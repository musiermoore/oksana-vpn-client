import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../models/local_socks_auth_settings.dart';
import '../models/connection_policy.dart';
import '../models/profile_ping_target.dart';
import '../models/vpn_routing_settings.dart';
import '../vpn/vpn_runtime.dart';
import '../services/xray_core_version_service.dart';
import '../widgets/settings_action_card.dart';
import '../widgets/startup_tile.dart';
import '../services/app_startup.dart';
import '../widgets/app_update_checker.dart';
import '../widgets/settings_subpage_app_bar.dart';
import 'application_routing_screen.dart';
import 'settings_page_route.dart';
import 'windows_application_proxy_screen.dart';
import 'appearance_settings_screen.dart';
import 'routing_settings_screen.dart';
import 'ping_settings_screen.dart';
import 'kill_switch_settings_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.vpnMode,
    required this.currentVpnMode,
    this.hasPendingConnectionSettings,
    required this.onVpnModeChanged,
    required this.runtime,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.supportsTun,
    required this.routingSettings,
    required this.currentRoutingSettings,
    required this.onRoutingSettingsChanged,
    required this.globalDnsSettings,
    required this.currentGlobalDnsSettings,
    required this.onGlobalDnsSettingsChanged,
    required this.localSocksAuthSettings,
    required this.currentLocalSocksAuthSettings,
    required this.onLocalSocksAuthSettingsChanged,
    this.onManageSubscriptions,
    this.startup = const AppStartup(),
    this.onOpenProfile,
    this.coreVersionReader,
    this.connectionPolicy = const ConnectionPolicy(),
    this.onConnectionPolicyChanged,
    this.httpPingTarget = defaultHttpPingTarget,
    this.onHttpPingTargetChanged,
  });

  final AppStartup startup;
  final VpnMode vpnMode;
  final VpnMode Function() currentVpnMode;
  final bool Function()? hasPendingConnectionSettings;
  final Future<void> Function(VpnMode) onVpnModeChanged;
  final VpnRuntime runtime;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final bool supportsTun;
  final VpnRoutingSettings routingSettings;
  final VpnRoutingSettings Function() currentRoutingSettings;
  final Future<void> Function(VpnRoutingSettings) onRoutingSettingsChanged;
  final GlobalDnsSettings globalDnsSettings;
  final GlobalDnsSettings Function() currentGlobalDnsSettings;
  final Future<void> Function(GlobalDnsSettings) onGlobalDnsSettingsChanged;
  final LocalSocksAuthSettings localSocksAuthSettings;
  final LocalSocksAuthSettings Function() currentLocalSocksAuthSettings;
  final Future<void> Function(LocalSocksAuthSettings)
      onLocalSocksAuthSettingsChanged;
  final VoidCallback? onManageSubscriptions;
  final VoidCallback? onOpenProfile;
  final Future<String?> Function(VpnMode)? coreVersionReader;
  final ConnectionPolicy connectionPolicy;
  final Future<void> Function(ConnectionPolicy)? onConnectionPolicyChanged;
  final String httpPingTarget;
  final Future<void> Function(String)? onHttpPingTargetChanged;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _platformChannel = MethodChannel('oksanavpn/deep_links');
  static const _repositoryUrl =
      'https://github.com/musiermoore/oksana-vpn-client';
  late final Future<String> _appVersion = _readAppVersion();
  final _coreVersions = <VpnMode, Future<String?>>{};

  Future<String?> _readCoreVersion(VpnMode mode) async {
    try {
      final read =
          widget.coreVersionReader ?? const XrayCoreVersionService().read;
      return XrayCoreVersionService.sanitize(await read(mode));
    } catch (_) {
      return null;
    }
  }

  late VpnMode _vpnMode = widget.runtime.supports(widget.vpnMode)
      ? widget.vpnMode
      : widget.supportsTun
          ? VpnMode.tun
          : VpnMode.proxy;
  late ThemeMode _themeMode = widget.themeMode;
  late VpnRoutingSettings _routingSettings = widget.routingSettings;
  late GlobalDnsSettings _globalDnsSettings = widget.globalDnsSettings;
  late LocalSocksAuthSettings _localSocksAuthSettings =
      widget.localSocksAuthSettings;
  late LocalSocksAuthSettings _savedLocalSocksAuthSettings =
      widget.localSocksAuthSettings;
  late ConnectionPolicy _connectionPolicy = widget.connectionPolicy;
  bool _savingConnectionPolicy = false;
  late String _httpPingTarget = widget.httpPingTarget;
  bool _showSocksPassword = false;
  bool _applying = false;

  Future<String> _readAppVersion() async {
    final manifest = await rootBundle.loadString('pubspec.yaml');
    return RegExp(r'^version:\s*(\S+)', multiLine: true)
            .firstMatch(manifest)
            ?.group(1) ??
        'неизвестна';
  }

  Future<void> _openSystemPage(String method, [String? argument]) async {
    var opened = false;
    try {
      opened =
          await _platformChannel.invokeMethod<bool>(method, argument) ?? false;
    } on PlatformException {
      // The platform could not open the requested page.
    } on MissingPluginException {
      // The platform channel is unavailable.
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть страницу.')),
      );
    }
  }

  bool get _localSocksAuthHasChanges =>
      _localSocksAuthSettings.encode() != _savedLocalSocksAuthSettings.encode();

  Future<void> _selectVpnMode(VpnMode mode) async {
    if (_applying || mode == _vpnMode) return;
    setState(() => _vpnMode = mode);
    await _applyChanges(() => widget.onVpnModeChanged(mode));
  }

  void _selectThemeMode(ThemeMode mode) {
    setState(() => _themeMode = mode);
    widget.onThemeModeChanged(mode);
  }

  Future<void> _openAppearanceSettings() async {
    final mode = await Navigator.of(context).push<ThemeMode>(
      MaterialPageRoute<ThemeMode>(
        builder: (_) => AppearanceSettingsScreen(themeMode: _themeMode),
      ),
    );
    if (mode == null || !mounted || mode == _themeMode) return;
    _selectThemeMode(mode);
  }

  Future<void> _openRoutingSettings() async {
    if (_applying || !widget.supportsTun) return;
    final settings = await Navigator.of(context).push<VpnRoutingSettings>(
      MaterialPageRoute<VpnRoutingSettings>(
        builder: (_) => RoutingSettingsScreen(
          settings: _routingSettings,
          supportsAppRouting: _supportsAppRouting,
        ),
      ),
    );
    if (settings == null || !mounted) return;
    setState(() => _routingSettings = settings);
    await _applyChanges(() => widget.onRoutingSettingsChanged(settings));
  }

  bool get _supportsAppRouting =>
      widget.supportsTun &&
      widget.runtime is VpnPlatformFeatures &&
      (widget.runtime as VpnPlatformFeatures).supportsAppRouting;

  bool get _supportsAppExclusions =>
      widget.supportsTun &&
      widget.runtime is VpnPlatformFeatures &&
      (widget.runtime as VpnPlatformFeatures).supportsAppExclusions;

  String get _appRoutingTitle =>
      _supportsAppExclusions ? 'Роутинг приложения' : 'Прокси по приложениям';

  String get _windowsAppProxySummary {
    final policy = _routingSettings.windowsAppProxy;
    if (policy == null) return 'Выбрать общий режим приложений';
    final count = policy.paths.length;
    return switch (policy.mode) {
      PerAppProxyMode.off => 'Всё через VPN',
      PerAppProxyMode.on => 'Только выбранные: $count',
      PerAppProxyMode.bypass => 'Обход VPN: $count',
    };
  }

  Future<void> _openApplicationRouting({required bool exclusions}) async {
    final settings = await Navigator.of(context).push<VpnRoutingSettings>(
      settingsPageRoute<VpnRoutingSettings>(
        context,
        builder: (_) => !exclusions && !_supportsAppExclusions
            ? WindowsApplicationProxyScreen(
                settings: _routingSettings,
                loadApplications: widget.runtime is VpnApplicationCatalog
                    ? (widget.runtime as VpnApplicationCatalog)
                        .installedApplications
                    : null,
                loadIcon: widget.runtime is WindowsApplicationCatalog
                    ? (widget.runtime as WindowsApplicationCatalog)
                        .applicationIcon
                    : null,
              )
            : ApplicationRoutingScreen(
                settings: _routingSettings,
                exclusions: exclusions,
                title: exclusions ? 'Прокси по приложениям' : _appRoutingTitle,
                loadIcon:
                    exclusions && widget.runtime is AndroidApplicationCatalog
                        ? (widget.runtime as AndroidApplicationCatalog)
                            .applicationIcon
                        : null,
                loadApplications: widget.runtime is VpnApplicationCatalog
                    ? (widget.runtime as VpnApplicationCatalog)
                        .installedApplications
                    : null,
              ),
      ),
    );
    if (settings == null || !mounted) return;
    setState(() => _routingSettings = settings);
    await _applyChanges(() => widget.onRoutingSettingsChanged(settings));
  }

  Future<void> _setConnectionPolicy(ConnectionPolicy value) async {
    final callback = widget.onConnectionPolicyChanged;
    if (callback == null || _savingConnectionPolicy) return;
    setState(() => _savingConnectionPolicy = true);
    try {
      await callback(value);
      if (mounted) setState(() => _connectionPolicy = value);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Не удалось сохранить настройку.')));
    } finally {
      if (mounted) setState(() => _savingConnectionPolicy = false);
    }
  }

  Widget _policyOption(
          {required String title,
          required String subtitle,
          required bool value,
          required ConnectionPolicy Function(bool) change}) =>
      SettingsActionCard(
        enabled: widget.onConnectionPolicyChanged != null &&
            !_savingConnectionPolicy,
        child: SwitchListTile.adaptive(
            title: Text(title),
            subtitle: Text(subtitle),
            value: value,
            onChanged: widget.onConnectionPolicyChanged == null ||
                    _savingConnectionPolicy
                ? null
                : (enabled) => _setConnectionPolicy(change(enabled))),
      );

  Future<void> _openPingSettings() async {
    final callback = widget.onHttpPingTargetChanged;
    if (callback == null) return;
    final address = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => PingSettingsScreen(target: _httpPingTarget),
    ));
    if (!mounted || address == null || address == _httpPingTarget) return;
    try {
      await callback(address);
      if (mounted) setState(() => _httpPingTarget = address);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось сохранить адрес проверки.')));
      }
    }
  }

  Future<void> _openGlobalDnsSettings() async {
    if (_applying || !widget.supportsTun) return;
    final settings = await Navigator.of(context).push<GlobalDnsSettings>(
      MaterialPageRoute(
        builder: (_) => _GlobalDnsSettingsScreen(settings: _globalDnsSettings),
      ),
    );
    if (settings == null ||
        !mounted ||
        settings.encode() == _globalDnsSettings.encode()) {
      return;
    }
    setState(() => _globalDnsSettings = settings);
    await _applyChanges(() => widget.onGlobalDnsSettingsChanged(settings));
  }

  void _updateLocalSocksAuth(LocalSocksAuthSettings settings) {
    setState(() => _localSocksAuthSettings = settings);
  }

  Future<void> _saveLocalSocksAuthSettings() async {
    final settings = _localSocksAuthSettings;
    if (settings.enabled && settings.validationError != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(settings.validationError!)),
        );
      return;
    }

    setState(() => _localSocksAuthSettings = settings);
    await _applyChanges(
      () => widget.onLocalSocksAuthSettingsChanged(settings),
    );
    if (mounted &&
        widget.currentLocalSocksAuthSettings().encode() == settings.encode()) {
      setState(() => _savedLocalSocksAuthSettings = settings);
    }
  }

  Future<void> _copyCredential(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Данные скопированы в буфер обмена.')),
      );
  }

  Future<void> _applyChanges(Future<void> Function() action) async {
    setState(() => _applying = true);
    try {
      await action();
    } on VpnRuntimeException catch (error) {
      if (mounted) {
        _syncSettings();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } catch (_) {
      if (mounted) {
        _syncSettings();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось сохранить настройки.')),
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  void _syncSettings() {
    setState(() {
      _vpnMode = widget.currentVpnMode();
      _routingSettings = widget.currentRoutingSettings();
      _globalDnsSettings = widget.currentGlobalDnsSettings();
      _localSocksAuthSettings = widget.currentLocalSocksAuthSettings();
      _savedLocalSocksAuthSettings = _localSocksAuthSettings;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final segmentedStyle = AppTheme.selectionControlStyle(colors);
    return StreamBuilder<VpnRuntimeSnapshot>(
      stream: widget.runtime.changes,
      initialData: widget.runtime.snapshot,
      builder: (context, snapshot) {
        final phase = snapshot.data?.phase ?? widget.runtime.snapshot.phase;
        final canChange = !_applying &&
            phase != VpnRuntimePhase.starting &&
            phase != VpnRuntimePhase.stopping;
        return Scaffold(
          appBar: AppBar(
            backgroundColor: theme.scaffoldBackgroundColor,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: false,
            leadingWidth: 48,
            titleSpacing: 0,
            title: Text(
              'Настройки',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ),
          body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  if (phase == VpnRuntimePhase.running &&
                      widget.hasPendingConnectionSettings?.call() == true)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Настройки сохранены. Переподключите VPN для применения изменений.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.primary, fontWeight: FontWeight.w600),
                      ),
                    ),
                  if (widget.runtime.supports(VpnMode.proxy) ||
                      widget.supportsTun) ...[
                    Text(
                      'Режим подключения',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<VpnMode>(
                      showSelectedIcon: false,
                      segments: [
                        if (widget.runtime.supports(VpnMode.proxy))
                          const ButtonSegment(
                              value: VpnMode.proxy, label: Text('Proxy')),
                        if (widget.supportsTun)
                          ButtonSegment(
                              value: VpnMode.tun, label: const Text('TUN')),
                      ],
                      selected: {_vpnMode},
                      onSelectionChanged: canChange
                          ? (value) => _selectVpnMode(value.first)
                          : null,
                      style: segmentedStyle,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _vpnMode == VpnMode.tun
                          ? 'Маршрутизирует системный трафик через VPN.'
                          : 'Локальный SOCKS/HTTP-прокси для настроенных приложений.',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    if (!canChange) ...[
                      const SizedBox(height: 4),
                      Text(
                        _applying
                            ? 'Сохраняем настройки подключения…'
                            : 'Дождитесь завершения подключения.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 16),
                  SettingsActionCard(
                    enabled: widget.onOpenProfile != null,
                    child: ListTile(
                      enabled: widget.onOpenProfile != null,
                      onTap: widget.onOpenProfile,
                      leading: Icon(Icons.person_outline_rounded, color: colors.primary),
                      title: const Text('Профиль'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Внешний вид',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  SettingsActionCard(
                    child: ListTile(
                      onTap: _openAppearanceSettings,
                      leading: Icon(Icons.palette_outlined,
                          color: theme.colorScheme.primary),
                      title: const Text('Тема приложения'),
                      subtitle: Text(_themeModeLabel(_themeMode)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (widget.supportsTun) ...[
                    Text(
                      'Маршрутизация',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    if (_supportsAppExclusions)
                      SettingsActionCard(
                          enabled: canChange,
                          child: ListTile(
                            enabled: canChange,
                            leading: Icon(Icons.filter_alt_outlined,
                                color: colors.primary),
                            title: const Text('Прокси по приложениям'),
                            subtitle: Text(_perAppProxySummary),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: canChange
                                ? () =>
                                    _openApplicationRouting(exclusions: true)
                                : null,
                          )),
                    if (_supportsAppRouting)
                      SettingsActionCard(
                          enabled: canChange,
                          child: ListTile(
                            enabled: canChange,
                            leading: Icon(
                                _supportsAppExclusions
                                    ? Icons.account_tree_outlined
                                    : Icons.filter_alt_outlined,
                                color: colors.primary),
                            title: Text(_appRoutingTitle),
                            subtitle: Text(_supportsAppExclusions
                                ? 'Правила для отдельных приложений'
                                : _windowsAppProxySummary),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: canChange
                                ? () =>
                                    _openApplicationRouting(exclusions: false)
                                : null,
                          )),
                    SettingsActionCard(
                        enabled: canChange,
                        child: ListTile(
                          enabled: canChange,
                          onTap: canChange ? _openRoutingSettings : null,
                          leading: Icon(Icons.alt_route_rounded,
                              color: colors.primary),
                          title: const Text('Роутинг конфига'),
                          subtitle: Text(_routingSummary),
                          trailing: const Icon(Icons.chevron_right_rounded),
                        )),
                    const SizedBox(height: 24),
                    Text(
                      'DNS',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    SettingsActionCard(
                      enabled: canChange,
                      child: ListTile(
                        enabled: canChange && widget.supportsTun,
                        onTap: canChange && widget.supportsTun
                            ? _openGlobalDnsSettings
                            : null,
                        leading: Icon(Icons.dns_rounded,
                            color: widget.supportsTun
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurfaceVariant),
                        title: const Text('Системный DNS'),
                        subtitle: Text(
                          _globalDnsSettingsLabel(_globalDnsSettings),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Применяется в режиме TUN. Если маршрутизация включена, DNS её активного шаблона имеет приоритет.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  Text('Подключение',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  _policyOption(
                      title: 'Самый быстрый сервер',
                      subtitle:
                          'При нажатии кнопки подключения проверять до 16 конфигураций выбранной подписки через HTTP.',
                      value: _connectionPolicy.fastest,
                      change: (v) => _connectionPolicy.copyWith(fastest: v)),
                  _policyOption(
                      title: 'Автопереподключение',
                      subtitle:
                          'Восстанавливать потерянное соединение с ограничением попыток; периодически проверять текущий HTTP-адрес. Не запускается после ручного отключения.',
                      value: _connectionPolicy.reconnect,
                      change: (v) => _connectionPolicy.copyWith(reconnect: v)),
                  _policyOption(
                      title: 'Резервный сервер',
                      subtitle:
                          'При сбое искать работающую конфигурацию только в выбранной подписке.',
                      value: _connectionPolicy.failover,
                      change: (v) => _connectionPolicy.copyWith(failover: v)),
                  SettingsActionCard(
                      child: ListTile(
                    title: const Text('Kill Switch'),
                    subtitle:
                        const Text('Системная блокировка соединений без VPN'),
                    leading: Icon(Icons.shield_outlined, color: colors.primary),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const KillSwitchSettingsScreen())),
                  )),
                  const SizedBox(height: 24),
                  Text('Ping',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  SettingsActionCard(
                    enabled: widget.onHttpPingTargetChanged != null,
                    child: ListTile(
                      enabled: widget.onHttpPingTargetChanged != null,
                      onTap: widget.onHttpPingTargetChanged != null
                          ? _openPingSettings
                          : null,
                      leading: Icon(Icons.speed_rounded, color: colors.primary),
                      title: const Text('Адрес проверки HTTP'),
                      subtitle: Text(_httpPingTarget,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: const Icon(Icons.chevron_right_rounded),
                    ),
                  ),
                  if (widget.runtime.supports(VpnMode.proxy)) ...[
                    const SizedBox(height: 24),
                    Text(
                      'Локальный SOCKS5',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    _buildLocalSocksAuthCard(theme, canChange),
                  ],
                  const SizedBox(height: 24),
                  Text('Провайдеры подписок',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  SettingsActionCard(
                    enabled: widget.onManageSubscriptions != null,
                    child: ListTile(
                      enabled: widget.onManageSubscriptions != null,
                      leading: Icon(Icons.subscriptions_outlined,
                          color: colors.primary),
                      title: const Text('Управление подписками'),
                      subtitle: const Text(
                          'Добавление и удаление сторонних подписок.'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: widget.onManageSubscriptions,
                    ),
                  ),
                  if (widget.startup.supported) ...[
                    const SizedBox(height: 8),
                    StartupTile(service: widget.startup),
                  ],
                  const SizedBox(height: 24),
                  Text('О приложении',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Card(
                    child: FutureBuilder<String>(
                      future: _appVersion,
                      builder: (context, snapshot) => ListTile(
                        leading: Icon(Icons.info_outline_rounded,
                            color: colors.primary),
                        title: const Text('Версия'),
                        subtitle: Text(snapshot.data ?? '—'),
                      ),
                    ),
                  ),
                  Card(
                    child: FutureBuilder<String?>(
                      key: ValueKey(_vpnMode),
                      future: _coreVersions.putIfAbsent(
                          _vpnMode, () => _readCoreVersion(_vpnMode)),
                      builder: (context, snapshot) => ListTile(
                        leading:
                            Icon(Icons.memory_rounded, color: colors.primary),
                        title: Text(Platform.isMacOS && _vpnMode == VpnMode.tun
                          ? 'Версия ядра Xray (установлено для TUN)'
                          : 'Версия ядра Xray'),
                        subtitle: Text(
                          snapshot.connectionState != ConnectionState.done
                              ? 'Определяем…'
                              : snapshot.data ?? 'Не удалось определить',
                        ),
                      ),
                    ),
                  ),
                  const SettingsActionCard(child: AppUpdateSettingsTile()),
                  SettingsActionCard(
                    child: ListTile(
                      leading: Icon(Icons.code_rounded, color: colors.primary),
                      title: const Text('GitHub'),
                      subtitle: const Text(_repositoryUrl),
                      trailing: const Icon(Icons.open_in_new_rounded),
                      onTap: () =>
                          _openSystemPage('openExternalUrl', _repositoryUrl),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLocalSocksAuthCard(
    ThemeData theme,
    bool canChange,
  ) {
    final colors = theme.colorScheme;
    final validationError = _localSocksAuthSettings.validationError;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile.adaptive(
            value: _localSocksAuthSettings.enabled,
            onChanged: canChange
                ? (enabled) => _updateLocalSocksAuth(
                      _localSocksAuthSettings.copyWith(enabled: enabled),
                    )
                : null,
            title: const Text('Требовать логин и пароль'),
            subtitle: Text(_vpnMode == VpnMode.proxy
                ? 'Адрес 127.0.0.1, порт показан на главном экране. Логин и пароль проверяют доступ, но не шифруют соединение.'
                : 'Настройка будет применяться в режиме Proxy.'),
          ),
          if (_localSocksAuthSettings.enabled) ...[
            Divider(height: 1, color: theme.dividerColor),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  TextFormField(
                    initialValue: _localSocksAuthSettings.username,
                    enabled: canChange,
                    onChanged: (username) => _updateLocalSocksAuth(
                      _localSocksAuthSettings.copyWith(username: username),
                    ),
                    decoration: InputDecoration(
                      labelText: 'Имя пользователя',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: 'Скопировать имя пользователя',
                        onPressed: _localSocksAuthSettings.username.isEmpty
                            ? null
                            : () => _copyCredential(
                                  _localSocksAuthSettings.username,
                                ),
                        icon: const Icon(Icons.copy_rounded),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: _localSocksAuthSettings.password,
                    enabled: canChange,
                    obscureText: !_showSocksPassword,
                    onChanged: (password) => _updateLocalSocksAuth(
                      _localSocksAuthSettings.copyWith(password: password),
                    ),
                    decoration: InputDecoration(
                      labelText: 'Пароль',
                      border: const OutlineInputBorder(),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: _showSocksPassword
                                ? 'Скрыть пароль'
                                : 'Показать пароль',
                            onPressed: canChange
                                ? () => setState(() =>
                                    _showSocksPassword = !_showSocksPassword)
                                : null,
                            icon: Icon(_showSocksPassword
                                ? Icons.visibility_off_rounded
                                : Icons.visibility_rounded),
                          ),
                          IconButton(
                            tooltip: 'Скопировать пароль',
                            onPressed: _localSocksAuthSettings.password.isEmpty
                                ? null
                                : () => _copyCredential(
                                      _localSocksAuthSettings.password,
                                    ),
                            icon: const Icon(Icons.copy_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (validationError != null) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        validationError,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: colors.error),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_localSocksAuthHasChanges)
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                _localSocksAuthSettings.enabled ? 0 : 8,
                16,
                16,
              ),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: canChange ? _saveLocalSocksAuthSettings : null,
                  icon: const Icon(Icons.save_rounded),
                  label: const Text('Сохранить'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String get _perAppProxySummary {
    final count = _routingSettings.perAppProxyApps.length;
    return switch (_routingSettings.perAppProxyMode) {
      PerAppProxyMode.off => 'ВЫКЛ · Все приложения',
      PerAppProxyMode.on => 'ВКЛ · Выбрано: $count',
      PerAppProxyMode.bypass => 'Обход · Выбрано: $count',
    };
  }

  String get _routingSummary {
    if (!widget.supportsTun) return 'Доступно только в режиме TUN.';
    final name = _routingSettings.activeTemplate.name;
    return '${_routingSettings.enabled ? 'Включены' : 'Выключены'} · $name';
  }

  String _themeModeLabel(ThemeMode mode) => switch (mode) {
        ThemeMode.system => 'Следовать настройкам системы',
        ThemeMode.light => 'Светлая тема',
        ThemeMode.dark => 'Тёмная тема',
      };
}

String _globalDnsProviderLabel(RoutingDnsProvider provider) =>
    switch (provider) {
      RoutingDnsProvider.internal => 'Внутренний',
      RoutingDnsProvider.google => 'Google',
      RoutingDnsProvider.cloudflare => 'Cloudflare',
      RoutingDnsProvider.cloudflareGoogle => 'Cloudflare + Google',
      RoutingDnsProvider.quad9 => 'Quad9',
      RoutingDnsProvider.adguard => 'AdGuard',
      RoutingDnsProvider.custom => 'Свой DNS',
    };

String _globalDnsSettingsLabel(GlobalDnsSettings settings) =>
    _globalDnsProviderLabel(settings.provider);

class _GlobalDnsSettingsScreen extends StatefulWidget {
  const _GlobalDnsSettingsScreen({required this.settings});

  final GlobalDnsSettings settings;

  @override
  State<_GlobalDnsSettingsScreen> createState() =>
      _GlobalDnsSettingsScreenState();
}

class _GlobalDnsSettingsScreenState extends State<_GlobalDnsSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  late RoutingDnsProvider _provider = widget.settings.provider;
  late final _serverController = TextEditingController(
    text: widget.settings.customServer,
  );
  late final _bootstrapController = TextEditingController(
    text: widget.settings.customBootstrapIp,
  );

  @override
  void dispose() {
    _serverController.dispose();
    _bootstrapController.dispose();
    super.dispose();
  }

  void _selectProvider(RoutingDnsProvider provider) {
    setState(() => _provider = provider);
  }

  String _providerAddress(RoutingDnsProvider provider) {
    if (provider == RoutingDnsProvider.internal) {
      return 'DNS из конфигурации VPN';
    }
    if (provider == RoutingDnsProvider.custom) {
      final value = _serverController.text.trim();
      return value.isEmpty ? 'Указать собственный адрес' : value;
    }
    return GlobalDnsSettings(provider: provider)
        .upstreams
        .map((server) => server.server)
        .join('\n');
  }

  Widget _providerOption(RoutingDnsProvider provider) {
    final selected = provider == _provider;
    final colors = Theme.of(context).colorScheme;
    return SettingsActionCard(
      selected: selected,
      child: ListTile(
        selected: selected,
        onTap: () => _selectProvider(provider),
        leading: Icon(
            provider == RoutingDnsProvider.custom
                ? Icons.edit_outlined
                : Icons.dns_outlined,
            color: selected ? colors.primary : colors.onSurfaceVariant),
        title: Text(_globalDnsProviderLabel(provider)),
        subtitle: Text(_providerAddress(provider)),
        trailing: Icon(
            selected
                ? Icons.radio_button_checked_rounded
                : Icons.radio_button_off,
            color: selected ? colors.primary : colors.onSurfaceVariant),
      ),
    );
  }

  String? _validateServer(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return 'Укажите IP-адрес или HTTPS-ссылку DoH.';
    if (InternetAddress.tryParse(value) != null) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return 'Укажите IP-адрес или корректную HTTPS-ссылку DoH.';
    }
    return null;
  }

  String? _validateBootstrapIp(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) {
      final server = _serverController.text.trim();
      if (InternetAddress.tryParse(server) != null) return null;
      final uri = Uri.tryParse(server);
      if (uri != null &&
          uri.hasAuthority &&
          uri.host.isNotEmpty &&
          InternetAddress.tryParse(uri.host) == null) {
        return 'Для DoH-ссылки с доменом укажите IP для первого подключения.';
      }
      return null;
    }
    if (InternetAddress.tryParse(value) == null) {
      return 'Укажите корректный IP-адрес.';
    }
    return null;
  }

  void _submit() {
    if (_provider == RoutingDnsProvider.custom &&
        !_formKey.currentState!.validate()) {
      return;
    }
    Navigator.of(context).pop(GlobalDnsSettings(
      provider: _provider,
      customServer: _serverController.text.trim().isEmpty
          ? null
          : _serverController.text.trim(),
      customBootstrapIp: _bootstrapController.text.trim().isEmpty
          ? null
          : _bootstrapController.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const SettingsSubpageAppBar(title: 'Системный DNS для TUN'),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Form(
              key: _formKey,
              child: Column(children: [
                Expanded(
                    child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Этот DNS используется для всего системного трафика в режиме TUN. Если маршрутизация включена, DNS её активного шаблона имеет приоритет.',
                      ),
                      const SizedBox(height: 14),
                      for (final provider in RoutingDnsProvider.values)
                        _providerOption(provider),
                      if (_provider == RoutingDnsProvider.custom) ...[
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _serverController,
                          decoration: const InputDecoration(
                            labelText: 'IP-адрес или HTTPS-ссылка DoH',
                            hintText:
                                'https://dns.example/dns-query или 9.9.9.9',
                          ),
                          validator: _validateServer,
                        ),
                        const SizedBox(height: 8),
                        TextFormField(
                          controller: _bootstrapController,
                          decoration: const InputDecoration(
                            labelText: 'IP для первого подключения',
                            hintText: 'Например, 9.9.9.9',
                            helperText:
                                'IP DoH-сервера для поиска домена без DNS.',
                            helperMaxLines: 2,
                          ),
                          validator: _validateBootstrapIp,
                        ),
                      ],
                    ],
                  ),
                )),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                        onPressed: _submit, child: const Text('Сохранить')),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
