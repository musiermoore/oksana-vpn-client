# macOS TUN runtime

The macOS implementation targets Apple Silicon (ARM64). It runs the bundled Xray binary as a root LaunchDaemon so the user does not need to enter a password for every VPN session. It does not use Apple's Network Extension and does not require the paid Developer Program or Network Extension entitlements.

## Build prerequisites

- Apple Silicon Mac, Flutter, Xcode, and Xray-core installed with Homebrew (`brew install xray`).
- Xray's `geoip.dat` and `geosite.dat` assets, which the Xcode build phase copies into the app.

The `Package VPN helper` build phase compiles `app/macos/PrivilegedHelper/main.swift` for ARM64 and bundles the helper, Xray, geodata, installer, and LaunchDaemon plist in the app's Resources. For a non-default Xray installation, set `XRAY_EXECUTABLE` and `XRAY_ASSET_DIR` in the build environment.

## First use

An ad-hoc private build is not notarized. The recipient should verify its provenance and integrity, then review macOS security prompts explicitly for that trusted file. Do not automatically remove quarantine or bypass Gatekeeper. Public distribution requires properly signed/notarized artifacts.

When the user first turns on TUN, the app opens one standard macOS administrator authorization prompt. After approval, the bundled installer:

1. Copies the helper, Xray, and geodata to `/Library/Application Support/OksanaVPN` with root ownership.
2. Installs the root-owned plist at `/Library/LaunchDaemons/com.oksana1984.oksanaVpnDesktop.daemon.plist`.
3. Registers and starts the LaunchDaemon through `launchctl`.

Later connect/disconnect actions use a Unix socket at `/var/run/com.oksana1984.oksanaVpnDesktop.sock`. The socket is mode `0600`, owned by the installing user, and the daemon checks the peer UID. The IPC supports only `start`, `stop`, and `status`; app requests cannot choose a binary path or arbitrary command.

## Routes and DNS

The app replaces profile inbounds with Xray's `tun` inbound and enables full IPv4/IPv6 `autoSystemRoutingTable` routes plus `autoOutboundsInterface: auto` so Xray's own server connection stays on the physical interface. The helper runs as root because Xray needs permission to create `utun` and manage routes.

Xray does not apply its `dns` field to macOS system DNS. The helper snapshots DNS settings per network service with `networksetup`, sets the effective resolver's IP address, and restores the previous settings when Xray stops or the daemon starts after a reboot. Settings offers a global DNS provider for TUN; DNS set by the active routing template takes precedence. DoH hostnames are bootstrapped through the `dns.hosts` map. The effective configuration must expose an IP resolver directly or through that map; the runtime does not silently substitute a public resolver. The DNS snapshot and temporary Xray config are kept under the root-only runtime directory.

The helper waits for Xray to create a new `utun` interface before it reports the tunnel as running. Xray owns route creation and removal. On stop or Xray termination, the helper restores DNS and removes the temporary config.

## Known limits

- This implementation directly changes macOS routes and DNS. Apple's Network Extension is the normal system VPN API; direct route management is a deliberate private-distribution trade-off.
- Runtime readiness checks verify that Xray remains alive and creates a new `utun` interface. They do not prove that every route is correct or that no traffic leaks.
- A live smoke test is still required for end-to-end traffic, DNS behavior, sleep/wake, app termination, helper restart, and recovery after forced Xray termination. The LaunchDaemon and route cleanup behavior must be confirmed on the actual target Mac.
- Closing the window hides the client to the menu bar; the single UI instance and native VPN remain active. Reopening raises the existing window; its normal frame is restored on a new launch. The app gates normal explicit Quit on confirmed disconnection after opening the VPN screen. If the UI is forcibly terminated, the LaunchDaemon/tunnel may outlive it. Disconnect through Oksana before Quit and test the behavior on a real Mac.
- The macOS helper targets ARM64 only. Windows x64 and Android use separate native runtimes; Linux is not supported.

Reference: [Xray-core TUN inbound documentation](https://github.com/XTLS/Xray-core/blob/main/proxy/tun/README.md).
