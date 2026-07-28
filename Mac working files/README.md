# Mac working files

The live macOS development tree. This is where you build, edit, and iterate on the macOS app.

```
Mac working files/
├── app/
│   ├── build.sh             ← build the .app
│   ├── build-zip.sh         ← package for distribution
│   ├── Sources/*.swift      ← Swift source (11 files)
│   └── Resources/Info.plist
├── watcher.py               ← Python capture daemon
├── wctl                     ← bash CLI for headless daemon control
├── requirements.txt
├── build/                   ← .app build output (gitignored)
├── dist/                    ← distribution zips (gitignored)
├── .venv/                   ← local Python venv (not used; we use ~/.screen-as-context/venv)
└── .screen-context/         ← runtime captures when watching this folder
```

## Common commands

Run these from inside this `Mac working files/` folder:

```bash
# Build
./app/build.sh

# Launch
open build/ScreenAsContext.app

# Package a public release. This forces a generic ad-hoc signature unless
# SAC_SIGN_IDENTITY is explicitly provided.
./app/build-zip.sh

# Run the full release gate before packaging. It verifies active-window,
# pinned-app, region, immediate stop, duplicate lock, OCR, and Claude isolation.
./app/test-release.sh

# Stop everything cleanly
pkill -f ScreenAsContext
pkill -f watcher.py

# Test the daemon headlessly (no GUI)
./wctl start
./wctl status
./wctl stop
```

## Where the full context lives

For architecture, design rationale, decision log, gotchas, and roadmap, see **`../CLAUDE.md`** at the project root. It's auto-loaded by Claude Code whenever you open a session in this project.

## Where the distribution lives

For shipping a build to a non-coder, see **`../For_distribution/Mac/`**. Only copy a package there after the full release gate passes, then run the root privacy audit described in `../CLAUDE.md`.

## First-time setup requirement

The small app bundle does not contain Python. On a new Mac, setup needs:

- an internet connection to download Apple’s screen-reading libraries;
- Python 3, normally supplied by Apple’s free Command Line Tools.

The welcome flow now explains what to install if Python is missing.
