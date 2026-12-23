#!/usr/bin/env bash
set -euo pipefail

apk="${1:?APK path required}"
version="${2:?Expected version required}"
build="${3:?Expected build required}"
expected_signer="${EXPECTED_SIGNER:?Trusted certificate SHA-256 required}"
[[ "$expected_signer" =~ ^[a-fA-F0-9]{64}$ ]] || { echo 'Invalid expected Android signer SHA-256.' >&2; exit 1; }
: "${ANDROID_HOME:?Android SDK required}"

signer_info="$("$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --verbose --print-certs "$apk")"
signer="$(printf '%s\n' "$signer_info" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p')"
printf '%s\n' "$signer_info" | grep -Fx 'Number of signers: 1'
printf '%s\n' "$signer_info" | grep -Fx 'Verified using v2 scheme (APK Signature Scheme v2): true'
[[ "$(printf '%s' "$signer" | tr '[:upper:]' '[:lower:]')" == "$(printf '%s' "$expected_signer" | tr '[:upper:]' '[:lower:]')" ]] || { echo 'APK signer pin mismatch' >&2; exit 1; }
badging="$("$ANDROID_HOME/build-tools/36.0.0/aapt" dump badging "$apk")"
printf '%s\n' "$badging" | grep -F "package: name='ru.oksana1984.oksanavpn' versionCode='$build' versionName='$version'"
python3 - "$apk" <<'PYCODE'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as apk:
    names = set(apk.namelist())
    actual = {name.split('/')[1] for name in names if name.startswith('lib/') and name.endswith('/libapp.so')}
    assert actual == {'arm64-v8a', 'armeabi-v7a', 'x86_64'}, actual
    notices = ['LICENSE', 'THIRD_PARTY_NOTICES.md', 'NOTICES.Z', 'licenses/libXray-MIT.txt', 'licenses/Xray-core-MPL-2.0.txt']
    assert all('assets/flutter_assets/' + notice in names for notice in notices), 'Missing bundled notices'
    assert all('assets/xray/' + file in names for file in ('LICENSE','geoip.dat','geosite.dat')), 'Missing runtime notices or geodata'
PYCODE
shasum -a 256 "$apk"
