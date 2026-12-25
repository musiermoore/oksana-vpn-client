#!/usr/bin/env bash
# Executes only in the authorized publication job after a native artifact verifier.
set -euo pipefail
[[ "${GH_REPO:?}" == musiermoore/oksana-vpn-client ]]
: "${PLATFORM:?}" "${TAG:?}" "${GITHUB_SHA:?}" "${WINDOWS_MODE:?}"
version="$(python3 scripts/release_version.py name)"
assets_dir="${RELEASE_ASSETS:-release-assets}"
export RELEASE_ASSETS="$assets_dir"
case "$PLATFORM" in
  android)
    [[ "$TAG" == "v$version" ]]
    artifact=oksana-vpn-android.apk
    title="Oksana VPN Android $version"
    notes='Android universal APK (release-signed). Android legacy update clients continue to use this Latest release.'
    latest_flag=--latest
    eligible=true ;;
  windows)
    [[ "$TAG" == "windows-v$version" ]]
    title="Oksana VPN Windows $version"
    latest_flag=--latest=false
    if [[ "$WINDOWS_MODE" == signed ]]; then
      artifact=oksana-vpn-windows-x64-setup.exe
      notes='Windows x64 Authenticode-signed installer.'
      eligible=true
    elif [[ "$WINDOWS_MODE" == unsigned-manual ]]; then
      artifact=oksana-vpn-windows-x64-UNSIGNED-bootstrap.exe
      notes='**Windows x64 installer is UNSIGNED by Authenticode — manual installation only when downloaded directly. Oksana clients with the embedded update key can verify the Ed25519 release descriptor and install it via the normal updater. Windows security warnings may still appear. Do not bypass system warnings if you do not trust the source.**'
      eligible=false
    else exit 1; fi ;;
  *) exit 1 ;;
esac
[[ "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]
remote_tag_commit() {
  local peeled direct
  peeled="$(git ls-remote origin "refs/tags/$TAG^{}" | cut -f1)"
  direct="$(git ls-remote origin "refs/tags/$TAG" | cut -f1)"
  printf '%s' "${peeled:-$direct}"
}
existing_tag="$(remote_tag_commit)"
[[ "$existing_tag" == "$GITHUB_SHA" ]] || { echo "Expected reserved tag $TAG at $GITHUB_SHA. Do not create or move tags during publication." >&2; exit 1; }
[[ "$(find "$assets_dir" -maxdepth 1 -type f | wc -l | tr -d ' ')" == 1 ]]
[[ -f "$assets_dir/$artifact" ]]
tmp="$(mktemp -d)"
trap 'if [[ -d "$tmp/feed-tree" ]]; then git worktree remove --force "$tmp/feed-tree" || true; fi; rm -rf "$tmp"' EXIT
# Restore the legacy Android pointer if the managed index was inadvertently promoted.
python3 scripts/refresh-download-catalog.py --repair-legacy-pointer
# Check platform-specific released versions independently, plus the Android-only
# Latest bridge. Refuse noncanonical tag names and downgrades.
gh release list --limit 1000 --json tagName,isLatest,isDraft,isPrerelease > "$tmp/releases.json"
python3 - "$tmp/releases.json" "$PLATFORM" "$TAG" <<'PY'
import json, re, sys
releases, platform, tag = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3]
prefix = 'v' if platform == 'android' else 'windows-v'
def parse(t, p):
    m = re.fullmatch(re.escape(p) + r'(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})', t)
    return tuple(map(int, m.groups())) if m else None
current = parse(tag, prefix)
assert current is not None
# The previous combined v0.2.1 included the initial unsigned Windows installer.
if platform == 'windows' and current <= (0, 2, 1):
    raise SystemExit('Independent Windows releases must exceed the already published 0.2.1 bootstrap')
for release in releases:
    if release['isDraft'] or release['isPrerelease']: continue
    old = parse(release['tagName'], prefix)
    if old is not None and old > current:
        raise SystemExit('Release would downgrade existing platform')
    if release['isLatest'] and parse(release['tagName'], 'v') is None:
        raise SystemExit('Latest must be reserved for Android legacy updates')
PY
previous_latest="$(jq -r '.[]|select(.isLatest)|.tagName' "$tmp/releases.json")"
# Load the current feed from Git rather than a mutable cached HTTP response.
# If no feed exists yet, use only the pinned existing verified v0.2.1 release seed.
if [[ "$eligible" == true ]]; then
  remote_feed="$(git ls-remote --heads origin refs/heads/update-feed)"
  if [[ -n "$remote_feed" ]]; then
    git fetch --no-tags origin refs/heads/update-feed
    previous_sha="$(git rev-parse FETCH_HEAD)"
    [[ "$previous_sha" == "${remote_feed%%[[:space:]]*}" ]] || { echo 'Feed changed during fetch; retry publication job.' >&2; exit 1; }
    git show "$previous_sha:manifest.json" > "$tmp/previous.json"
  else
    previous_sha=''
    printf '%s  %s\n' 430b8e216532b48962d684864c839bcd97fdec02db7c8312a90fed43d75fa130 scripts/update-feed-seed.json | sha256sum --check --strict
    cp scripts/update-feed-seed.json "$tmp/previous.json"
  fi
  python3 scripts/platform-release-feed.py --platform "$PLATFORM" --artifact "$assets_dir/$artifact" --previous "$tmp/previous.json" --output "$tmp/merged.json" --release-entry "$assets_dir/manifest.json"
fi
# The detached application-level signature covers exact installer bytes and
# identity. The private signing key is supplied only to this publication step.
if [[ "$PLATFORM" == windows && "$WINDOWS_MODE" == unsigned-manual ]]; then
  python3 scripts/sign-windows-update.py "$assets_dir/$artifact" "$assets_dir/windows-update.json"
fi
unset OKSANA_WINDOWS_UPDATE_SIGNING_KEY_B64
# Same immutable release may be resumed only with EXACT original bytes (rerun
# failed publish job, not the builders). Drafts with partial or differing assets
# are never modified automatically or marked latest.
if gh release view "$TAG" --json isDraft,isPrerelease,assets,tagName > "$tmp/remote-release.json" 2>/dev/null; then
  echo 'Existing release: verify exact asset bytes before safe resume.'
else
  args=("$TAG" --verify-tag --title "$title" --draft)
  printf '%s\n' "$notes" > "$tmp/notes.md"
  changelog="docs/releases/$version-$PLATFORM.md"
  if [[ -f "$changelog" ]]; then printf '\n' >> "$tmp/notes.md"; cat "$changelog" >> "$tmp/notes.md"; fi
  gh release create "${args[@]}" --notes-file "$tmp/notes.md" "$assets_dir"/*
  gh release view "$TAG" --json isDraft,isPrerelease,assets,tagName > "$tmp/remote-release.json"
fi
[[ "$(remote_tag_commit)" == "$GITHUB_SHA" ]] || { echo 'Release tag points to another source commit.' >&2; exit 1; }
python3 - "$tmp/remote-release.json" "$TAG" <<'PY'
import hashlib,json,os,pathlib,sys
release=json.load(open(sys.argv[1]))
assert release['tagName']==sys.argv[2] and not release['isPrerelease']
paths={p.name:p for p in pathlib.Path(os.environ['RELEASE_ASSETS']).iterdir() if p.is_file()}
assert len(release['assets'])==len(paths) and {a['name'] for a in release['assets']}==set(paths)
for asset in release['assets']:
    path=paths[asset['name']]
    with path.open('rb') as f: digest=hashlib.file_digest(f,'sha256').hexdigest()
    assert asset['state']=='uploaded' and asset['size']==path.stat().st_size and asset['digest']=='sha256:'+digest, asset['name']
PY
# Publishing Windows as not-Latest preserves the old Android update endpoint.
gh release edit "$TAG" --draft=false "$latest_flag"
if [[ "$PLATFORM" == android ]]; then
  [[ "$(gh api "repos/$GH_REPO/releases/latest" --jq '.tag_name')" == "$TAG" ]]
else
  current_latest="$(gh release list --limit 1000 --json tagName,isLatest --jq '.[]|select(.isLatest)|.tagName')"
  [[ "$current_latest" == "$previous_latest" ]] || { echo 'Windows release changed Latest unexpectedly.' >&2; exit 1; }
fi
# Only after asset upload + digest validation + visibility, atomically update one
# branch commit. A concurrent change is rejected by a normal FF push; old feed
# remains valid. No force pushes, no deleting/replacing live manifest assets.
if [[ "$eligible" == true ]]; then
  if cmp -s "$tmp/previous.json" "$tmp/merged.json" && [[ -n "$previous_sha" ]]; then
    echo 'Feed already contains exact reviewed release.'
  else
    git worktree add --detach --no-checkout "$tmp/feed-tree" "${previous_sha:-$GITHUB_SHA}"
    if [[ -n "$previous_sha" ]]; then
      git -C "$tmp/feed-tree" checkout --detach "$previous_sha"
    else
      git -C "$tmp/feed-tree" switch --orphan update-feed-local
    fi
    cp "$tmp/merged.json" "$tmp/feed-tree/manifest.json"
    git -C "$tmp/feed-tree" add manifest.json
    git -C "$tmp/feed-tree" -c user.name='Oksana Release CI' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' commit -m "Publish verified $TAG update metadata"
    git -C "$tmp/feed-tree" push origin HEAD:refs/heads/update-feed
    [[ "$(git ls-remote --heads origin refs/heads/update-feed | cut -f1)" == "$(git -C "$tmp/feed-tree" rev-parse HEAD)" ]]
  fi
fi
