# Screen as Context — Mac source code

This folder contains everything needed to build, test, or change the macOS app.

## What the pieces do

1. `watcher.py` captures an active window, a chosen app, or a selected screen area. It reads on-screen text with Apple Vision and writes the result into the selected project's `.screen-context/` folder.
2. `app/Sources/` contains the SwiftUI floating panel used to choose a project, capture target, and frequency.
3. `HookInstaller.swift` installs the Claude Code connector that adds fresh screen context whenever a prompt is sent.

Read `CLAUDE.md` in this folder for the complete architecture, decisions, known limitations, and file-by-file guide.

## Build it

Requirements:

- macOS 14 or newer
- Xcode Command Line Tools (provides the compiler and normally Python 3)
- an internet connection for first-time setup

From this folder:

```bash
./app/build.sh
open build/ScreenAsContext.app
```

The first launch guides you through Python setup, Claude Code connection, and Screen Recording permission.

## Make changes with Claude Code

Open a terminal in this folder and start Claude Code. It will read `CLAUDE.md` automatically.

Useful starting points:

- Main panel UI: `app/Sources/FloatingPanelView.swift`
- First-run experience: `app/Sources/FirstRunSheet.swift`
- Capture and OCR: `watcher.py`
- Claude Code context connector: `app/Sources/HookInstaller.swift`
- Selected-area overlay: `app/Sources/RegionPicker.swift`

Make and test changes here. Do not edit a copy inside `Direct install/`; that folder is only for finished packages.

## Test before sharing

```bash
./app/test-release.sh
```

The release gate checks:

- active-window capture;
- pinned-app capture;
- selected-area capture;
- clean immediate stopping;
- direct duplicate-watcher plus established and simultaneous second-app rejection;
- real Claude Code hook delivery;
- separate cursors and real OCR delivery for separate Claude sessions;
- no context leakage into unrelated projects or unrelated PIDs;
- no false match between project paths sharing a prefix;
- screenshot delivery even when no OCR diff log exists;
- forced OCR failure, visible stalled-state error, and automatic stop;
- selected-area PNG dimensions at Retina scale;
- Apple Silicon and Intel support;
- signature validity;
- Python 3.9 compatibility;
- bundled-source consistency.

Do not package a release unless every check passes.

## Package it

```bash
./app/build-zip.sh
```

This creates:

- `dist/ScreenAsContext-<version>-<hash>.zip`
- a matching designer-friendly `README.txt`

Public packages are ad-hoc signed by default, so a private local development identity cannot be included accidentally. Users may need to right-click the app and choose Open the first time.

To use a public Apple Developer ID instead, provide it explicitly with `SAC_SIGN_IDENTITY`.

The package script validates the generic bundle ID, both Mac architectures, minimum macOS version, signature, source consistency, and common privacy leaks before creating the archive, then extracts and verifies the archive again.

## Headless testing

```bash
./wctl start
./wctl status
./wctl tail 100
./wctl stop
```

The command-line controller is useful for testing the Python watcher without the floating panel.
