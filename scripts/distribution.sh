#!/usr/bin/env bash
# Shared by both packagers. Validate before building or replacing an existing app.
configure_distribution() {
  local LC_ALL=C
  swift_args=("$@")
  [[ "${TASTO_OFFICIAL_BUILD:-0}" == 1 ]] || return 0

  if [[ ! "${TASTO_LICENSE_PRODUCT_SHA256:-}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "TASTO_LICENSE_PRODUCT_SHA256 must contain exactly 64 lowercase hexadecimal digits" >&2
    return 1
  fi
  license_api_base="${TASTO_LICENSE_API_BASE_URL-https://api.creem.io}"
  case "$license_api_base" in
    https://api.creem.io|https://test-api.creem.io) ;;
    *)
      echo "Invalid TASTO_LICENSE_API_BASE_URL" >&2
      return 1
      ;;
  esac
  swift_args+=(-Xswiftc -DTASTO_LICENSE_ENFORCED)
}

stage_distribution_plist() {
  local plist="$1/Contents/Info.plist"
  cp "$ROOT_DIR/Resources/Info.plist" "$plist"
  mkdir -p "$1/Contents/Resources/ko.lproj"
  cp "$ROOT_DIR/Resources/ko.lproj/InfoPlist.strings" "$1/Contents/Resources/ko.lproj/"
  [[ "${TASTO_OFFICIAL_BUILD:-0}" == 1 ]] || return 0
  plutil -insert TastoDistributionChannel -string official "$plist"
  plutil -insert TastoLicenseProductSHA256 -string "$TASTO_LICENSE_PRODUCT_SHA256" "$plist"
  plutil -insert TastoLicenseAPIBaseURL -string "$license_api_base" "$plist"
}
