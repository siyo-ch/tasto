#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Tasto"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
CONFIG="${1:-debug}"
source "$ROOT_DIR/scripts/sparkle.sh"
source "$ROOT_DIR/scripts/distribution.sh"
configure_distribution -c "$CONFIG"

echo "==> Building SwiftPM target (${CONFIG})..."
cd "$ROOT_DIR"
swift build "${swift_args[@]}"
BIN_PATH="$(swift build "${swift_args[@]}" --show-bin-path)/${APP_NAME}"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
if [[ -d "$APP_BUNDLE" ]]; then
  find "$APP_BUNDLE" -delete
fi
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
stage_distribution_plist "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj"
if [[ -d "$ROOT_DIR/Resources/Tasto.icon" ]]; then
  echo "==> Compiling Icon Composer bundle (Resources/Tasto.icon -> Assets.car + Tasto.icns)..."
  xcrun actool "$ROOT_DIR/Resources/Tasto.icon" \
    --compile "$APP_BUNDLE/Contents/Resources" \
    --output-format human-readable-text \
    --notices --warnings --errors \
    --output-partial-info-plist "$BUILD_DIR/icon-partial-info.plist" \
    --app-icon Tasto \
    --include-all-app-icons \
    --enable-on-demand-resources NO \
    --development-region en \
    --target-device mac \
    --minimum-deployment-target 26.0 \
    --platform macosx
  rm -f "$BUILD_DIR/icon-partial-info.plist"
fi
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
embed_sparkle "$APP_BUNDLE" "$(dirname "$BIN_PATH")"

# Prefer Developer ID Application (matches installed /Applications/Tasto.app TCC
# trust) or a valid local Apple Development identity; fall back cleanly if a
# stale keychain certificate fails to sign.
SIGN_IDENTITY="${TASTO_SIGN_IDENTITY:-}"
if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
  CANDIDATE_IDENTITIES=("$SIGN_IDENTITY")
elif [[ "$SIGN_IDENTITY" == "-" ]]; then
  CANDIDATE_IDENTITIES=()
else
  CANDIDATE_IDENTITIES=()
  while IFS= read -r id; do
    [[ -n "$id" ]] && CANDIDATE_IDENTITIES+=("$id")
  done < <(
    {
      security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application:' | grep -v 'REVOKED' || true
      security find-identity -v -p codesigning 2>/dev/null | grep 'Apple Development:' | grep -v 'REVOKED' || true
    } | awk '{print $2}'
  )
fi

SIGNED=0
for identity in "${CANDIDATE_IDENTITIES[@]+"${CANDIDATE_IDENTITIES[@]}"}"; do
  echo "==> Signing with identity: ${identity} (unsandboxed)"
  if sign_tasto_app "$APP_BUNDLE" "$identity"; then
    SIGNED=1
    break
  fi
  echo "Warning: signing with ${identity} failed; trying next fallback..." >&2
done

if [[ "$SIGNED" -eq 0 ]]; then
  if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
    echo "Error: failed to sign with requested TASTO_SIGN_IDENTITY=${SIGN_IDENTITY}" >&2
    exit 1
  fi
  echo "==> No usable signing identity succeeded; using ad-hoc signature (-)"
  sign_tasto_app "$APP_BUNDLE" -
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo ""
echo "Done! App bundle ready at:"
echo "  $APP_BUNDLE"
echo ""
echo "Launch with:"
echo "  open \"$APP_BUNDLE\""
