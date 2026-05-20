# Screen as Context — Project Handoff

> This file is auto-loaded by Claude Code when you open a session in this directory. It captures everything a new agent needs to continue building on this project.

---

## ⚠️ Working rules — read these first

These are the binding rules for how to work in this repo. Follow them by default; only deviate if the user explicitly asks.

1. **All Mac code edits + builds happen inside `Mac working files/`.** That's the live dev tree. `cd "Mac working files"` before running `./app/build.sh`, `./app/build-zip.sh`, or `./wctl`. Edits go to files under `Mac working files/app/`, `Mac working files/watcher.py`, etc.
2. **All Windows code work belongs in `Windows working files/`.** As of v0.1 scaffolding: `watcher_win.py` (pywin32 + Windows.Media.Ocr daemon, untested on Windows) + `wctl.ps1` (PowerShell control CLI) + `requirements_win.txt` exist. **GUI framework decision: Tauri** (Rust + web frontend, ~5 MB output, will live in `Windows working files/app/`). GUI is not yet scaffolded — deliberately deferred until the daemon is proven to capture + OCR on real Windows hardware. Continue mirroring the Mac structure inside `Windows working files/`. Do not put Windows code under `For_distribution/`.
3. **`For_distribution/` is the read-only-ish shipping snapshot.** It holds sanitized, ready-to-share builds. Do NOT make routine dev edits in there. It exists to be Slack-able to non-coders or curious tinkerers as-is.
4. **CLAUDE.md and README.md stay at the project root.** Never move CLAUDE.md into a working folder — Claude Code auto-loads it only from the directory the session was started in.
5. **When you ship a new release**, follow this dance — do not skip steps:
   - Build + test inside `Mac working files/` first (your personal cert + bundle ID, fast iteration).
   - When the build is good, **mirror the source changes into `For_distribution/Mac/Open source files (to tinker with)/`** — but preserve its sanitized values (`com.example.screenascontext` bundle ID, no `nischal`/`nmasand`/`Ather`/`atherenergy` references, no `/Users/nischal.masand/...` paths).
   - Rebuild from inside `For_distribution/Mac/Open source files (to tinker with)/` (`./app/build.sh && ./app/build-zip.sh`).
   - Copy the resulting `dist/*.zip` and `dist/*-README.txt` into `For_distribution/Mac/Direct install/`, deleting the previous ones.
   - Delete `build/` and `dist/` inside the open-source folder afterward — that folder should contain source only, not built artifacts.
   - **Run the full sanitization audit (rule 6) and confirm zero hits before declaring the change done.**
6. **🚨 MANDATORY sanitization audit — run EVERY time you touch ANYTHING inside `For_distribution/`.** This is non-negotiable. Before reporting the change as complete, before any commit, before any push:

   **Step A — plaintext scan across all sources, configs, scripts, and docs in `For_distribution/`:**
   ```bash
   cd "/Users/nischal.masand/Desktop/Work/Experiments/screen as context"
   grep -rln --binary-files=without-match \
     -e "nischal" -e "nmasand" -e "Nischal" \
     -e "atherenergy" -e "ather-mobile" -e "Ather app" -e "Ather " \
     -e "/Users/nischal" -e "com.nmasand" \
     For_distribution/
   ```
   Must return **zero output**. If anything matches, fix it before continuing.

   **Step B — binary/zip inspection** (because Info.plist + signature live inside any .app or .zip and can leak identifiers):
   ```bash
   tmp=$(mktemp -d) && for z in For_distribution/Mac/Direct\ install/*.zip; do
     unzip -o -q "$z" -d "$tmp" || true
   done
   grep -rln --binary-files=without-match \
     -e "nischal" -e "nmasand" -e "Nischal" \
     -e "atherenergy" -e "Ather" -e "com.nmasand" \
     "$tmp"
   rm -rf "$tmp"
   ```
   Also zero output. Pay special attention to `Info.plist` (`CFBundleIdentifier` must be `com.example.screenascontext`, never `com.nmasand.screenascontext`) and the embedded code signature authority.

   **Step C — sidecar README check** for any `*-README.txt` you copy into `For_distribution/Mac/Direct install/`. The text "ping Nischal," "Nischal," or any user contact info must not be present. Use generic phrasing like "ping whoever shared this with you."

   **What counts as identifying info — the full denylist:**
   - User names in any case: `nischal`, `Nischal`, `nmasand`
   - Personal email: any string containing `@atherenergy.com` or the user's email
   - Company-specific names: `Ather`, `ather-mobile`, `Ather app`, `atherenergy`
   - Personal absolute paths: `/Users/nischal*`
   - Personal bundle IDs: `com.nmasand.*` (the sanitized counterpart is `com.example.screenascontext`)
   - Any other strings derived from the user's identity that aren't generic placeholders

   **If you find a hit, do not declare success. Fix it, then re-run Steps A + B + C until all three are clean.** Show the user the clean grep output as proof when you report the change.

7. **Never commit / share** anything under `Mac working files/.screen-context/`, `Mac working files/build/`, `Mac working files/dist/`, `Mac working files/.venv/`, or the user's local code-signing cert files at `~/.screen-as-context/codesign.{key,crt,p12}`.

If a request from the user is ambiguous about which folder to touch, **default to `Mac working files/`** for editing and rebuilding. Only touch `For_distribution/` when the user explicitly says "ship," "release," "update the distribution," or similar — and any such request automatically obligates you to run rule 6 before finishing.

---

## TL;DR

A macOS app + python daemon + Claude Code hook that **automatically streams what's on your screen into your Claude Code conversation**, with no manual screenshots. Built for designers who run long processes (Gradle sync, build logs, IDE error panels) and want Claude to see those processes as they unfold.

**Current state:** working end-to-end. Floating-panel macOS app, region/window capture, OCR via Apple Vision, hook auto-installation, persistent code signing, distributable .zip. v0.1, ~256 KB download.

---

## The pain it solves

User is a designer (Nischal, `nischal.masand@atherenergy.com`) at Ather Energy who codes with Claude Code. Canonical pain point: a Gradle sync in Android Studio takes 5+ minutes and emits error lists; today they'd screenshot each chunk and paste into Claude. We wanted that flow to be automatic — Claude sees the IDE in real time, the user just types prompts.

Goals (in priority order):
1. Zero-touch context flow during long processes.
2. Per-project scoping (no leaking unrelated screen content).
3. Distributable to other designers on the team.

---

## Architecture at a glance

```
┌──────────────────────┐                ┌──────────────────────────────┐
│ macOS app            │                │ watcher.py (python daemon)   │
│ ScreenAsContext.app  │ spawns ─────▶  │ • finds target window/region │
│                      │                │ • screencaps every N sec     │
│ • floating panel UI  │                │ • Apple Vision OCR           │
│ • app picker         │                │ • unified-diff vs prior      │
│ • region picker      │                │ • writes pid + active.json   │
│ • first-run setup    │                │ • writes CONTEXT.md          │
│ • menu bar icon      │                └────────────┬─────────────────┘
│ • global hotkey      │                             │ writes
└──────────────────────┘                             ▼
                                       <watched-project>/.screen-context/
                                         ├── daemon.pid
                                         ├── latest.png, latest.txt
                                         ├── ocr.log         (rolling diffs)
                                         ├── CONTEXT.md      (structured brief)
                                         └── keyframes/      (significant changes)

                                       ~/.screen-as-context/
                                         ├── venv/           (pyobjc runtime)
                                         ├── active.json     (currently-watched proj)
                                         └── CONTEXT.md      (global mirror)
                                                  ▲
                                                  │ reads on every prompt
                                       ┌──────────┴──────────────────────┐
                                       │ ~/.claude/hooks/                │
                                       │ screen-as-context.sh            │
                                       │ (UserPromptSubmit hook, v2)     │
                                       │                                 │
                                       │ 1. Try $CLAUDE_PROJECT_DIR/     │
                                       │    .screen-context/daemon.pid   │
                                       │ 2. Fall back to active.json     │
                                       │ 3. Inject diffs + screenshot    │
                                       │    path as additionalContext    │
                                       └─────────────────────────────────┘
```

**Three pieces. One binding rule:** the hook fires on every prompt in any Claude Code session; it injects context only if a watcher is alive (project-scoped or globally-active). The user can keep one Claude session open in any directory and still receive context from whatever the app is watching.

---

## File layout

```
/Users/nischal.masand/Desktop/Work/Experiments/screen as context/
├── CLAUDE.md                   ← this file (auto-loaded by Claude Code)
├── README.md                   ← user-facing intro for designers
├── .claude/                    ← project-level Claude Code settings (hooks, permissions)
├── Mac working files/          ← live macOS dev tree (build, edit, iterate here)
│   ├── README.md               ← how to build/run from this folder
│   ├── watcher.py              ← python daemon (main capture loop)
│   ├── wctl                    ← bash CLI for daemon control (mostly superseded by the .app)
│   ├── requirements.txt        ← pyobjc deps
│   ├── app/
│   │   ├── build.sh            ← compiles Swift sources → .app, signs with stable cert
│   │   ├── build-zip.sh        ← packages .app + README.txt for distribution
│   │   ├── Sources/
│   │   │   ├── App.swift               ← @main entry; NSApplicationDelegate; first-run dispatch
│   │   │   ├── AppState.swift          ← @MainActor ObservableObject; CaptureMode enum
│   │   │   ├── FloatingPanel.swift     ← NSPanel host for the SwiftUI view
│   │   │   ├── FloatingPanelView.swift ← the main SwiftUI panel UI
│   │   │   ├── FirstRunSheet.swift     ← welcome + setup wizard UI
│   │   │   ├── SetupManager.swift      ← orchestrates venv + hook + permission
│   │   │   ├── WatcherController.swift ← spawns/terminates watcher.py process
│   │   │   ├── HookInstaller.swift     ← writes/upgrades ~/.claude/hooks/screen-as-context.sh
│   │   │   ├── HotkeyManager.swift     ← global ⌥⌘S hotkey via Carbon
│   │   │   ├── RegionPicker.swift      ← full-screen drag-to-select overlay
│   │   │   └── ClaudeDiscovery.swift   ← scans `ps`/`lsof` for running `claude` cwds
│   │   └── Resources/Info.plist
│   ├── build/ScreenAsContext.app   ← built bundle (gitignored normally)
│   ├── dist/                       ← zipped releases (gitignored normally)
│   ├── .venv/                      ← local Python venv (not the runtime; we use ~/.screen-as-context/venv)
│   └── .screen-context/            ← daemon output if this dir is ever watched (mostly stale)
├── Windows working files/      ← Windows port (scaffolding stage)
│   ├── README.md                   ← state + how to test on a Windows machine
│   ├── watcher_win.py              ← daemon (pywin32 + Windows.Media.Ocr) — UNTESTED
│   ├── wctl.ps1                    ← PowerShell control CLI
│   ├── requirements_win.txt
│   └── app/                        ← reserved for the eventual GUI (empty)
└── For_distribution/           ← ready-to-share Mac and Windows packages (sanitized)
    ├── Mac/
    │   ├── Direct install/         ← .zip + README for non-coders
    │   └── Open source files/      ← sanitized source for tinkerers
    └── Windows/
        ├── Direct install/         ← placeholder
        └── Open source files/      ← Windows port architecture plan
```

> ⚠️ **Important: from here on, run all build/dev commands from inside `Mac working files/`.** The build scripts use paths relative to themselves, so `./app/build.sh` from `Mac working files/` produces `Mac working files/build/ScreenAsContext.app` correctly.

### Live state directories (created at runtime, not in repo)

```
~/.screen-as-context/
├── venv/                       ← python venv with pyobjc-{Quartz,Vision,Cocoa}
├── active.json                 ← {project, pid, started_at, interval, pin_app, region}
├── CONTEXT.md                  ← mirror of watched-project's CONTEXT.md
├── codesign.{key,crt,p12}      ← self-signed code-signing identity (for stable TCC)
└── openssl-ca.cnf

~/.claude/
├── settings.json               ← contains the UserPromptSubmit hook entry
└── hooks/
    └── screen-as-context.sh    ← the hook script (v2)

<watched-project>/.screen-context/    ← created when daemon starts on a project
├── daemon.pid
├── daemon.log
├── latest.png, latest.txt
├── ocr.log
├── CONTEXT.md
├── keyframes/<ts>.png …
└── .hook-cursor                ← byte offset of last hook injection
```

---

## Components in detail

### `watcher.py` — the capture daemon

Python 3, pyobjc. ~350 lines. Single-process loop:

1. Parse args: `--project`, `--interval`, `--pin-app`, `--region "x,y,w,h"`
2. `write_pid_files()` → daemon.pid (project) + active.json (global). **Watcher owns these files.**
3. Register SIGTERM/SIGINT → `cleanup_pid_files()` (only deletes if the file still points to *our* pid — defends against orphan races).
4. Main loop, every tick:
   - If `REGION` set → `capture_region_png(rect)` via `CGWindowListCreateImage` with explicit rect.
   - Else → `find_target_window()` (frontmost OR pinned app via `NSWorkspace.runningApplications`) then `capture_window_png(window_id)`.
   - `ocr_png()` via `VNRecognizeTextRequest` (recognitionLevel=accurate, usesLanguageCorrection=false to preserve stack traces).
   - `difflib.unified_diff` against last OCR → append to `ocr.log`.
   - Save full PNG keyframe on big diff / window change / every 30 ticks.
   - Update `latest.png`, `latest.txt`, `CONTEXT.md`.
   - **Every 5 ticks**: re-write daemon.pid + active.json (defense against a stale duplicate watcher clobbering our files).

Capture uses `CGWindowListCreateImage`. That API is deprecated in macOS 14+ in favor of ScreenCaptureKit, but still works on Tahoe. We accept the deprecation warning.

### `~/.claude/hooks/screen-as-context.sh` — the hook (v2)

Bash. Pure no-op when no daemon alive. When alive:
1. Resolve which project to read from:
   a. If `$CLAUDE_PROJECT_DIR/.screen-context/daemon.pid` exists and the pid is alive → use that (project-scoped).
   b. Else if `~/.screen-as-context/active.json` exists and its pid is alive → read its `project` field (global fallback).
   c. Else silent exit 0.
2. Read new bytes since last hook fire (via `.hook-cursor`), tail at 8 KB cap.
3. Emit JSON: `{ hookSpecificOutput: { hookEventName: "UserPromptSubmit", additionalContext: "<screen-context>…</screen-context>" } }`.
4. The injected block includes `Source: <watched-project>` line and notes when the session's cwd differs from the watched project (avoids Claude confusing the two).

The hook **body lives in two places** that must stay in sync:
- `app/Sources/HookInstaller.swift` (`hookScriptBody`) — the template used during install/upgrade.
- The actual `~/.claude/hooks/screen-as-context.sh` on disk — written by `HookInstaller.install()`.

A sentinel comment `# screen-as-context: global injector v2` marks the version. `HookInstaller.upgradeIfNeeded()` runs on every app launch and silently bumps legacy v1 installs to current.

### The macOS app (Swift, ~1500 LOC)

**Activation policy: `.accessory`** (no Dock icon, LSUIElement=true). Menu bar status item + global hotkey ⌥⌘S as entry points.

#### `App.swift` — entry & first-run gate

- `applicationDidFinishLaunching`:
  1. `WatcherController.killOrphans()` — reaps any watcher.py left over from a previous app instance (PPID=1 detection).
  2. `HookInstaller.upgradeIfNeeded()` — silent v1→v2 upgrade.
  3. Creates the floating panel + hotkey + status bar item.
  4. If `!hasCompletedFirstRun || needsSetup()` → presents the welcome sheet as a modal panel-level NSWindow.

Debug logging goes to `/tmp/screenascontext-debug.log` — useful for diagnosing launch issues.

#### `AppState.swift`

`@MainActor ObservableObject` with `CaptureMode` enum (`activeWindow`/`pinApp`/`region`), persistence via UserDefaults, two timers:
- **Fast (1s)**: `refreshLatestArtifacts()` — only file stat + read, no shell-outs.
- **Slow (5s)**: `refreshRunningApps()` + `Task.detached` for `ClaudeDiscovery.findRunningProjectDirs()`.

Why two cadences: the slow stuff spawns `ps` + `lsof` and must never block the main thread (a previous bug). Discovery results are diffed before reassignment to avoid SwiftUI Picker churn.

#### `FloatingPanelView.swift` — the panel UI

Sections: Project / Capture target / Interval / Controls / Live preview / Footer.
- Capture target is a `.segmented` picker over `CaptureMode.allCases`.
- Pin-to-app shows an **inline scrollable list** of running apps with real icons (`NSRunningApplication.icon`), 140pt to match the Live preview container. Selected row highlights with `Color.accentColor.opacity(0.18)`.
- **Hot-swap**: tapping a different app while watching → `hotSwapPin()` stops + restarts the daemon with the new `--pin-app`. A `state.isSwappingPin` flag triggers a transient overlay.
- Region row shows current rectangle as text + Pick/Re-pick button.
- Validation hint chip appears above the Start button when something's missing (e.g., "Pick a project folder to start").
- Stop button is `.borderedProminent` red for high contrast.
- Background is `.regularMaterial` → adapts to system light/dark.

#### `WatcherController.swift`

Static `killOrphans()` for the launch-time orphan reaper. The streaming Process I/O pattern (drain pipe via `readDataToEndOfFile()` **before** `waitUntilExit()`) is crucial — a previous bug was that `waitUntilExit` deadlocked when `ps` output exceeded the pipe buffer.

`start()` looks up Python in this order:
1. `Bundle.main.resourceURL/python-runtime/bin/python3` — bundled (not used today, here for future).
2. `~/.screen-as-context/venv/bin/python3` — shared user venv (the primary path).
3. `<project>/.venv/bin/python3` — fallback for dev workflows.
4. `/usr/bin/env python3` — system python (will fail without pyobjc; only happens if setup wasn't run).

Stop signals SIGTERM; the watcher's signal handler does its own pid file cleanup.

#### `HookInstaller.swift`

Manages `~/.claude/settings.json` + the hook script. Merges hook entries into existing settings.json **non-destructively** (preserves other hooks, plugins, etc.). Uses `JSONSerialization`, prettyPrinted+sortedKeys.

#### `FirstRunSheet.swift` + `SetupManager.swift`

Welcome → Running → Done. SetupManager spawns the venv create + pip install with line-by-line streaming into the SwiftUI log view. ESC/permission flow: on step 3 we `openScreenRecordingSettings()` then expose an "I granted it — continue" button that re-probes via a 1×1 `CGWindowListCreateImage` test capture.

#### `RegionPicker.swift`

Full-screen borderless NSWindow at `.screenSaver` level over the primary display. Black 32% overlay, drag-to-select with a punched-through hole + accent-color border + live `W × H` dimensions chip. Converts NSScreen coords (origin lower-left) to Quartz coords (origin upper-left) before completion. ESC cancels.

### `wctl` — bash CLI

Pre-existed before the .app. Still works for headless workflows. Largely superseded by the panel, kept around for testing. `wctl start/stop/status/tail/clear`.

---

## How a session works end-to-end

1. User launches the .app. Floating panel appears in top-center of main display.
2. Picks project path (or clicks an auto-detected Claude-session shortcut).
3. Picks capture mode (Active window / Pin to app / Region).
4. (If Region) drags out the rectangle on the dimmed overlay.
5. Sets interval, clicks Start.
6. `WatcherController.start()` spawns `python3 watcher.py --project … --interval … --pin-app …` (or `--region …`).
7. Watcher writes `daemon.pid` + `~/.screen-as-context/active.json` within ~100ms.
8. Every Nth second the watcher captures + OCRs + writes `latest.{png,txt}`, `CONTEXT.md`, appends to `ocr.log`.
9. User goes to any terminal, runs `claude`, types a prompt.
10. Claude Code fires `UserPromptSubmit` hook → script resolves the active project → reads new diffs since last fire → injects them as `additionalContext`.
11. Claude responds with full awareness of what's on screen.
12. User clicks Stop. Watcher's signal handler removes its pid + active.json. Hook becomes a no-op again.

---

## How to develop

```bash
# All dev work happens inside Mac working files/:
cd "/Users/nischal.masand/Desktop/Work/Experiments/screen as context/Mac working files"

# Build the .app (compiles Swift, copies watcher.py, ad-hoc OR stable-cert signs)
./app/build.sh

# Launch it
open build/ScreenAsContext.app

# Stop everything cleanly
pkill -f ScreenAsContext
pkill -f watcher.py

# Reset to fresh-install state to re-test the welcome flow
defaults delete com.nmasand.screenascontext sac.firstRunComplete 2>/dev/null
rm -rf ~/.screen-as-context/venv
rm -f ~/.claude/hooks/screen-as-context.sh

# Debug log
tail -f /tmp/screenascontext-debug.log

# Watch daemon log for a project
tail -f "<project>/.screen-context/daemon.log"

# Hook diagnostic — run it manually with a project cwd to test injection
CLAUDE_PROJECT_DIR="<project>" bash ~/.claude/hooks/screen-as-context.sh
```

### Stable code-signing identity (already set up)

The keychain has a self-signed `ScreenAsContext Dev` cert. `build.sh` detects it and uses it for every rebuild → **same TCC identity across rebuilds → Screen Recording permission persists.** Without this, every rebuild changes the binary hash and macOS treats it as a new app, re-prompting.

If the identity is lost (new machine), regenerate via the original commands in the session history. Cert files live at `~/.screen-as-context/codesign.{key,crt,p12}`.

If the user reports the Screen Recording permission prompt returning anyway: `codesign -dvv build/ScreenAsContext.app` should show `Authority=ScreenAsContext Dev`, not `adhoc`. If it shows adhoc, the cert isn't being found; check `security find-certificate -c "ScreenAsContext Dev" login.keychain`.

---

## How to ship to a new user

From inside `Mac working files/`:

```bash
./app/build-zip.sh
```

Produces:
- `Mac working files/dist/ScreenAsContext-<version>-<sha>.zip` (the .app, ~256 KB)
- `Mac working files/dist/ScreenAsContext-<version>-<sha>-README.txt` (designer-friendly install steps)

**For sharing with someone else**, copy those two files into `For_distribution/Mac/Direct install/` (replacing the existing ones if you want the new build to be the canonical share). Remember: `For_distribution/Mac/Direct install/` contains the **sanitized** build (bundle ID `com.example.screenascontext`, no user-identifying strings inside). The build you produce locally has `com.nmasand.screenascontext` baked in. If you want the new build to be truly shareable, rebuild from `For_distribution/Mac/Open source files (to tinker with)/` instead.

Slack both files to the designer. They:
1. Unzip → drag to /Applications.
2. Double-click. macOS warns "unidentified developer" (we have no Apple Developer ID). Right-click → Open → confirm. One-time per machine.
3. Welcome sheet runs setup (~30s for pyobjc install). They grant Screen Recording. Done.
4. Floating panel; pick project + target; Start.

---

## Key decisions & rationale (record from build sessions)

| Decision | Choice | Why |
|---|---|---|
| Capture target | Active window / Pin to app / Region | User wanted pin-to-app for Gradle case (stays on Studio even when alt-tabbing); region for "just the build pane"; active for general browsing. |
| OCR engine | Apple Vision (`VNRecognizeTextRequest`) | Beats Tesseract on monospace IDE/terminal text. Free, offline. `usesLanguageCorrection=false` preserves stack traces. |
| Daemon language | Python with pyobjc | Vision APIs are easier to call from Python than from Swift via subprocess; watcher already worked from manual `wctl` era. Swift app spawns it. |
| Hook scope | Project-first, global-active fallback | User runs Claude in one project; watcher targets another (Ather Android, Figma, etc.). Global fallback solves the cross-project flow. |
| CONTEXT.md | Materialized at every tick, both project-local + `~/.screen-as-context/CONTEXT.md` mirror | Designer asked for "package it in a readable .md too" so they can reference it manually. Belt + suspenders alongside the hook. |
| Pin-file ownership | watcher.py owns its own pid + active.json files; the Swift controller never writes them | Avoids orphan-vs-fresh races. Watcher's signal handler only deletes files if they still point to its own pid (defends against a duplicate watcher clobbering an alive one). |
| Code signing | Self-signed cert in keychain, `build.sh` uses it | Stable TCC identity across rebuilds → permissions persist. Ad-hoc signing forced re-prompting every build. |
| Python runtime | Set up on first run, not bundled | Keeps .app at 256 KB. 30s wait is acceptable. Macs ship with python3 on Tahoe. Bundling adds significant complexity (relocatable venv). |
| Distribution v1 | .zip + README | 30 min to ship vs 3+ hours for proper DMG. Good enough for first 2–3 designers. DMG queued for later. |
| UI background | `.regularMaterial` | Adapts to system light/dark. Was `.hudWindow` (always dark) earlier; switched after user mentioned dark mode preference but wanted system respect. |
| Idle status dot | Hidden when not watching | User flagged it as visual noise. Header is cleaner without it. Dot reappears with a green glow only when watching. |
| First-run UX | Full-screen modal welcome sheet | Most discoverable for designers (vs inline banner, vs silent auto-do). Three numbered steps with copy that avoids paths/jargon. |

---

## Known issues & gotchas

0. **🚨 `watcher.py` MUST stay Python 3.9-compatible.** Apple's `/usr/bin/python3` is 3.9 and the SetupManager wizard creates the shared venv from whatever `python3` is on PATH at first-run time — for a fresh designer that's almost always 3.9. **Never use PEP 604 (`str | None`) union syntax** in watcher.py annotations; use string-quoted forward refs (`# type: "str | None"`) or `Optional[X]` from typing. Same rule for `match` statements (3.10+), `except*` (3.11+), `tomllib`, etc. Verify with `/usr/bin/python3 -c "import ast; ast.parse(open('Mac working files/watcher.py').read())"` before shipping. **This bug shipped once already** — watcher crashed in <100ms on every Start, panel showed stale data, no UI surfacing of the error. Fixed in this session by string-quoting all union annotations.

1. **`CGWindowListCreateImage` is deprecated** on macOS 14+. Still works on Tahoe (26). Eventually port to ScreenCaptureKit. Build warns but doesn't fail.
2. **External monitor region picking is not supported** — `RegionPicker` covers only the primary display by design. User explicitly chose this scope.
3. **Permission re-prompt on every rebuild was a recurring issue** during dev. Solved by the stable self-signed cert. If it returns, check `codesign -dvv` Authority field.
4. **`waitUntilExit` deadlocks** if a child process fills the pipe buffer and we don't drain. Pattern: read `readDataToEndOfFile()` first, then `waitUntilExit()`. Applied in `WatcherController.killOrphans()` and `ClaudeDiscovery`.
5. **Hook reload**: Claude Code reads `~/.claude/settings.json` at session start. If a session was running before hook install, run `/hooks` in Claude to reload, OR restart that one session. Subsequent sessions get the hook automatically.
6. **OCR noise on small text**: SF Pro at low effective sizes (the IDE chrome) produces character-level jitter in diffs (e.g., `"release y"` flipping to `"release \""`). Not a bug; it's the cost of accurate OCR. Region capture mitigates by letting you focus on bigger text.
7. **Two-process startup race**: If `start()` is called twice rapidly (e.g., user clicks Start twice while waiting for permission grant), the old watcher's signal handler can theoretically delete the new watcher's pid files. Mitigated by (a) Swift `start()` waiting up to 3s for the previous process to die before spawning, (b) pid files are pid-owned (cleanup only if matches own pid), (c) periodic re-assert every 5 ticks.

---

## What's next (roadmap, in order)

1. **DMG packaging** (`./app/build-dmg.sh` using `create-dmg`) — polish the install. ~30 min.
2. **Apple Developer ID signing + notarization** — kills the "unidentified developer" warning. $99/yr. Required if rolling out to >10 designers.
3. **Notch widget (Phase 2 of original plan)** — small persistent indicator near the MacBook notch. User wanted gradient outline that pulses when watching. NSPanel at `.statusBar` level + CAGradientLayer.
4. **Claude Code plugin packaging** — when `claude plugins` is stable in your CLI, wrap the .app + hook + `/screen-watch` slash command into a single plugin. One-command install.
5. **Multi-display region picker** — extend `RegionPicker` over `NSScreen.screens` union.
6. **ScreenCaptureKit migration** — once deprecation gets serious or we want better performance.
7. **Region-anchored-to-window** — instead of fixed screen coords, anchor to a window so it follows. User picked screen-coord for v1 ("simpler, predictable, re-pick if I reorganize").
8. **Auto-update mechanism** — Sparkle or a custom check-on-launch.
9. **Status item menu** — currently the menu bar icon just toggles the panel; could have Start/Stop/Status as quick actions.

---

## Quick verification recipes

**Is the daemon alive?**
```bash
ps -ax -o pid,ppid,command | grep watcher.py | grep -v grep
cat ~/.screen-as-context/active.json
```

**Is the hook installed?**
```bash
head -3 ~/.claude/hooks/screen-as-context.sh
# Should show: # screen-as-context: global injector v2
```

**Test the hook manually:**
```bash
CLAUDE_PROJECT_DIR=/Users/nischal.masand/Desktop/Work/Experiments/screen\ as\ context \
  bash ~/.claude/hooks/screen-as-context.sh | python3 -m json.tool
```

**Is captures actually flowing?**
```bash
stat -f "%Sm" "<watched-project>/.screen-context/latest.png"
# Should be within the last 5 seconds.
```

**Is the binary signed with the stable cert?**
```bash
codesign -dvv build/ScreenAsContext.app 2>&1 | grep Authority
# Should be: Authority=ScreenAsContext Dev (not "adhoc")
```

---

## Project metadata

- **Owner:** Nischal Masand (`nischal.masand@atherenergy.com`)
- **Started:** 2026-05-15
- **macOS target:** 14+ (built and tested on Tahoe / macOS 26)
- **Bundle ID:** `com.nmasand.screenascontext`
- **Plan file with phase history:** `~/.claude/plans/one-line-brief-i-moonlit-blanket.md`

---

## When starting a new Claude session on this project

1. Read this file (auto-loaded).
2. Check daemon state: `cat ~/.screen-as-context/active.json 2>/dev/null` — tells you what's being watched right now (if anything).
3. Check the plan file (above path) for the longer-form chronological record of decisions and phases.
4. **All dev work happens inside `Mac working files/`.** `cd` there before running build scripts.
5. Common starting points:
   - **Bug:** check `/tmp/screenascontext-debug.log` and `<watched-project>/.screen-context/daemon.log`.
   - **New UI feature:** edit `Mac working files/app/Sources/FloatingPanelView.swift`, rebuild with `(cd "Mac working files" && ./app/build.sh)`.
   - **New capture mode:** modify `Mac working files/watcher.py` + the `CaptureMode` enum in `Mac working files/app/Sources/AppState.swift`.
   - **Distribution change:** `Mac working files/app/build-zip.sh` (future: a `build-dmg.sh` alongside).
   - **Updating the public/sanitized source for distribution:** mirror your changes into `For_distribution/Mac/Open source files (to tinker with)/`, keeping the sanitized bundle ID (`com.example.screenascontext`) and scrubbed paths.
