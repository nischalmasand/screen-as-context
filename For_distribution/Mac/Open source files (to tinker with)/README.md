# Screen as Context — source code (Mac)

You're in the "tinker with" folder. Here are all the files needed to build, modify, or extend the macOS app.

## What this is

A macOS app that streams what's on your screen into Claude Code automatically — so prompts you send to Claude carry the latest screen state without you taking screenshots.

It has three moving pieces:

1. **`watcher.py`** — a Python daemon that uses `pyobjc` to capture a window/region every N seconds, runs Apple Vision OCR on it, and writes diffs + screenshots into the watched project's `.screen-context/` folder.
2. **`ScreenAsContext.app`** — a SwiftUI floating panel (in `app/Sources/`) that gives you a UI to start/stop the daemon, pick what to watch, and see a live preview.
3. **A Claude Code hook** — a tiny bash script auto-installed into `~/.claude/hooks/` that injects the daemon's output into every prompt you send to Claude Code.

For the full architecture, decisions, gotchas, and roadmap, read **`CLAUDE.md`** — it's the master design doc. If you `cd` into this folder and run `claude`, Claude Code will auto-load it.

## Quick build

```bash
# One-time: set up the Python runtime + the Claude hook (the .app does this for end users
# via its built-in welcome wizard; here we do it manually).
python3 -m venv ~/.screen-as-context/venv
~/.screen-as-context/venv/bin/pip install -r requirements.txt

# Build the .app
./app/build.sh
# → produces build/ScreenAsContext.app

# Launch
open build/ScreenAsContext.app
```

The first launch will run the welcome wizard, which installs the Claude Code hook. After that, the app is ready.

## Quick edits

- **UI tweaks** — `app/Sources/FloatingPanelView.swift` (SwiftUI; rebuild after editing)
- **Welcome wizard** — `app/Sources/FirstRunSheet.swift` + `SetupManager.swift`
- **Capture logic** — `watcher.py` (Python)
- **What goes into Claude's context** — `app/Sources/HookInstaller.swift` (the embedded hook body)
- **Region picker** — `app/Sources/RegionPicker.swift`

## Package a release

```bash
./app/build-zip.sh
# → produces dist/ScreenAsContext-<version>-<hash>.zip + a README.txt for users
```

Slack both files to whoever wants the app. They unzip, drag to /Applications, double-click.

## Headless / CLI

```bash
./wctl start              # default 3 s interval
./wctl status
./wctl tail 100
./wctl stop
./wctl clear
```

Useful for testing the daemon in isolation without the GUI.

## Requirements

- macOS 14 (Sonoma) or newer
- Swift 6+ (ships with Xcode Command Line Tools — `xcode-select --install`)
- `python3` (ships with modern macOS)

## License / ownership

This is a personal/internal tool. Use, modify, and redistribute freely within your team. No warranty.

## See also

- **`CLAUDE.md`** — full design context (auto-loaded by Claude Code in this folder)
- The README.md at the top of the distribution folder explains the bigger picture
