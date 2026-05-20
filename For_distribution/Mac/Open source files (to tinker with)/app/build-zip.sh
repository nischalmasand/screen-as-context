#!/usr/bin/env bash
# Build a distributable zip of ScreenAsContext.app for sharing with new users.
# Output: dist/ScreenAsContext-<short-sha>.zip + a matching install instructions file.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP="$ROOT/build/ScreenAsContext.app"

if [[ ! -d "$APP" ]]; then
  echo "→ no built .app at $APP. Running build first…"
  "$HERE/build.sh"
fi

DIST="$ROOT/dist"
mkdir -p "$DIST"

# Tag with a short version: app's CFBundleShortVersionString + first 7 chars of executable sha.
VERSION=$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "0.0.0")
SHA=$(shasum "$APP/Contents/MacOS/ScreenAsContext" | awk '{print substr($1,1,7)}')
NAME="ScreenAsContext-${VERSION}-${SHA}"
OUT="$DIST/${NAME}.zip"

rm -f "$OUT"
echo "→ zipping $APP → $OUT"
# Use ditto to preserve extended attributes, code signature, and bundle structure.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT"

# Sidecar README with install steps for designers.
README="$DIST/${NAME}-README.txt"
cat > "$README" <<'EOF'
ScreenAsContext — install in 60 seconds
========================================

1. Unzip the file you downloaded. You'll see "ScreenAsContext.app".

2. Drag ScreenAsContext.app into your /Applications folder.

3. Double-click it to launch. macOS may say "this app is from an
   unidentified developer" the first time — right-click the app,
   choose Open, then click Open in the dialog. You only need to do
   this once.

4. The "Welcome to Screen as Context" window appears. Click Run setup.
   This takes about 30 seconds:
       - Installs the Python libraries it needs to read your screen
       - Installs the Claude Code hook so prompts auto-carry context
       - Opens System Settings so you can grant Screen Recording

5. When System Settings opens, find "ScreenAsContext" in the list and
   turn it ON. Come back to the app and click "I granted it — continue".

6. Done. Pick a project folder, choose what to capture, click Start
   watching. Every prompt you send in Claude Code now carries fresh
   screen context automatically — no screenshots needed.

If anything goes wrong, check ~/.screen-as-context/ and your project's
.screen-context/daemon.log for hints. Or ping whoever shared this with you.
EOF

echo ""
echo "→ done"
echo "   .zip:    $OUT"
echo "   README:  $README"
echo ""
echo "   Slack/email both files to a designer. They unzip, drag, double-click."
ls -lh "$OUT" "$README"
