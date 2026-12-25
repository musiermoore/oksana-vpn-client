# Independent Android, Windows and macOS releases

One source repository, one `app/pubspec.yaml` semantic version, one release builder per platform. The Flutter project lives in `app/`; platform folders follow Flutter conventions. A version may be published on Android and Windows independently at the same source version, or a platform may ship a later version while another remains unchanged. The derived internal build number is unchanged: e.g. `0.2.2` → `2003`. Increase `app/pubspec.yaml` when preparing a new version; never move a published tag.

## Build and publish

Release workflows are restricted to the repository owner and explicitly authorized collaborators with GitHub write access. The owner manages the repository Actions variable `OKSANA_RELEASE_ACTOR_IDS` as a JSON array of numeric GitHub user IDs encoded as strings (not changeable usernames). An empty or unset list allows only the owner. This is a release workflow gate, not a replacement for GitHub repository and branch permissions; restrict write access to trusted maintainers. Keep all existing source, signing and publication checks.

Version-specific human-readable notes for 0.2.2 are in [Android](releases/0.2.2-android.md), [Windows](releases/0.2.2-windows.md) and [macOS](releases/0.2.2-macos.md); preserve signing and manual-distribution caveats when using them in the GitHub release description. Before publishing, verify a build-only Android and Windows run from the exact reviewed main commit. Local debug/portable artifacts are not production update assets.

In GitHub Actions, open **Build and release Oksana VPN** → **Run workflow** on `main`:

- `platform=all` (default) builds Android universal and Windows x64 in parallel after the shared checks. Select `android` or `windows` to build just one.
- `version` is optional: leave it blank to use `app/pubspec.yaml`, or enter the matching `x.y.z` / `vX.Y.Z`. Bump and commit the pubspec before a new version. A mismatch fails before building.
- `windows_mode=unsigned-manual` (default until signing is available) produces a manual-only installer; no certificate settings are needed. Select `signed` only after SignPath/PFX and verified signer pins are configured.
- `publish=true` (default) reserves the necessary immutable version tags at the start, then publishes releases only after the selected builders succeed. Uncheck it to upload CI artifacts only.

```sh
# One dispatch builds both, publishes Android vX.Y.Z and Windows windows-vX.Y.Z.
gh workflow run build-client-update.yml --ref main -f platform=all -f publish=true

# Optional: publish only Android or Windows at the same committed version.
gh workflow run build-client-update.yml --ref main -f platform=android -f publish=true
gh workflow run build-client-update.yml --ref main -f platform=windows -f publish=true

# Tag-triggered single-platform publication is also supported:
# git tag vX.Y.Z && git push origin refs/tags/vX.Y.Z
# git tag windows-vX.Y.Z && git push origin refs/tags/windows-vX.Y.Z
```

Tag references must match the source semantic version exactly and point to a main-history commit. Never reuse a published tag for a different source or artifact. Android uses the existing trusted release certificate; Windows unsigned bootstrap artifacts have no Authenticode update endpoint or publisher certificate pin, and cannot change a previous signed Windows feed entry. The publisher instead attaches a version-specific Ed25519-signed `windows-update.json` using the application update key; clients containing that pin can authenticate and install the exact package. The public table still labels direct downloads as unsigned/manual. Selecting signed never falls back to unsigned on a signing failure. Users need one manual signed upgrade to establish the trusted Windows publisher pin. macOS remains local-only.

## Compatibility and stable feed

Already installed Android 0.2.1 reads `https://github.com/musiermoore/oksana-vpn-client/releases/latest/download/manifest.json` and requires plain `vX.Y.Z` asset tags. Keep that endpoint indefinitely: **Android uses plain `vX.Y.Z` tags and is the only platform marked Latest**. Each new Android release includes its own Android-only `manifest.json` with the signed APK digest. This is the compatibility bridge release: 0.2.1 can upgrade to the next normal Android release without reinstalling. Existing signed Android certificate stays the same.

New Android/Windows builds embed the official fixed feed:

```
https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/manifest.json
```

The client trusts cross-origin GitHub release assets only for this exact public repository/branch/path. Android entries still require `vX.Y.Z`; Windows entries require `windows-vX.Y.Z`. Artifact URLs cannot use Latest, different repositories, credentials, query strings, or arbitrary CDN links. GitHub's existing narrow signed CDN redirect handling remains. APK and Authenticode validation, exact package/product version and pinned Windows publisher checks are unchanged. Mac is not advertised in this Android/Windows JSON feed; Sparkle uses a separate signed appcast.

The first successful eligible platform release initializes `update-feed` using the pinned SHA256-verified Android 0.2.1 manifest already published. No feed branch or release is created merely by deploying this code. Publication is serialized; with all selected, both builders must succeed first. The tag reservation job creates missing immutable refs via the GitHub REST API before the lengthy builds, using only the standard token with contents-write. The publisher requires those exact tags, creates draft releases, and checks uploaded hashes/sizes. This avoids the workflow-permission error if main changes during compilation. If a builder fails, the reserved tags are not published releases; rerun failed jobs on the same source without moving tags. If tag reservation itself fails due to a concurrent workflow change, dispatch again from current main only if no version tag has been created, or have a trusted maintainer reserve the missing tag at the original run SHA. Then the release is made public (Android Latest or Windows explicitly not Latest). Finally the new feed is one normal forward-only Git commit, not a mutable release asset overwritten in place. The other platform's existing entry is preserved exactly. Versions cannot decrease or replace a same-version entry with different bytes. If another writer races or publication fails, the previous feed remains intact; rerun **only the failed publication job**, which reuses the already built artifact. A published release can resume feed synchronization only if its exact original asset names, sizes and digests match. Never force-push the feed branch or overwrite a partially uploaded draft; inspect drafts manually. The workflow uses contents-write only in tag reservation and publication, with the signing secrets confined to their builder.

This means Android and Windows can ship in any order; Android legacy upgrades work as long as future manual releases never claim Latest. If the branch is briefly absent before initial feed publication, old Android clients still use the legacy endpoint; a new build-only artifact has no live feed until an eligible release initializes it. No unsafe fallback occurs.

## macOS (local only)

There is no hosted macOS CI job. Continue building on an Apple Silicon Mac with the existing documented build scripts and verified local DMG; `OKSANA_UPDATE_MANIFEST_URL=''` keeps manual installs out of automatic updates. Upload a separately reviewed local artifact via **`macos-vX.Y.Z`**, explicitly **not Latest** (and never include macOS in the Android/Windows `manifest.json`; the signed Sparkle appcast is separate). Ensure the source tag matches the app version and build, and the release notes accurately say whether notarization or signing was performed. To include the verified local DMG in the permanent downloads catalog, generate a small manual-only descriptor on the Mac after building (it rechecks actual image version, ARM64 contents, code signature and SHA-256):

```sh
bash scripts/prepare-macos-download.sh build/release/oksana-vpn-macos-arm64.dmg
```

Attach the DMG, `macos-download.json`, and (for Sparkle-enabled builds) `macos-appcast.xml` to the version-specific release. The descriptor is catalog metadata, not an update manifest. For example after explicit owner approval:

```sh
# gh release create macos-v0.2.2 --verify-tag --latest=false --title 'Oksana VPN macOS 0.2.2' --notes 'Manual ARM64 distribution; ad-hoc signed, not notarized.' build/release/oksana-vpn-macos-arm64.dmg build/release/macos-download.json build/release/macos-appcast.xml
```

Do not use the example until the source tag exists and the actual local DMG passes verification. The local packaging script is authoritative for the actual filename. The signed Sparkle feed uses a separate local Keychain key and a signed appcast; previous manual releases without an appcast remain manual.

## Permanent public download page

Share [Latest downloads](https://github.com/musiermoore/oksana-vpn-client/releases/tag/latest) with users. This is a fixed `latest` tag used solely for a human-readable page with direct versioned installer links, version/size/SHA-256 and signing/manual-install labels. The page has **no uploaded installer or manifest assets**, never moves its tag, and is explicitly not GitHub's special Latest release. `/releases/latest/download/manifest.json` remains the old Android update bridge. The independent update feed remains the verified `update-feed` branch and never reads the catalog.

The publication job refreshes the page once after successfully publishing the selected platforms and updating the eligible feed. If the managed links-only catalog is accidentally set as GitHub Latest, the publisher restores the newest verified Android release without guessing a tag or changing its assets. A manually published/edited `macos-vX.Y.Z` release with a valid local descriptor triggers the same serialized refresh. You can also run **Refresh public download page** from Actions on `main` (or `gh workflow run refresh-download-catalog.yml --ref main`); it does not build or upload any installer, change versioned release assets or tags, change the feed, or promote itself to Latest. It rejects a downgrade or changed same-version bytes instead of dropping a previous valid platform.

## Exact-version download pages

Each published plain Android `vX.Y.Z` release doubles as the page for that exact source version. Catalog refresh adds an idempotent managed table linking verified Android, Windows and macOS installers **with that same version** (when published). It retains original release notes and all installer/manifest assets; Windows/macOS files remain in their own platform releases. If the platforms ship different versions, the common `latest` page shows the newest of each platform, while an exact-version page omits unavailable matching platforms. The Android legacy Latest pointer and Android manifest bytes are verified unchanged. Do not create empty placeholder plain tags, copy installers across releases, or move published tags.

The desktop manual discovery UI reads the existing public catalog's verified JSON block through the fixed official GitHub release API. This does not add unsigned Windows or ad-hoc macOS to the Authenticode/Android automatic update feed. Windows clients with a verified Ed25519 descriptor may use the normal in-app handoff; otherwise the Windows catalog path is manual. Sparkle has its own signed macOS feed; the catalog fallback opens a DMG for manual installation. See [app updates](app-updates.md).

## Sparkle publication from the Mac

For Sparkle-enabled builds, the DMG packaging script now runs `prepare-macos-download.sh`, which validates the package, writes `macos-download.json` and signs `macos-appcast.xml` using the owner’s separate Sparkle Keychain account `ru.oksana1984.oksanaVpnDesktop.sparkle`. Tools and framework are pinned to 2.11.1. Keep this private key in the Mac Keychain; never export or upload it to GitHub. The open key is pinned in Info.plist. On a Mac without the matching key, do not create a replacement key for an existing release; use the signing Mac. Upload all three files to the exact new `macos-vX.Y.Z` release, explicitly not GitHub Latest. Catalog refresh validates the signed appcast against the pinned key, exact release URL/version/build/size/SHA-256, rejects downgrade/same-version changes and advances only `update-feed/macos-appcast.xml`. Android's legacy manifest and the Android/Windows update feed stay untouched. If a macOS release has no signed appcast, it stays manual-only.
