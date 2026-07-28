# Screen as Context

**A tool that lets Claude Code see what's on your screen — automatically.**

> **Quick orientation:**
> - **Just want to install and use it?** Open `For_distribution/Mac/Direct install/` and follow the README there.
> - **Want to tinker with the code?** Open `For_distribution/Mac/Open source files (to tinker with)/`.
> - **Looking for the live dev tree (Mac)?** It's in `Mac working files/`.
> - **Windows port?** `Windows working files/` is a placeholder; planning notes in `For_distribution/Windows/Open source files (to tinker with)/`.
> - **Full design context for AI agents?** `CLAUDE.md` at this root, auto-loaded by Claude Code.


You know that thing where you're running a Gradle sync or a build, errors are flying by in Android Studio, and you keep screenshotting them one by one to paste into Claude? This fixes that. Start watching once, and every prompt you send to Claude carries whatever's currently on your screen — no screenshots, no copy-paste, nothing.

It's quiet when you don't need it and helpful when you do.

---

## Installing it

You should have received two files in Slack:

- `ScreenAsContext-x.x.x.zip`
- `ScreenAsContext-x.x.x-README.txt`

Here's what to do:

1. **Unzip** the file. You'll see `ScreenAsContext.app`.
2. **Drag** the app into your **Applications** folder.
3. **Double-click** it to open.

The very first time, macOS will say *"this app is from an unidentified developer."* That's just because we're not a big company with an Apple developer license. To get past it:

- **Right-click** the app → choose **Open** → click **Open** in the dialog that appears.

You'll only need to do this once.

---

## First-time setup (takes about 30 seconds)

A **Welcome** window opens the first time you launch. You need an internet connection for this one-time setup. Click **Run setup**. The app then does three things for you, in order:

1. **Sets up screen reading** — installs the bits needed to capture your screen and read text from it (about 30 seconds, you'll see a progress bar).
2. **Connects to Claude Code** — adds a small connector so Claude knows about your screen automatically.
3. **Asks for screen access** — macOS will pop open System Settings → find **ScreenAsContext** in the list → flip the toggle on → come back to the welcome window → click **I granted it — continue**.

When you see **"You're all set"**, click **Get started**. Done.

If Python 3 is missing, the app will ask you to install Apple's free Command Line Tools first. Follow that prompt, reopen Screen as Context, and run setup again.

---

## Using it

The floating panel that appears is your control center. It has five things:

### 1. Project
The folder you're working in (typically your codebase). You can type the path or click the folder icon to browse. If you have a Claude Code session already running somewhere, you'll see a shortcut to it.

### 2. Capture target
Three choices:

- **Active window** — captures whatever app you're currently focused on. The watcher follows you as you switch apps.
- **Pin to app** *(most common)* — pick one app from the list (Android Studio, Figma, Chrome, etc.) and lock to it. Even when you tab to Claude, the watcher keeps capturing that one app. Best for "watch this slow process while I type prompts."
- **Region** — drag a rectangle on your screen. Captures only that area. Great when you only want the build output panel, not the whole IDE.

You can **switch between apps without stopping**. If you picked "Android Studio" and want to switch to Chrome mid-session, just click Chrome in the list — the watcher seamlessly hot-swaps in about half a second.

### 3. Interval
How often it captures. Default is 3 seconds. Slower (10s, 30s) for processes that change rarely; faster (1s) when something's changing constantly.

### 4. Start watching
Click it. The status dot turns green. The live preview at the bottom starts updating.

Now open Claude Code from that same project folder. Prompts in that project receive the fresh screen context; other projects do not. This prevents one project's screen from leaking into another Claude session.

### 5. Live preview
Shows the latest screenshot and the text read from it, refreshed every tick. Confirms the watcher is working.

---

## Shortcuts

- **⌥⌘S** (option + command + S) — show/hide the floating panel from anywhere.
- **Click the eye-circle icon** in the menu bar (top-right of your screen, next to the clock) — same thing, with your mouse.

---

## Stopping

- Click **Stop** in the panel. The watcher stops, the connector goes silent. Claude won't see your screen anymore until you start again.
- Or click **Quit** in the panel footer to close the app entirely.

You can also leave it running forever. It uses very little battery when idle.

---

## A few things worth knowing

**Privacy:** The app has no server of its own. Screenshots and OCR files stay in your selected project folder. When you submit a Claude Code prompt, the connector adds fresh OCR context to that prompt, so it follows the same network and privacy rules as the rest of your Claude Code conversation.

**Where it stores things:**
- Inside the project you're watching, a folder called `.screen-context/` appears (this is what Claude reads from).
- In your home folder, `~/.screen-as-context/` holds the screen-reading runtime.

You can safely delete either folder when you're done — the app rebuilds what it needs.

**It's silent when off.** When the watcher isn't running, Claude doesn't get any screen context. You only "pay" for it (in tokens, in privacy, in anything) when you've actively clicked Start.

**Switching projects:** Stop the watcher, change the Project field, Start again. Your last project, capture mode, and pinned app are remembered between launches.

---

## If something goes wrong

A few common things and what to try:

**"The Start button is disabled and has an orange warning"**
The orange chip tells you what's missing — usually a project folder or, if you're in Pin or Region mode, you haven't picked an app or region yet.

**"I clicked Start but the live preview is empty / says capture failed"**
Most likely macOS revoked Screen Recording permission. Go to **System Settings → Privacy & Security → Screen & System Audio Recording** and make sure **ScreenAsContext** is turned on. Then quit and reopen the app.

**"I'm in Claude Code but nothing seems to be coming through"**
Make sure the panel shows the **green status dot** and that Claude Code was started from the exact same project folder selected in the app. If the session started before the connector was installed, run `/hooks` in Claude Code or restart that one Claude session.

**"It's slow / my fan kicks on"**
Reduce the capture interval (move the slider toward 30s). Region mode is also lighter than full-window mode if you only need a specific area.

**Anything else** — ask whoever shared the app with you, or open an issue in the project repository.

---

## One real example

You're investigating a flaky Gradle build:

1. Open Android Studio with your project.
2. Open the Screen as Context app, set Project to the same folder, pick **Pin to app → Android Studio**, hit Start.
3. Open a terminal, run `claude` from the project folder.
4. Trigger the Gradle sync in Android Studio.
5. Tab over to Claude and type something like:
   > *Watch the gradle sync. When errors come up, summarize them and suggest fixes.*
6. Claude responds in real time as the build runs. New errors that pop up are picked up on each prompt you send.
7. When you're done, click Stop.

That's it. The whole loop happens without you ever taking a screenshot.
