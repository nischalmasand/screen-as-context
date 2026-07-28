# Screen as Context — project handoff

This is the working context for a new Claude Code session opened at the repository root.

## Working rules

1. Mac development happens only in `Mac working files/`.
2. Windows development happens only in `Windows working files/`. The Windows port is paused and remains untested scaffolding.
3. `For_distribution/` is a sanitized shipping snapshot, not the development tree.
4. Root `README.md`, `AGENTS.md`, and this file stay at the repository root.
5. Never share build caches, local capture data, Python environments, signing keys, or certificates.
6. Do not edit `For_distribution/` during routine development.
7. Before a Mac release:
   - build and test in `Mac working files/`;
   - run `./app/test-release.sh` and require every check to pass;
   - mirror the tested source into `For_distribution/Mac/Open source files (to tinker with)/`;
   - build the public archive from that sanitized source;
   - place only the final zip and matching README in `For_distribution/Mac/Direct install/`;
   - remove `build/` and `dist/` from the open-source snapshot;
   - run the privacy audit below.

## Mandatory distribution privacy audit

Run this whenever anything in `For_distribution/` changes, and before any commit or push that includes it.

```bash
cd "<repository-root>"

# Text files: no user-specific absolute paths or email addresses.
grep -rln --binary-files=without-match \
  -E '(/Users/[^/[:space:]]+|[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,})' \
  For_distribution/

# Also scan for every private name, organization, internal project name,
# private bundle identifier, and account handle known to the maintainer.
```

Both commands must return no matches. Then inspect every zip:

```bash
audit_dir=$(mktemp -d)
for archive in For_distribution/Mac/Direct\ install/*.zip; do
  ditto -x -k "$archive" "$audit_dir"
done

grep -rln --binary-files=without-match \
  -E '(/Users/[^/[:space:]]+|[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,})' \
  "$audit_dir"

/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
  "$audit_dir/ScreenAsContext.app/Contents/Info.plist"
lipo -archs "$audit_dir/ScreenAsContext.app/Contents/MacOS/ScreenAsContext"
codesign --verify --deep --strict --verbose=2 \
  "$audit_dir/ScreenAsContext.app"
codesign -dvvv "$audit_dir/ScreenAsContext.app" 2>&1
rm -rf "$audit_dir"
```

Required results:

- no private text or binary strings;
- bundle ID `com.example.screenascontext`;
- both `arm64` and `x86_64`;
- valid signature;
- public archive is ad-hoc signed unless an explicit public Developer ID was supplied;
- sidecar README contains no private contact details;
- bundled `watcher.py` exactly matches the sanitized source.

## What the product does

Screen as Context is a small macOS utility for designers and other Claude Code users. It captures an active window, one pinned app, or a selected screen region; uses Apple Vision to read visible text; and adds the fresh context to prompts in the matching Claude project.

The canonical use case is a long IDE process such as a build or dependency sync. The user starts watching, lets errors accumulate in the IDE, and asks Claude questions without manually taking screenshots.

Privacy boundary:

- capture files stay in the selected project’s `.screen-context/`;
- the hook only injects into a Claude session whose project folder matches the selected project;
- unrelated projects receive no context;
- every Claude session has its own OCR cursor, so one session cannot consume another session’s unseen changes;
- the hook is a silent no-op while no valid watcher for that project is alive.

## Current status

Mac v0.1 works end to end:

- floating SwiftUI panel;
- active-window, exact pinned-app, and selected-region capture;
- Apple Vision OCR;
- live preview and readable `CONTEXT.md`;
- first-run Python setup and Screen Recording permission flow;
- Claude Code `UserPromptSubmit` hook;
- project-only and per-session context delivery;
- immediate Stop and fail-safe Quit;
- project lock preventing duplicate watchers;
- universal `arm64 + x86_64` build;
- strict signing and public packaging checks;
- automated live release gate.

The expanded release gate currently covers:

- Python 3.9 compatibility;
- OCR framework imports;
- bundle signature, architecture, and macOS target;
- malformed-region rejection;
- active-window ownership;
- exact pinned-app ownership and non-empty OCR;
- direct duplicate watcher, established second-app, and simultaneous-start rejection;
- prompt injection from a real watcher;
- independent cursors for two Claude sessions;
- proof that both sessions receive the same real OCR change;
- no injection into another project;
- rejection of project paths that merely share a prefix;
- rejection of an unrelated live PID;
- screenshot injection when no OCR diff log exists;
- forced Vision OCR failure, stalled-state error display, and automatic stop;
- selected-region metadata and Retina pixel dimensions;
- direct normal-Stop PID death plus fail-safe Quit, including a 30-second capture interval.

## Repository layout

```text
<repository-root>/
├── README.md
├── AGENTS.md
├── CLAUDE.md
├── Mac working files/
│   ├── README.md
│   ├── watcher.py
│   ├── wctl
│   ├── requirements.txt
│   └── app/
│       ├── build.sh
│       ├── build-zip.sh
│       ├── test-release.sh
│       ├── Resources/Info.plist
│       └── Sources/*.swift
├── Windows working files/
└── For_distribution/
    ├── Mac/
    │   ├── Direct install/
    │   └── Open source files (to tinker with)/
    └── Windows/
```

Generated directories that must not be shared:

```text
Mac working files/build/
Mac working files/dist/
Mac working files/.venv/
Mac working files/.screen-context/
<selected-project>/.screen-context/
~/.screen-as-context/
```

## Runtime architecture

```text
ScreenAsContext.app
  └─ WatcherController starts bundled watcher.py
       ├─ captures a window or region every N seconds
       ├─ runs Apple Vision OCR
       └─ writes <selected-project>/.screen-context/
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
       ├─ resolves only the current Claude project
       ├─ verifies daemon.pid is a live watcher for that project
       ├─ reads this Claude session’s new OCR bytes
       └─ emits additionalContext JSON
```

There is intentionally no global active-project fallback and no global context mirror.

## Core files

### `watcher.py`

Python 3.9-compatible daemon.

Flow:

1. Parse and validate `--project`, `--interval`, exact `--pin-app`, and `--region`.
2. Acquire an exclusive `fcntl` lock in the project’s `.screen-context/`.
3. Write a PID owned by this process.
4. Capture:
   - region with `CGWindowListCreateImage`, or
   - exact pinned app from `NSWorkspace` plus Quartz window z-order, or
   - the frontmost normal window directly from Quartz z-order.
5. OCR with `VNRecognizeTextRequest`.
6. Treat Vision failure as a real error; do not silently write empty success.
7. Write latest files, unified OCR diffs, keyframes, and `CONTEXT.md`.
8. Wait with `threading.Event`, allowing Stop to interrupt a 30-second interval immediately.
9. On exit, remove only this process’s PID and release the lock.

Keep this file compatible with Apple’s Python 3.9:

- no `match`;
- no `except*`;
- no unquoted PEP 604 annotations;
- no newer standard-library-only modules.

### `WatcherController.swift`

- Checks Screen Recording permission before starting.
- Uses the shared first-run Python environment when no runtime is bundled.
- Clears stale preview artifacts before launch.
- Accepts startup only when `daemon.pid` exactly matches the new child PID.
- Starts and stops asynchronously so the panel remains responsive.
- Escalates normal Stop from SIGTERM to SIGKILL after a timeout.
- Quit synchronously kills only its exact known watcher child before AppKit exits.
- Reaps only true orphaned bundled watchers whose parent PID is 1.

### `AppState.swift`

- Stores selected project, mode, app, interval, and region.
- Polls preview files once per second.
- Refreshes app and Claude-project discovery on a slower background cadence.
- Marks capture failed when no successful `CONTEXT.md` arrives within the freshness window.
- Clears stale preview content and stops the watcher on failure.

### `FloatingPanelView.swift`

- Project selection is disabled while watching or transitioning.
- Capture mode, region, and interval are locked while watching.
- Pinned app rows can hot-swap while watching.
- Start, Stop, and Switch show explicit progress states.
- Stop is high-contrast red.
- Errors remain visible and offer a Screen Recording settings shortcut when relevant.

### `RegionPicker.swift`

- Opens on the display under the pointer.
- Converts that display’s local AppKit coordinates into global Quartz coordinates.
- Supports displays to either side of the main display.
- Region size is expressed in points; Retina PNGs can be 2× in pixels.

### `HookInstaller.swift`

- Installs `~/.claude/hooks/screen-as-context.sh`.
- Registers it in `~/.claude/settings.json`.
- Preserves unrelated settings and hooks.
- Refuses to overwrite malformed JSON or unexpected hook structures.
- `isInstalled()` verifies both the current script sentinel and the settings registration.
- Current sentinel: `# screen-as-context: project injector v5`.
- Uses the private first-run Python environment, with a `python3` fallback.

Hook behavior:

- reads hook JSON from stdin;
- uses `session_id` and project `cwd`;
- requires the matching project’s live `daemon.pid`;
- verifies the PID command is `watcher.py --project <that project>`;
- stores the byte cursor in `.hook-cursors/<session-id>`;
- caps new OCR diffs at 8 KB;
- still supplies `latest.png` and current OCR when no diff log exists.

### `SetupManager.swift`

- Keeps launch checks non-blocking.
- Creates `~/.screen-as-context/venv`.
- downloads the required PyObjC frameworks;
- verifies imports;
- explains that internet is required;
- gives a clear Command Line Tools instruction when Python 3 is missing.

The direct install is intentionally small and does not bundle Python. First setup therefore needs internet and Python 3, normally from Apple’s free Command Line Tools.

### Build and package scripts

`app/build.sh`:

- builds `arm64` and `x86_64` with macOS 14 deployment target;
- combines them with `lipo`;
- uses isolated temporary compiler caches;
- copies current `watcher.py`;
- signs with explicit `SAC_SIGN_IDENTITY`, a stable local development identity when available, or ad-hoc;
- fails on signing errors and verifies the final bundle.

`app/build-zip.sh`:

- rebuilds by default;
- forces ad-hoc signing by default to prevent a private development identity entering a public package;
- permits an explicit public signing identity;
- validates generic bundle ID, macOS target, universal architecture, matching watcher, signature, and generic privacy patterns;
- hashes all release-relevant inputs for the filename;
- extracts and revalidates the final archive;
- writes designer-friendly setup instructions.

`app/test-release.sh` is the required release gate. It launches real app instances and uses the real watcher and installed hook.

## Normal development flow

```bash
cd "Mac working files"

./app/build.sh
open build/ScreenAsContext.app

# Required before release:
./app/test-release.sh
```

Headless watcher checks:

```bash
./wctl start 3
./wctl status
./wctl tail
./wctl stop
```

`wctl` validates that the PID belongs to this project’s watcher before signaling it. It never deletes a still-running unverified PID.

Debug locations:

```text
/tmp/screenascontext-debug.log
<selected-project>/.screen-context/daemon.log
```

## User flow

1. Open Claude Code from the project folder.
2. Launch Screen as Context.
3. Select that same project folder in the app.
4. Choose Active window, Pin to app, or Region.
5. Pick an interval and click Start.
6. Wait for the green status and changing preview.
7. Send prompts in that project’s Claude session.
8. Click Stop when finished.

If the hook was installed after the Claude session started, run `/hooks` or restart that session.

## Known limitations

1. `CGWindowListCreateImage` is deprecated on newer macOS releases. It still works, but ScreenCaptureKit is the planned migration.
2. Apple Developer ID signing and notarization are not configured. Public ad-hoc builds show the unidentified-developer warning and updates may require Screen Recording permission again.
3. The first setup downloads PyObjC and therefore needs internet.
4. OCR can jitter on very small IDE text. Region mode focused on larger text is the practical workaround.
5. Region coordinates are fixed to the display, not anchored to a moving window.
6. The Windows port remains paused and unverified on Windows hardware.

## Roadmap

1. Apple Developer ID signing and notarization.
2. Bundled or otherwise self-contained Python runtime.
3. ScreenCaptureKit migration.
4. DMG packaging.
5. Auto-update support.
6. Window-anchored regions.
7. Optional menu bar quick actions and notch indicator.
8. Resume Windows only when a real Windows test machine is available.
