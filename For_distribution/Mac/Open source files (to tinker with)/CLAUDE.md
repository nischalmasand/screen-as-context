# Screen as Context — Project Handoff

> Auto-loaded by Claude Code when you open a session in this directory. Captures everything a new agent or contributor needs to continue building on this project.

---

## TL;DR

A macOS app + python daemon + Claude Code hook that **automatically streams what's on your screen into your Claude Code conversation**, with no manual screenshots. Built for anyone who runs long processes (Gradle sync, build logs, IDE error panels) and wants Claude to see those processes as they unfold.

**Current state:** working end-to-end on macOS. Floating-panel app, region/window capture, OCR via Apple Vision, hook auto-installation, persistent code signing, distributable .zip. v0.1, ~256 KB download.

---

## The pain it solves

Long-running processes emit information you want Claude to react to in real time — but copying screenshots in chunk by chunk is friction-heavy. This tool removes the friction: start watching once, every prompt you send to Claude carries fresh screen state automatically.

Design goals (in priority order):
1. Zero-touch context flow during long processes.
2. Per-project scoping (no leaking unrelated screen content).
3. Distributable to other users on a team without source-code knowledge.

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

## File layout (this folder)

```
.
├── README.md                   ← how to build / quick edits
├── CLAUDE.md                   ← this file (full project context)
├── watcher.py                  ← python daemon (main capture loop)
├── wctl                        ← bash CLI for daemon control (mostly superseded by the .app)
├── requirements.txt            ← pyobjc deps
└── app/
    ├── build.sh                ← compiles Swift sources → .app, signs with stable cert
    ├── build-zip.sh            ← packages .app + README.txt for distribution
    ├── Sources/
    │   ├── App.swift           ← @main entry; NSApplicationDelegate; first-run dispatch
    │   ├── AppState.swift      ← @MainActor ObservableObject; CaptureMode enum
    │   ├── FloatingPanel.swift ← NSPanel host for the SwiftUI view
    │   ├── FloatingPanelView.swift ← the main SwiftUI panel UI
    │   ├── FirstRunSheet.swift ← welcome + setup wizard UI
    │   ├── SetupManager.swift  ← orchestrates venv + hook + permission
    │   ├── WatcherController.swift ← spawns/terminates watcher.py process
    │   ├── HookInstaller.swift ← writes/upgrades ~/.claude/hooks/screen-as-context.sh + settings.json
    │   ├── HotkeyManager.swift ← global ⌥⌘S hotkey via Carbon
    │   ├── RegionPicker.swift  ← full-screen drag-to-select overlay
    │   └── ClaudeDiscovery.swift ← scans `ps`/`lsof` for running `claude` cwds
    └── Resources/Info.plist
```

### Live state directories (created at runtime, not in repo)

```
~/.screen-as-context/
├── venv/                       ← python venv with pyobjc-{Quartz,Vision,Cocoa}
├── active.json                 ← {project, pid, started_at, interval, pin_app, region}
├── CONTEXT.md                  ← mirror of watched-project's CONTEXT.md
└── codesign.{key,crt,p12}      ← self-signed code-signing identity (only on dev machines)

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
# From this folder:

# Build the .app (compiles Swift, copies watcher.py, signs)
./app/build.sh

# Launch it
open build/ScreenAsContext.app

# Stop everything cleanly
pkill -f ScreenAsContext
pkill -f watcher.py

# Reset to fresh-install state to re-test the welcome flow
defaults delete com.example.screenascontext sac.firstRunComplete 2>/dev/null
rm -rf ~/.screen-as-context/venv
rm -f ~/.claude/hooks/screen-as-context.sh

# Debug log
tail -f /tmp/screenascontext-debug.log

# Watch daemon log for a project
tail -f "<project>/.screen-context/daemon.log"

# Hook diagnostic — run it manually with a project cwd to test injection
CLAUDE_PROJECT_DIR="<project>" bash ~/.claude/hooks/screen-as-context.sh
```

### Stable code-signing identity (one-time setup)

For dev work, set up a self-signed cert so Screen Recording permission persists across rebuilds. Without this, every rebuild changes the binary hash and macOS treats it as a new app, re-prompting for permission. `build.sh` detects the cert at `ScreenAsContext Dev` and uses it; falls back to ad-hoc signing if missing.

To create the dev cert (one-time):

```bash
mkdir -p ~/.screen-as-context && cd ~/.screen-as-context
cat > openssl-ca.cnf <<'EOF'
[req]
distinguished_name = req_dn
x509_extensions = v3_ca
prompt = no
[req_dn]
CN = ScreenAsContext Dev
[v3_ca]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
1.2.840.113635.100.6.1.13 = critical, ASN1:NULL
EOF
openssl req -x509 -newkey rsa:2048 -keyout codesign.key -out codesign.crt -days 3650 -nodes -config openssl-ca.cnf -extensions v3_ca
openssl pkcs12 -export -inkey codesign.key -in codesign.crt -out codesign.p12 -name "ScreenAsContext Dev" -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg SHA1 -passout pass:dev
security import codesign.p12 -k ~/Library/Keychains/login.keychain-db -P dev -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" ~/Library/Keychains/login.keychain-db
```

Verify with: `codesign -dvv build/ScreenAsContext.app 2>&1 | grep Authority` — should show `Authority=ScreenAsContext Dev`.

---

## How to ship to a new user

```bash
./app/build-zip.sh
```

Produces:
- `dist/ScreenAsContext-<version>-<sha>.zip` (the .app, ~256 KB)
- `dist/ScreenAsContext-<version>-<sha>-README.txt` (designer-friendly install steps)

Slack/email both files to the user. They:
1. Unzip → drag to /Applications.
2. Double-click. macOS warns "unidentified developer" (we have no Apple Developer ID). Right-click → Open → confirm. One-time per machine.
3. Welcome sheet runs setup (~30s for pyobjc install). They grant Screen Recording. Done.
4. Floating panel; pick project + target; Start.

---

## Key decisions & rationale

| Decision | Choice | Why |
|---|---|---|
| Capture target | Active window / Pin to app / Region | Pin-to-app stays on the target even when alt-tabbing; region for "just the build pane"; active for general browsing. |
| OCR engine | Apple Vision (`VNRecognizeTextRequest`) | Beats Tesseract on monospace IDE/terminal text. Free, offline. `usesLanguageCorrection=false` preserves stack traces. |
| Daemon language | Python with pyobjc | Vision APIs are easier to call from Python than from Swift via subprocess; watcher already worked from manual `wctl` era. Swift app spawns it. |
| Hook scope | Project-first, global-active fallback | Users typically run Claude in one project; watcher targets another. Global fallback solves the cross-project flow. |
| CONTEXT.md | Materialized at every tick, both project-local + `~/.screen-as-context/CONTEXT.md` mirror | Provides a readable .md you can reference manually. Belt + suspenders alongside the hook. |
| Pin-file ownership | watcher.py owns its own pid + active.json files; the Swift controller never writes them | Avoids orphan-vs-fresh races. Watcher's signal handler only deletes files if they still point to its own pid (defends against a duplicate watcher clobbering an alive one). |
| Code signing | Self-signed cert in keychain, `build.sh` uses it | Stable TCC identity across rebuilds → permissions persist. Ad-hoc signing forced re-prompting every build. |
| Python runtime | Set up on first run, not bundled | Keeps .app at 256 KB. 30s wait is acceptable. Macs ship with python3. Bundling adds significant complexity (relocatable venv). |
| Distribution v1 | .zip + README | 30 min to ship vs 3+ hours for proper DMG. Good enough for first users. DMG queued for later. |
| UI background | `.regularMaterial` | Adapts to system light/dark. |
| Idle status dot | Hidden when not watching | Header is cleaner without it. Dot reappears with a green glow only when watching. |
| First-run UX | Full-screen modal welcome sheet | Most discoverable for non-technical users. Three numbered steps with copy that avoids paths/jargon. |

---

## Known issues & gotchas

1. **`CGWindowListCreateImage` is deprecated** on macOS 14+. Still works on Tahoe (26). Eventually port to ScreenCaptureKit. Build warns but doesn't fail.
2. **External monitor region picking is not supported** — `RegionPicker` covers only the primary display by design.
3. **Permission re-prompt on every rebuild was a recurring issue** during dev. Solved by the stable self-signed cert. If it returns, check `codesign -dvv` Authority field.
4. **`waitUntilExit` deadlocks** if a child process fills the pipe buffer and we don't drain. Pattern: read `readDataToEndOfFile()` first, then `waitUntilExit()`. Applied in `WatcherController.killOrphans()` and `ClaudeDiscovery`.
5. **Hook reload**: Claude Code reads `~/.claude/settings.json` at session start. If a session was running before hook install, run `/hooks` in Claude to reload, OR restart that one session. Subsequent sessions get the hook automatically.
6. **OCR noise on small text**: SF Pro at low effective sizes (the IDE chrome) produces character-level jitter in diffs (e.g., `"release y"` flipping to `"release \""`). Not a bug; it's the cost of accurate OCR. Region capture mitigates by letting you focus on bigger text.
7. **Two-process startup race**: If `start()` is called twice rapidly, the old watcher's signal handler can theoretically delete the new watcher's pid files. Mitigated by (a) Swift `start()` waiting up to 3s for the previous process to die before spawning, (b) pid files are pid-owned (cleanup only if matches own pid), (c) periodic re-assert every 5 ticks.

---

## What's next (roadmap)

1. **DMG packaging** (`./app/build-dmg.sh` using `create-dmg`) — polish the install. ~30 min.
2. **Apple Developer ID signing + notarization** — kills the "unidentified developer" warning. $99/yr. Required if rolling out widely.
3. **Notch widget** — small persistent indicator near the MacBook notch. Pulsing gradient outline when watching. NSPanel at `.statusBar` level + CAGradientLayer.
4. **Claude Code plugin packaging** — once `claude plugins` is stable, wrap the .app + hook + `/screen-watch` slash command into a single plugin. One-command install.
5. **Multi-display region picker** — extend `RegionPicker` over `NSScreen.screens` union.
6. **ScreenCaptureKit migration** — once deprecation gets serious or we want better performance.
7. **Region-anchored-to-window** — instead of fixed screen coords, anchor to a window so it follows.
8. **Auto-update mechanism** — Sparkle or a custom check-on-launch.
9. **Status item menu** — currently the menu bar icon just toggles the panel; could have Start/Stop/Status as quick actions.
10. **Windows port** — see `Windows/Open source files (to tinker with)/README.md` for the architecture plan.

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
CLAUDE_PROJECT_DIR=<your-project-path> bash ~/.claude/hooks/screen-as-context.sh | python3 -m json.tool
```

**Are captures actually flowing?**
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

## When starting a new Claude session on this project

1. Read this file (auto-loaded).
2. Check daemon state: `cat ~/.screen-as-context/active.json 2>/dev/null` — tells you what's being watched right now (if anything).
3. Common starting points:
   - **Bug:** check `/tmp/screenascontext-debug.log` and `<project>/.screen-context/daemon.log`.
   - **New UI feature:** edit `app/Sources/FloatingPanelView.swift`, rebuild with `./app/build.sh`.
   - **New capture mode:** modify `watcher.py` capture functions + the `CaptureMode` enum in `AppState.swift`.
   - **Distribution change:** `app/build-zip.sh` (future: `app/build-dmg.sh`).
