#!/usr/bin/env bash
set -euo pipefail

dmg="${1:?DMG path required}"
expected_version="${2:?Expected version required}"
expected_build="${3:?Expected build required}"
[[ "$(uname -m)" == arm64 ]]
hdiutil verify "$dmg"
mount="$(mktemp -d)"
trap 'hdiutil detach "$mount" || true; rmdir "$mount" || true' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg"
app="$mount/Oksana VPN Client.app"
res="$app/Contents/Resources"
[[ "$(lipo -archs "$app/Contents/MacOS/oksana_vpn_desktop")" == arm64 ]]
[[ "$(lipo -archs "$res/vpn-helper")" == arm64 ]]
[[ "$(lipo -archs "$res/xray")" == arm64 ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$expected_version" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")" == "$expected_build" ]]
codesign --verify --deep --strict "$app"
codesign --verify --strict "$res/vpn-helper"
codesign --verify --strict "$res/xray"
test -f "$res/vpn-helper-manifest.json"
assets="$app/Contents/Frameworks/App.framework/Resources/flutter_assets"
for notice in LICENSE THIRD_PARTY_NOTICES.md NOTICES.Z licenses/Xray-core-MPL-2.0.txt licenses/Xray-rules-dat-GPL-3.0.txt; do
  test -f "$assets/$notice"
done
printf 'Source commit: %s\nVersion: %s+%s\nNot notarized; ad-hoc code signature.\n' "${GITHUB_SHA:-$(git rev-parse HEAD)}" "$expected_version" "$expected_build"
brew list --versions xray xray-rules-dat || true
cat "$res/vpn-helper-manifest.json"
shasum -a 256 "$res/xray" "$res/geoip.dat" "$res/geosite.dat" "$dmg"
