#!/usr/bin/env python3
"""Active-window screen watcher. Captures frontmost window, OCRs via Apple
Vision, appends diffs to ocr.log, saves keyframe screenshots on big changes."""

import argparse
import difflib
import fcntl
import math
import os
import signal
import sys
import threading
from datetime import datetime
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
LOCK_FILE = CTX / "daemon.lock"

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
_stop_event = threading.Event()
_lock_handle = None
_force_ocr_failure = False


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


def _pick_front_window(windows):
    """Pick the frontmost normal, visible window from Quartz's live z-order."""
    for w in windows:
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
        apps = list(NSWorkspace.sharedWorkspace().runningApplications())
        # The UI passes a localized app name. Prefer an exact name or bundle-ID
        # match so short names such as "Code" cannot accidentally select Xcode
        # or another similarly named process.
        for app in apps:
            name = (app.localizedName() or "")
            bundle = (app.bundleIdentifier() or "")
            if target == name.lower() or target == bundle.lower():
                hit = _pick_window(app.processIdentifier(), windows)
                if hit:
                    return hit
        return None

    # Quartz returns windows in current front-to-back order. Using that live
    # stack avoids NSWorkspace.frontmostApplication() becoming stale in this
    # background Python process, which has no AppKit event loop.
    return _pick_front_window(windows)


def capture_region_png(region):
    # type: (tuple) -> "bytes | None"
    """Capture a fixed rectangle in global Quartz display coordinates."""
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
    if _force_ocr_failure:
        raise RuntimeError("Vision OCR failed: forced release-test failure")
    ns_data = NSData.dataWithBytes_length_(png_bytes, len(png_bytes))
    handler = Vision.VNImageRequestHandler.alloc().initWithData_options_(ns_data, None)
    request = Vision.VNRecognizeTextRequest.alloc().init()
    request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
    request.setUsesLanguageCorrection_(False)
    ok, err = handler.performRequests_error_([request], objc.nil)
    if not ok:
        raise RuntimeError(f"Vision OCR failed: {err}")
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


def acquire_project_lock() -> None:
    """Allow only one watcher to own a project's capture directory."""
    global _lock_handle
    _lock_handle = LOCK_FILE.open("a+")
    try:
        fcntl.flock(_lock_handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        _lock_handle.close()
        _lock_handle = None
        raise RuntimeError(f"another watcher is already running for {ROOT}")


def write_pid_file() -> None:
    """Write the project-local daemon PID after the project lock is held."""
    PID_FILE.write_text(f"{os.getpid()}\n")


def cleanup_pid_files() -> None:
    """Remove only this process's PID file, then release the project lock."""
    global _lock_handle
    my_pid = os.getpid()
    try:
        if PID_FILE.exists():
            try:
                content = PID_FILE.read_text().strip()
                if content == str(my_pid):
                    PID_FILE.unlink()
            except Exception:
                pass
    except Exception:
        pass
    if _lock_handle is not None:
        try:
            fcntl.flock(_lock_handle.fileno(), fcntl.LOCK_UN)
            _lock_handle.close()
        except Exception:
            pass
        _lock_handle = None


def write_context_md(header: str, tick: int) -> None:
    """Build the project-local CONTEXT.md. Cheap, called every successful tick."""
    last_tick_iso = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    if REGION is not None:
        x, y, w, h = REGION
        target_line = f"Region {int(w)}×{int(h)} @ ({int(x)},{int(y)})"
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


def handle_signal(signum, frame):
    global _running
    _running = False
    _stop_event.set()
    log(f"received signal {signum}, shutting down")


def main():
    global ROOT, CTX, KEYFRAMES, OCR_LOG, LATEST_TXT, LATEST_PNG, DAEMON_LOG
    global PID_FILE, CONTEXT_MD, LOCK_FILE, PIN_APP, REGION, INTERVAL
    global _force_ocr_failure
    parser = argparse.ArgumentParser()
    parser.add_argument("--interval", type=float, default=3.0)
    parser.add_argument("--project", type=str, default=None,
                        help="Project directory to write .screen-context/ under. Defaults to script dir.")
    parser.add_argument("--pin-app", type=str, default=None,
                        help="Pin capture to this exact app name or bundle id. Default: follow frontmost.")
    parser.add_argument("--region", type=str, default=None,
                        help="Capture a fixed screen rectangle 'x,y,w,h' (Quartz coords). Overrides --pin-app.")
    parser.add_argument("--test-force-ocr-failure", action="store_true",
                        help=argparse.SUPPRESS)
    args = parser.parse_args()

    if args.project:
        ROOT = Path(args.project).expanduser().resolve()
    if not ROOT.is_dir():
        parser.error(f"project directory does not exist: {ROOT}")
    CTX = ROOT / ".screen-context"
    KEYFRAMES = CTX / "keyframes"
    OCR_LOG = CTX / "ocr.log"
    LATEST_TXT = CTX / "latest.txt"
    LATEST_PNG = CTX / "latest.png"
    DAEMON_LOG = CTX / "daemon.log"
    PID_FILE = CTX / "daemon.pid"
    CONTEXT_MD = CTX / "CONTEXT.md"
    LOCK_FILE = CTX / "daemon.lock"
    PIN_APP = args.pin_app
    INTERVAL = args.interval
    _force_ocr_failure = args.test_force_ocr_failure
    if not math.isfinite(INTERVAL) or INTERVAL <= 0:
        parser.error("--interval must be a positive number")
    if args.region:
        try:
            parts = [float(p) for p in args.region.split(",")]
        except ValueError:
            parser.error("--region must contain four numbers: x,y,w,h")
        if (
            len(parts) != 4
            or not all(math.isfinite(value) for value in parts)
            or parts[2] <= 0
            or parts[3] <= 0
        ):
            parser.error("--region must contain four finite numbers with positive width and height")
        REGION = (parts[0], parts[1], parts[2], parts[3])

    CTX.mkdir(parents=True, exist_ok=True)
    KEYFRAMES.mkdir(exist_ok=True)

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    try:
      acquire_project_lock()
      write_pid_file()
      log(f"watcher started, project={ROOT}, interval={args.interval}s, pin_app={PIN_APP!r}, region={REGION}, pid={os.getpid()}")

      prev_text = LATEST_TXT.read_text() if LATEST_TXT.exists() else ""
      prev_title = ""
      tick = 0

      while _running:
        tick += 1
        try:
            if REGION is not None:
                x, y, w, h = REGION
                header = f"Region {int(w)}×{int(h)} @ ({int(x)},{int(y)})"
                png = capture_region_png(REGION)
                if png is None:
                    log(f"capture failed for {header}")
                    _stop_event.wait(args.interval)
                    continue
            else:
                win = find_target_window()
                if win is None:
                    _stop_event.wait(args.interval)
                    continue
                win_id, owner, title = win
                header = f"{owner} — {title}".strip(" —")

                png = capture_window_png(win_id)
                if png is None:
                    log(f"capture failed for {header}")
                    _stop_event.wait(args.interval)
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
            prev_text = text
            prev_title = header

        except Exception as e:
            log(f"tick error: {e}")

        _stop_event.wait(args.interval)
    finally:
      cleanup_pid_files()
      try:
          log("watcher exited cleanly")
      except Exception:
          pass


if __name__ == "__main__":
    main()
