# Screen as Context — Codex Project Guide

This file gives a new Codex session the project structure, safety rules, and release workflow.

## Working rules

1. Make all macOS source edits and test builds inside `Mac working files/`.
2. Keep Windows work inside `Windows working files/`. The Windows port is paused unless the user explicitly resumes it.
3. Treat `For_distribution/` as a shipping snapshot. Do not use it as a development tree.
4. Keep `AGENTS.md`, `CLAUDE.md`, and `README.md` at the repository root.
5. Do not put private names, email addresses, employer or client names, machine-specific paths, credentials, or personal bundle identifiers in public source or distribution files.
6. Do not commit runtime or build output from:
   - `Mac working files/.screen-context/`
   - `Mac working files/build/`
   - `Mac working files/dist/`
   - `Mac working files/.venv/`
   - `~/.screen-as-context/`
7. Do not edit or rebuild `For_distribution/` until the development build passes `./app/test-release.sh`.

## What the app does

Screen as Context is a macOS floating-panel app for designers and developers. It watches an active window, a pinned app, or a selected screen area; captures it at a chosen interval; runs local OCR with Apple Vision; and writes the latest visual context into the selected project.

The watched project receives:

```text
.screen-context/
├── latest.png
├── latest.txt
├── ocr.log
├── CONTEXT.md
├── daemon.pid
└── keyframes/
```

A Claude Code `UserPromptSubmit` hook reads new OCR changes whenever the user sends a prompt. If the hook is not available in another coding assistant, `CONTEXT.md` and `latest.png` remain readable project-local fallbacks.

The hook is project-only: the Claude Code session must run from the same project selected in the app. It validates that the PID belongs to that project’s watcher and stores an independent OCR cursor for each Claude session.

## Repository layout

```text
Screen as Context/
├── AGENTS.md
├── CLAUDE.md
├── README.md
├── Mac working files/
│   ├── watcher.py
│   ├── wctl
│   ├── requirements.txt
│   └── app/
│       ├── Sources/
│       ├── Resources/Info.plist
│       ├── build.sh
│       ├── build-zip.sh
│       └── test-release.sh
├── Windows working files/
└── For_distribution/
    ├── Mac/
    │   ├── Direct install/
    │   └── Open source files (to tinker with)/
    └── Windows/
```

## macOS development commands

Run these from `Mac working files/`:

```bash
./app/build.sh
open build/ScreenAsContext.app
./app/test-release.sh
./app/build-zip.sh
```

The app supports macOS 14 or later. The development build must be a validly signed universal binary containing both `arm64` and `x86_64`.

`watcher.py` must remain compatible with Python 3.9. Avoid syntax introduced in Python 3.10 or later.

## Important implementation details

- `App.swift` owns application startup, menu-bar setup, the floating panel, and hidden release-test launch arguments.
- `AppState.swift` owns UI state, project selection, app discovery, and preview refreshes.
- `FloatingPanelView.swift` contains the main panel UI.
- `WatcherController.swift` validates Screen Recording permission and starts or stops the Python watcher.
- `SetupManager.swift` creates the shared Python environment and guides first-run permissions.
- `HookInstaller.swift` installs and upgrades the Claude Code hook without overwriting unrelated settings.
- `watcher.py` captures, performs OCR, writes diffs and context files, and owns its PID files.

Screen Recording permission must be checked before launching the watcher. If permission is missing, the UI must show a clear route to System Settings instead of appearing to watch successfully.

## Release gate

Before preparing a release:

1. Build in `Mac working files/`.
2. Run `./app/test-release.sh`.
3. Confirm active-window, pinned-app, selected-region, stop/cleanup, and hook tests pass.
4. Confirm the app signature is valid, the binary is universal, the bundled watcher matches source, and Python 3.9 parses the watcher.
5. Only then mirror source changes into `For_distribution/Mac/Open source files (to tinker with)/`.
6. Preserve the public bundle ID `com.example.screenascontext`.
7. Rebuild and package from the distribution source tree.
8. Put only the final zip and its designer-friendly README into `For_distribution/Mac/Direct install/`.
9. Remove `build/` and `dist/` from the open-source distribution tree.

## Mandatory distribution privacy audit

Every change under `For_distribution/` requires a final audit before a commit, push, or completion report:

- Scan source, scripts, configuration, documentation, app bundles, and extracted zip contents.
- Reject personal names, handles, email addresses, organization names, internal project names, `/Users/<username>/...` paths, credentials, and non-generic bundle IDs.
- Verify the packaged app uses `com.example.screenascontext`.
- Inspect the code signature and packaged `Info.plist`.
- Confirm the sidecar README contains only generic support wording.
- Fix every hit and rerun the complete audit until it returns zero private-data findings.

## Current release-hardening status

The current macOS release gate has passed with:

- isolated compiler caches for reliable local builds;
- universal Apple Silicon and Intel compilation;
- strict signing verification;
- package extraction and post-zip signature verification;
- preflight Screen Recording permission handling;
- hidden app-driven smoke-test arguments;
- a release test script covering capture modes and hook delivery;
- project-only hook isolation and independent session cursors;
- duplicate-watcher rejection and PID ownership checks;
- immediate Stop and fail-safe Quit behavior;
- removal of automatic `.cursorrules` mutation.

Rerun the complete release gate after every source change; a previous pass does not cover later edits.
