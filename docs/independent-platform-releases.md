# Independent platform releases

One source repository, one semantic version (`app/pubspec.yaml`), independently published platform installers and one common GitHub release page. The internal build number is calculated by `scripts/release_version.py`; e.g. `0.2.3` → `2004`.

| Tag | Contents | GitHub Latest |
| --- | --- | --- |
| `android-vX.Y.Z` | Release-signed universal APK and platform manifest | No |
| `windows-vX.Y.Z` | x64 installer and verification metadata | No |
| `macos-vX.Y.Z` | ARM64 DMG, local descriptor and signed Sparkle appcast | No |
| `vX.Y.Z` | Common page linking the verified platform installers; no uploaded assets | Yes, for the highest published version |

Share [Latest downloads](https://github.com/musiermoore/oksana-vpn-client/releases/latest). The common Latest page always lists the newest available installer for each platform, even if versions differ. For example, Android `1.2.3`, Windows `1.2.4`, and macOS `1.2.2` appear on `v1.2.4`; its exact-version section identifies the installers belonging to `1.2.4`. Older common pages list only their own version. No static `latest` tag, Android-only Latest, or legacy seed/redirect logic is necessary. Past beta releases and tags are not rewritten; users of older clients may need to install the new version manually once.

## Build and publish

Release workflows are restricted to the repository owner and authorized collaborators with GitHub write access. The owner manages `OKSANA_RELEASE_ACTOR_IDS` (JSON array of numeric GitHub user IDs encoded as strings). An empty list means owner only. Protect write access and signing secrets.

1. Bump and commit `app/pubspec.yaml`; push the reviewed source on `main`.
2. In GitHub Actions open **Build and release Oksana VPN** → **Run workflow** on `main`.
3. Choose `platform=all` (default: Android and Windows run in parallel), `android`, or `windows`. macOS is built locally.
4. `version` is optional and must match the committed pubspec (`x.y.z` or `vX.Y.Z`). `windows_mode=unsigned-manual` (default) signs the exact installer descriptor with the application Ed25519 key; it does not have an Authenticode certificate. Select `signed` only with configured SignPath/PFX and signer pins. No fallback on signing failure.
5. `publish=true` (default) reserves source tags, verifies builders, publishes platform releases, updates feeds and refreshes the common page. Uncheck publish for build-only artifacts.

```sh
gh workflow run build-client-update.yml --ref main -f platform=all -f publish=true
# Or separately, from the same committed source version:
gh workflow run build-client-update.yml --ref main -f platform=android -f publish=true
# gh workflow run build-client-update.yml --ref main -f platform=windows -f publish=true
# Tag-triggered publication, from the exact reviewed main-history commit:
# git tag android-vX.Y.Z && git push origin refs/tags/android-vX.Y.Z
# git tag windows-vX.Y.Z && git push origin refs/tags/windows-vX.Y.Z
```

All platform tags sharing a version and the common tag must point to the exact same main-history source commit. If source changes, use a new version. The common `vX.Y.Z` tag never triggers builds. The standard token reserves lightweight platform and common tags **before** lengthy builds to avoid workflow permission failures if main advances. Platform releases stay draft until their asset names, sizes and digests match the verified artifacts. With all selected both hosted builds must succeed. Publication is serialized; each platform release is explicitly not Latest. The common page is created or refreshed only after successful platform publication. The release page contains links only; installers are not duplicated. SHA-256 and signing labels are shown.

If a build fails, reserved tags are not releases. Rerun failed jobs on the same SHA; if publication fails, rerun only the publisher using its original verified artifacts. Never move a tag, overwrite a partially uploaded draft, downgrade a platform, or replace a same-version asset. If the standard token cannot create a missing tag for an older SHA after workflow changes, have a trusted maintainer create that exact tag, not a tag for current main. Common page refresh never edits unrelated historical releases that have their own assets.

### Android artifact policy

All GitHub builds and releases publish a single signed universal APK, containing ARM64, ARMv7 and x86_64. Separate ARM64 APKs may be built for local testing only; no separate ABI APKs or ABI-specific feed entries are uploaded. Keep the canonical version/build, stable configured certificate, v2 signature, package name, minSdk 26, exact universal ABI/native-library set, 16 KiB alignment, geodata, all notices and licenses. JNI libraries remain uncompressed by default.

## Update discovery

- Android and Authenticode-signed Windows: the official fixed HTTPS feed `https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/platforms.json`. The feed starts empty and merges validated platform entries forward-only; APK URLs use `android-vX.Y.Z`, Windows URLs `windows-vX.Y.Z`. Each eligible platform release includes its own `manifest.json`. Only the exact official repository/feed can reference platform release CDN assets, with narrow HTTPS redirects. Other platforms' feed entries remain intact.
- Windows without Authenticode: the common Latest page offers the newest Windows version. The independent `windows-update.json` descriptor is signed with the app-level pinned Ed25519 key and binds the exact update metadata and installer bytes. The manual download is labelled unsigned (Windows warnings still apply). A signed Windows release offered to an unpinned build remains manual until a verified publisher pin is established.
- macOS uses the separately signed `update-feed/macos-appcast.xml` with Sparkle; the common page also lists the verified DMG for manual installation and version discovery.

Desktop manual discovery reads the managed catalog on `https://api.github.com/repos/musiermoore/oksana-vpn-client/releases/latest`. The common tag must match the highest semantic version in that catalog, and each installer link must point to its exact platform tag. It is not installer trust; signature/hash and native handoff checks remain mandatory. See [app updates](app-updates.md).

Publishing a new feed entry is one normal forward-only Git commit; no force pushes or mutable release asset replacement. A common page refresh rejects a downgrade or changed same-version bytes. A new release on a different platform may advance the common Latest without changing another platform's actual version.

## macOS (local only)

There is no hosted macOS CI job. On the Apple Silicon signing Mac, check out the exact committed source matching the common version/tag and build:

```sh
OKSANA_UPDATE_MANIFEST_URL='' OKSANA_BUILD_UPDATE_DMG=1 bash scripts/build-macos.sh
# An already-built Release app can be repackaged:
# bash scripts/build-macos.sh --package-only
```

The package script validates the DMG and generates `build/release/oksana-vpn-macos-arm64.dmg`, `macos-download.json` and `macos-appcast.xml`; the latter is signed with Sparkle 2.11.1 using the Keychain account `ru.oksana1984.oksanaVpnDesktop.sparkle`. Keep the private key in that Mac's Keychain; never export or upload it to GitHub. Do not generate a replacement for an existing pin. The app is ad-hoc signed, not notarized. The normal system checks remain enabled.

Create/push matching `macos-vX.Y.Z` and `vX.Y.Z` source tags if they do not already exist. Check any existing common tag points to the exact local source. Attach the three files to the Mac release only, **not Latest**, and ensure its source tag and full built version match. For example, after review and publication approval:

```sh
version=$(python3 scripts/release_version.py name)
# git tag "macos-v$version" && git push origin "refs/tags/macos-v$version"
# If the common tag is not reserved yet:
# git tag "v$version" && git push origin "refs/tags/v$version"
# gh release create "macos-v$version" --verify-tag --latest=false --title "Oksana VPN macOS $version" --notes 'ARM64; ad-hoc signed, not notarized.' build/release/oksana-vpn-macos-arm64.dmg build/release/macos-download.json build/release/macos-appcast.xml
```

Publishing or editing that release invokes the serialized **Refresh public download page** workflow. It verifies the local descriptor against GitHub asset size/hash, verifies the Sparkle appcast's pinned signature and exact artifact URL/version/build, advances the separate macOS appcast only forward, and creates or updates the common version pages. The Android/Windows feed is untouched. You can manually run the same workflow on `main`:

```sh
gh workflow run refresh-download-catalog.yml --ref main
```

This never copies an installer or moves an existing tag. Hosted Android/Windows builds call the same refresh automatically. New common pages must reference checked main-history source; if the common tag was not reserved and GitHub refuses to create it, create the exact common source tag and rerun the refresh.
