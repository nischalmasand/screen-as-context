# Install on Mac

You should see two files in this folder:

- `ScreenAsContext-x.x.x-<hash>.zip` — the app itself
- `ScreenAsContext-x.x.x-<hash>-README.txt` — the install steps in plain text

**Install in 60 seconds:**

1. **Unzip** the `.zip` file. You'll get `ScreenAsContext.app`.
2. **Drag** `ScreenAsContext.app` into your **Applications** folder.
3. **Double-click** it to open.
4. macOS will say *"this app is from an unidentified developer"* the first time. **Right-click** the app → **Open** → click **Open** in the dialog. Only happens once.
5. A **Welcome** window appears. Click **Run setup**. It does three things automatically:
   - Installs the libraries needed to read your screen (~30 seconds)
   - Installs the Claude Code connector
   - Opens System Settings so you can grant Screen Recording permission
6. When System Settings opens, find **ScreenAsContext** under *Screen & System Audio Recording* → turn it **ON** → return to the welcome window → click **I granted it — continue**.
7. The floating panel appears. Pick a **Project** folder, pick **Capture target**, click **Start watching**.
8. Open a terminal, run `claude` in any folder, and start chatting. Whatever's on your screen now flows automatically into every prompt.

That's it. No more screenshotting.

**Where to go for more detail:** see the README at the top of the folder you got this from, or ping the person who shared it with you.

**Requirements:** macOS 14 (Sonoma) or newer. Tested on macOS 26 (Tahoe).
