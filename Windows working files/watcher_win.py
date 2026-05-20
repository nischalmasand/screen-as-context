#!/usr/bin/env python3
"""Active-window / pinned-app / region screen watcher — Windows port.

Mirror of the macOS `watcher.py`. Same on-disk contract:
    <project>/.screen-context/{daemon.pid, daemon.log, latest.png, latest.txt,
                               ocr.log, CONTEXT.md, keyframes/}
    ~/.screen-as-context/{active.json, CONTEXT.md}

…so the Claude Code hook at `~/.claude/hooks/screen-as-context.sh` works
unchanged on Windows (as long as it's invoked under WSL, Git Bash, or any
bash-capable Claude Code runtime).

Implementation:
  • Window capture       — Win32 `PrintWindow(hwnd, dc, PW_RENDERFULLCONTENT)`
                           with a BitBlt fallback for older windows.
  • Region capture       — BitBlt from the desktop DC, clipped to the rect.
  • Window enumeration   — `EnumWindows` + `GetWindowThreadProcessId` + psutil.
  • OCR                  — `winrt.windows.media.ocr.OcrEngine` (built into
                           Windows 10+; no external Tesseract dependency).
  • DPI awareness        — `SetProcessDpiAwareness(2)` so captures are at the
                           real pixel resolution.

This file has not been executed yet (the author developed it on macOS). Test
on a Windows machine before relying on it.
"""

import argparse
import asyncio
import ctypes
import difflib
import io
import json
import os
import signal
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import win32gui
import win32ui
import win32con
import win32process
import psutil
from PIL import Image

# winrt — Windows.Media.Ocr APIs
from winrt.windows.media.ocr import OcrEngine
from winrt.windows.globalization import Language
from winrt.windows.graphics.imaging import BitmapDecoder
from winrt.windows.storage.streams import InMemoryRandomAccessStream, DataWriter

# ----------------------------------------------------------------------------
# Globals — reassigned in main() after argparse
# ----------------------------------------------------------------------------

ROOT = Path(__file__).resolve().parent
CTX = ROOT / ".screen-context"
KEYFRAMES = CTX / "keyframes"
OCR_LOG = CTX / "ocr.log"
LATEST_TXT = CTX / "latest.txt"
LATEST_PNG = CTX / "latest.png"
DAEMON_LOG = CTX / "daemon.log"
PID_FILE = CTX / "daemon.pid"
CONTEXT_MD = CTX / "CONTEXT.md"

GLOBAL_DIR = Path.home() / ".screen-as-context"
GLOBAL_ACTIVE = GLOBAL_DIR / "active.json"
GLOBAL_CONTEXT_MD = GLOBAL_DIR / "CONTEXT.md"

PIN_APP: "str | None" = None
REGION: "tuple[float, float, float, float] | None" = None
INTERVAL: float = 3.0
RECENT_KEYFRAMES: list = []

MAX_LOG_LINES = 5000
MAX_KEYFRAMES = 50
KEYFRAME_EVERY_N_TICKS = 30
KEYFRAME_DIFF_THRESHOLD = 20

_running = True

# Win32 constants the bindings don't expose by name
PW_RENDERFULLCONTENT = 0x00000002

_user32 = ctypes.windll.user32


# ----------------------------------------------------------------------------
# Logging
# ----------------------------------------------------------------------------

def log(msg: str) -> None:
    ts = datetime.now().strftime("%H:%M:%S")
    try:
        with DAEMON_LOG.open("a", encoding="utf-8") as f:
            f.write(f"[{ts}] {msg}\n")
    except Exception:
        pass


# ----------------------------------------------------------------------------
# pid / active.json ownership
# ----------------------------------------------------------------------------

def write_pid_files() -> None:
    PID_FILE.write_text(f"{os.getpid()}\n", encoding="utf-8")
    GLOBAL_DIR.mkdir(parents=True, exist_ok=True)
    payload = {
        "project": str(ROOT),
        "pid": os.getpid(),
        "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "interval": INTERVAL,
        "pin_app": PIN_APP,
        "region": list(REGION) if REGION else None,
        "platform": "windows",
    }
    GLOBAL_ACTIVE.write_text(json.dumps(payload, indent=2), encoding="utf-8")


def cleanup_pid_files() -> None:
    """Remove pid / active.json / global CONTEXT.md ONLY if they still point at us.
    Guards against orphan-race scenarios where a duplicate watcher's signal
    handler could otherwise clobber an alive watcher's files."""
    my_pid = os.getpid()
    try:
        if PID_FILE.exists():
            content = PID_FILE.read_text(encoding="utf-8").strip()
            if content == str(my_pid):
                PID_FILE.unlink()
    except Exception:
        pass
    try:
        if GLOBAL_ACTIVE.exists():
            data = json.loads(GLOBAL_ACTIVE.read_text(encoding="utf-8"))
            if data.get("pid") == my_pid:
                GLOBAL_ACTIVE.unlink()
                try:
                    if GLOBAL_CONTEXT_MD.exists():
                        GLOBAL_CONTEXT_MD.unlink()
                except Exception:
                    pass
    except Exception:
        pass


# ----------------------------------------------------------------------------
# Window enumeration
# ----------------------------------------------------------------------------

def _is_real_window(hwnd) -> bool:
    """Skip invisible, parented, tiny, or untitled windows."""
    if not win32gui.IsWindowVisible(hwnd):
        return False
    if win32gui.GetParent(hwnd) != 0:
        return False
    if not win32gui.GetWindowText(hwnd):
        return False
    try:
        l, t, r, b = win32gui.GetWindowRect(hwnd)
        if (r - l) < 100 or (b - t) < 100:
            return False
    except Exception:
        return False
    return True


def _process_name_for_hwnd(hwnd) -> str:
    try:
        _, pid = win32process.GetWindowThreadProcessId(hwnd)
        if pid <= 0:
            return "?"
        return psutil.Process(pid).name() or "?"
    except Exception:
        return "?"


def find_target_window():
    """Return (hwnd, owner_process_name, window_title) or None.

    If PIN_APP is set, find any visible top-level window whose owning process
    name OR window title contains PIN_APP (case-insensitive). Prefers the
    foreground window among matches, else returns the first found.

    If PIN_APP is unset, returns the foreground window.
    """
    if PIN_APP:
        target = PIN_APP.lower()
        matched = []

        def enum_proc(hwnd, _):
            if not _is_real_window(hwnd):
                return True
            name = _process_name_for_hwnd(hwnd)
            title = win32gui.GetWindowText(hwnd)
            if target in name.lower() or target in title.lower():
                matched.append((hwnd, name, title))
            return True

        win32gui.EnumWindows(enum_proc, None)
        if not matched:
            return None
        fg = win32gui.GetForegroundWindow()
        for m in matched:
            if m[0] == fg:
                return m
        return matched[0]

    hwnd = win32gui.GetForegroundWindow()
    if hwnd == 0 or not _is_real_window(hwnd):
        return None
    return (hwnd, _process_name_for_hwnd(hwnd), win32gui.GetWindowText(hwnd))


# ----------------------------------------------------------------------------
# Capture
# ----------------------------------------------------------------------------

def _dib_to_pil(bmp_handle) -> Image.Image:
    """Convert a win32ui CreateBitmap output to a PIL Image."""
    bmp_info = bmp_handle.GetInfo()
    bmp_str = bmp_handle.GetBitmapBits(True)
    return Image.frombuffer(
        "RGB",
        (bmp_info["bmWidth"], bmp_info["bmHeight"]),
        bmp_str, "raw", "BGRX", 0, 1,
    )


def _capture_window_via_printwindow(hwnd):
    """Capture an HWND. Uses PrintWindow with PW_RENDERFULLCONTENT for accurate
    captures of DWM-rendered windows (Chrome, Electron, modern Win32). Falls
    back to BitBlt if PrintWindow refuses."""
    hwndDC = None
    mfcDC = None
    saveDC = None
    bmp = None
    try:
        l, t, r, b = win32gui.GetWindowRect(hwnd)
        w, h = r - l, b - t
        if w < 1 or h < 1:
            return None
        hwndDC = win32gui.GetWindowDC(hwnd)
        mfcDC = win32ui.CreateDCFromHandle(hwndDC)
        saveDC = mfcDC.CreateCompatibleDC()
        bmp = win32ui.CreateBitmap()
        bmp.CreateCompatibleBitmap(mfcDC, w, h)
        saveDC.SelectObject(bmp)

        result = _user32.PrintWindow(hwnd, saveDC.GetSafeHdc(), PW_RENDERFULLCONTENT)
        if result == 0:
            saveDC.BitBlt((0, 0), (w, h), mfcDC, (0, 0), win32con.SRCCOPY)
        return _dib_to_pil(bmp)
    except Exception as e:
        log(f"window-capture exception: {e}")
        return None
    finally:
        try:
            if bmp is not None:
                win32gui.DeleteObject(bmp.GetHandle())
        except Exception:
            pass
        try:
            if saveDC is not None:
                saveDC.DeleteDC()
        except Exception:
            pass
        try:
            if mfcDC is not None:
                mfcDC.DeleteDC()
        except Exception:
            pass
        try:
            if hwndDC is not None:
                win32gui.ReleaseDC(hwnd, hwndDC)
        except Exception:
            pass


def _capture_region(rect):
    """Capture a fixed screen-coordinate rectangle off the primary display."""
    hdesktop = None
    hwndDC = None
    mfcDC = None
    saveDC = None
    bmp = None
    try:
        x, y, w, h = int(rect[0]), int(rect[1]), int(rect[2]), int(rect[3])
        if w < 1 or h < 1:
            return None
        hdesktop = win32gui.GetDesktopWindow()
        hwndDC = win32gui.GetWindowDC(hdesktop)
        mfcDC = win32ui.CreateDCFromHandle(hwndDC)
        saveDC = mfcDC.CreateCompatibleDC()
        bmp = win32ui.CreateBitmap()
        bmp.CreateCompatibleBitmap(mfcDC, w, h)
        saveDC.SelectObject(bmp)
        saveDC.BitBlt((0, 0), (w, h), mfcDC, (x, y), win32con.SRCCOPY)
        return _dib_to_pil(bmp)
    except Exception as e:
        log(f"region-capture exception: {e}")
        return None
    finally:
        try:
            if bmp is not None:
                win32gui.DeleteObject(bmp.GetHandle())
        except Exception:
            pass
        try:
            if saveDC is not None:
                saveDC.DeleteDC()
        except Exception:
            pass
        try:
            if mfcDC is not None:
                mfcDC.DeleteDC()
        except Exception:
            pass
        try:
            if hdesktop is not None and hwndDC is not None:
                win32gui.ReleaseDC(hdesktop, hwndDC)
        except Exception:
            pass


def image_to_png_bytes(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


# ----------------------------------------------------------------------------
# OCR — Windows.Media.Ocr (async)
# ----------------------------------------------------------------------------

async def _ocr_png_async(png_bytes: bytes) -> str:
    stream = InMemoryRandomAccessStream()
    writer = DataWriter(stream.get_output_stream_at(0))
    writer.write_bytes(png_bytes)
    await writer.store_async()
    await writer.flush_async()
    stream.seek(0)

    decoder = await BitmapDecoder.create_async(stream)
    bitmap = await decoder.get_software_bitmap_async()

    # Prefer English; if the language pack isn't installed, fall back to the
    # user's profile languages. If neither works, return empty.
    language = Language("en-US")
    engine = OcrEngine.try_create_from_language(language)
    if engine is None:
        engine = OcrEngine.try_create_from_user_profile_languages()
    if engine is None:
        return ""

    result = await engine.recognize_async(bitmap)
    return "\n".join(line.text for line in result.lines)


def ocr_png(png_bytes: bytes) -> str:
    try:
        return asyncio.run(_ocr_png_async(png_bytes))
    except Exception as e:
        log(f"OCR exception: {e}")
        return ""


# ----------------------------------------------------------------------------
# Diff + state files
# ----------------------------------------------------------------------------

def rotate_log() -> None:
    if not OCR_LOG.exists():
        return
    try:
        with OCR_LOG.open("r", encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
        if len(lines) > MAX_LOG_LINES:
            with OCR_LOG.open("w", encoding="utf-8") as f:
                f.writelines(lines[-MAX_LOG_LINES:])
    except Exception as e:
        log(f"rotate_log error: {e}")


def prune_keyframes() -> None:
    try:
        files = sorted(KEYFRAMES.glob("*.png"), key=lambda p: p.stat().st_mtime)
        while len(files) > MAX_KEYFRAMES:
            files[0].unlink(missing_ok=True)
            files = files[1:]
    except Exception:
        pass


def append_diff(prev: str, curr: str, header: str) -> int:
    diff = list(difflib.unified_diff(prev.splitlines(), curr.splitlines(),
                                     lineterm="", n=1))
    if not diff:
        return 0
    added = sum(1 for line in diff if line.startswith("+") and not line.startswith("+++"))
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    with OCR_LOG.open("a", encoding="utf-8") as f:
        f.write(f"\n=== {ts} | {header} ===\n")
        for line in diff:
            f.write(line + "\n")
    return added


def write_context_md(header: str, tick: int) -> None:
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
            latest_text = LATEST_TXT.read_text(encoding="utf-8", errors="replace")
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
- **Platform:** Windows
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
    CONTEXT_MD.write_text(body, encoding="utf-8")
    try:
        GLOBAL_DIR.mkdir(parents=True, exist_ok=True)
        GLOBAL_CONTEXT_MD.write_text(body, encoding="utf-8")
    except Exception:
        pass


# ----------------------------------------------------------------------------
# Signal handler
# ----------------------------------------------------------------------------

def handle_signal(signum, frame):
    global _running
    _running = False
    log(f"received signal {signum}, shutting down")


# ----------------------------------------------------------------------------
# DPI awareness — must run before any GDI calls
# ----------------------------------------------------------------------------

def _set_dpi_awareness() -> None:
    try:
        # PROCESS_PER_MONITOR_DPI_AWARE = 2 (Windows 8.1+)
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
        return
    except Exception:
        pass
    try:
        ctypes.windll.user32.SetProcessDPIAware()
    except Exception:
        pass


# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------

def main():
    global ROOT, CTX, KEYFRAMES, OCR_LOG, LATEST_TXT, LATEST_PNG, DAEMON_LOG
    global PID_FILE, CONTEXT_MD, PIN_APP, REGION, INTERVAL

    parser = argparse.ArgumentParser()
    parser.add_argument("--interval", type=float, default=3.0)
    parser.add_argument("--project", type=str, default=None,
                        help="Project directory to write .screen-context/ under. Defaults to script dir.")
    parser.add_argument("--pin-app", type=str, default=None,
                        help="Match against owner process name (e.g. 'chrome', 'studio64') "
                             "OR window title substring. Default: follow foreground.")
    parser.add_argument("--region", type=str, default=None,
                        help="'x,y,w,h' in primary-display screen coords. Overrides --pin-app.")
    args = parser.parse_args()

    if args.project:
        ROOT = Path(args.project).expanduser().resolve()
    CTX = ROOT / ".screen-context"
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

    _set_dpi_awareness()

    # SIGINT always works on Windows. SIGTERM is mapped to SIGINT under Windows
    # Python. SIGBREAK fires on Ctrl-Break. Register all that the platform allows.
    signal.signal(signal.SIGINT, handle_signal)
    for s in ("SIGTERM", "SIGBREAK"):
        if hasattr(signal, s):
            try:
                signal.signal(getattr(signal, s), handle_signal)
            except Exception:
                pass

    write_pid_files()
    log(f"watcher started, project={ROOT}, interval={args.interval}s, "
        f"pin_app={PIN_APP!r}, region={REGION}, pid={os.getpid()}")

    prev_text = LATEST_TXT.read_text(encoding="utf-8", errors="replace") if LATEST_TXT.exists() else ""
    prev_title = ""
    tick = 0

    try:
        while _running:
            tick += 1
            try:
                if REGION is not None:
                    x, y, w, h = REGION
                    header = f"Region {int(w)}×{int(h)} @ ({int(x)},{int(y)})"
                    img = _capture_region(REGION)
                    if img is None:
                        log(f"capture failed for {header}")
                        time.sleep(args.interval)
                        continue
                else:
                    win = find_target_window()
                    if win is None:
                        time.sleep(args.interval)
                        continue
                    hwnd, owner, title = win
                    header = f"{owner} — {title}".strip(" —")
                    img = _capture_window_via_printwindow(hwnd)
                    if img is None:
                        log(f"capture failed for {header}")
                        time.sleep(args.interval)
                        continue

                png = image_to_png_bytes(img)
                LATEST_PNG.write_bytes(png)
                text = ocr_png(png)

                added = append_diff(prev_text, text, header)
                LATEST_TXT.write_text(text, encoding="utf-8")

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

                # Re-assert pid ownership periodically (defense vs duplicate-watcher races).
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
