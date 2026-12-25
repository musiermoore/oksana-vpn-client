#!/bin/bash

set -eo pipefail
cd "$(dirname "$0")/.."

export XRAY_EXECUTABLE=/opt/homebrew/opt/xray/libexec/xray
export XRAY_ASSET_DIR=/opt/homebrew/opt/xray/share/xray

# Package an existing Release .app without invoking Flutter or Xcode again.
package_only=0
case "${1:-}" in
  --package-only) package_only=1; shift ;;
  '') ;;
  *) echo "Usage: $0 [--package-only]" >&2; exit 2 ;;
esac
if [[ "$#" != 0 ]]; then echo "Usage: $0 [--package-only]" >&2; exit 2; fi

if [[ "$package_only" == 0 ]]; then
  defines=()
  if [[ -n "${OKSANA_UPDATE_MANIFEST_URL:-}" ]]; then
    if [[ "$OKSANA_UPDATE_MANIFEST_URL" != https://* ]]; then
      echo "Update manifest must use HTTPS" >&2; exit 1
    fi
    defines+=("--dart-define=OKSANA_UPDATE_MANIFEST_URL=$OKSANA_UPDATE_MANIFEST_URL")
  fi
  name="$(python3 scripts/release_version.py name)"
  build="$(python3 scripts/release_version.py build)"
  (cd app && flutter pub get && flutter build macos --release --build-name="$name" --build-number="$build" "${defines[@]}")
fi

# Opt-in local distribution package; no upload or Gatekeeper bypass.
if [[ "$package_only" == 1 || "${OKSANA_BUILD_UPDATE_DMG:-}" == 1 ]]; then
  app="app/build/macos/Build/Products/Release/Oksana VPN Client.app"
  output="build/release/oksana-vpn-macos-arm64.dmg"
  if [[ "$package_only" == 1 && ! -d "$app" && -d "build/macos/Build/Products/Release/Oksana VPN Client.app" ]]; then
    app="build/macos/Build/Products/Release/Oksana VPN Client.app"
    echo "Packaging existing pre-move Release application; version will be checked."
  fi
  if [[ ! -d "$app" ]]; then
    echo "Expected macOS application is missing: $app" >&2; exit 1
  fi
  # Confirm package-only does not silently reuse the wrong version.
  name="$(python3 scripts/release_version.py name)"
  build="$(python3 scripts/release_version.py build)"
  if [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")" != "$name" ||
        "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")" != "$build" ]]; then
    echo "Release .app version differs from pubspec.yaml; rebuild the app first." >&2; exit 1
  fi
  mkdir -p build/release
  if [[ -L "$output" || ( -e "$output" && ( ! -f "$output" || ! -w "$output" ) ) ]]; then
    echo "Cannot replace existing DMG (not a writable regular file): $output" >&2; exit 1
  fi
  if [[ -f "$output" ]]; then
    # Replacing a mounted image can leave Finder showing the old contents.
    if ! hdiutil info -plist | python3 -c '
import os, plistlib, sys
output = os.path.realpath(sys.argv[1])
for image in plistlib.loads(sys.stdin.buffer.read()).get("images", []):
    path = image.get("image-path")
    if path and os.path.realpath(path) == output:
        print("Eject the existing DMG before repackaging: " + output, file=sys.stderr)
        sys.exit(1)
' "$output"; then
      echo "Could not confirm the existing DMG is unmounted; leaving it unchanged." >&2; exit 1
    fi
  fi
  # Stage and image must be separate; keep the new image on the destination
  # filesystem so replacement is atomic and a failed create preserves the old DMG.
  temporary="$(mktemp -d build/release/.macos-dmg.XXXXXXXX)"
  trap 'rm -rf -- "$temporary"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  stage="$temporary/stage"
  image="$temporary/oksana-vpn-macos-arm64.dmg"
  mkdir "$stage"
  ditto "$app" "$stage/Oksana VPN Client.app"
  ln -s /Applications "$stage/Applications"
  hdiutil create -fs HFS+ -volname "Oksana VPN Client" -srcfolder "$stage" \
    -format UDZO "$image"
  test -s "$image"
  hdiutil verify "$image"
  if ! python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$image" "$output"; then
    echo "Could not replace the DMG; check file permissions and eject any mounted image. Existing image was not removed." >&2
    exit 1
  fi
  printf 'DMG ready: %s\n' "$output"
  # Future Sparkle-enabled releases require both the verified descriptor and
  # the signed appcast. Package and sign them together on the owner's Mac.
  if [[ -d "$app/Contents/Frameworks/Sparkle.framework" ]]; then
    bash scripts/prepare-macos-download.sh "$output"
  fi
fi
