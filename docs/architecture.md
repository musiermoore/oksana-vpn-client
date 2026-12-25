# Архитектура Flutter VPN-клиента

## Проекты и границы

- `../oksana-vpn-ui` — работающий Vue 3 SPA для Web и Telegram Mini App, дизайн-референс и источник API-контрактов.
- `oksana-vpn-client/app` — общий Flutter-клиент для Android 8+, Windows x64 и macOS ARM64. `lib/` содержит модели, сервисы, экраны и виджеты, а `android/`, `windows/` и `macos/` — нативные реализации. Нет отдельного вложенного Flutter-проекта, заглушек Linux/iOS/Windows ARM64 или Rust-службы.
- API, административная панель и боты — отдельные проекты; изменение клиента не означает изменение backend.

## Экраны и дизайн

Общий экран входа поддерживает Telegram (проверяемый callback), логин/пароль и гостевой режим Free. После входа доступны три страницы: VPN (выбор конфигурации, Proxy/TUN, подключение и диагностика), «Подписки» (источники, обновление, импорт) и «Профиль» (аккаунт и метаданные подписки). Настройки доступны из общего заголовка; видимые функции определяются возможностями runtime.

`app/lib/app_theme.dart` — источник фактической темы:

- Primary `#7956FF` (в тёмной теме `#A18AFF`), pressed `#613DEB`.
- Light background `#F7F6FC`, surface `#FFFFFF`, text `#121826`, secondary `#667085`, border `#E9E7F1`.
- Dark background `#0C1222`, surface `#11192D`, text `#F2F5FB`, secondary `#A9B5C9`, border `#22304A`.
- Material 3, закруглённые карточки, адаптивная раскладка; активный статус подписки, срок и иконка выделяются зелёным в обеих темах. Карточка достаточности средств на следующее продление не отображается; баланс, скидка, лимиты и расход трафика сохраняются. Диалоги выхода без сохранения изменений маршрутизации имеют одинаковые кнопки «Остаться» и «Выйти».

Profile flag emoji use the shared platform-independent vector painter for supported country codes, including Kazakhstan (`🇰🇿`); unsupported region codes retain the generic flag fallback.

## Subscription API and state

Main endpoint: `https://connect.oksana1984.ru/app?token=<UUID>` (build-time `SUBSCRIPTION_ENDPOINT`); Oksana account API: `https://api.oksana1984.ru/api/v1` (`AUTH_API_BASE_URL`). The built-in Free source is `https://connect.oksana1984.ru/free`; it always exists, updates automatically and cannot be removed or replaced. Guest mode chooses Free explicitly even offline. Do not select another source when Free is unavailable.

Main returns Xray JSON profiles with fields such as `remarks`, `inbounds`, `outbounds`, `routing`, and `dns`. Local proxy inbounds normally listen at loopback ports 10808 (SOCKS), 10809 (HTTP). Runtime-specific transformations preserve unrelated routing, balancer and outbound settings. Third-party HTTPS subscriptions as well as local VLESS/VMess/Trojan links, JSON and key lists can coexist with Main and Free. Local imports from pasted text, clipboard, file and QR image are processed locally.

Subscription and routing-resource HTTP requests identify the installed app as `OksanaVPN-Client/<major.minor.patch>` (e.g. `OksanaVPN-Client/0.2.3`). Version comes from Android package metadata or the Flutter manifest bundled with the running release; if metadata is unavailable the product name is sent alone. This is a product/version string only, not a persistent device identifier. No token, account, device ID, or subscription slug is encoded in it; the server knows the requested subscription from its route.

Subscription response metadata uses `profile-title` (UTF-8 in `base64:<value>` for non-ASCII text), `profile-update-interval` (hours, 1–168), `profile-web-page-url` (website), `bot-url` (`telegram-url` / `profile-telegram-url` are aliases), `announce-url` (channel), `support-url`, `subscription-userinfo` (`upload`, `download`, `total` in bytes; `expire` Unix epoch seconds), `x-subscription-devices-limit`, and `x-subscription-devices-used`. External titles are provider-defined; Main and Free retain their fixed user-facing names. URL actions validate HTTP(S) links and open them only when tapped. Other custom headers have no automatic UI or tracking behavior in the client.

UUID and URLs containing credentials are sensitive. Platform secure storage holds authentication, settings and a bounded last-good cache scoped to the exact source identity. The cache accepts nonempty validated results and is used only after eligible transient network failures, never to extend an expired/denied subscription. No raw profiles, credentials or URLs in diagnostic reports. Confirm backend logging/retention with its owner; this repository neither verifies nor changes backend logging policy.

### While connected

The shared controller serializes refresh, subscription changes, runtime transitions and recovery. Periodic and manual refresh preserve the actual running configuration; new profile data is used on the next explicit connection/reconnection. Selecting another non-expired source with usable profiles explicitly disconnects and reconnects using that source, never silently falls back to another source. Unrelated source removal leaves the connection alone. Removing an imported source that owns the current connection (or whose ownership cannot be established after Android UI recreation) requires confirmation and confirmed disconnection before deletion. Failed disconnect leaves the source intact. Free is not removable; Main logout is a separate action.

On Android a recreated UI can observe a live native session before it knows the original source/profile. It shows a background connection rather than falsely assigning it to the currently selected profile and allows explicit disconnect.

## Runtime boundary

UI depends on the typed `VpnRuntime` contract and portable profile/session models. The runtime reports confirmed native status, not merely UI intent. Proxy mode exposes loopback SOCKS/HTTP listeners (with optional SOCKS authentication); it does not automatically change system proxy settings. TUN targets the device route. Optional auto-select, reconnect and failover are limited to the explicit current connection intent and current source. Native stop/revoke, logout and failed consent suppress unintended reconnection. There is no automatic new connection at application launch.

Routing templates match domains, IP, ports, networks, protocols and supported process/package conditions; combined imported conditions retain AND semantics. DNS interception and resolver rules precede traffic rules; application-specific rules precede general template rules, then profile rules. Template DNS takes precedence over global TUN DNS. Feature availability is platform-dependent:
- **Android:** «Маршрутизация → Прокси по приложениям» stores `perAppProxyMode` and `perAppProxyApps` independently of templates. ВЫКЛ adds no extra OS app filter; ВКЛ passes only selected apps into the VPN; Обход excludes selected apps from the VPN. The selected list survives mode changes; former exclusions migrate to Обход. If combined with pure app templates, the OS's single allowlist/denylist preserves both filters; an empty effective allowlist is rejected before connecting. Mixed UID-based rules require Android 11+, and mixed FakeDNS has limitations. OS lockdown can prevent bypass traffic from connecting directly.
- Android app catalog: read-only package IDs, search, lazy bounded native PNG icons, multiple checkboxes and transparent selected-only filter; accessible mode help explains lockdown.
- **Windows:** `WindowsApplicationProxyScreen` offers three global TUN modes: all VPN (`off`), only selected EXEs through VPN (`on`), and selected EXEs bypass (`bypass`). `WindowsAppProxySettings` preserves absolute EXE paths and the mode independently from routing templates and Android package selections; the nullable `windowsAppProxy` field keeps the old configuration policy until the first explicit save. The catalog reads current-session process image paths and local Start Menu shortcuts via native Win32, with lazy PNG icon extraction; search, checkbox selection and multiple-file picker all edit one list. The transparent selected-only filter shares the app checkbox alignment; the three mode titles have accessible descriptions without persistent explanatory rows. Windows and Android per-app editors compare the final mode and set of normalized app identifiers with the original on exit; order, search/filter changes and undone edits do not count as modifications. No application is launched, no path is logged. `WindowsAppProxyConfiguration` places DNS and block rules first, then one selected-process rule (when applicable) and the TUN-only TCP/UDP catch-all. The profile's valid VPN default/balancer is retained when it cannot select a direct outbound. Ordinary profile/template traffic rules for the TUN are overridden by the explicit global mode; internal non-TUN routing remains. Process matching uses the core's case-sensitive exact absolute path, not Android OS exclusion. Protected/unidentified processes and changed executable paths may miss matching: on-mode default is direct, bypass/all default VPN; validate actual traffic before relying on it. Empty VPN-only lists and selective FakeDNS are rejected. The catalog cannot guarantee every installed app is discoverable; use the EXE picker.
- **macOS:** process matching remains disabled in this client; no equivalent OS package filter. Before enabling per-app TUN on macOS, validate Darwin process detection and native application catalog with the installed Xray on Apple Silicon. TUN routing uses Xray's native utun.

## Native runtimes and lifecycle

- **Windows x64:** bundled Xray/Wintun, a fixed-operation elevated companion with narrow named-pipe operations `start`, `stop`, `status`, normal UAC consent. Closing a window hides it to the system tray (minimize fallback); one instance per session/user, second launch restores the existing window. Persist normal window size and maximized state in the user's registry and clamp on restore. Explicit Quit is separate from hide/minimize and is gated by confirmed disconnected state; updater has its own verified handoff. Active WFP filters are not a crash-safe system-wide Kill Switch.
- **macOS ARM64:** bundled Xray native `utun` and a root LaunchDaemon; normal administrator authorization for helper installation/update. UID-checked Unix socket accepts only fixed operations `start`, `stop`, `status`. Root-only runtime files; snapshot/restore system DNS and wait for a live Xray process and a new `utun` before reporting running. One instance, reopening raises its existing window, stored frame is restored/clamped. Window close hides the UI to the menu bar and does not stop the VPN. Explicit Quit requires a confirmed disconnected state. See [macOS TUN](macos-tunnel.md).
- **Android:** embedded libXray through a started foreground `VpnService`, socket protection, native configuration in memory. Android Quick Settings short tap can start a prepared request in the native foreground service without Activity when permission and expiry permit, or stop directly. Preparation is bounded to one in-memory selected request, at most 12 hours or subscription expiry, invalidated on source/settings/auth changes and revoke. A matching opaque process-local ID on runtime readiness identifies the tile session while the UI still knows it; otherwise it is unidentified. Long press opens the app through the standard QS_TILE_PREFERENCES intent. Activity closure/back at root/task removal does not send a stop command. Native service remains active under ordinary task closure, and the recreated UI reattaches to the runtime state. Explicit disconnect, notification/tile stop, OS revoke, force-stop and OS/OEM process termination are distinct; no raw credentials persisted or automatic reconnect from disk. Android's system Always-on VPN with lockdown is the supported Kill Switch.

See [System quick actions](system-quick-actions.md) and [Kill Switch](kill-switch.md) for limitations and device checks.

## Version and diagnostics

Settings → «О приложении» → «Версия ядра Xray» reads actual core metadata through `XrayCoreVersionService`: Android's verified libXray API, Windows's bundled `xray.exe version`, macOS's bundled core (the configured Proxy override/Homebrew fallback where applicable) in Proxy mode; in TUN mode, the regular installed Xray file in the fixed system helper directory, or unavailable if missing/unreadable. These are installed binary metadata, not proof of the identity of a running process. Reads are bounded by timeout and sanitized; failures report unavailable, not guessed versions. Reading metadata does not start/stop/change the VPN. The application version remains distinct from the version of the core.

Diagnostics are bounded and redacted. Do not log raw Xray output, profiles, credentials, addresses, identifiers or traffic.

## Build and verification

Follow [Development](development.md) for native build prerequisites, commands and targeted tests. Separate Windows x64/Android builds and local macOS ARM64 packaging follow [independent releases](independent-platform-releases.md). A successful build, native compile or synthetic/widget test is not a real-device acceptance result. End-to-end routing, DNS/leaks, sleep/wake, native UI/background lifetime and signed upgrades must be confirmed on each target platform. Do not claim real hardware coverage from fixture tests.

References: [Xray-core TUN](https://github.com/XTLS/Xray-core/blob/main/proxy/tun/README.md), [Apple LaunchDaemons](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html), [Flutter platform channels](https://docs.flutter.dev/platform-integration/platform-channels).

### Shared header and connection-check consent

The shared header stays outside tab scrolling within the safe area. The Home scroll viewport is clipped below the header, with space reserved above the power control to keep its active halo visible. The update reminder uses the selected-configuration card styling and can be dismissed independently of connection state.

BrandLogo and BrandWordmark use the unchanged transparent PNG artwork, cached at twice the physical display size after premultiplied-alpha area averaging off the UI isolate. The wordmark retains its dark-theme primary tint and fixed aspect ratio. The IP/country confirmation uses two equally sized filled actions; cancellation still returns false and never initiates the HTTPS check. Widget tests use synthetic runtimes and cover both themes and representative DPI values; native display and live networking remain separate checks.

### Saved versus active connection preferences

VpnHomeScreen captures a session-only snapshot of VPN mode, routing, DNS, local SOCKS authentication, automatic connection policy and ping preferences at explicit connection intent. Save updates secure settings only; the current runtime and its recovery/probe paths keep the snapshot. An explicit stop and start or explicit server/source switch adopts saved preferences; theme applies immediately. A pending-settings warning clears if preferences match again or a new connection starts. An unidentified native background connection cannot prove the active proxy mode and requires reconnect before the IP inspection. No session credentials/configuration are additionally persisted.
