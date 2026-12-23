#!/usr/bin/env bash
# Shared by development builds and the notarized DMG. Only modify the staged copy.

framework_rpath_count() {
  otool -l "$1" | awk -v path="$2" '
    /cmd LC_RPATH/ {getline; getline; if ($2 == path) count++}
    END {print count+0}
  '
}

embed_sparkle() {
  local app="$1" products="$2"
  local executable="$app/Contents/MacOS/Tasto"
  local frameworks="$app/Contents/Frameworks"
  local source="$products/Sparkle.framework"
  local rpath="@executable_path/../Frameworks"

  if [[ ! -d "$source" ]]; then
    echo "Error: missing SwiftPM framework at $source" >&2
    return 1
  fi
  mkdir -p "$frameworks"
  ditto --arch arm64 --noextattr --noqtn "$source" "$frameworks/Sparkle.framework"
  cp "$ROOT_DIR/.build/artifacts/sparkle/Sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"

  if [[ "$(framework_rpath_count "$executable" "$rpath")" == 0 ]]; then
    if codesign -d "$executable" 2>/dev/null; then
      codesign --remove-signature "$executable"
    fi
    install_name_tool -add_rpath "$rpath" "$executable"
  fi
  if [[ "$(framework_rpath_count "$executable" "$rpath")" != 1 ]]; then
    echo "Error: expected exactly one LC_RPATH for $rpath" >&2
    return 1
  fi
}

sign_tasto_app() {
  local app="$1" identity="$2"
  local framework="$app/Contents/Frameworks/Sparkle.framework"
  local version="$framework/Versions/Current"
  local item
  local flags=(--force --sign "$identity")
  if [[ "$identity" != "-" ]]; then
    flags+=(--options runtime --timestamp)
  fi

  # Sign every nested bundle before its parent. The downloader can have its own entitlements.
  for item in "$version/XPCServices/Installer.xpc" "$version/XPCServices/Downloader.xpc" \
              "$version/Autoupdate" "$version/Updater.app"; do
    [[ -e "$item" ]] || continue
    if [[ "$item" == */Downloader.xpc && "$identity" != "-" ]]; then
      codesign "${flags[@]}" --preserve-metadata=entitlements "$item" || return 1
    else
      codesign "${flags[@]}" "$item" || return 1
    fi
  done
  codesign "${flags[@]}" "$framework" || return 1
  codesign "${flags[@]}" "$app" || return 1
}
