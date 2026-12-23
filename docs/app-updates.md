# Oksana VPN application updates (private distribution)

The client checks an owner-controlled release manifest at launch and when it resumes (at most once every 12 hours per running app), and exposes a manual check under Settings. It never downloads/installs an update without the user's confirmation. Debug clients do not make background checks. The release host is a **build-time** `OKSANA_UPDATE_MANIFEST_URL` Dart define; without it the checker is inactive and manual checks explain that the feed is not configured. The official GitHub release workflow embeds `https://github.com/musiermoore/oksana-vpn-client/releases/latest/download/manifest.json`. While the repo/releases are private, unauthenticated updates cannot fetch them; no GitHub token is embedded. Do not reuse the subscription endpoint or accept a feed from a subscription.

## Release host contract

Host a small JSON document and finalized artifacts on one exact HTTPS origin (hostname and port). Ordinary feeds reject redirects and foreign-origin download links. GitHub Releases alone permits a bounded HTTPS redirect from the configured repository’s release asset to the same asset at a tag, then to the exact GitHub release-asset CDN hosts (`release-assets.githubusercontent.com` or `objects.githubusercontent.com`); no arbitrary redirects, credentials or cookies. GitHub manifest asset URLs must name the same repository and exact immutable full version tag. Serve artifacts with identity encoding; upload/verify all final files in a draft release before setting it latest. Use a dedicated controlled host, normal TLS validation and restricted publishing permissions. The APK additionally must have the same application ID, current signing certificate(s), and the manifest's version/build; Windows installer must have a valid Authenticode signature with the build-pinned signing certificate AND signed product identity, x64 installer description/original filename, and exact full semantic version/build matching the manifest. macOS opens the verified disk image with normal OS quarantine; it does not replace the app automatically or bypass Gatekeeper. The manifest is trusted over HTTPS, supplemented by per-platform verification; SHA-256 alone is not protection against a compromised publisher/host.

Example manifest (placeholders, not a live feed):

```json
{
  "schema": 1,
  "releases": [
    {"platform": "android", "arch": "universal", "version": "0.2.0", "build": 2001,
     "format": "apk", "url": "oksana-vpn-android.apk", "size": 123,
     "sha256": "<64 hex digits of the FINAL signed APK>", "notes": "Обновление клиента"},
    {"platform": "windows", "arch": "x64", "version": "0.2.0", "build": 2001,
     "format": "installer-exe", "url": "oksana-vpn-windows-x64-setup.exe", "size": 123,
     "sha256": "<64 hex digits of the FINAL signed installer>"}
  ]
}
```

Android supports `universal` or matching `arm64-v8a`, `armeabi-v7a`, `x86_64`; Windows `x64`; macOS `arm64` with `format: dmg`. A version must strictly increase; Android's version code must increase independently. Increment `version: x.y.z` in `pubspec.yaml` for every distribution; the CI and packaging scripts derive `build = major*1,000,000 + minor*1,000 + patch + 1` from components 0–999 (1–1,000,000,000, below Android’s versionCode limit). `0.2.0` maps to build 2001, above the old build 1. Windows fixed binary PE version stores semantic components and 0 as the fourth field, with exact full derived version in signed installer textual metadata. Flutter build flags and macOS plist use the derived number; do not override it manually. For each platform generate metadata **after** signing. `scripts/generate-update-manifest.py` computes exact size and SHA-256 and can accept multiple repeated `--asset PLATFORM ARCH FORMAT FILE URL` arguments (relative URLs resolve against ordinary manifests; GitHub releases require version-pinned URLs). Never hand-write hashes or sign/change an artifact after generating metadata.

## Android (priority)

Current debug APKs use a local/debug signer and cannot be upgraded in place by a new production signer. A debug install may need manual removal and reinstallation once when switching distribution keys. That can remove local app data; never do it silently. Create one stable private distribution keystore and retain it securely; future APKs must use that same signer. This updater intentionally targets sideloaded APKs, not Play Store distribution: use the Play Store's update mechanism instead for Google Play variants and remove `REQUEST_INSTALL_PACKAGES` from that variant if needed.

Set `OKSANA_ANDROID_KEYSTORE` (absolute file path), `OKSANA_ANDROID_KEYSTORE_PASSWORD`, `OKSANA_ANDROID_KEY_ALIAS`, `OKSANA_ANDROID_KEY_PASSWORD` outside Git. Build:

```sh
flutter build apk --release --build-name="$(python3 scripts/release_version.py name)" --build-number="$(python3 scripts/release_version.py build)" --dart-define="OKSANA_UPDATE_MANIFEST_URL=$UPDATE_MANIFEST_URL"
```

Run `apksigner verify` on the generated APK, check the installed signing identity matches, then generate metadata. Android prompts for trusted-source permission if disabled and subsequently uses the OS package installation screen. No silent install. Verify on a device with an earlier release-signed installation; signature mismatch is rejected and leaves the existing app intact.

## Windows (priority)

The previous ZIP is a portable bundle, not an installer. `scripts/build-windows.ps1 -Installer` uses Inno Setup 6 to create a per-user installable `.exe` (the existing ZIP remains available for manual installs). To enable updates, set `OKSANA_UPDATE_MANIFEST_URL` and `OKSANA_UPDATE_WINDOWS_SIGNER_SHA256` to the URL and SHA-256 of the DER-encoded publisher certificate (not the conventional SHA-1 thumbprint; use `[BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($certificate.RawData)).Replace('-', '')`). Sign the resulting installer with that certificate and verify its Authenticode signature. The client refuses to launch an unsigned/untrusted installer, one whose publisher certificate does not match its pin, or one with incorrect signed PE identity/full version resources. This also rejects older or unrelated installers signed with the same certificate. Inno writes these resources from the exact bundled pubspec version. For certificate rotation, distribute a build signed with the still-trusted old certificate and containing both independently verified old/new pins before changing certificate; if that is impossible, require a manual trusted install. Never take trust pins from the manifest. A portable user can switch to the installer once; it creates a per-user install and preserves existing Flutter/secure-storage user settings rather than deleting them. Updates from an installed copy use the same Inno AppId and location.

The runtime gate blocks installation while VPN is active or transitioning and rechecks immediately before handoff. On Windows 10/11, disconnect VPN before accepting installation. A current per-user Inno installation registered at the running executable's exact location supports one-click in-app upgrade: verified setup is downloaded internally, the app requests normal quit, and a detached coordinator waits for the old process and VPN helper to exit naturally. It rechecks the signed package/hash and install registration, runs Inno in visible progress-only `/SILENT` mode with no forced process closing or OS restart, checks the exit code and installed application's complete PE version, then restarts it. Inno reuses the previous app directory and does not uninstall or delete Flutter's user data. If a staged upgrade fails before installation, the unchanged old app can be reopened; if installation fails or the new version is unverified, the coordinator leaves the verified package for manual retry and shows a native error rather than declaring success. A pending Windows reboot is reported, not triggered. A portable copy or unknown registration uses the ordinary interactive installer for the first installation. Test real upgrade from an older signed Windows install on a dedicated machine, including shutdown, helper absence, failure/recovery, restart and settings retention. Do not publish unverified installers.

## GitHub Actions and publication

`Build and release Oksana VPN` (`.github/workflows/build-client-update.yml`) runs two independent release builders in parallel, exactly:

| Platform | Artifact | Architecture |
| --- | --- | --- |
| Android | `oksana-vpn-android.apk` | Universal: ARM64, ARM32, x86_64 |
| Windows | `oksana-vpn-windows-x64-setup.exe` | x64 |

A final job verifies both platform artifacts exist and creates one `manifest.json` from eligible trusted update assets. It records versioned GitHub download URLs (`.../releases/download/v0.2.0/...`) and uploads a consolidated CI artifact. Manual workflow dispatch defaults to **build-only**; no release or tag is created unless `publish=true` is explicitly selected. A pushed matching tag also requests publication. Both paths are restricted to the official repository and the `main` history. Releases are assembled as drafts and made latest only after upload completion; existing releases are never replaced. The old debug/portable build workflows remain manual developer tools, not tag-triggered release pipelines.

Set GitHub repository **secrets** (never commit these):

- Android: `OKSANA_ANDROID_KEYSTORE_BASE64`, `OKSANA_ANDROID_KEYSTORE_PASSWORD`, `OKSANA_ANDROID_KEY_ALIAS`, `OKSANA_ANDROID_KEY_PASSWORD`. Required repo variable `OKSANA_ANDROID_SIGNER_SHA256` pins the stable APK signer in CI.
- Windows: default provider is SignPath Foundation after eligibility/approval and configuration; see [SignPath setup](signpath-windows.md). `OKSANA_UPDATE_WINDOWS_SIGNER_SHA256` is always required (owner-verified leaf DER SHA-256, or comma-separated old/new pins). Alternative `OKSANA_WINDOWS_SIGNING_PROVIDER=pfx` uses `OKSANA_WINDOWS_SIGNER_PFX_BASE64`, `OKSANA_WINDOWS_SIGNER_PFX_PASSWORD` and `OKSANA_WINDOWS_TIMESTAMP_URL`. A valid signed Windows installer is mandatory before adding Windows to the manifest. The owner may explicitly set `OKSANA_WINDOWS_UNSIGNED_MANUAL_TAG` to the exact stable version tag (for example `v0.2.1`) to include an unsigned Windows installer for **manual installation only** in the same two-platform release. Its filename contains `UNSIGNED-bootstrap`, its update feed and trusted publisher pins are not embedded, and it is excluded from the update manifest. This version-scoped option never activates because signing failed. A later version defaults to the signed path; users of the unsigned Windows build must manually install the first trusted signed release once to enable in-app updates.
- macOS: excluded from CI and GitHub release assets because hosted ARM64 runners are scarce. Local ARM64 builds and source remain supported; developer signing/notarization is not configured. See local build below.

Build-only smoke test from the GitHub Actions UI: select the workflow; branch `main`; leave publish unchecked. Download CI artifact `oksana-client-release`. After prerequisites are configured and both native packages have been checked, increment `version: x.y.z` in pubspec, commit, and choose **one** publication route. Example commands (for the release owner to run deliberately):

```sh
# Option A: run workflow from main and approve publication
# gh workflow run build-client-update.yml --ref main -f publish=true
# Option B: after pushing the release commit to main, push its exact version tag
# git tag 'v0.2.0'
# git push origin 'v0.2.0'
```

A manual publish can create that exact tag at the source commit. A tag must match the plain pubspec semantic version, without a build suffix. If a draft release is left after an interrupted upload, inspect it manually before retrying; the pipeline will refuse to overwrite a release. The repo must eventually be public for anonymous client updates to work. This workflow does not change repository visibility, expose keys, or automatically publish merely on a branch commit.

## macOS (optional)

`OKSANA_BUILD_UPDATE_DMG=1 OKSANA_UPDATE_MANIFEST_URL=... ./scripts/build-macos.sh` generates a DMG using the existing local Flutter/Homebrew Xray toolchain. The client downloads and verifies the DMG, marks the image quarantined, and opens it using `/usr/bin/open`. The user quits the old app and copies the new app into Applications. For public distribution, sign/notarize the final application and DMG using your Apple Developer identity; the current automated ad-hoc build is not equivalent to a notarized release. If re-signing nested helper binaries, regenerate their fingerprint manifest before signing the outer app, and regenerate the release manifest after the final signed/notarized DMG is produced. Updating the VPN helper may still require the usual separate system authorization. Never suppress Gatekeeper or automatically manipulate the installed root helper during an application update.

### Independent build-only platform checks

- macOS ARM64: build locally with `OKSANA_BUILD_UPDATE_DMG=1 ./scripts/build-macos.sh`, optionally run `bash scripts/verify-macos-dmg.sh build/release/oksana-vpn-macos-arm64.dmg "$(python3 scripts/release_version.py name)" "$(python3 scripts/release_version.py build)"`. No CI runner, release asset, or macOS manifest entry is produced.
- GitHub Actions → **Android signed universal APK build** → Run workflow (main): creates a release-signed universal APK artifact only; no release or manifest is published and Windows signing is not invoked. Configure the four Android repository secrets above and the required trusted signer SHA-256 repository variable before running it. The APK embeds the official future update-feed URL but no new feed is published by this job.

For Android, preserve the original distribution signing key if a release APK has already been distributed; a different key cannot update it. If this is the first production release, the owner can generate a dedicated RSA signing keystore privately using Android Studio (Build → Generate Signed Bundle/APK → APK → Create new), store a secure offline backup, and use that same keystore for subsequent releases. Do not copy debug keys, put keys/passwords into source control, paste them in chat, or use command-line password arguments. Convert the keystore bytes to Base64 locally (`base64 < /path/to/distribution.jks | tr -d '\n'` on macOS) and transfer directly into the GitHub Actions repository secret `OKSANA_ANDROID_KEYSTORE_BASE64`; configure the associated three password/alias secrets. Obtain the public certificate fingerprint using `keytool -list -v -keystore /path/to/distribution.jks -alias YOUR_ALIAS` (password requested interactively); copy SHA-256 without colons into repository variable `OKSANA_ANDROID_SIGNER_SHA256`. Never output or share the private file or its passwords.

### CI release graph

The full release workflow validates the exact main/tag commit and plain semantic version once, then runs the platform-independent Flutter updater tests in `prepare`. Android and Windows jobs branch from this gate and run in parallel on separate OS runners, each checking out the same commit, restoring its own OS cache and preparing its required native SDK/toolchain. Platform-specific tests and signed/packaged artifact verification are independent and mandatory. `consolidate` runs only after both succeed and expects exactly two artifacts before generating the manifest (only Android is eligible if explicitly configured Windows manual-only mode applies). `publish` alone has repository-write permission and runs only on a stable semantic tag or the explicit publish choice.

Standalone build-only workflows still run shared tests themselves. Local composite actions centralize the Flutter version and OS-specific cache setup, Android SDK setup, and common Flutter tests. Android APK verification is shared between standalone and stable CI; macOS DMG verification remains a local tool; signing credentials remain in their platform job, never in the common prepare job, caches, or build outputs.
