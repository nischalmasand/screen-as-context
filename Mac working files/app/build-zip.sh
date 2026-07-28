#!/usr/bin/env bash
# Build a distributable zip of ScreenAsContext.app for sharing with new users.
# Output: dist/ScreenAsContext-<short-sha>.zip + a matching install instructions file.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP="$ROOT/build/ScreenAsContext.app"
EXECUTABLE="$APP/Contents/MacOS/ScreenAsContext"
INFO_PLIST="$APP/Contents/Info.plist"
EXPECTED_BUNDLE_ID="com.example.screenascontext"
USER_PATH_PATTERN="/""Users/[^/[:space:]]+"
EMAIL_PATTERN='[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}'

# Releases must never package a stale app. Always rebuild unless a caller has
# explicitly opted out for a local archive-only diagnostic.
if [[ "${SAC_SKIP_BUILD:-0}" != "1" ]]; then
  if [[ -n "${SAC_SIGN_IDENTITY:-}" ]]; then
    "$HERE/build.sh"
  else
    # Public archives are ad-hoc signed by default. This prevents a developer's
    # private local certificate identity from accidentally entering a release.
    SAC_ADHOC_SIGN=1 "$HERE/build.sh"
  fi
elif [[ ! -d "$APP" ]]; then
  echo "error: SAC_SKIP_BUILD=1 but no built app exists at $APP" >&2
  exit 1
fi

codesign --verify --deep --strict --verbose=2 "$APP"
cmp -s "$ROOT/watcher.py" "$APP/Contents/Resources/watcher.py" || {
  echo "error: bundled watcher.py does not match the current source" >&2
  exit 1
}
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO_PLIST")" == "$EXPECTED_BUNDLE_ID" ]] || {
  echo "error: public bundle ID must be $EXPECTED_BUNDLE_ID" >&2
  exit 1
}
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO_PLIST")" == "14.0" ]] || {
  echo "error: minimum macOS version must be 14.0" >&2
  exit 1
}
ARCHS="$(lipo -archs "$EXECUTABLE")"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || {
  echo "error: release must include both arm64 and x86_64" >&2
  exit 1
}
SIGN_DETAILS="$(codesign -dvvv "$APP" 2>&1 || true)"
if [[ -z "${SAC_SIGN_IDENTITY:-}" && "$SIGN_DETAILS" != *"Signature=adhoc"* ]]; then
  echo "error: public release unexpectedly contains a non-public signing identity" >&2
  exit 1
fi
if grep -rIlE --binary-files=without-match \
  -e "$USER_PATH_PATTERN" -e "$EMAIL_PATTERN" \
  "$APP" | grep -q .; then
  echo "error: public app contains a personal path or email address" >&2
  exit 1
fi

DIST="$ROOT/dist"
mkdir -p "$DIST"

# Tag with a short version plus a digest of every release-relevant input.
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" \
  "$INFO_PLIST")
SHA="$(
  {
    shasum "$EXECUTABLE"
    shasum "$APP/Contents/Resources/watcher.py"
    shasum "$INFO_PLIST"
    shasum "$HERE/build-zip.sh"
  } | shasum | awk '{print substr($1,1,7)}'
)"
NAME="ScreenAsContext-${VERSION}-${SHA}"
OUT="$DIST/${NAME}.zip"

rm -f "$OUT"
echo "→ zipping $APP → $OUT"
# Use ditto to preserve extended attributes, code signature, and bundle structure.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT"

# Verify the archive itself, not only the source bundle. This catches packaging
# mistakes that strip or alter signed files.
VERIFY_DIR="$(mktemp -d)"
trap 'rm -rf "$VERIFY_DIR"' EXIT
ditto -x -k "$OUT" "$VERIFY_DIR"
ARCHIVE_APP="$VERIFY_DIR/ScreenAsContext.app"
codesign --verify --deep --strict --verbose=2 "$ARCHIVE_APP"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ARCHIVE_APP/Contents/Info.plist")" == "$EXPECTED_BUNDLE_ID" ]]
[[ "$(lipo -archs "$ARCHIVE_APP/Contents/MacOS/ScreenAsContext")" == *arm64* ]]
[[ "$(lipo -archs "$ARCHIVE_APP/Contents/MacOS/ScreenAsContext")" == *x86_64* ]]
cmp -s "$ROOT/watcher.py" "$ARCHIVE_APP/Contents/Resources/watcher.py"
if grep -rIlE --binary-files=without-match \
  -e "$USER_PATH_PATTERN" -e "$EMAIL_PATTERN" \
  "$ARCHIVE_APP" | grep -q .; then
  echo "error: packaged archive contains a personal path or email address" >&2
  exit 1
fi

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
   This takes about 30 seconds and needs an internet connection:
       - Installs the Python libraries it needs to read your screen
       - Installs the Claude Code hook so prompts auto-carry context
       - Opens System Settings so you can grant Screen Recording

   If your Mac does not already have Python 3, the app will ask you to
   install Apple's free Command Line Tools first. Reopen the app after
   that installation and run setup again.

5. When System Settings opens, find "ScreenAsContext" in the list and
   turn it ON. Come back to the app and click "I granted it — continue".

6. Done. Open Claude Code in the same project folder you select in the
   app. Choose what to capture, then click Start watching. Prompts in
   that project's Claude session now carry fresh screen context
   automatically — other projects do not receive it.

If anything goes wrong, check ~/.screen-as-context/ and your project's
.screen-context/daemon.log for hints, or ask whoever shared the app with you.
EOF

echo ""
echo "→ done"
echo "   .zip:    $OUT"
echo "   README:  $README"
echo ""
echo "   Slack/email both files to a designer. They unzip, drag, double-click."
ls -lh "$OUT" "$README"
