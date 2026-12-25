#!/usr/bin/env bash
# Pinned official Sparkle tools; no private key is downloaded or generated here.
set -euo pipefail
version=2.11.1
digest=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
destination="$HOME/.config/oksana-vpn-signing/sparkle-tools/$version"
if [[ ! -x "$destination/bin/sign_update" || ! -x "$destination/bin/generate_keys" ]]; then
  mkdir -p "$(dirname "$destination")"
  tmp="$(mktemp -d "$(dirname "$destination")/.sparkle.XXXXXXXX")"
  trap 'rm -rf -- "$tmp"' EXIT
  curl -fL --retry 2 --connect-timeout 15 -o "$tmp/distribution.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
  printf '%s  %s\n' "$digest" "$tmp/distribution.tar.xz" | shasum -a 256 -c -
  mkdir -p "$tmp/unpacked"
  tar -xJf "$tmp/distribution.tar.xz" -C "$tmp/unpacked"
  test -x "$tmp/unpacked/bin/sign_update"
  test -x "$tmp/unpacked/bin/generate_keys"
  # A partial existing setup is never silently overwritten.
  [[ ! -e "$destination" ]] || { echo "Remove incomplete tools directory after inspection: $destination" >&2; exit 1; }
  mv "$tmp/unpacked" "$destination"
fi
printf '%s\n' "$destination/bin"
