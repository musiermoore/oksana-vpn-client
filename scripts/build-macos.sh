#!/bin/bash

set -e

export XRAY_EXECUTABLE=/opt/homebrew/opt/xray/libexec/xray
export XRAY_ASSET_DIR=/opt/homebrew/opt/xray/share/xray

flutter pub get
defines=()
if [[ -n "${OKSANA_UPDATE_MANIFEST_URL:-}" ]]; then
  if [[ "$OKSANA_UPDATE_MANIFEST_URL" != https://* ]]; then
    echo "Update manifest must use HTTPS" >&2; exit 1
  fi
  defines+=("--dart-define=OKSANA_UPDATE_MANIFEST_URL=$OKSANA_UPDATE_MANIFEST_URL")
fi
name="$(python3 scripts/release_version.py name)"
build="$(python3 scripts/release_version.py build)"
flutter build macos --release --build-name="$name" --build-number="$build" "${defines[@]}"

# Opt-in local distribution package; no upload or Gatekeeper bypass.
if [[ "${OKSANA_BUILD_UPDATE_DMG:-}" == 1 ]]; then
  app="build/macos/Build/Products/Release/oksana_vpn_desktop.app"
  if [[ ! -d "$app" ]]; then
    echo "Expected macOS application is missing: $app" >&2; exit 1
  fi
  mkdir -p build/release
  stage="$(mktemp -d)"
  trap 'rm -rf "$stage"' EXIT
  ditto "$app" "$stage/Oksana VPN.app"
  ln -s /Applications "$stage/Applications"
  hdiutil create -fs HFS+ -volname "Oksana VPN" -srcfolder "$stage" \
    -format UDZO "build/release/oksana-vpn-macos-arm64.dmg"
fi
