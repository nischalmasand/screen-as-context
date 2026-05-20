# GUI app (Tauri) — to be scaffolded

This folder will hold the Windows GUI app. **Framework decision is locked: Tauri** (Rust backend + HTML/CSS/JS frontend).

## Why Tauri

- ~5 MB final binary (vs ~100 MB for Electron) — matches the lightweight feel of the Mac version
- Rust backend lets us spawn `watcher_win.py` cleanly + call Win32 APIs (region picker overlay, hotkey registration) natively
- HTML/CSS frontend means we can prototype the UI fast without learning XAML/C#
- One framework choice can eventually serve a Linux port too without a third rewrite
- Has reasonable Windows installer support (MSI via WiX) for the eventual `For_distribution/Windows/Direct install/`

## When to scaffold

After the daemon (`../watcher_win.py`) is verified end-to-end on a real Windows machine: install → capture → OCR → `daemon.pid` written → hook injection into a real Claude Code session works. Doing the GUI before this risks rebuilding it if the daemon needs a fundamental change.

## Planned layout (parallel to Mac)

```
Windows working files/app/
├── src-tauri/                ← Rust backend
│   ├── src/main.rs           ← entry; spawns watcher_win.py
│   ├── src/watcher.rs        ← WatcherController equivalent (start/stop/hot-swap)
│   ├── src/hook.rs           ← HookInstaller equivalent (writes ~/.claude/hooks/…)
│   ├── src/region_picker.rs  ← full-screen overlay drag-select (Win32 layered window)
│   ├── src/hotkey.rs         ← global ⌥⌘S equivalent (RegisterHotKey Win32)
│   └── tauri.conf.json
├── src/                      ← frontend (HTML/CSS/JS or React)
│   ├── index.html
│   ├── main.js               ← FloatingPanel + AppState equivalents
│   └── style.css
├── package.json
└── README.md                 ← this file
```

## Bootstrap commands (run on Windows when ready to begin)

```powershell
# Prereqs: install Rust (rustup-init.exe) and Node.js (LTS)
# Then:
cd "Windows working files\app"
npm create tauri-app@latest
# Choose: project name = screenascontext, framework = Vanilla (or React if preferred), language = TypeScript
cd screenascontext
npm install
npm run tauri dev
```

The first scaffolded `npm run tauri dev` opens an empty Tauri window. From there, port the Mac UI sections one at a time (Project → Capture target → Interval → Live preview → Start/Stop).

## Reference

- **Mac GUI source** at `../../Mac working files/app/Sources/` — particularly `FloatingPanelView.swift`, `AppState.swift`, `WatcherController.swift`. Translate each section to Tauri equivalents.
- **Architecture decisions** in `../../CLAUDE.md`.
- **Untested watcher daemon** in `../watcher_win.py` — verify this works on real Windows before investing in the GUI.
