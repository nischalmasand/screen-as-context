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

# Package a release (produces dist/ScreenAsContext-…-.zip + README)
./app/build-zip.sh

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

For shipping a build to a non-coder, see **`../For_distribution/Mac/`**. Drop the latest `dist/*.zip` and `*-README.txt` into `../For_distribution/Mac/Direct install/` and they're ready to share.
