#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="VolKeyPoC"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
CONFIG="${1:-debug}"

echo "==> Building SwiftPM target (${CONFIG})..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/${APP_NAME}"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Packaging ${APP_BUNDLE} (unsandboxed local PoC)..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
mkdir -p "$APP_BUNDLE/Contents/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

# Prefer a valid local Apple Development identity so macOS TCC remembers
# Accessibility & Bluetooth permissions across rebuilds; fall back to ad-hoc.
SIGN_IDENTITY="${VOLKEY_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep 'Apple Development:' \
    | grep -v 'REVOKED' \
    | head -n 1 \
    | awk '{print $2}' || true)"
fi

if [[ -n "$SIGN_IDENTITY" ]]; then
  echo "==> Signing with Apple Development identity: ${SIGN_IDENTITY} (unsandboxed)"
  codesign --force --deep --timestamp=none --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "==> No valid Apple Development identity found; using ad-hoc signature (-)"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "==> Verifying signature..."
codesign --verify --verbose=2 "$APP_BUNDLE"

echo ""
echo "Done! App bundle ready at:"
echo "  $APP_BUNDLE"
echo ""
echo "Launch with:"
echo "  open \"$APP_BUNDLE\""
