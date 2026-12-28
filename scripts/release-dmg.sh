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
APP_BUNDLE="$RELEASE_DIR/${APP_NAME}.app"
UNSIGNED_LOCAL=false
source "$ROOT_DIR/scripts/sparkle.sh"
source "$ROOT_DIR/scripts/distribution.sh"
configure_distribution -c release --arch arm64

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
VOL_NAME="${APP_NAME} ${VERSION}"

echo "==> [1/6] Building ${APP_NAME} v${VERSION} (Release, arm64, minOS ${MIN_OS})..."
cd "$ROOT_DIR"
swift build "${swift_args[@]}"
BIN_PATH="$(swift build "${swift_args[@]}" --show-bin-path)/${APP_NAME}"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> [2/6] Assembling ${APP_BUNDLE}..."
if [[ -d "$APP_BUNDLE" ]]; then
  find "$APP_BUNDLE" -delete
fi
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources/en.lproj"
mkdir -p "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
stage_distribution_plist "$APP_BUNDLE"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
embed_sparkle "$APP_BUNDLE" "$(dirname "$BIN_PATH")"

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
NON_SYS_LIBS="$(otool -L "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" | tail -n +2 | awk '{print $1}' | grep -vE '^(/System/Library/|/usr/lib/|@rpath/Sparkle\.framework/Versions/B/Sparkle$)' || true)"
if [[ -n "$NON_SYS_LIBS" ]]; then
  echo "Error: unexpected non-system dynamic libraries linked:" >&2
  echo "$NON_SYS_LIBS" >&2
  exit 1
fi
echo "OK: only Apple system libraries and the bundled Sparkle framework linked."

if [[ "$UNSIGNED_LOCAL" == "true" ]]; then
  echo "==> [4/6] Ad-hoc signing (--unsigned-local dry-run; NOT for public distribution)..."
  sign_tasto_app "$APP_BUNDLE" -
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
  sign_tasto_app "$APP_BUNDLE" "$SIGN_IDENTITY"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "==> [5/6] Packaging ${DMG_PATH}..."
WORK_DIR="$(mktemp -d "$RELEASE_DIR/installer.XXXXXX")"
BG_1X="$WORK_DIR/bg-1x.png"
BG_2X="$WORK_DIR/bg-2x.png"
BG_TIFF="$WORK_DIR/background.tiff"
RW_DMG="$WORK_DIR/installer.dmg"
DEVICE=""

detach_image() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if hdiutil detach "$1"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

cleanup_installer() {
  if [[ -n "$DEVICE" ]] && ! detach_image "$DEVICE"; then
    echo "Could not detach $DEVICE. Preserving $WORK_DIR for recovery." >&2
    return 1
  fi
  rm -f "$BG_1X" "$BG_2X" "$BG_TIFF" "$RW_DMG" "$WORK_DIR/$DMG_NAME"
  if [[ -d "$WORK_DIR/stage" ]]; then
    find "$WORK_DIR/stage" -delete
  fi
  rmdir "$WORK_DIR"
}
trap cleanup_installer EXIT

swift "$ROOT_DIR/scripts/generate-dmg-bg.swift" "$BG_1X" "$BG_2X"
/usr/bin/tiffutil -cathidpicheck "$BG_1X" "$BG_2X" -out "$BG_TIFF"

# Only detach disk images, never physical drives with similar names.
while IFS= read -r previous; do
  detach_image "$previous"
done < <(hdiutil info | awk -F '\t' -v volume="/Volumes/$VOL_NAME" '$NF == volume { print $NF }')

ditto "$APP_BUNDLE" "$WORK_DIR/stage/$APP_NAME.app"
ln -s /Applications "$WORK_DIR/stage/Applications"
ICON="$APP_BUNDLE/Contents/Resources/Tasto.icns"
if [[ -f "$ICON" ]]; then
  cp "$ICON" "$WORK_DIR/stage/.VolumeIcon.icns"
fi
hdiutil create -srcfolder "$WORK_DIR/stage" -format UDRW -fs HFS+ -size 32m \
  -volname "$VOL_NAME" "$RW_DMG"
ATTACH_INFO="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEVICE="$(awk '/^\/dev\/disk/ { print $1; exit }' <<< "$ATTACH_INFO")"
MOUNT_DIR="$(awk -F '\t' '$NF ~ /^\/Volumes\// { print $NF; exit }' <<< "$ATTACH_INFO")"
if [[ -z "$DEVICE" || "$MOUNT_DIR" != "/Volumes/$VOL_NAME" ]]; then
  echo "Error: unexpected installer mount: $ATTACH_INFO" >&2
  exit 1
fi

mkdir "$MOUNT_DIR/.background"
cp "$BG_TIFF" "$MOUNT_DIR/.background/background.tiff"
SET_FILE="$(xcrun -f SetFile 2>/dev/null || true)"
hide_item() {
  chflags hidden "$1"
  if [[ -n "$SET_FILE" ]]; then
    "$SET_FILE" -a V "$1"
  fi
}
hide_item "$MOUNT_DIR/.background"
if [[ -f "$MOUNT_DIR/.VolumeIcon.icns" ]]; then
  if [[ -n "$SET_FILE" ]]; then
    "$SET_FILE" -a C "$MOUNT_DIR"
  fi
  hide_item "$MOUNT_DIR/.VolumeIcon.icns"
fi

osascript - "$VOL_NAME" "$APP_NAME.app" <<'APPLESCRIPT'
on run argv
  set volumeName to item 1 of argv
  set appName to item 2 of argv
  tell application "Finder"
    tell disk volumeName
      open
      tell container window
        set current view to icon view
        set toolbar visible to false
        set statusbar visible to false
        try
          set pathbar visible to false
        end try
        -- 32 pt title bar above the 640 x 440 pt background.
        set bounds to {216, 120, 856, 592}
      end tell
      set options to icon view options of container window
      set arrangement of options to not arranged
      set icon size of options to 128
      set text size of options to 13
      set label position of options to bottom
      set background picture of options to file ".background:background.tiff"
      delay 0.5
      set position of item appName to {170, 234}
      set position of item "Applications" to {470, 234}
      try
        set position of item ".background" to {160, 560}
      end try
      try
        set position of item ".fseventsd" to {320, 560}
      end try
      try
        set position of item ".VolumeIcon.icns" to {480, 560}
      end try
      close
      open
      update without registering applications
      delay 1
      -- Finder can reflow icons on reopen when hidden files are shown.
      set position of item appName to {170, 234}
      set position of item "Applications" to {470, 234}
      -- Keep hidden installer metadata below the fold for users who leave Show Hidden Files enabled.
      try
        set position of item ".background" to {160, 560}
      end try
      try
        set position of item ".fseventsd" to {320, 560}
      end try
      try
        set position of item ".VolumeIcon.icns" to {480, 560}
      end try
      update without registering applications
      delay 1
    end tell
  end tell
end run
APPLESCRIPT

for attempt in {1..20}; do
  [[ -s "$MOUNT_DIR/.DS_Store" ]] && break
  sleep 0.25
done
osascript - "$VOL_NAME" <<'APPLESCRIPT'
on run argv
  tell application "Finder" to close disk (item 1 of argv)
end run
APPLESCRIPT
sleep 0.5
if [[ ! -s "$MOUNT_DIR/.DS_Store" ]]; then
  echo "Error: Finder did not save the installer layout." >&2
  exit 1
fi

# Verify (and enforce) icon coordinates in .DS_Store so hidden metadata never overlaps the canvas.
python3 - "$MOUNT_DIR/.DS_Store" "$APP_NAME.app" <<'PY'
import struct, sys

path, app_name = sys.argv[1], sys.argv[2]
data = bytearray(open(path, "rb").read())
targets = {
    app_name: (170, 234),
    "Applications": (470, 234),
    ".background": (160, 560),
    ".fseventsd": (320, 560),
    ".VolumeIcon.icns": (480, 560),
}
changed = False
for name, (tx, ty) in targets.items():
    needle = name.encode("utf-16-be") + b"Ilocblob"
    idx = data.find(needle)
    if idx == -1:
        if name in (app_name, "Applications"):
            sys.exit(f"Error: missing .DS_Store Iloc record for {name}")
        continue
    pos = idx + len(needle) + 4
    cx, cy = struct.unpack(">II", data[pos:pos + 8])
    if (cx, cy) != (tx, ty):
        data[pos:pos + 8] = struct.pack(">II", tx, ty)
        changed = True
        print(f"Adjusted .DS_Store Iloc for {name}: ({cx}, {cy}) -> ({tx}, {ty})")
    else:
        print(f"Verified .DS_Store Iloc for {name}: ({cx}, {cy})")
if changed:
    with open(path, "wb") as f:
        f.write(data)
PY

# Ensure custom volume icon survived Finder's metadata flush.
if [[ -f "$ICON" ]]; then
  if [[ ! -f "$MOUNT_DIR/.VolumeIcon.icns" ]]; then
    cp "$ICON" "$MOUNT_DIR/.VolumeIcon.icns"
  fi
  if [[ -n "$SET_FILE" ]]; then
    "$SET_FILE" -a C "$MOUNT_DIR"
  fi
  hide_item "$MOUNT_DIR/.VolumeIcon.icns"
  cmp "$ICON" "$MOUNT_DIR/.VolumeIcon.icns"
fi
sync
detach_image "$DEVICE"
DEVICE=""
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$WORK_DIR/$DMG_NAME"
mv -f "$WORK_DIR/$DMG_NAME" "$DMG_PATH"
cleanup_installer
trap - EXIT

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
