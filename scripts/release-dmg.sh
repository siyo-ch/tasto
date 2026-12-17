#!/usr/bin/env bash
set -euo pipefail

# Build, sign (Developer ID + Hardened Runtime), package (.dmg), notarize, and verify Tasto for direct distribution.
#
# Standard signed & notarized release (once Apple Developer ID Application cert is installed):
#   TASTO_DEVELOPER_ID="Developer ID Application: Shilu Cheng (TEAMID)" \
#   TASTO_NOTARY_PROFILE="tasto-notary" \
#   bash scripts/release-dmg.sh
#
# One-time keychain setup for notarytool:
#   xcrun notarytool store-credentials "tasto-notary" \
#     --apple-id "<apple-id>" --team-id "<TEAMID>" --password "<app-specific-password>"
#
# Dry-run unsigned local DMG check (before Developer ID certificate is ready):
#   bash scripts/release-dmg.sh --unsigned-local

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Tasto"
BUILD_DIR="$ROOT_DIR/build"
RELEASE_DIR="$BUILD_DIR/release-dmg"
STAGE_DIR="$RELEASE_DIR/stage"
APP_BUNDLE="$RELEASE_DIR/${APP_NAME}.app"
UNSIGNED_LOCAL=false

for arg in "$@"; do
  case "$arg" in
    --unsigned-local)
      UNSIGNED_LOCAL=true
      ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: bash scripts/release-dmg.sh [--unsigned-local]" >&2
      exit 2
      ;;
  esac
done

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$ROOT_DIR/Resources/Info.plist")"
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
DMG_PATH="$RELEASE_DIR/$DMG_NAME"

echo "==> [1/6] Building ${APP_NAME} v${VERSION} (Release, arm64, minOS ${MIN_OS})..."
cd "$ROOT_DIR"
swift build -c release --arch arm64
BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> [2/6] Assembling ${APP_BUNDLE}..."
rm -rf "$RELEASE_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources/en.lproj"
mkdir -p "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

if [[ -d "$ROOT_DIR/Resources/Tasto.icon" ]]; then
  echo "==> Compiling Icon Composer bundle (Resources/Tasto.icon -> Assets.car + Tasto.icns)..."
  xcrun actool "$ROOT_DIR/Resources/Tasto.icon" \
    --compile "$APP_BUNDLE/Contents/Resources" \
    --output-format human-readable-text \
    --notices --warnings --errors \
    --output-partial-info-plist "$RELEASE_DIR/icon-partial-info.plist" \
    --app-icon Tasto \
    --include-all-app-icons \
    --enable-on-demand-resources NO \
    --development-region en \
    --target-device mac \
    --minimum-deployment-target "$MIN_OS" \
    --platform macosx
  rm -f "$RELEASE_DIR/icon-partial-info.plist"
fi

echo "==> [3/6] Binary architecture & linkage audit..."
lipo -info "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
vtool -show-build "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" | grep -E "platform|minos|sdk" || true
NON_SYS_LIBS="$(otool -L "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" | tail -n +2 | awk '{print $1}' | grep -vE '^(/System/Library/|/usr/lib/)' || true)"
if [[ -n "$NON_SYS_LIBS" ]]; then
  echo "Error: unexpected non-system dynamic libraries linked:" >&2
  echo "$NON_SYS_LIBS" >&2
  exit 1
fi
echo "OK: only Apple system frameworks/libraries linked."

if [[ "$UNSIGNED_LOCAL" == "true" ]]; then
  echo "==> [4/6] Ad-hoc signing (--unsigned-local dry-run; NOT for public distribution)..."
  codesign --force --deep --sign - "$APP_BUNDLE"
else
  SIGN_IDENTITY="${TASTO_DEVELOPER_ID:-}"
  if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | grep 'Developer ID Application:' \
      | grep -v 'REVOKED' \
      | head -n 1 \
      | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  fi
  if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "Error: no 'Developer ID Application' signing identity found in Keychain." >&2
    echo "Install your Apple Developer ID Application certificate, or pass --unsigned-local for a dry-run." >&2
    exit 1
  fi

  echo "==> [4/6] Signing with Developer ID + Hardened Runtime: ${SIGN_IDENTITY}..."
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
fi

echo "==> [5/6] Packaging ${DMG_PATH}..."
mkdir -p "$STAGE_DIR"
cp -R "$APP_BUNDLE" "$STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"

if [[ "$UNSIGNED_LOCAL" == "true" ]]; then
  echo "==> [6/6] Skipping Apple notarization (--unsigned-local)."
else
  echo "==> Signing DMG container..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"

  NOTARY_PROFILE="${TASTO_NOTARY_PROFILE:-tasto-notary}"
  echo "==> [6/6] Submitting to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait

  echo "==> Stapling notarization ticket to DMG..."
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"

  echo "==> Gatekeeper assessment..."
  spctl --assess --type open --context context:primary-signature -vvv "$DMG_PATH"
fi

echo ""
echo "=========================================="
echo "Release artifact ready:"
echo "  File:   $DMG_PATH"
echo "  Size:   $(du -h "$DMG_PATH" | awk '{print $1}')"
echo "  SHA256: $(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "=========================================="
