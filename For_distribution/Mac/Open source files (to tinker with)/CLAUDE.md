# Screen as Context — Mac source guide

This folder is a self-contained, sanitized source snapshot for people who want to change the Mac app with Claude Code.

## What it does

Screen as Context captures an active window, an exact pinned app, or a selected display area. It reads visible text with Apple Vision and writes project-local context that Claude Code receives with the next prompt.

The privacy boundary is strict:

- the user chooses a project folder before capture begins;
- files stay in `<project>/.screen-context/`;
- Claude Code must be running from that same project;
- unrelated projects receive no context;
- each Claude session keeps an independent OCR cursor;
- the hook verifies that the recorded PID is a real watcher for that project.

There is no global active-project fallback.

## Layout

```text
.
├── README.md
├── CLAUDE.md
├── watcher.py
├── wctl
├── requirements.txt
└── app/
    ├── build.sh
    ├── build-zip.sh
    ├── test-release.sh
    ├── Resources/Info.plist
    └── Sources/
        ├── App.swift
        ├── AppState.swift
        ├── ClaudeDiscovery.swift
        ├── FirstRunSheet.swift
        ├── FloatingPanel.swift
        ├── FloatingPanelView.swift
        ├── HookInstaller.swift
        ├── HotkeyManager.swift
        ├── RegionPicker.swift
        ├── SetupManager.swift
        └── WatcherController.swift
```

Generated `build/`, `dist/`, `.venv/`, and `.screen-context/` folders are local only and must not be shared as source.

## Build and test

Requirements:

- macOS 14 or newer;
- Xcode Command Line Tools;
- Python 3;
- internet during first-time setup;
- Screen Recording permission for live tests.

```bash
./app/build.sh
open build/ScreenAsContext.app
./app/test-release.sh
```

Do not package or share a changed build unless every release test passes.

The release gate verifies:

- valid universal `arm64 + x86_64` bundle;
- macOS 14 deployment target;
- Python 3.9-compatible watcher;
- Apple Vision runtime imports;
- malformed-region rejection;
- active-window and exact pinned-app ownership;
- non-empty OCR from the pinned target;
- one watcher per project, including established and simultaneous second app starts;
- real project-only hook injection;
- independent cursors for two Claude sessions;
- the same real OCR change reaching both sessions independently;
- no unrelated-project or unrelated-PID injection;
- no path-prefix confusion between similarly named projects;
- screenshot context when no OCR diff log exists;
- forced OCR failure, stalled-state UI error, and automatic watcher stop;
- region metadata and 1×/2× PNG dimensions;
- direct normal-Stop PID death and fail-safe Quit behavior.

## Runtime flow

```text
ScreenAsContext.app
  └─ WatcherController starts watcher.py
       └─ <selected-project>/.screen-context/
            ├─ daemon.lock
            ├─ daemon.pid
            ├─ daemon.log
            ├─ latest.png
            ├─ latest.txt
            ├─ ocr.log
            ├─ CONTEXT.md
            ├─ keyframes/
            └─ .hook-cursors/<claude-session-id>

Claude Code UserPromptSubmit
  └─ ~/.claude/hooks/screen-as-context.sh
       └─ additionalContext for the matching project only
```

## Important files

### `watcher.py`

- Must remain compatible with Python 3.9.
- Validates interval and region arguments.
- Matches pinned apps by exact localized name or exact bundle ID.
- Uses Quartz live window order for active-window capture.
- Acquires an exclusive project lock before writing its PID.
- Treats Vision OCR failure as an error.
- Uses an interruptible event so a 30-second interval still stops immediately.
- Removes only its own PID on clean exit.

Avoid Python 3.10+ syntax such as unquoted `X | Y` annotations and `match`.

### `WatcherController.swift`

- Checks Screen Recording permission.
- Starts asynchronously and accepts only the PID written by its new child.
- Clears stale preview files before launch.
- Stops gracefully, then force-stops after a timeout.
- Quit force-stops only its exact watcher child before AppKit exits.
- Reaps only bundled watchers whose parent PID is 1.

### `AppState.swift`

- Stores project, mode, target app, region, and interval.
- Refreshes preview files without blocking the UI.
- Detects a stalled capture from stale `CONTEXT.md`, clears the green state, and shows an error.

### `FloatingPanelView.swift`

- Locks project, mode, region, and interval while watching.
- Lets a pinned app hot-swap while watching.
- Shows Starting, Switching, and Stopping progress.
- Keeps Stop prominent and displays actionable errors.

### `RegionPicker.swift`

- Opens on the display under the pointer.
- Converts display-local AppKit coordinates to global Quartz coordinates.
- Region dimensions are points; Retina image dimensions can be 2× pixels.

### `HookInstaller.swift`

- Writes `~/.claude/hooks/screen-as-context.sh`.
- Merges its `UserPromptSubmit` entry without replacing unrelated settings.
- Refuses malformed JSON and unexpected hook structures.
- Verifies both script version and settings registration.
- Current sentinel: `# screen-as-context: project injector v5`.
- Uses the private first-run Python environment, with a `python3` fallback.
- Stores OCR cursors in `.hook-cursors/<session-id>`.
- Does not require `ocr.log` before sharing the latest screenshot.

### `SetupManager.swift`

- Keeps app launch non-blocking.
- Creates the private Python environment on first run.
- Downloads PyObjC and verifies imports.
- Explains the internet requirement.
- Directs the user to Apple’s free Command Line Tools when Python 3 is missing.

The app intentionally does not bundle Python, keeping the archive small at the cost of one-time setup.

## Packaging

```bash
./app/build-zip.sh
```

The package script:

- rebuilds by default;
- forces an ad-hoc public signature unless `SAC_SIGN_IDENTITY` is explicitly set;
- requires bundle ID `com.example.screenascontext`;
- requires macOS 14, `arm64`, and `x86_64`;
- verifies signature and bundled watcher consistency;
- checks for common personal paths and email addresses;
- hashes all release-relevant inputs for the filename;
- extracts and verifies the final zip.

An ad-hoc build triggers macOS’s unidentified-developer warning. A future public release should use Apple Developer ID signing and notarization.

## Headless watcher control

```bash
./wctl start 3
./wctl status
./wctl tail 100
./wctl stop
```

`wctl` checks that `daemon.pid` belongs to this project’s watcher before sending a signal. It refuses to touch an unrelated live PID.

## User flow

1. Run Claude Code from the project folder.
2. Launch the app and choose that exact folder.
3. Choose Active window, Pin to app, or Region.
4. Click Start and wait for a changing preview.
5. Send prompts in the matching Claude session.
6. Click Stop when finished.

If the hook was installed after Claude started, run `/hooks` or restart that Claude session.

## Known limitations

1. Capture still uses deprecated `CGWindowListCreateImage`; ScreenCaptureKit is the future replacement.
2. The public archive is not notarized.
3. First setup needs internet and Python 3.
4. Small IDE text can cause OCR jitter.
5. A selected region is display-fixed rather than attached to a moving window.
