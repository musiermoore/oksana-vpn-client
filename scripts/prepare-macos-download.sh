#!/usr/bin/env bash
# Local only, never publishes or creates an automatic update manifest.
set -euo pipefail
path="${1:-build/release/oksana-vpn-macos-arm64.dmg}"
[[ "$(basename "$path")" == oksana-vpn-macos-arm64.dmg ]]
version="$(python3 scripts/release_version.py name)"
build="$(python3 scripts/release_version.py build)"
bash scripts/verify-macos-dmg.sh "$path" "$version" "$build"
# Check the actual outer app signature, never infer notarization from metadata.
mount="$(mktemp -d)"
trap 'hdiutil detach "$mount" || true; rmdir "$mount" || true' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$path"
codesign -d --verbose=4 "$mount/Oksana VPN Client.app" 2>&1 | grep -Fx 'Signature=adhoc'
python3 - "$path" "$version" "$build" <<'PY'
import hashlib,json,pathlib,sys
p=pathlib.Path(sys.argv[1])
with p.open('rb') as f: digest=hashlib.file_digest(f,'sha256').hexdigest()
meta={'schema':1,'version':sys.argv[2],'build':int(sys.argv[3]),'arch':'arm64','manual_only':True,'signing':'adhoc-not-notarized','filename':p.name,'size':p.stat().st_size,'sha256':digest}
output=p.with_name('macos-download.json'); output.write_text(json.dumps(meta,indent=2)+'\n')
print('Manual download metadata:',output)
PY

# Only a bundle actually containing Sparkle may advertise an automatic update.
if /usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$mount/Oksana VPN Client.app/Contents/Info.plist" >/dev/null 2>&1; then
  test -d "$mount/Oksana VPN Client.app/Contents/Frameworks/Sparkle.framework"
  bash scripts/setup-sparkle-tools.sh >/dev/null
  python3 scripts/macos_appcast.py "$path" "$(dirname "$path")/macos-download.json"
else
  echo "Legacy manual-only DMG; no Sparkle appcast was generated."
fi
