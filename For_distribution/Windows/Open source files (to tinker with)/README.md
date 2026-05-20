# Screen as Context — Windows port (planning)

There's no working Windows build yet. This folder is intentionally empty of code — it holds the architecture plan for whoever wants to build the port. The Mac version is the reference implementation; see `../../Mac/Open source files (to tinker with)/` for the design.

---

## What needs to be ported

The Mac implementation has three pieces. Each needs a Windows-side equivalent:

### 1. Screen capture + OCR daemon

The Mac daemon (`watcher.py`) does three things in a loop: capture a window/region as PNG, OCR it, write diffs to disk. Windows-native equivalents:

| Mac piece | Windows piece |
|---|---|
| `CGWindowListCreateImage` (window/region capture) | **Windows.Graphics.Capture** (modern, supports HDR, capture-the-cursor option), or **BitBlt + GDI** (older, simpler, works on all Windows versions) |
| `VNRecognizeTextRequest` (Apple Vision OCR) | **Windows.Media.Ocr** (built into Windows 10+, decent quality, no external dependency), or **Tesseract** via `pytesseract` (cross-platform but requires an install) |
| `NSWorkspace.runningApplications` (frontmost / pinned app lookup) | **EnumWindows + GetWindowThreadProcessId + GetWindowText** via `pywin32` |
| `signal.SIGTERM` handler for cleanup | Same on Windows via Python `signal` module (use `CTRL_BREAK_EVENT` for graceful shutdown from the parent) |

A **Python daemon stays the same shape** — capture loop, OCR, diff, write to `.screen-context/`. Just swap the pyobjc imports for `pywin32` + `winrt-Windows.Media.Ocr` (or `pytesseract`).

A **starter watcher.py for Windows** would look like:

```python
# pseudocode — not real, just to give you the shape
import win32gui, win32ui, win32con  # window capture
from PIL import Image
import winrt.windows.media.ocr as ocr   # OCR
# capture_window_png() uses BitBlt instead of CGWindowListCreateImage
# ocr_png() uses Windows.Media.Ocr instead of VNRecognizeTextRequest
# the rest of the loop is unchanged
```

### 2. The Claude Code hook

**No changes needed.** The hook is bash, and Claude Code on Windows runs under WSL or Git Bash where bash works fine. The hook lives at `~/.claude/hooks/screen-as-context.sh` exactly the same way. Just need to make sure:
- The hook installer works for Windows path conventions (probably needs `C:\Users\<name>\.claude\` instead of `~/.claude/` if running outside WSL)
- The `python3` invocation inside the hook points at the Windows daemon's Python

### 3. The GUI app

The Mac app is SwiftUI/AppKit, none of which exists on Windows. Three reasonable choices:

- **Tauri** (Rust + web frontend) — lightweight (~5 MB), cross-platform, lets you re-skin the Mac UI with HTML/CSS. Most efficient if you want one codebase for both platforms eventually.
- **WinUI 3** (C# / XAML) — most native-Windows feel. Heavier; needs MSIX packaging.
- **Electron** (web frontend) — easy but heavyweight (~100+ MB per install). Fine if you don't care about install size.

**Recommendation: Tauri.** It can spawn the Python daemon as a subprocess just like the Swift `WatcherController` does on Mac, and the UI work translates cleanly.

The same UI sections apply: Project / Capture target / Interval / Start-Stop / Live preview. The Region picker on Windows needs an overlay window with `WS_EX_LAYERED | WS_EX_TRANSPARENT` for the dim, plus mouse capture for the drag-select.

### 4. First-run setup

On Mac, the welcome wizard installs pyobjc + the Claude hook + opens Screen Recording settings.

On Windows:
- Install Python deps (`pywin32`, `winrt-Windows.Media.Ocr` or `pytesseract`) into a per-user venv at `%LOCALAPPDATA%\screen-as-context\venv\`.
- Install the Claude hook at `%USERPROFILE%\.claude\hooks\screen-as-context.sh` (assuming Git Bash / WSL) or a `.cmd` equivalent if Claude Code's Windows version supports both.
- Screen capture permission: Windows doesn't have a granular "Screen Recording" permission like macOS, but it does have **Privacy → Screenshots and screen recording** (Windows 11). The installer should open `ms-settings:privacy-graphicscapturewithoutborder` and verify.

---

## Suggested first commit

Build the Python daemon equivalent first — `watcher_win.py` — and validate it by running headlessly via a `wctl.cmd` or `wctl.ps1` script (mirroring the Mac `wctl` bash CLI). Once captures + OCR work end-to-end into `.screen-context/`, then layer the GUI on top.

---

## Pinging questions

There are a few open design questions someone starting the port should think about:

1. **Where does Claude Code on Windows look for hooks?** Confirm the path conventions (`%USERPROFILE%\.claude\settings.json` vs WSL `~/.claude/`). The current macOS `HookInstaller` assumes Unix paths via `FileManager.default.homeDirectoryForCurrentUser`.
2. **OCR engine choice — `Windows.Media.Ocr` or `Tesseract`?** Bench against a typical IDE screenshot. `Windows.Media.Ocr` is zero-install but locale-dependent. Tesseract is heavier but more controllable.
3. **WSL or native?** If your team's designers run Claude Code under WSL, the Python daemon can stay Linux-style; capture and OCR still need to call into the Windows host. Trickier. Native Windows Python is simpler.

---

## See also

- The full Mac architecture, decision log, and gotchas: `../../Mac/Open source files (to tinker with)/CLAUDE.md`
- The Mac source code: same path. Read it as the reference; the Python loop and UI sections translate almost directly.
