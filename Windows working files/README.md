# Windows working files

The live Windows development tree. Mirrors the macOS layout under `../Mac working files/`.

**Current state: scaffolding stage.** The Python daemon, control CLI, and dependency list are in place. None of it has been executed yet — the author wrote it on macOS and it requires a Windows 10/11 machine to test. **The GUI app is not built yet** (Tauri scaffolding deferred until the daemon is proven). First-class headless usage via `wctl.ps1` works as soon as you install the deps.

---

## 🪟 Future Windows Claude Code session — start here

If you're a Claude Code agent (or human) opening this project on a Windows machine for the first time, this is your boot sequence. Run these commands; report what breaks; iterate.

```powershell
# 1. Verify Python is available (3.10+ required)
py -3 --version

# 2. Create + populate the shared venv
py -3 -m venv "$env:USERPROFILE\.screen-as-context\venv"
& "$env:USERPROFILE\.screen-as-context\venv\Scripts\python.exe" -m pip install --upgrade pip
& "$env:USERPROFILE\.screen-as-context\venv\Scripts\python.exe" -m pip install -r requirements_win.txt

# 3. Smoke-test imports
& "$env:USERPROFILE\.screen-as-context\venv\Scripts\python.exe" -c "import win32gui, win32ui, win32con, win32process, psutil; from PIL import Image; from winrt.windows.media.ocr import OcrEngine; print('imports OK')"

# 4. Try a 10-second headless capture run pointed at any app
mkdir C:\Temp\sac-test -Force | Out-Null
.\wctl.ps1 start -Project C:\Temp\sac-test -PinApp chrome -Interval 2
Start-Sleep -Seconds 10
.\wctl.ps1 status
.\wctl.ps1 stop

# 5. Verify the on-disk contract
Get-ChildItem C:\Temp\sac-test\.screen-context\
Get-Item C:\Temp\sac-test\.screen-context\latest.png
Get-Content C:\Temp\sac-test\.screen-context\latest.txt -TotalCount 20
Get-Content "$env:USERPROFILE\.screen-as-context\active.json"
```

**Expected outcomes:**
- Step 3: prints `imports OK`. If `ImportError` on a `winrt.*` module, the Python version or winrt-Windows packages aren't compatible; try Python 3.11 specifically, that's the most-tested combo.
- Step 4: `wctl.ps1 status` shows `running pid=… ocr.log lines=N`. If `pid=` but no lines, OCR may be failing silently — check the daemon log: `Get-Content C:\Temp\sac-test\.screen-context\daemon.log -Tail 50`.
- Step 5: `latest.png` exists and renders a current Chrome window. `latest.txt` contains plausible text. `active.json` has `"platform": "windows"` and a live pid.

**Known likely failure points** (file an issue or fix on the spot):
1. `winrt.windows.media.ocr.OcrEngine.try_create_from_language` returns `None` if the English OCR language pack isn't installed → fall back to `try_create_from_user_profile_languages`. Already handled in code; verify it works.
2. `PrintWindow` returns 0 for some elevated/UAC-protected windows → the BitBlt fallback kicks in but may produce a black image. Test against multiple apps.
3. `Path.home()` resolves to `C:\Users\<name>` in regular Windows but to `/home/<name>` under WSL — make sure you're running under regular Windows Python, not WSL Python, since the watcher uses Win32 APIs.
4. The Claude Code hook (`~/.claude/hooks/screen-as-context.sh`) is bash. Verify Claude Code on Windows can invoke bash hooks — either via WSL integration, Git Bash, or a future native shell. If not, a `.ps1` variant needs to be written.

When all five steps pass, move on to scaffolding the Tauri GUI (see `./app/README.md`).

---

```
Windows working files/
├── README.md                  ← this file
├── watcher_win.py             ← Python daemon (window/region capture + OCR, mirrors Mac watcher.py)
├── wctl.ps1                   ← PowerShell control CLI (mirrors Mac wctl bash script)
├── requirements_win.txt       ← pip deps
└── app/                       ← reserved for the eventual GUI app (empty)
    ├── Sources/
    └── Resources/
```

## What works (in code, untested)

- **Window capture** via Win32 `PrintWindow(hwnd, dc, PW_RENDERFULLCONTENT)` with a BitBlt fallback. Captures any visible top-level window, including DWM-composited apps (Chrome, Electron, modern Win32, Windows Store apps).
- **Region capture** via BitBlt from the desktop DC over a fixed `x,y,w,h` rect.
- **Active-window / pin-to-app modes** with the same semantics as macOS. `--pin-app` matches against process name (`chrome`, `studio64`, `code`, etc.) or window-title substring.
- **OCR** via the built-in `winrt.windows.media.ocr.OcrEngine` — no Tesseract install required. Quality is decent on monospace IDE/terminal text.
- **All on-disk artifacts** are identical to the Mac contract: `.screen-context/{daemon.pid, daemon.log, latest.png, latest.txt, ocr.log, keyframes/, CONTEXT.md}` plus the global `~/.screen-as-context/{active.json, CONTEXT.md}`. The `active.json` payload adds `"platform": "windows"` so the hook can tell where context is coming from.
- **Signal handling, pid-file ownership, periodic re-assertion every 5 ticks** — same defensive logic as Mac.
- **DPI awareness** — `SetProcessDpiAwareness(2)` so screenshots are at the real pixel resolution, not the virtual one.

## What's missing

1. **GUI app.** Project picker / capture-target picker / interval slider / live preview / first-run setup — all to be built. Three reasonable framework choices are documented in `../For_distribution/Windows/Open source files (to tinker with)/README.md`. Recommendation: Tauri (Rust + web frontend, ~5 MB, cross-platform-friendly).
2. **First-run setup flow** for installing the Python runtime, installing the Claude Code hook, and the Windows permission prompt for graphics capture.
3. **Build/packaging scripts** equivalent to the Mac `app/build.sh` + `app/build-zip.sh`.
4. **A signed installer** (MSIX / NSIS) for distribution to non-coders.

## How to test (on a Windows 10/11 machine)

Open PowerShell as a regular user — no admin needed.

**Step 1 — create the shared Python venv and install deps:**

```powershell
py -3 -m venv "$env:USERPROFILE\.screen-as-context\venv"
& "$env:USERPROFILE\.screen-as-context\venv\Scripts\python.exe" -m pip install --upgrade pip
& "$env:USERPROFILE\.screen-as-context\venv\Scripts\python.exe" -m pip install -r requirements_win.txt
```

**Step 2 — verify imports work:**

```powershell
& "$env:USERPROFILE\.screen-as-context\venv\Scripts\python.exe" -c "import win32gui, win32ui, win32con, win32process, psutil; from PIL import Image; from winrt.windows.media.ocr import OcrEngine; print('all imports OK')"
```

If you get `ImportError` for any `winrt.*` module, your Python version probably isn't compatible. The `winrt-*` packages support CPython 3.10+ on Windows 10 build 19041+.

**Step 3 — try a headless run against a test project:**

```powershell
mkdir C:\Temp\sac-test
.\wctl.ps1 start -Project C:\Temp\sac-test -PinApp chrome
.\wctl.ps1 status
# Wait ~10s, then peek at the OCR
.\wctl.ps1 tail 50
# Check there's a screenshot
Get-Item C:\Temp\sac-test\.screen-context\latest.png
.\wctl.ps1 stop
```

If the file `C:\Temp\sac-test\.screen-context\latest.png` exists and has plausible content (a current Chrome window), the capture half works.

**Step 4 — verify OCR ran:**

```powershell
Get-Content C:\Temp\sac-test\.screen-context\latest.txt | Select-Object -First 20
```

You should see text matching what's visible in Chrome.

**Step 5 — check the global active.json (the hook reads this):**

```powershell
Get-Content "$env:USERPROFILE\.screen-as-context\active.json"
```

Should contain `"platform": "windows"`, the project path, the live pid, etc.

## How the Claude Code hook works on Windows

The Mac hook script at `~/.claude/hooks/screen-as-context.sh` is plain bash — it doesn't know which platform it's running on. It just:
1. Reads `$CLAUDE_PROJECT_DIR/.screen-context/daemon.pid` or `~/.screen-as-context/active.json`.
2. Pulls new bytes out of `ocr.log`.
3. Emits JSON for Claude Code to inject.

For this to work on Windows, Claude Code must invoke the hook via a bash-capable shell. Options:
- **WSL** — Claude Code runs in WSL, sees `~/.claude/hooks/` as a Linux path, no changes needed. Easiest.
- **Git Bash** — same idea; `bash.exe` interprets the script.
- **Pure Windows Claude Code** — if/when Claude Code on Windows ships with native PowerShell hooks rather than bash, we'll need a `screen-as-context.ps1` equivalent. Open question — confirm by running `claude --version` on Windows and checking the docs.

For v1, **assume the user runs Claude Code under WSL or Git Bash.** Then the existing Mac hook installer (`HookInstaller.swift` in `../Mac working files/app/Sources/`) is the model — port its logic to whatever GUI framework we pick for Windows.

## Open design questions

1. **GUI framework** — Tauri vs WinUI 3 vs Electron. Tauri keeps the bundle small (~5 MB) and matches the lightweight Mac feel best. WinUI 3 looks most native but is C#-heavy and ties us to Visual Studio. Electron is easiest but heavy.
2. **Hook delivery model on Windows** — bash-only (WSL/Git Bash) for v1, or also ship a `.ps1` variant that Claude Code's native Windows runtime can invoke. Need to verify what Claude Code on Windows actually supports.
3. **Permission UX** — Windows 11 has a "Graphics Capture Without Border" permission that some apps trigger. Investigate whether `PrintWindow` falls under that (most likely yes for some Store apps).
4. **Multi-display region picker** — same scope decision as macOS. Primary-only for v1, multi-monitor as a follow-up.

## Reference points

- **macOS source** at `../Mac working files/` — the reference implementation. The Python loop, on-disk contract, and decision rationale all translate. Read `../CLAUDE.md` for the full design context.
- **Windows port architecture plan** at `../For_distribution/Windows/Open source files (to tinker with)/README.md` — has the "suggested APIs" mapping and a discussion of the framework choices.

## Status checklist

- [x] Python daemon (`watcher_win.py`) — pywin32 + winrt OCR
- [x] PowerShell control CLI (`wctl.ps1`)
- [x] `requirements_win.txt`
- [ ] Verify the daemon actually captures + OCRs on a real Windows machine
- [ ] Verify Claude Code hook fires correctly under WSL / Git Bash
- [ ] Pick + scaffold a GUI framework (Tauri recommended)
- [ ] Build the floating panel + welcome wizard equivalents
- [ ] Build/package script → `For_distribution/Windows/Direct install/*.zip` (or MSIX)
