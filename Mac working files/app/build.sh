#!/usr/bin/env bash
# Build ScreenAsContext.app from Swift sources using CLT swiftc.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP_NAME="ScreenAsContext"
BUILD_DIR="$ROOT/build"
APP_DIR="$BUILD_DIR/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
TMP_DIR="$(mktemp -d /tmp/screen-as-context-build.XXXXXX)"

cleanup_build_tmp() {
  rm -rf "$TMP_DIR"
}
trap cleanup_build_tmp EXIT

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# Collect Swift sources
SRC_FILES=( "$HERE/Sources/"*.swift )

compile_arch() {
  local arch="$1"
  echo "→ compiling Swift sources (${#SRC_FILES[@]} files) for ${arch}…"
  SWIFT_MODULE_CACHE_PATH="$TMP_DIR/swift-cache-$arch" \
  CLANG_MODULE_CACHE_PATH="$TMP_DIR/clang-cache-$arch" \
  swiftc \
    -parse-as-library \
    -swift-version 5 \
    -O \
    -target "$arch-apple-macosx14" \
    -framework AppKit -framework SwiftUI -framework Carbon \
    -o "$TMP_DIR/$APP_NAME-$arch" \
    "${SRC_FILES[@]}"
}

compile_arch arm64
compile_arch x86_64

lipo -create \
  "$TMP_DIR/$APP_NAME-arm64" \
  "$TMP_DIR/$APP_NAME-x86_64" \
  -output "$MACOS_DIR/$APP_NAME"

cp "$HERE/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/watcher.py" "$RES_DIR/watcher.py"
plutil -lint "$CONTENTS/Info.plist" >/dev/null

# Do not leave compiler caches or architecture-specific intermediates behind.
cleanup_build_tmp
trap - EXIT

# A caller can provide an Apple Developer ID or local development identity:
#   SAC_SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" ./app/build.sh
#
# Without an explicit identity, use the old local ScreenAsContext Dev identity
# when it is valid. Otherwise use ad-hoc signing. Never hide signing failures:
# an invalid signature is worse than an explicit ad-hoc signature.
REQUESTED_SIGN_IDENT="${SAC_SIGN_IDENTITY:-}"
FORCE_ADHOC_SIGN="${SAC_ADHOC_SIGN:-0}"
LOCAL_SIGN_IDENT="ScreenAsContext Dev"
LOCAL_SIGN_KEYCHAIN="$HOME/.screen-as-context/codesign.keychain-db"
if [[ -n "${SAC_SIGN_KEYCHAIN:-}" ]]; then
  AVAILABLE_IDENTITIES="$(
    security find-identity -p codesigning -v "$SAC_SIGN_KEYCHAIN" 2>/dev/null || true
  )"
else
  AVAILABLE_IDENTITIES="$(security find-identity -p codesigning -v 2>/dev/null || true)"
fi

if [[ "$FORCE_ADHOC_SIGN" == "1" ]]; then
  codesign --force --sign - "$APP_DIR"
  SIGNING_LABEL="ad-hoc (forced)"
elif [[ -n "$REQUESTED_SIGN_IDENT" ]]; then
  if ! grep -Fq "\"$REQUESTED_SIGN_IDENT\"" <<<"$AVAILABLE_IDENTITIES"; then
    echo "error: requested signing identity is not available: $REQUESTED_SIGN_IDENT" >&2
    exit 1
  fi
  if [[ -n "${SAC_SIGN_KEYCHAIN:-}" ]]; then
    codesign --force --sign "$REQUESTED_SIGN_IDENT" \
      --keychain "$SAC_SIGN_KEYCHAIN" "$APP_DIR"
  else
    codesign --force --sign "$REQUESTED_SIGN_IDENT" "$APP_DIR"
  fi
  SIGNING_LABEL="$REQUESTED_SIGN_IDENT"
elif [[ -f "$LOCAL_SIGN_KEYCHAIN" ]]; then
  # Development builds use a dedicated local keychain so the identity remains
  # stable even when it is not visible in the login keychain search result.
  codesign --force --sign "$LOCAL_SIGN_IDENT" \
    --keychain "$LOCAL_SIGN_KEYCHAIN" "$APP_DIR"
  SIGNING_LABEL="$LOCAL_SIGN_IDENT"
elif grep -Fq "\"$LOCAL_SIGN_IDENT\"" <<<"$AVAILABLE_IDENTITIES"; then
  codesign --force --sign "$LOCAL_SIGN_IDENT" "$APP_DIR"
  SIGNING_LABEL="$LOCAL_SIGN_IDENT"
else
  codesign --force --sign - "$APP_DIR"
  SIGNING_LABEL="ad-hoc"
fi

# A successful build must always be valid on disk.
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "→ signed with: $SIGNING_LABEL"
echo "→ architectures: $(lipo -archs "$MACOS_DIR/$APP_NAME")"
echo "→ built $APP_DIR"
echo "   launch with: open '$APP_DIR'"
