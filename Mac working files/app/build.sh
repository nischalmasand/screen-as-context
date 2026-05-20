#!/usr/bin/env bash
# Build ScreenAsContext.app from Swift sources using CLT swiftc.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP_NAME="ScreenAsContext"
APP_DIR="$ROOT/build/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# Collect Swift sources
SRC_FILES=( "$HERE/Sources/"*.swift )

echo "→ compiling Swift sources (${#SRC_FILES[@]} files)…"
swiftc \
  -parse-as-library \
  -swift-version 5 \
  -O \
  -target arm64-apple-macosx14 \
  -framework AppKit -framework SwiftUI -framework Carbon \
  -o "$MACOS_DIR/$APP_NAME" \
  "${SRC_FILES[@]}"

cp "$HERE/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/watcher.py" "$RES_DIR/watcher.py"

# Sign with the persistent dev identity so macOS TCC permissions survive rebuilds.
# Falls back to ad-hoc if the identity isn't installed (first-time setup).
SIGN_IDENT="ScreenAsContext Dev"
if security find-certificate -c "$SIGN_IDENT" login.keychain >/dev/null 2>&1; then
  codesign --force --deep --sign "$SIGN_IDENT" "$APP_DIR" 2>/dev/null || \
    codesign --force --deep --sign - "$APP_DIR" 2>/dev/null || true
  echo "→ signed with: $SIGN_IDENT (stable identity)"
else
  codesign --force --deep --sign - "$APP_DIR" 2>/dev/null || true
  echo "→ signed ad-hoc (permission will re-prompt on each rebuild)"
fi

echo "→ built $APP_DIR"
echo "   launch with: open '$APP_DIR'"
