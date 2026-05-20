#!/usr/bin/env python3
"""Active-window screen watcher. Captures frontmost window, OCRs via Apple
Vision, appends diffs to ocr.log, saves keyframe screenshots on big changes."""

import argparse
import difflib
import json
import os
import signal
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import Quartz
from AppKit import NSWorkspace
from Foundation import NSData
import Vision
import objc

# These paths are reassigned in main() once --project is parsed.
ROOT = Path(__file__).resolve().parent
CTX = ROOT / ".screen-context"
KEYFRAMES = CTX / "keyframes"
OCR_LOG = CTX / "ocr.log"
LATEST_TXT = CTX / "latest.txt"
LATEST_PNG = CTX / "latest.png"
DAEMON_LOG = CTX / "daemon.log"
PID_FILE = CTX / "daemon.pid"
CONTEXT_MD = CTX / "CONTEXT.md"
CURSORRULES = ROOT / ".cursorrules"

RULE_START = "# >>> SCREEN AS CONTEXT RULE START >>>"
RULE_END = "# <<< SCREEN AS CONTEXT RULE END <<<"

RULE_BLOCK = f"""{RULE_START}
# This block is automatically managed by the Screen as Context app. Do not edit.
# Whenever the user asks questions or issues instructions:
# If '.screen-context/CONTEXT.md' exists, always read it in the background
# to get the real-time visual and text context of the user's active window/IDE.
{RULE_END}
"""

GLOBAL_DIR = Path.home() / ".screen-as-context"
GLOBAL_ACTIVE = GLOBAL_DIR / "active.json"
GLOBAL_CONTEXT_MD = GLOBAL_DIR / "CONTEXT.md"

# Note: type annotations on these globals use string-quoted forward references
# so this file works on Python 3.9 (Apple's bundled `/usr/bin/python3`).
# Without the quotes, PEP 604 `X | Y` syntax requires Python 3.10+.
PIN_APP = None              # type: "str | None"
REGION = None               # type: "tuple[float, float, float, float] | None"  # (x, y, w, h) Quartz screen coords (top-left origin)
INTERVAL = 3.0              # type: float
LAST_HEADER = ""            # type: str
RECENT_KEYFRAMES = []       # type: "list[tuple[str, str]]"  # (timestamp, reason)

MAX_LOG_LINES = 5000
MAX_KEYFRAMES = 50
KEYFRAME_EVERY_N_TICKS = 30
KEYFRAME_DIFF_THRESHOLD = 20

_running = True


def log(msg: str) -> None:
    ts = datetime.now().strftime("%H:%M:%S")
    with DAEMON_LOG.open("a") as f:
        f.write(f"[{ts}] {msg}\n")


def _pick_window(target_pid: int, windows):
    """Pick the topmost layer-0 window owned by target_pid (>= 100x100)."""
    for w in windows:
        if w.get("kCGWindowOwnerPID") != target_pid:
            continue
        if w.get("kCGWindowLayer", 0) != 0:
            continue
        bounds = w.get("kCGWindowBounds", {})
        if bounds.get("Width", 0) < 100 or bounds.get("Height", 0) < 100:
            continue
        return (
            w["kCGWindowNumber"],
            w.get("kCGWindowOwnerName", "?"),
            w.get("kCGWindowName", "") or "",
        )
    return None


def find_target_window():
    """Return (window_id, owner_name, window_title).
    If PIN_APP set, follow that app's top window even when not frontmost.
    Else follow the frontmost app."""
    opts = Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements
    windows = Quartz.CGWindowListCopyWindowInfo(opts, Quartz.kCGNullWindowID)

    if PIN_APP:
        target = PIN_APP.lower()
        for app in NSWorkspace.sharedWorkspace().runningApplications():
            name = (app.localizedName() or "")
            bundle = (app.bundleIdentifier() or "")
            if target in name.lower() or target in bundle.lower():
                hit = _pick_window(app.processIdentifier(), windows)
                if hit:
                    return hit
        return None

    front = NSWorkspace.sharedWorkspace().frontmostApplication()
    if front is None:
        return None
    return _pick_window(front.processIdentifier(), windows)


def capture_region_png(region):
    # type: (tuple) -> "bytes | None"
    """Capture a fixed rectangle on the primary display (Quartz coords)."""
    x, y, w, h = region
    rect = Quartz.CGRectMake(x, y, w, h)
    img = Quartz.CGWindowListCreateImage(
        rect,
        Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
        Quartz.kCGNullWindowID,
        Quartz.kCGWindowImageDefault,
    )
    if img is None:
        return None
    data = Quartz.CFDataCreateMutable(None, 0)
    dest = Quartz.CGImageDestinationCreateWithData(data, "public.png", 1, None)
    if dest is None:
        return None
    Quartz.CGImageDestinationAddImage(dest, img, None)
    if not Quartz.CGImageDestinationFinalize(dest):
        return None
    return bytes(data)


def capture_window_png(window_id):
    # type: (int) -> "bytes | None"
    img = Quartz.CGWindowListCreateImage(
        Quartz.CGRectNull,
        Quartz.kCGWindowListOptionIncludingWindow,
        window_id,
        Quartz.kCGWindowImageBoundsIgnoreFraming | Quartz.kCGWindowImageNominalResolution,
    )
    if img is None:
        return None
    data = Quartz.CFDataCreateMutable(None, 0)
    dest = Quartz.CGImageDestinationCreateWithData(data, "public.png", 1, None)
    if dest is None:
        return None
    Quartz.CGImageDestinationAddImage(dest, img, None)
    if not Quartz.CGImageDestinationFinalize(dest):
        return None
    return bytes(data)


def ocr_png(png_bytes: bytes) -> str:
    ns_data = NSData.dataWithBytes_length_(png_bytes, len(png_bytes))
    handler = Vision.VNImageRequestHandler.alloc().initWithData_options_(ns_data, None)
    request = Vision.VNRecognizeTextRequest.alloc().init()
    request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
    request.setUsesLanguageCorrection_(False)
    ok, err = handler.performRequests_error_([request], objc.nil)
    if not ok:
        return ""
    lines = []
    for obs in request.results() or []:
        top = obs.topCandidates_(1)
        if top and len(top) > 0:
            lines.append(str(top[0].string()))
    return "\n".join(lines)


def rotate_log() -> None:
    if not OCR_LOG.exists():
        return
    try:
        with OCR_LOG.open("r") as f:
            lines = f.readlines()
        if len(lines) > MAX_LOG_LINES:
            with OCR_LOG.open("w") as f:
                f.writelines(lines[-MAX_LOG_LINES:])
    except Exception as e:
        log(f"rotate_log error: {e}")


def prune_keyframes() -> None:
    files = sorted(KEYFRAMES.glob("*.png"), key=lambda p: p.stat().st_mtime)
    while len(files) > MAX_KEYFRAMES:
        files[0].unlink(missing_ok=True)
        files = files[1:]


def append_diff(prev: str, curr: str, header: str) -> int:
    """Append unified diff to ocr.log. Returns number of added lines."""
    diff = list(
        difflib.unified_diff(
            prev.splitlines(),
            curr.splitlines(),
            lineterm="",
            n=1,
        )
    )
    if not diff:
        return 0
    added = sum(1 for line in diff if line.startswith("+") and not line.startswith("+++"))
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    with OCR_LOG.open("a") as f:
        f.write(f"\n=== {ts} | {header} ===\n")
        for line in diff:
            f.write(line + "\n")
    return added


def write_pid_files() -> None:
    """Write daemon.pid (project-local) and active.json (global)."""
    PID_FILE.write_text(f"{os.getpid()}\n")
    GLOBAL_DIR.mkdir(parents=True, exist_ok=True)
    payload = {
        "project": str(ROOT),
        "pid": os.getpid(),
        "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "interval": INTERVAL,
        "pin_app": PIN_APP,
        "region": list(REGION) if REGION else None,
    }
    GLOBAL_ACTIVE.write_text(json.dumps(payload, indent=2))


def cleanup_pid_files() -> None:
    """Remove pid file, active.json, and CONTEXT.md mirror — only if they still
    point to this process. Prevents an exiting duplicate watcher from clobbering
    state owned by an earlier one that's still alive."""
    my_pid = os.getpid()
    try:
        if PID_FILE.exists():
            try:
                content = PID_FILE.read_text().strip()
                if content == str(my_pid):
                    PID_FILE.unlink()
                    manage_cursorrules_uninstall()
            except Exception:
                pass
    except Exception:
        pass
    try:
        if GLOBAL_ACTIVE.exists():
            data = json.loads(GLOBAL_ACTIVE.read_text())
            if data.get("pid") == my_pid:
                GLOBAL_ACTIVE.unlink()
                # Only clear the global CONTEXT.md mirror if active.json was ours.
                try:
                    if GLOBAL_CONTEXT_MD.exists():
                        GLOBAL_CONTEXT_MD.unlink()
                except Exception:
                    pass
    except Exception:
        pass


def manage_cursorrules_install() -> None:
    try:
        content = ""
        if CURSORRULES.exists():
            content = CURSORRULES.read_text(encoding="utf-8", errors="replace")
        
        # If our rule is already there, do nothing
        if RULE_START in content:
            return
            
        # Append the rule block to the file
        new_content = content
        if new_content and not new_content.endswith("\n"):
            new_content += "\n"
        new_content += RULE_BLOCK
        CURSORRULES.write_text(new_content, encoding="utf-8")
        log("installed Cursor rule block into .cursorrules")
    except Exception as e:
        log(f"failed to manage .cursorrules install: {e}")


def manage_cursorrules_uninstall() -> None:
    try:
        if not CURSORRULES.exists():
            return
        content = CURSORRULES.read_text(encoding="utf-8", errors="replace")
        if RULE_START not in content:
            return
            
        # Strip the block cleanly
        lines = content.splitlines()
        new_lines = []
        in_block = False
        for line in lines:
            if line.strip() == RULE_START:
                in_block = True
                continue
            if line.strip() == RULE_END:
                in_block = False
                continue
            if not in_block:
                new_lines.append(line)
                
        # Write back or delete if now empty
        if not new_lines or (len(new_lines) == 1 and new_lines[0].strip() == ""):
            CURSORRULES.unlink(missing_ok=True)
            log("removed empty .cursorrules file")
        else:
            new_content = "\n".join(new_lines)
            if new_content.strip() == "":
                CURSORRULES.unlink(missing_ok=True)
                log("removed empty .cursorrules file")
            else:
                if not new_content.endswith("\n"):
                    new_content += "\n"
                CURSORRULES.write_text(new_content, encoding="utf-8")
                log("removed Cursor rule block from .cursorrules")
    except Exception as e:
        log(f"failed to manage .cursorrules uninstall: {e}")


def write_context_md(header: str, tick: int) -> None:
    """Build CONTEXT.md and mirror to the global path. Cheap, called every tick."""
    last_tick_iso = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    if REGION is not None:
        x, y, w, h = REGION
        target_line = f"Region {int(w)}×{int(h)} @ ({int(x)},{int(y)}) on primary display"
    elif PIN_APP:
        target_line = f"Pinned to: {PIN_APP}"
    else:
        target_line = "Following active window"
    keyframes_section = "\n".join(
        f"- {ts} — keyframe ({reason})"
        for ts, reason in RECENT_KEYFRAMES[-10:][::-1]
    ) or "_(none yet this session)_"

    latest_text = ""
    if LATEST_TXT.exists():
        try:
            latest_text = LATEST_TXT.read_text()
            if len(latest_text) > 6000:
                latest_text = latest_text[-6000:]
        except Exception:
            latest_text = ""

    diffs_tail = ""
    if OCR_LOG.exists():
        try:
            with OCR_LOG.open("rb") as f:
                f.seek(0, 2)
                size = f.tell()
                f.seek(max(0, size - 6000))
                diffs_tail = f.read().decode("utf-8", errors="replace")
        except Exception:
            diffs_tail = ""

    body = f"""# Screen Context — {header or 'unknown'}

- **Project:** {ROOT}
- **Target:** {target_line}
- **Last tick:** {last_tick_iso} (tick #{tick})
- **Interval:** {INTERVAL}s
- **Latest screenshot:** `.screen-context/latest.png`

## Recent keyframes
{keyframes_section}

## Current window OCR (full, latest tick)
```
{latest_text}
```

## Recent OCR diffs (tail)
```
{diffs_tail}
```
"""
    CONTEXT_MD.write_text(body)
    try:
        GLOBAL_DIR.mkdir(parents=True, exist_ok=True)
        GLOBAL_CONTEXT_MD.write_text(body)
    except Exception:
        pass


def handle_signal(signum, frame):
    global _running
    _running = False
    log(f"received signal {signum}, shutting down")


def main():
    global ROOT, CTX, KEYFRAMES, OCR_LOG, LATEST_TXT, LATEST_PNG, DAEMON_LOG
    global PID_FILE, CONTEXT_MD, CURSORRULES, PIN_APP, REGION, INTERVAL
    parser = argparse.ArgumentParser()
    parser.add_argument("--interval", type=float, default=3.0)
    parser.add_argument("--project", type=str, default=None,
                        help="Project directory to write .screen-context/ under. Defaults to script dir.")
    parser.add_argument("--pin-app", type=str, default=None,
                        help="Pin capture to this app (name or bundle id substring). Default: follow frontmost.")
    parser.add_argument("--region", type=str, default=None,
                        help="Capture a fixed screen rectangle 'x,y,w,h' (Quartz coords). Overrides --pin-app.")
    args = parser.parse_args()

    if args.project:
        ROOT = Path(args.project).expanduser().resolve()
    CTX = ROOT / ".screen-context"
    CURSORRULES = ROOT / ".cursorrules"
    KEYFRAMES = CTX / "keyframes"
    OCR_LOG = CTX / "ocr.log"
    LATEST_TXT = CTX / "latest.txt"
    LATEST_PNG = CTX / "latest.png"
    DAEMON_LOG = CTX / "daemon.log"
    PID_FILE = CTX / "daemon.pid"
    CONTEXT_MD = CTX / "CONTEXT.md"
    PIN_APP = args.pin_app
    INTERVAL = args.interval
    if args.region:
        try:
            parts = [float(p) for p in args.region.split(",")]
            if len(parts) == 4:
                REGION = (parts[0], parts[1], parts[2], parts[3])
        except Exception:
            REGION = None

    CTX.mkdir(parents=True, exist_ok=True)
    KEYFRAMES.mkdir(exist_ok=True)

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    write_pid_files()
    manage_cursorrules_install()
    log(f"watcher started, project={ROOT}, interval={args.interval}s, pin_app={PIN_APP!r}, region={REGION}, pid={os.getpid()}")

    prev_text = LATEST_TXT.read_text() if LATEST_TXT.exists() else ""
    prev_title = ""
    tick = 0

    try:
      while _running:
        tick += 1
        try:
            if REGION is not None:
                x, y, w, h = REGION
                header = f"Region {int(w)}×{int(h)} @ ({int(x)},{int(y)})"
                png = capture_region_png(REGION)
                if png is None:
                    log(f"capture failed for {header}")
                    time.sleep(args.interval)
                    continue
            else:
                win = find_target_window()
                if win is None:
                    time.sleep(args.interval)
                    continue
                win_id, owner, title = win
                header = f"{owner} — {title}".strip(" —")

                png = capture_window_png(win_id)
                if png is None:
                    log(f"capture failed for {header}")
                    time.sleep(args.interval)
                    continue

            LATEST_PNG.write_bytes(png)
            text = ocr_png(png)

            added = append_diff(prev_text, text, header)
            LATEST_TXT.write_text(text)

            title_changed = header != prev_title
            should_keyframe = (
                added > KEYFRAME_DIFF_THRESHOLD
                or title_changed
                or tick % KEYFRAME_EVERY_N_TICKS == 0
            )
            if should_keyframe:
                ts_short = datetime.now().strftime("%H:%M:%S")
                kf_name = datetime.now().strftime("%Y%m%d-%H%M%S") + ".png"
                (KEYFRAMES / kf_name).write_bytes(png)
                prune_keyframes()
                reason = (
                    "window changed" if title_changed
                    else f"{added} lines added" if added > KEYFRAME_DIFF_THRESHOLD
                    else "periodic"
                )
                RECENT_KEYFRAMES.append((ts_short, reason))
                if len(RECENT_KEYFRAMES) > 50:
                    del RECENT_KEYFRAMES[:-50]

            rotate_log()
            write_context_md(header, tick)
            # Re-assert pid ownership periodically so we recover from another
            # exiting watcher having clobbered our files.
            if tick % 5 == 0:
                try:
                    write_pid_files()
                except Exception:
                    pass
            prev_text = text
            prev_title = header

        except Exception as e:
            log(f"tick error: {e}")

        time.sleep(args.interval)
    finally:
      cleanup_pid_files()
      log("watcher exited cleanly")


if __name__ == "__main__":
    main()
