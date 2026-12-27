import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';

import '../models/subscription_metadata.dart';
import '../models/subscription_profile.dart';
import '../models/profile_ping_mode.dart';
import '../models/profile_ping_target.dart';
import '../models/local_socks_auth_settings.dart';
import '../models/connection_policy.dart';
import '../models/vpn_routing_settings.dart';
import '../services/app_settings_store.dart';
import '../services/app_update_service.dart';
import '../services/auth_api.dart';
import '../services/auth_store.dart';
import '../services/subscription_api.dart';
import '../services/subscription_store.dart';
import '../services/server_menu.dart';
import '../services/profile_ping_service.dart';
import '../services/fastest_profile_selector.dart';
import '../services/connection_recovery_scheduler.dart';
import '../services/current_connection_checker.dart';
import '../services/desktop_network_monitor.dart';
import '../services/subscription_fallback.dart';
import '../services/subscription_profile_cache.dart';
import '../services/profile_import_parser.dart';
import '../services/system_quick_actions.dart';
import '../services/windows_update_handoff.dart';
import '../widgets/profile_import_input_actions.dart';
import '../vpn/vpn_runtime.dart';
import '../vpn/android_vpn_runtime.dart';
import '../vpn/vpn_diagnostic.dart';
import '../vpn/vpn_runtime_factory.dart';
import '../widgets/brand_header.dart';
import '../widgets/app_update_checker.dart';
import '../widgets/platform_emoji.dart';
import 'settings_screen.dart';
import 'settings_page_route.dart';
import 'subscription_screen.dart';

const _freeSubscriptionKey = 'external:$freeSubscriptionUrl';

// Saved preferences may change during a session. The active intent owns a
// separate immutable snapshot, including policy and probe settings, so even
// automatic recovery cannot apply those changes before an explicit reconnect.
typedef _ConnectionPreferences = ({
  VpnMode mode,
  VpnRoutingSettings routing,
  GlobalDnsSettings dns,
  LocalSocksAuthSettings socks,
  ConnectionPolicy policy,
  ProfilePingMode pingMode,
  String httpTarget,
});

typedef _PreparedAndroidConnection = ({
  String id,
  String source,
  SubscriptionProfile profile,
  _ConnectionPreferences preferences,
  int? expiresAt,
  DateTime preparedAt,
});

const _reconnectSettingsMessage =
    'Настройки сохранены. Переподключите VPN для применения изменений.';

String _profilePingModeLabel(ProfilePingMode mode) => switch (mode) {
      ProfilePingMode.http => 'HTTP',
      ProfilePingMode.tcp => 'TCP',
      ProfilePingMode.icmp => 'ICMP',
    };

int _compareGroupOrders(int? a, int? b) {
  if (a == null) return b == null ? 0 : 1;
  if (b == null) return -1;
  return a.compareTo(b);
}

class VpnHomeScreen extends StatefulWidget {
  const VpnHomeScreen({
    super.key,
    required this.profiles,
    required this.accountName,
    required this.themeMode,
    required this.onThemeModeChanged,
    this.authToken,
    this.forceFreeOnEntry = false,
    this.menuStore = const ServerMenuStore(),
    this.accountProfile,
    this.primarySubscriptionError,
    this.primaryFromCache = false,
    this.primaryMetadata = const SubscriptionMetadata(),
    this.initialTab = 0,
    this.runtime,
    this.connectionChecker,
    this.desktopNetworkMonitor,
    this.subscriptionApi,
    this.subscriptionStore = const SubscriptionStore(),
    this.authApi,
  });

  final List<SubscriptionProfile> profiles;
  final String accountName;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final String? authToken;
  final bool forceFreeOnEntry;
  final ServerMenuStore menuStore;
  final AuthProfile? accountProfile;
  final String? primarySubscriptionError;
  final bool primaryFromCache;
  final SubscriptionMetadata primaryMetadata;
  final int initialTab;
  final VpnRuntime? runtime;
  final CurrentConnectionChecker? connectionChecker;
  final DesktopNetworkMonitor? desktopNetworkMonitor;
  final SubscriptionApi? subscriptionApi;
  final SubscriptionStore subscriptionStore;
  final AuthApi? authApi;

  @override
  State<VpnHomeScreen> createState() => _VpnHomeScreenState();
}

class _VpnHomeScreenState extends State<VpnHomeScreen>
    with WidgetsBindingObserver {
  static const _deepLinkChannel = MethodChannel('oksanavpn/deep_links');
  static Object? _updateGateOwner;
  bool _runtimeStatusObserved = false;

  late final VpnRuntime _runtime = widget.runtime ?? createVpnRuntime();
  final _externalUrlController = TextEditingController();
  late final _subscriptionApi = widget.subscriptionApi ?? SubscriptionApi();
  SubscriptionStore get _subscriptionStore => widget.subscriptionStore;
  final _settingsStore = const AppSettingsStore();
  final _profileCache = SubscriptionProfileCache();
  final _fallbackStore = const SubscriptionFallbackStore();
  late final _fallbackLoader = SubscriptionFallbackLoader(_subscriptionApi);
  final _fallbackUrls = <String, String>{};
  final _fallbackActive = <String>{};
  final _cachedSources = <String>{};
  ConnectionPolicy _connectionPolicy = const ConnectionPolicy();
  final _recovery = ConnectionRecoveryScheduler();
  final _fastestSelector = const FastestProfileSelector();
  late final _currentCheck =
      widget.connectionChecker ?? const CurrentConnectionChecker();
  final _quickActions = SystemQuickActions();
  bool _connectionDesired = false;
  bool _connectionOperation = false;
  int? _preparingGeneration;
  bool get _preparing =>
      _preparingGeneration == _intentGeneration &&
      _connectionDesired &&
      !_choosingFastest &&
      !_recovery.pending &&
      _runtime.snapshot.phase != VpnRuntimePhase.running &&
      _runtime.snapshot.phase != VpnRuntimePhase.stopping;

  bool _choosingFastest = false;
  bool _recoveringConnection = false;
  int _intentGeneration = 0;
  String? _intendedSubscriptionKey;
  SubscriptionProfile? _intendedProfile;
  Timer? _healthTimer;
  late final DesktopNetworkMonitor? _desktopNetworkMonitor =
      widget.desktopNetworkMonitor ??
          (widget.runtime == null && (Platform.isWindows || Platform.isMacOS)
              ? DesktopNetworkMonitor()
              : null);
  Timer? _desktopNetworkTimer;
  bool _desktopNetworkSampling = false;
  bool _desktopNetworkRecovery = false;
  bool _desktopNetworkOnline = true;
  bool _healthChecking = false;
  int _healthFailures = 0;
  DateTime? _lastHealthCheck;

  late final _authApi = widget.authApi ?? AuthApi();
  final _authStore = const AuthStore();

  late final List<SubscriptionProfile> _primaryProfiles =
      List.of(widget.profiles);
  SubscriptionMetadata _primaryMetadata = const SubscriptionMetadata();
  late List<SubscriptionProfile> _profiles = List.of(widget.profiles);
  final Map<String, List<SubscriptionProfile>> _externalProfilesByUrl = {};
  final Map<String, SubscriptionMetadata> _externalMetadataByUrl = {};
  final Map<String, String> _externalFetchErrors = {};
  final Map<String, Timer> _subscriptionTimers = {};
  SubscriptionProfile? _selectedProfile;
  final Map<SubscriptionProfile, int> _pingResults = {};
  final Set<SubscriptionProfile> _pingingProfiles = {};
  final Map<String, Set<String>> _favoriteProfilesBySubscription = {};
  bool _pingingAll = false;
  bool _savingFavorites = false;
  late final _menu = ServerMenu(widget.authToken, widget.menuStore);
  bool _restoreSelection = false;
  bool _manualSource = false;
  bool get _favoritesExpanded => _menu.favorites(_activeSubscriptionKey!);
  bool _refreshingSubscriptions = false;
  String? _activeSubscriptionKey;
  VpnMode _selectedMode = VpnMode.tun;
  VpnRoutingSettings _routingSettings = const VpnRoutingSettings();
  GlobalDnsSettings _globalDnsSettings = const GlobalDnsSettings();
  LocalSocksAuthSettings _localSocksAuthSettings =
      const LocalSocksAuthSettings();
  ThemeMode _selectedThemeMode = ThemeMode.system;
  ProfilePingMode _profilePingMode = ProfilePingMode.http;
  String _httpPingTarget = defaultHttpPingTarget;
  int _pingGeneration = 0;
  late int _selectedTab = widget.initialTab;
  bool _switchingServer = false;
  bool _savingConnectionSettings = false;
  _ConnectionPreferences? _sessionPreferences;
  _PreparedAndroidConnection? _preparedAndroidConnection;
  _PreparedAndroidConnection? _startingAndroidConnection;
  bool _quickConnectRevoked = false;
  bool _connectionSettingsLoaded = false;
  List<String> _externalUrls = [freeSubscriptionUrl];
  final Set<String> _autoRefreshingKeys = {};
  bool _loadingExternal = true;
  bool _externalStoreLoaded = false;
  String? _externalError;
  String? _primarySubscriptionError;
  late AuthProfile? _accountProfile = widget.accountProfile;
  String? _accountError;
  bool _refreshingAccount = false;
  String? _subscriptionError;
  StreamSubscription<VpnRuntimeSnapshot>? _diagnosticSubscription;
  VpnDiagnostic? _lastDiagnostic;
  DateTime? _lastErrorAt;
  final _diagnosticLog = <String>[];
  VpnRuntimePhase? _lastLoggedPhase;
  String? _lastLoggedDiagnostic;
  String? _lastDiagnosticSubscriptionKind;
  VpnMode? _lastDiagnosticMode;
  String _diagnosticClientVersion = '—';

  Future<void> _loadDiagnosticClientVersion() async {
    try {
      final manifest = await rootBundle.loadString('pubspec.yaml');
      final raw = RegExp(r'^version:\s*(\S+)', multiLine: true)
          .firstMatch(manifest)
          ?.group(1);
      if (mounted &&
          raw != null &&
          RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}([.+-][A-Za-z0-9]{1,16}){0,3}$')
              .hasMatch(raw)) {
        _diagnosticClientVersion = raw;
      }
    } catch (_) {}
  }

  void _rememberDiagnostic(VpnDiagnostic diagnostic) {
    if (!mounted || _lastLoggedDiagnostic == diagnostic.description) return;
    setState(() {
      _lastDiagnostic = diagnostic;
      _lastDiagnosticMode = _effectivePreferences.mode;
      _lastDiagnosticSubscriptionKind =
          _activeSubscriptionKey == _freeSubscriptionKey
              ? 'Free'
              : _activeSubscriptionKey == 'oksana'
                  ? 'Main'
                  : _activeSubscriptionKey == null
                      ? '—'
                      : 'Third-party';
      _lastErrorAt = DateTime.now();
      _lastLoggedDiagnostic = diagnostic.description;
      _appendDiagnosticLog('${diagnostic.stage}: ${diagnostic.code}'
          '${diagnostic.systemCode == null ? '' : ':${diagnostic.systemCode}'}'
          '${diagnostic.causeCode == null ? '' : ' (${diagnostic.causeCode})'}');
    });
  }

  void _appendDiagnosticLog(String entry) {
    _diagnosticLog.add('${DateTime.now().toIso8601String()}  $entry');
    if (_diagnosticLog.length > 30) _diagnosticLog.removeAt(0);
  }

  void _observeRuntime(VpnRuntimeSnapshot state) {
    if (!mounted) return;
    if (state.userInitiated ||
        state.diagnostic?.code == 'revoked' ||
        state.diagnostic?.code == 'cancelled') {
      _clearConnectionIntent();
    }
    if (state.phase == VpnRuntimePhase.starting &&
        !state.networkRecovering &&
        state.quickConnectId != null) {
      final prepared = _preparedAndroidConnection;
      _startingAndroidConnection =
          prepared?.id == state.quickConnectId ? prepared : null;
      // A tile tap is an explicit new session, not automatic recovery of
      // the previous one. Do not retain the old applied parameters.
      if (_connectionDesired) _clearConnectionIntent();
    }
    final prepared = _startingAndroidConnection ?? _preparedAndroidConnection;
    if (state.phase == VpnRuntimePhase.running &&
        !_connectionDesired &&
        state.quickConnectId != null &&
        prepared != null &&
        state.quickConnectId == prepared.id &&
        prepared.source == _activeSubscriptionKey) {
      _armConnectionIntent(prepared.profile, preferences: prepared.preferences);
      _selectedProfile = prepared.profile;
    }
    if (state.phase != VpnRuntimePhase.starting) {
      _startingAndroidConnection = null;
    }
    final phaseChanged = state.phase != _lastLoggedPhase;
    if (phaseChanged) {
      _appendDiagnosticLog('VPN: ${state.phase.name}');
      if (state.phase == VpnRuntimePhase.starting) _lastLoggedDiagnostic = null;
      _lastLoggedPhase = state.phase;
    }
    if (state.phase == VpnRuntimePhase.error) {
      _rememberDiagnostic(state.diagnostic ??
          VpnDiagnostic.fromCode(
              VpnDiagnostic.classifyMessage(state.errorMessage),
              stage: 'runtime'));
    } else if (state.phase == VpnRuntimePhase.disconnected &&
        !_switchingServer) {
      setState(_selectAvailableSubscription);
    } else if (state.phase == VpnRuntimePhase.running) {
      if (_connectionDesired && phaseChanged) {
        _recovery.success();
        _desktopNetworkRecovery = false;
        _healthFailures = 0;
        _scheduleHealthMonitoring();
        _startDesktopNetworkMonitoring();
      }
      setState(() {
        _lastDiagnostic = null;
        _lastErrorAt = null;
      });
    }
    if ((state.phase == VpnRuntimePhase.error ||
            state.phase == VpnRuntimePhase.disconnected) &&
        !_connectionOperation &&
        !_switchingServer &&
        _connectionDesired) {
      _scheduleRecovery();
    }
  }

  void _recordConnectionError(Object error) {
    final state = _runtime.snapshot;
    final diagnostic =
        state.phase == VpnRuntimePhase.error && state.diagnostic != null
            ? state.diagnostic!
            : (error is VpnRuntimeException ? error.diagnostic : null) ??
                VpnDiagnostic.fromError(error, stage: 'connect');
    _rememberDiagnostic(diagnostic);
    _showMessage(diagnostic.summary);
  }

  Future<void> _showDiagnostics() async {
    final error = _lastDiagnostic;
    if (error == null) return;
    final header = [
      'Диагностика Oksana VPN',
      'Клиент: $_diagnosticClientVersion (${const bool.fromEnvironment('dart.vm.product') ? 'release' : 'dev'})',
      'Платформа: ${Platform.operatingSystem}',
      'Режим: ${(_lastDiagnosticMode ?? _selectedMode).name}',
      'Подписка: ${_lastDiagnosticSubscriptionKind ?? '—'}',
      'Время: ${_lastErrorAt?.toIso8601String() ?? '—'}',
      '',
      error.description,
    ].join('\n');
    final log = List<String>.of(_diagnosticLog);
    final report = '$header\n\nПоследние события:\n${log.join('\n')}';
    var expanded = false;
    await showDialog<void>(
        context: context,
        builder: (context) => StatefulBuilder(
              builder: (context, update) {
                final colors = Theme.of(context).colorScheme;
                final visible = expanded || log.length <= 5
                    ? log
                    : log.sublist(log.length - 5);
                return AlertDialog(
                  title: const Text('Диагностика подключения'),
                  content: SizedBox(
                      width: 560,
                      child: SingleChildScrollView(
                          child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SelectableText(header),
                          const SizedBox(height: 12),
                          Row(children: [
                            Expanded(
                                child: Text('Последние события (${log.length})',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge)),
                            if (log.length > 5)
                              TextButton(
                                  onPressed: () =>
                                      update(() => expanded = !expanded),
                                  child: Text(
                                      expanded ? 'Свернуть' : 'Развернуть'))
                          ]),
                          Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                  color: colors.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(8)),
                              child: SelectableText(visible.join('\n'),
                                  style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 12,
                                      color: colors.onSurface))),
                        ],
                      ))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Закрыть')),
                    FilledButton.icon(
                        icon: const Icon(Icons.copy_rounded),
                        label: const Text('Скопировать'),
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: report));
                          if (!context.mounted) return;
                          Navigator.pop(context);
                          _showMessage('Диагностика скопирована');
                        }),
                  ],
                );
              },
            ));
  }

  Widget _connectionError(VpnRuntimeSnapshot state) {
    final diagnostic = _lastDiagnostic ?? state.diagnostic;
    if (diagnostic == null) return const SizedBox.shrink();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Text(diagnostic.summary,
          textAlign: TextAlign.center,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.error)),
      TextButton.icon(
          onPressed: _lastDiagnostic == null ? null : _showDiagnostics,
          icon: const Icon(Icons.description_outlined, size: 16),
          label: const Text('Подробнее')),
    ]);
  }

  bool get _pinging => _pingingProfiles.isNotEmpty;

  bool get _subscriptionControlsAvailable {
    final phase = _runtime.snapshot.phase;
    return !windowsUpdateHandoffActive &&
        !_connectionOperation &&
        !_switchingServer &&
        !_savingConnectionSettings &&
        !_pinging &&
        (phase == VpnRuntimePhase.disconnected ||
            phase == VpnRuntimePhase.running);
  }

  bool get _canRefreshSubscriptions =>
      _subscriptionControlsAvailable &&
      !_refreshingSubscriptions &&
      !_loadingExternal &&
      _autoRefreshingKeys.isEmpty;

  bool get _canModifySubscriptions =>
      _canRefreshSubscriptions && _externalStoreLoaded && !_savingFavorites;

  // Android and desktop helpers may outlive the UI process. A restored
  // native running state alone cannot identify its profile or preferences.
  bool get _unidentifiedBackgroundSession =>
      _runtime.snapshot.phase == VpnRuntimePhase.running &&
      _intendedProfile == null;

  bool get _canQuitSafely =>
      mounted &&
      _runtimeStatusObserved &&
      _connectionSettingsLoaded &&
      _runtime.snapshot.phase == VpnRuntimePhase.disconnected &&
      !_connectionOperation &&
      !_switchingServer &&
      !_savingConnectionSettings &&
      !_pinging &&
      !_healthChecking &&
      !_connectionDesired &&
      !_recovery.pending;

  bool get _canDownloadAppUpdate =>
      _canQuitSafely ||
      (mounted &&
          _runtimeStatusObserved &&
          _connectionSettingsLoaded &&
          _runtime.snapshot.phase == VpnRuntimePhase.running &&
          !_connectionOperation &&
          !_switchingServer &&
          !_savingConnectionSettings &&
          !_pinging &&
          !_healthChecking &&
          !_recovery.pending);

  String _appUpdateNetworkRoute() {
    final state = _runtime.snapshot;
    if (state.phase == VpnRuntimePhase.disconnected) return 'DIRECT';
    if (state.phase == VpnRuntimePhase.running) {
      if (_sessionPreferences?.mode == VpnMode.tun) return 'DIRECT';
      if (_sessionPreferences?.mode == VpnMode.proxy) {
        final port = CurrentConnectionChecker.activeHttpProxyPort(
            _intendedProfile, state);
        if (port != null) return 'PROXY 127.0.0.1:$port';
      }
      throw const AppUpdateDownloadException(
          'В текущем подключении не удалось определить HTTP-прокси для загрузки.');
    }
    throw const AppUpdateException(
        'Дождитесь завершения операции VPN и повторите.');
  }

  Future<void> _disconnectForAppUpdate() async {
    if (!_canDownloadAppUpdate ||
        _runtime.snapshot.phase != VpnRuntimePhase.running) {
      return;
    }
    await _stopConnection();
  }

  Future<void> _invalidateAndroidQuickConnect() async {
    final runtime = _runtime;
    if (runtime is! AndroidVpnRuntime) return;
    _preparedAndroidConnection = null;
    await runtime.invalidateQuickConnect();
  }

  void _syncAndroidQuickConnect() {
    final runtime = _runtime;
    if (runtime is! AndroidVpnRuntime || !mounted) return;
    final phase = runtime.snapshot.phase;
    // The start event can arrive before the running event: retain the
    // prepared ID so the confirmed session can be matched on readiness.
    if (phase == VpnRuntimePhase.starting ||
        phase == VpnRuntimePhase.stopping ||
        _connectionOperation ||
        _switchingServer) return;
    final source = _activeSubscriptionKey;
    final selected = _selectedProfile;
    final preferences = _savedPreferences;
    final eligible = !AppUpdateService.instance.updateInProgress &&
        !_quickConnectRevoked &&
        _selectionReady &&
        !_unidentifiedBackgroundSession &&
        _connectionSettingsLoaded &&
        !_savingConnectionSettings &&
        !_loadingExternal &&
        !_refreshingSubscriptions &&
        !_refreshingAccount &&
        _autoRefreshingKeys.isEmpty &&
        !_pinging &&
        (!_connectionDesired || phase == VpnRuntimePhase.running) &&
        !preferences.policy.fastest &&
        source != null &&
        selected != null &&
        !_subscriptionExpired(source) &&
        runtime.supports(preferences.mode);
    SubscriptionProfile? candidate;
    if (eligible) {
      final profiles =
          _subscriptionSets()[source] ?? const <SubscriptionProfile>[];
      if (profiles.contains(selected)) {
        candidate = selected;
      } else {
        final matches = profiles
            .where((profile) => profile.favoriteKey == selected.favoriteKey)
            .toList();
        if (matches.length == 1) candidate = matches.single;
      }
    }
    if (candidate == null || source == null) {
      if (_preparedAndroidConnection != null) {
        unawaited(_invalidateAndroidQuickConnect());
      }
      return;
    }

    final expires = _metadataFor(source).expiresAt;
    final previous = _preparedAndroidConnection;
    final now = DateTime.now();
    if (previous != null &&
        previous.source == source &&
        identical(previous.profile, candidate) &&
        previous.expiresAt == expires &&
        _sameConnectionPreferences(previous.preferences, preferences) &&
        now.difference(previous.preparedAt) < const Duration(hours: 6)) {
      return;
    }
    // A non-secret process-local ID: credentials and profiles never travel
    // in the tile intent or quick-actions state channel.
    final random = math.Random.secure();
    final id = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    _preparedAndroidConnection = (
      id: id,
      source: source,
      profile: candidate,
      preferences: preferences,
      expiresAt: expires,
      preparedAt: now,
    );
    unawaited(runtime.prepareQuickConnect(candidate, preferences.mode,
        routingSettings: preferences.routing,
        globalDnsSettings: preferences.dns,
        localSocksAuthSettings: preferences.socks,
        expiresAt: expires != null && expires > 0
            ? DateTime.fromMillisecondsSinceEpoch(expires * 1000)
            : null,
        quickConnectId: id));
  }

  void _publishQuickActions() {
    if (!mounted) return;
    unawaited(_quickActions.update(
      phase: _runtime.snapshot.phase,
      canConnect: _canQuickConnect,
      canQuit: _canQuitSafely && !AppUpdateService.instance.updateInProgress,
    ));
    _syncAndroidQuickConnect();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (identical(_updateGateOwner, this)) {
      _updateGateOwner = null;
      final updater = AppUpdateService.instance;
      updater.installAllowed = () => false;
      updater.downloadAllowed = () => false;
      updater.vpnConnected = () => false;
      updater.disconnectForUpdate = null;
      updater.onUpdateActivityChanged = null;
      updater.networkRoute = null;
    }
    _quickActions.dispose();
    _clearConnectionIntent();
    unawaited(_diagnosticSubscription?.cancel());
    _runtime.dispose();
    for (final timer in _subscriptionTimers.values) {
      timer.cancel();
    }
    _subscriptionApi.close();
    _authApi.close();
    _externalUrlController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_invalidateAndroidQuickConnect());
    _updateGateOwner = this;
    final updater = AppUpdateService.instance;
    updater.installAllowed = () => _canQuitSafely;
    updater.downloadAllowed = () => _canDownloadAppUpdate;
    updater.vpnConnected =
        () => mounted && _runtime.snapshot.phase == VpnRuntimePhase.running;
    updater.disconnectForUpdate = _disconnectForAppUpdate;
    updater.networkRoute = _appUpdateNetworkRoute;
    updater.onUpdateActivityChanged = (active) async {
      if (!mounted) return;
      if (active) await _invalidateAndroidQuickConnect();
      if (mounted) _publishQuickActions();
    };
    unawaited(_quickActions.start(onAction: (action) async {
      if (!mounted) return;
      if (action == SystemQuickAction.disconnect) {
        await _stopConnection();
      } else if (_canQuickConnect) {
        await _toggleConnection();
      }
    }));
    unawaited(_loadDiagnosticClientVersion());
    // A provisional default until both the menu and source list are available.
    _activeSubscriptionKey =
        widget.authToken != null || _primaryProfiles.isNotEmpty
            ? 'oksana'
            : _freeSubscriptionKey;
    _observeRuntime(_runtime.snapshot);
    _diagnosticSubscription = _runtime.changes.listen((state) {
      _runtimeStatusObserved = true;
      _observeRuntime(state);
      _publishQuickActions();
    });
    _primarySubscriptionError = widget.primarySubscriptionError;
    _primaryMetadata = widget.primaryMetadata;
    if (widget.primaryFromCache) _cachedSources.add('oksana');
    _selectedThemeMode = widget.themeMode;
    if (widget.authToken != null && _accountProfile == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refreshAccount());
      });
    }
    unawaited(_restoreVpnMode());
    if (_profiles.isNotEmpty) {
      _selectedProfile = _profiles.first;
      _scheduleSubscriptionUpdate('oksana', _primaryMetadata);
    }
    if (widget.authToken != null && _primaryProfiles.isEmpty) {
      _scheduleSubscriptionUpdate('oksana', _primaryMetadata,
          delay: const Duration(minutes: 5));
    }
    unawaited(_restoreMenu());
    unawaited(_restoreExternalSubscriptions());
    unawaited(_restoreFavoriteProfiles());
  }

  Future<void> _refreshAccount() async {
    final token = widget.authToken;
    if (token == null || _refreshingAccount) return;
    setState(() {
      _refreshingAccount = true;
      _accountError = null;
    });
    try {
      await _invalidateAndroidQuickConnect();
      final profile = await _authApi.fetchProfile(token);
      if (!mounted) return;
      setState(() {
        _accountProfile = profile;
        _accountError = null;
      });
    } on AuthApiException catch (error) {
      if (error.accessDenied) {
        try {
          await _profileCache.evict(SubscriptionProfileCache.mainKey(token));
        } catch (_) {}
        _primaryProfiles.clear();
        _cachedSources.remove('oksana');
        if (_intendedSubscriptionKey == 'oksana') _clearConnectionIntent();
      }
      if (mounted)
        setState(() {
          _accountError = error.message;
          _selectAvailableSubscription();
        });
    } catch (_) {
      if (mounted) {
        setState(() => _accountError = 'Не удалось обновить данные аккаунта.');
      }
    } finally {
      if (mounted) setState(() => _refreshingAccount = false);
    }
  }

  Future<void> _restoreVpnMode() async {
    try {
      final mode = await _settingsStore.readVpnMode();
      final themeMode = await _settingsStore.readThemeMode();
      final profilePingMode = await _settingsStore.readProfilePingMode();
      final httpPingTarget = await _settingsStore.readHttpPingTarget();
      final connectionPolicy = await _settingsStore.readConnectionPolicy();
      final routingSettings = await _settingsStore.readRoutingSettings();
      final globalDnsSettings = await _settingsStore.readGlobalDnsSettings();
      final localSocksAuthSettings =
          await _settingsStore.readLocalSocksAuthSettings();
      if (!mounted) return;
      setState(() {
        if (mode != null && _runtime.supports(mode)) _selectedMode = mode;
        if (!_runtime.supports(_selectedMode) &&
            _runtime.supports(VpnMode.tun)) {
          _selectedMode = VpnMode.tun;
        } else if (!_runtime.supports(_selectedMode) &&
            _runtime.supports(VpnMode.proxy)) {
          _selectedMode = VpnMode.proxy;
        }
        if (themeMode != null) _selectedThemeMode = themeMode;
        if (profilePingMode != null) _profilePingMode = profilePingMode;
        _httpPingTarget = httpPingTarget;
        _connectionPolicy = connectionPolicy;
        _routingSettings = routingSettings;
        _globalDnsSettings = globalDnsSettings;
        _localSocksAuthSettings = localSocksAuthSettings;
        _connectionSettingsLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _localSocksAuthSettings = LocalSocksAuthSettings.createSecureDefault();
        _connectionSettingsLoaded = true;
      });
    } finally {
      _publishQuickActions();
    }
  }

  Future<void> _restoreFavoriteProfiles() async {
    try {
      final favorites = await _subscriptionStore.readFavoriteProfiles();
      if (!mounted) return;
      setState(() {
        for (final entry in favorites.entries) {
          final existing =
              _favoriteProfilesBySubscription.putIfAbsent(entry.key, () => {});
          existing.addAll(entry.value);
        }
      });
    } catch (_) {
      // Favorites remain available for the current session if storage fails.
    }
  }

  bool _isFavorite(SubscriptionProfile profile) {
    final subscriptionKey = _activeSubscriptionKey;
    if (subscriptionKey == null) return false;
    return _favoriteProfilesBySubscription[subscriptionKey]
            ?.contains(profile.favoriteKey) ??
        false;
  }

  Future<void> _toggleFavorite(SubscriptionProfile profile) async {
    final subscriptionKey = _activeSubscriptionKey;
    if (subscriptionKey == null || _savingFavorites) return;

    final previous = Set<String>.of(
      _favoriteProfilesBySubscription[subscriptionKey] ?? const {},
    );
    final updated = Set<String>.of(previous);
    if (!updated.add(profile.favoriteKey)) {
      updated.remove(profile.favoriteKey);
    }

    setState(() {
      _favoriteProfilesBySubscription[subscriptionKey] = updated;
      _savingFavorites = true;
    });
    try {
      await _subscriptionStore.saveFavoriteProfiles(
        _favoriteProfilesBySubscription.map(
          (key, value) => MapEntry(key, Set<String>.of(value)),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          if (previous.isEmpty) {
            _favoriteProfilesBySubscription.remove(subscriptionKey);
          } else {
            _favoriteProfilesBySubscription[subscriptionKey] = previous;
          }
        });
        _showMessage('Не удалось сохранить избранное.');
      }
    } finally {
      if (mounted) setState(() => _savingFavorites = false);
    }
  }

  Future<void> _restoreMenu() async {
    await _menu.restore();
    if (!mounted) return;
    setState(() {
      _restoreSelection = true;
      _selectAvailableSubscription();
    });
    _publishQuickActions();
  }

  Future<void> _restoreExternalSubscriptions() async {
    var urls = <String>[freeSubscriptionUrl];
    try {
      urls = SubscriptionStore.withManagedFree(
          await _subscriptionStore.readExternalSubscriptions());
      _fallbackUrls.addAll(await _fallbackStore.read());
      _fallbackUrls.removeWhere((key, _) => !urls.contains(key));
      try {
        await _profileCache.retainExternal(urls);
      } catch (_) {}
      _externalStoreLoaded = true;
    } catch (_) {
      _externalStoreLoaded = false;
    }
    if (!mounted) return;
    await _refreshAllExternal(urls);
  }

  Future<SubscriptionLoadResult> _loadExternal(String url,
      {bool importing = false}) async {
    final cacheKey = SubscriptionProfileCache.externalKey(url);
    try {
      final loaded = await _fallbackLoader.external(url, _fallbackUrls[url]);
      if (mounted && (_externalUrls.contains(url) || importing)) {
        _cachedSources.remove(url);
        if (loaded.usedFallback) {
          _fallbackActive.add(url);
        } else {
          _fallbackActive.remove(url);
        }
        if (!importing) await _profileCache.save(cacheKey, loaded.result);
      }
      return loaded.result;
    } on SubscriptionApiException catch (error) {
      if (error.accessDenied) {
        try {
          await _profileCache.evict(cacheKey);
        } catch (_) {}
        _externalProfilesByUrl.remove(url);
        _externalMetadataByUrl.remove(url);
        _cachedSources.remove(url);
        _fallbackActive.remove(url);
      } else if (!error.retryable && !importing) {
        _externalProfilesByUrl.remove(url);
        _externalMetadataByUrl.remove(url);
        _cachedSources.remove(url);
        _fallbackActive.remove(url);
      } else if (error.retryable && !importing && _externalUrls.contains(url)) {
        if ((_externalProfilesByUrl[url]?.isNotEmpty ?? false)) {
          _cachedSources.add(url);
          rethrow;
        }
        final cached = await _profileCache.read(cacheKey);
        if (cached != null) {
          _cachedSources.add(url);
          _fallbackActive.remove(url);
          return cached;
        }
      }
      rethrow;
    }
  }

  Future<SubscriptionLoadResult> _loadMain(String uuid, String token) async {
    final key = SubscriptionProfileCache.mainKey(token);
    try {
      final loaded = await _fallbackLoader.main(uuid);
      if (mounted) {
        _cachedSources.remove('oksana');
        if (loaded.usedFallback) {
          _fallbackActive.add('oksana');
        } else {
          _fallbackActive.remove('oksana');
        }
        await _profileCache.save(key, loaded.result);
      }
      return loaded.result;
    } on SubscriptionApiException catch (error) {
      if (error.accessDenied) {
        try {
          await _profileCache.evict(key);
        } catch (_) {}
        _primaryProfiles.clear();
        _cachedSources.remove('oksana');
      } else if (!error.retryable) {
        _primaryProfiles.clear();
        _cachedSources.remove('oksana');
      } else if (error.retryable) {
        if (_primaryProfiles.isNotEmpty) {
          _cachedSources.add('oksana');
          rethrow;
        }
        final cached = await _profileCache.read(key);
        if (cached != null) {
          _cachedSources.add('oksana');
          return cached;
        }
      }
      rethrow;
    }
  }

  Map<String, List<SubscriptionProfile>> _subscriptionSets() {
    final sets = <String, List<SubscriptionProfile>>{};
    if (widget.authToken != null || _primaryProfiles.isNotEmpty) {
      sets['oksana'] = _primaryProfiles;
    }
    for (final url in _externalUrls) {
      final profiles = _externalProfilesByUrl[url];
      if (SubscriptionStore.isManagedFree(url)) {
        sets[_freeSubscriptionKey] = profiles ?? const [];
      } else {
        sets['external:$url'] = profiles ?? const [];
      }
    }
    return sets;
  }

  SubscriptionMetadata _metadataFor(String? key) {
    if (key == 'oksana') return _primaryMetadata;
    if (key != null && key.startsWith('external:')) {
      return _externalMetadataByUrl[key.substring('external:'.length)] ??
          const SubscriptionMetadata();
    }
    return const SubscriptionMetadata();
  }

  String _subscriptionName(String key) {
    if (key == 'oksana') return 'Основная подписка';
    if (key == 'external:$freeSubscriptionUrl') return 'Бесплатная подписка';
    final source = key.substring('external:'.length);
    if (ProfileImportParser.isLocalSource(source))
      return ProfileImportParser.displayLabel(source);
    final title = _metadataFor(key).title;
    if (title != null && title.isNotEmpty) return title;
    final index = _externalUrls.indexOf(key.substring('external:'.length));
    return index < 0 ? 'Сторонняя подписка' : 'Сторонняя подписка ${index + 1}';
  }

  void _selectAvailableSubscription() {
    // A refresh may replace provider profiles while the native connection is
    // running. Keep the actual running configuration pinned until disconnect,
    // but show all other fresh configurations immediately.
    final phase = _runtime.snapshot.phase;
    if (_switchingServer ||
        phase == VpnRuntimePhase.starting ||
        phase == VpnRuntimePhase.stopping) {
      return;
    }
    if (phase == VpnRuntimePhase.running &&
        _selectedProfile != null &&
        !_unidentifiedBackgroundSession) {
      final current = _selectedProfile!;
      final fresh = List<SubscriptionProfile>.of(
          _subscriptionSets()[_activeSubscriptionKey] ?? const []);
      final same =
          fresh.indexWhere((p) => p.favoriteKey == current.favoriteKey);
      if (same < 0) {
        fresh.insert(0, current);
      } else {
        fresh[same] = current;
      }
      _profiles = fresh;
      return;
    }

    final previousKey = _activeSubscriptionKey;
    final previousProfile = _selectedProfile;
    final sets = _subscriptionSets();
    final restoring =
        _restoreSelection && !_connectionDesired && !_connectionOperation;
    final preferred = restoring && (!widget.forceFreeOnEntry || _manualSource)
        ? _menu.preferredSource(sets.keys)
        : null;
    final key = preferred ??
        (sets.containsKey(previousKey)
            ? previousKey
            : sets.containsKey(_freeSubscriptionKey)
                ? _freeSubscriptionKey
                : sets.keys.firstOrNull);
    // The list of registered sources may arrive after the menu.
    if (restoring && (_externalStoreLoaded || !_loadingExternal)) {
      _restoreSelection = false;
    }
    _activeSubscriptionKey = key;
    _profiles = List.of(sets[key] ?? const <SubscriptionProfile>[]);
    if (restoring ||
        previousKey != key ||
        !_profiles.contains(previousProfile)) {
      _selectedProfile = (key == null ? null : _menu.resolve(key, _profiles)) ??
          (previousKey == key && _profiles.contains(previousProfile)
              ? previousProfile
              : _profiles.firstOrNull);
    }
  }

  String _emptySubscriptionMessage() {
    final key = _activeSubscriptionKey;
    if (key == _freeSubscriptionKey) {
      return _loadingExternal
          ? 'Загружаем бесплатную подписку…'
          : 'В бесплатной подписке нет доступных конфигураций.';
    }
    if (key == 'oksana') {
      return _primarySubscriptionError ??
          'В основной подписке нет доступных конфигураций.';
    }
    return 'В выбранной подписке нет доступных конфигураций.';
  }

  Future<Map<String, SubscriptionLoadResult>> _fetchExternal(List<String> urls,
      {bool progressive = false}) async {
    final profilesByUrl = <String, SubscriptionLoadResult>{};
    await Future.wait(urls.toSet().map((url) async {
      try {
        final loaded = await _loadExternal(url);
        profilesByUrl[url] = loaded;
        _clearExternalFetchError(url);
        if (progressive && mounted) {
          setState(() {
            _mergeExternalResults({url: loaded});
            _selectAvailableSubscription();
          });
        }
      } on SubscriptionApiException catch (error) {
        _externalFetchErrors[url] = error.message;
        _externalError = error.message;
      }
    }));
    return profilesByUrl;
  }

  void _clearExternalFetchError(String url) {
    final old = _externalFetchErrors.remove(url);
    if (old == null) return;
    final remaining = _externalFetchErrors.values.firstOrNull;
    if (_externalError == old) _externalError = remaining;
    if (_subscriptionError == old) _subscriptionError = remaining;
  }

  Future<void> _refreshAllExternal(List<String> urls) async {
    setState(() {
      _loadingExternal = true;
      _externalError = null;
      _externalUrls = SubscriptionStore.withManagedFree(urls);
      _selectAvailableSubscription();
    });
    await _invalidateAndroidQuickConnect();
    final externalProfiles =
        await _fetchExternal(_externalUrls, progressive: true);
    if (!mounted) return;
    setState(() {
      _mergeExternalResults(externalProfiles);
      _scheduleExternalUpdates(externalProfiles);
      _loadingExternal = false;
      _selectAvailableSubscription();
      if (!_externalStoreLoaded) {
        _externalError ??= 'Не удалось прочитать список сторонних подписок.';
      }
    });
  }

  void _mergeExternalResults(
    Map<String, SubscriptionLoadResult> sources,
  ) {
    _externalProfilesByUrl
        .removeWhere((url, _) => !_externalUrls.contains(url));
    _externalMetadataByUrl
        .removeWhere((url, _) => !_externalUrls.contains(url));
    _externalFetchErrors.removeWhere((url, _) => !_externalUrls.contains(url));
    for (final entry in sources.entries) {
      _externalProfilesByUrl[entry.key] = entry.value.profiles;
      _externalMetadataByUrl[entry.key] = entry.value.metadata;
    }
  }

  void _scheduleExternalUpdates(
    Map<String, SubscriptionLoadResult> sources,
  ) {
    final activeUrls = sources.keys.toSet();
    final removed = _subscriptionTimers.keys
        .where((key) =>
            key.startsWith('external:') &&
            !_externalUrls.contains(key.substring('external:'.length)))
        .toList();
    for (final key in removed) {
      _subscriptionTimers.remove(key)?.cancel();
    }
    for (final url in _externalUrls) {
      final key = 'external:$url';
      final metadata = sources[url]?.metadata ?? _externalMetadataByUrl[url];
      if (!activeUrls.contains(url)) {
        if (SubscriptionStore.isManagedFree(url)) {
          _scheduleSubscriptionUpdate(
              key, metadata ?? const SubscriptionMetadata(),
              delay: metadata?.refreshInterval ?? const Duration(minutes: 5));
        } else if (metadata != null) {
          _scheduleSubscriptionUpdate(key, metadata);
        }
        continue;
      }
      _scheduleSubscriptionUpdate(key, metadata!);
    }
  }

  void _scheduleSubscriptionUpdate(
    String key,
    SubscriptionMetadata metadata, {
    Duration? delay,
  }) {
    _subscriptionTimers.remove(key)?.cancel();
    if (!mounted) return;
    final managed = key == 'external:$freeSubscriptionUrl' || key == 'oksana';
    final source = key.startsWith('external:') ? key.substring(9) : key;
    final interval = delay ??
        (_cachedSources.contains(source) ? const Duration(minutes: 5) : null) ??
        metadata.refreshInterval ??
        (managed ? const Duration(hours: 1) : null);
    if (interval == null) return;
    _subscriptionTimers[key] = Timer(
      interval,
      () => unawaited(_autoRefreshSubscription(key)),
    );
  }

  Future<void> _autoRefreshSubscription(String key) async {
    if (!mounted) return;
    if (!_canRefreshSubscriptions) {
      _scheduleSubscriptionUpdate(
        key,
        _metadataFor(key),
        delay: const Duration(minutes: 5),
      );
      return;
    }

    setState(() => _autoRefreshingKeys.add(key));
    try {
      await _invalidateAndroidQuickConnect();
      if (key == 'oksana') {
        final token = widget.authToken;
        if (token == null) return;
        final account = await _authApi.fetchProfile(token);
        final loaded = await _loadMain(account.uuid, token);
        if (!mounted) return;
        setState(() {
          _accountProfile = account;
          _accountError = null;
          _primaryProfiles
            ..clear()
            ..addAll(loaded.profiles);
          _primaryMetadata = loaded.metadata;
          _primarySubscriptionError = null;
          _selectAvailableSubscription();
          _pingResults.clear();
        });
        _scheduleSubscriptionUpdate(key, loaded.metadata);
        return;
      }

      final url = key.substring('external:'.length);
      if (!_externalUrls.contains(url)) return;
      final loaded = await _loadExternal(url);
      if (!mounted || !_externalUrls.contains(url)) return;
      setState(() {
        _clearExternalFetchError(url);
        _externalProfilesByUrl[url] = loaded.profiles;
        _externalMetadataByUrl[url] = loaded.metadata;
        _selectAvailableSubscription();
        _pingResults.clear();
      });
      _scheduleSubscriptionUpdate(key, loaded.metadata);
    } on AuthApiException catch (error) {
      if (error.accessDenied) {
        final token = widget.authToken;
        if (token != null) {
          try {
            await _profileCache.evict(SubscriptionProfileCache.mainKey(token));
          } catch (_) {}
        }
        _primaryProfiles.clear();
        _cachedSources.remove('oksana');
      }
      if (mounted)
        setState(() {
          _subscriptionError = error.message;
          _selectAvailableSubscription();
        });
      _scheduleSubscriptionUpdate(key, _metadataFor(key),
          delay:
              _metadataFor(key).refreshInterval ?? const Duration(minutes: 5));
    } on SubscriptionApiException catch (error) {
      if (mounted) {
        setState(() {
          if (key.startsWith('external:')) {
            _externalFetchErrors[key.substring('external:'.length)] =
                error.message;
            _externalError = error.message;
          }
          _subscriptionError = error.message;
          _selectAvailableSubscription();
        });
      }
      _scheduleSubscriptionUpdate(key, _metadataFor(key),
          delay:
              _metadataFor(key).refreshInterval ?? const Duration(minutes: 5));
    } catch (_) {
      _scheduleSubscriptionUpdate(key, _metadataFor(key),
          delay:
              _metadataFor(key).refreshInterval ?? const Duration(minutes: 5));
    } finally {
      if (mounted) {
        setState(() => _autoRefreshingKeys.remove(key));
      } else {
        _autoRefreshingKeys.remove(key);
      }
    }
  }

  _ConnectionPreferences get _savedPreferences => (
        mode: _selectedMode,
        routing: _routingSettings,
        dns: _globalDnsSettings,
        socks: _localSocksAuthSettings,
        policy: _connectionPolicy,
        pingMode: _profilePingMode,
        httpTarget: _httpPingTarget,
      );

  _ConnectionPreferences get _effectivePreferences =>
      _sessionPreferences ?? _savedPreferences;

  bool get _hasPendingConnectionSettings {
    final active = _sessionPreferences;
    if (active == null) {
      // A reopened background session has no confirmed settings snapshot.
      return _runtime.snapshot.phase == VpnRuntimePhase.running;
    }
    return !_sameConnectionPreferences(active, _savedPreferences);
  }

  bool _sameConnectionPreferences(
          _ConnectionPreferences active, _ConnectionPreferences saved) =>
      active.mode == saved.mode &&
      (identical(active.routing, saved.routing) ||
          _canonicalRoutingSettings(active.routing) ==
              _canonicalRoutingSettings(saved.routing)) &&
      active.dns.encode() == saved.dns.encode() &&
      active.socks.encode() == saved.socks.encode() &&
      active.policy.encode() == saved.policy.encode() &&
      active.pingMode == saved.pingMode &&
      active.httpTarget == saved.httpTarget;

  void _armConnectionIntent(SubscriptionProfile profile,
      {_ConnectionPreferences? preferences}) {
    final previous = _effectivePreferences;
    _sessionPreferences = preferences ?? _savedPreferences;
    if (previous.pingMode != _sessionPreferences!.pingMode ||
        previous.httpTarget != _sessionPreferences!.httpTarget) {
      _pingGeneration++;
      _pingResults.clear();
    }
    _intentGeneration++;
    _connectionDesired = true;
    _desktopNetworkRecovery = false;
    _desktopNetworkOnline = true;
    _desktopNetworkMonitor?.reset();
    _intendedSubscriptionKey = _activeSubscriptionKey;
    _intendedProfile = profile;
    _recovery.arm();
    _healthFailures = 0;
  }

  void _clearConnectionIntent() {
    _intentGeneration++;
    _connectionDesired = false;
    _intendedSubscriptionKey = null;
    _intendedProfile = null;
    final previous = _sessionPreferences;
    _sessionPreferences = null;
    if (previous != null &&
        (previous.pingMode != _profilePingMode ||
            previous.httpTarget != _httpPingTarget)) {
      _pingGeneration++;
      _pingResults.clear();
    }
    _recovery.disarm();
    _healthTimer?.cancel();
    _healthTimer = null;
    _desktopNetworkTimer?.cancel();
    _desktopNetworkTimer = null;
    _desktopNetworkMonitor?.reset();
    _desktopNetworkRecovery = false;
    _desktopNetworkOnline = true;
    _healthFailures = 0;
  }

  bool _validIntent(int generation) =>
      mounted &&
      _connectionDesired &&
      generation == _intentGeneration &&
      _activeSubscriptionKey == _intendedSubscriptionKey;

  bool _nonRetryable(VpnRuntimeSnapshot state) {
    final diagnostic = state.diagnostic ?? _lastDiagnostic;
    final code = diagnostic?.code ?? '';
    if (code == 'permission' ||
        code == 'cancelled' ||
        code == 'revoked' ||
        code == 'unsupported' ||
        code.startsWith('install_')) return true;
    return diagnostic?.stage.startsWith('install_') == true;
  }

  Future<void> _connectIntended(
      SubscriptionProfile profile, int generation) async {
    if (!_validIntent(generation)) return;
    setState(() {
      _selectedProfile = profile;
      _intendedProfile = profile;
    });
    final preferences = _sessionPreferences!;
    await _runtime.connect(profile, preferences.mode,
        routingSettings: preferences.routing,
        globalDnsSettings: preferences.dns,
        localSocksAuthSettings: preferences.socks);
    // A native notification STOP may arrive while connect is awaiting.
    if (!_validIntent(generation) &&
        _runtime.snapshot.phase == VpnRuntimePhase.running) {
      await _runtime.disconnect();
    }
  }

  Future<List<SubscriptionProfile>> _rankProfiles(
      List<SubscriptionProfile> candidates, int generation) async {
    if (_runtime is! VpnConnectivityProbe) return const [];
    final target = Uri.parse(_effectivePreferences.httpTarget);
    return _fastestSelector.workingProfiles(
        candidates: candidates,
        probe: (profile) => (_runtime as VpnConnectivityProbe)
            .probeConnectivity(profile, target),
        isCurrent: () => _validIntent(generation));
  }

  Future<void> _stopConnection() async {
    _clearConnectionIntent();
    if (mounted) setState(() {});
    if (_runtime.snapshot.phase == VpnRuntimePhase.running ||
        _runtime.snapshot.phase == VpnRuntimePhase.starting ||
        _runtime.snapshot.phase == VpnRuntimePhase.error) {
      try {
        await _runtime.disconnect();
      } catch (error) {
        _recordConnectionError(error);
      }
    }
    if (mounted) {
      // A fastest/failover candidate belongs only to the completed session.
      _restoreSelection = true;
      setState(_selectAvailableSubscription);
    }
    _publishQuickActions();
  }

  bool _subscriptionExpired(String? key) {
    final expiry = _metadataFor(key).expiresAt;
    return expiry != null &&
        expiry > 0 &&
        expiry <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  Future<void> _toggleConnection() async {
    if (windowsUpdateHandoffActive ||
        AppUpdateService.instance.updateInProgress) return;
    if (!_connectionSettingsLoaded) {
      _showMessage('Загружаем настройки подключения…');
      return;
    }
    final phase = _runtime.snapshot.phase;
    if (_runtime.snapshot.networkRecovering ||
        phase == VpnRuntimePhase.running ||
        (_connectionDesired &&
            (_recovery.pending || _choosingFastest || _recoveringConnection))) {
      await _stopConnection();
      return;
    }
    if (!_selectionReady ||
        _savingConnectionSettings ||
        _connectionOperation ||
        _switchingServer ||
        phase == VpnRuntimePhase.starting ||
        phase == VpnRuntimePhase.stopping) return;
    final selectedProfile = _selectedProfile;
    if (_subscriptionExpired(_activeSubscriptionKey)) {
      _showMessage('Срок действия выбранной подписки истёк.');
      return;
    }
    final candidates = _subscriptionSets()[_activeSubscriptionKey] ??
        const <SubscriptionProfile>[];
    if (selectedProfile == null || !candidates.contains(selectedProfile)) {
      _showMessage(_emptySubscriptionMessage());
      return;
    }
    _armConnectionIntent(selectedProfile);
    final generation = _intentGeneration;
    setState(() {
      _connectionOperation = true;
      _preparingGeneration = generation;
    });
    try {
      _publishQuickActions();
      await _invalidateAndroidQuickConnect();
      if (!_validIntent(generation)) return;
      var profile = selectedProfile;
      if (_effectivePreferences.policy.fastest &&
          _runtime is VpnConnectivityProbe) {
        setState(() => _choosingFastest = true);
        final ranked = await _rankProfiles(List.of(candidates), generation);
        if (!_validIntent(generation)) return;
        if (ranked.isEmpty) {
          _clearConnectionIntent();
          _showMessage(
              'Не найден доступный сервер в выбранной подписке. Выберите его вручную.');
          return;
        }
        profile = ranked.first;
      }
      if (mounted) setState(() => _choosingFastest = false);
      if (_runtime.snapshot.phase == VpnRuntimePhase.error)
        await _runtime.disconnect();
      await _connectIntended(profile, generation);
    } catch (error) {
      _recordConnectionError(error);
    } finally {
      _connectionOperation = false;
      if (_preparingGeneration == generation) _preparingGeneration = null;
      if (mounted) setState(() => _choosingFastest = false);
      _publishQuickActions();
      if (_validIntent(generation) &&
          _runtime.snapshot.phase != VpnRuntimePhase.running)
        _scheduleRecovery();
    }
  }

  void _scheduleRecovery({bool immediate = false}) {
    if (!mounted ||
        !_connectionDesired ||
        (!_effectivePreferences.policy.recoveryEnabled &&
            !_desktopNetworkRecovery) ||
        (_desktopNetworkRecovery && !_desktopNetworkOnline) ||
        _connectionOperation ||
        _switchingServer) return;
    final state = _runtime.snapshot;
    if (state.phase != VpnRuntimePhase.error &&
        state.phase != VpnRuntimePhase.disconnected) return;
    if (_nonRetryable(state)) {
      _clearConnectionIntent();
      return;
    }
    if (_recovery.exhausted) {
      _clearConnectionIntent();
      if (mounted) setState(() {});
      _showMessage(
          'Автоматическое переподключение не удалось. Выберите сервер вручную.');
      return;
    }
    final generation = _intentGeneration;
    if (_recovery.schedule(() => _recoverConnection(generation),
            immediate: immediate) &&
        mounted) setState(() {});
  }

  Future<void> _recoverConnection(int generation) async {
    if (!_validIntent(generation) ||
        _connectionOperation ||
        _switchingServer ||
        (!_effectivePreferences.policy.recoveryEnabled &&
            !_desktopNetworkRecovery) ||
        (_desktopNetworkRecovery && !_desktopNetworkOnline)) return;
    final state = _runtime.snapshot;
    if (state.phase != VpnRuntimePhase.error &&
        state.phase != VpnRuntimePhase.disconnected) return;
    final key = _intendedSubscriptionKey;
    final old = _intendedProfile;
    final candidates =
        _subscriptionSets()[key] ?? const <SubscriptionProfile>[];
    if (key == null || candidates.isEmpty || _subscriptionExpired(key)) {
      _clearConnectionIntent();
      return;
    }
    _connectionOperation = true;
    _publishQuickActions();
    if (mounted)
      setState(() {
        _switchingServer = true;
        _recoveringConnection = true;
      });
    try {
      SubscriptionProfile? profile;
      if (!_desktopNetworkRecovery &&
          _effectivePreferences.policy.failover &&
          _runtime is VpnConnectivityProbe) {
        final alternatives =
            candidates.where((p) => p.favoriteKey != old?.favoriteKey).toList();
        final ranked = await _rankProfiles(alternatives, generation);
        profile = ranked.firstOrNull;
      }
      if (!_validIntent(generation)) return;
      if (profile == null &&
          (_desktopNetworkRecovery || _effectivePreferences.policy.reconnect)) {
        profile = candidates
            .where((p) => p.favoriteKey == old?.favoriteKey)
            .firstOrNull;
      }
      if (profile == null) {
        // Retry probes with backoff, but never silently switch provider.
        return;
      }
      if (state.phase == VpnRuntimePhase.error) await _runtime.disconnect();
      if (_validIntent(generation)) await _connectIntended(profile, generation);
    } catch (error) {
      _recordConnectionError(error);
    } finally {
      _connectionOperation = false;
      if (mounted)
        setState(() {
          _switchingServer = false;
          _recoveringConnection = false;
        });
      _publishQuickActions();
      if (_validIntent(generation) &&
          _runtime.snapshot.phase != VpnRuntimePhase.running)
        _scheduleRecovery();
    }
  }

  void _startDesktopNetworkMonitoring() {
    if (_desktopNetworkMonitor == null || _desktopNetworkTimer != null) return;
    _desktopNetworkTimer = Timer.periodic(const Duration(seconds: 5),
        (_) => unawaited(_pollDesktopNetwork()));
    unawaited(_pollDesktopNetwork());
  }

  Future<void> _pollDesktopNetwork() async {
    final monitor = _desktopNetworkMonitor;
    if (monitor == null || !_connectionDesired || _desktopNetworkSampling) {
      return;
    }

    final generation = _intentGeneration;
    _desktopNetworkSampling = true;
    try {
      final change = await monitor.sample();
      if (!_validIntent(generation)) return;
      if (change == DesktopNetworkChange.offline) {
        _desktopNetworkOnline = false;
        return;
      }
      if (change == DesktopNetworkChange.changed) {
        _desktopNetworkOnline = true;
        _desktopNetworkRecovery = true;
        _healthFailures = 0;
        _lastHealthCheck = null;
      }
      if (!_desktopNetworkRecovery ||
          !_desktopNetworkOnline ||
          AppUpdateService.instance.updateInProgress) {
        return;
      }

      final phase = _runtime.snapshot.phase;
      if (phase == VpnRuntimePhase.running) {
        await _checkConnectionHealth(networkHandoff: true);
      } else if (phase == VpnRuntimePhase.error ||
          phase == VpnRuntimePhase.disconnected) {
        _scheduleRecovery(immediate: true);
      }
    } finally {
      _desktopNetworkSampling = false;
    }
  }

  void _scheduleHealthMonitoring() {
    _healthTimer?.cancel();
    _healthTimer = null;
    if (!_connectionDesired || !_effectivePreferences.policy.recoveryEnabled)
      return;
    _healthTimer = Timer.periodic(const Duration(seconds: 45),
        (_) => unawaited(_checkConnectionHealth()));
  }

  Future<void> _checkConnectionHealth({bool networkHandoff = false}) async {
    if (!mounted ||
        AppUpdateService.instance.updateInProgress ||
        !_connectionDesired ||
        (!_effectivePreferences.policy.recoveryEnabled && !networkHandoff) ||
        _healthChecking ||
        _connectionOperation ||
        _switchingServer ||
        _pinging ||
        _runtime.snapshot.phase != VpnRuntimePhase.running) return;
    final generation = _intentGeneration;
    if (!networkHandoff &&
        _lastHealthCheck != null &&
        DateTime.now().difference(_lastHealthCheck!) <
            const Duration(seconds: 10)) return;
    _lastHealthCheck = DateTime.now();
    _healthChecking = true;
    try {
      final healthy = await _currentCheck.checkConnectivity(
          _effectivePreferences.mode,
          _intendedProfile,
          _runtime.snapshot,
          Uri.parse(_effectivePreferences.httpTarget));
      if (!_validIntent(generation)) return;
      if (healthy == null) {
        if (networkHandoff) _desktopNetworkRecovery = false;
        return;
      }
      if (healthy) {
        _healthFailures = 0;
        if (networkHandoff) _desktopNetworkRecovery = false;
        return;
      }
      if (++_healthFailures < 2) return;
      if (_connectionOperation ||
          _switchingServer ||
          _runtime is! VpnConnectivityProbe) return;
      // A test website outage is not proof the VPN is broken. Before tearing
      // down a running route, prove that at least one permitted profile works.
      final candidates = _subscriptionSets()[_intendedSubscriptionKey] ??
          const <SubscriptionProfile>[];
      if (_subscriptionExpired(_intendedSubscriptionKey)) return;
      final checkCandidates =
          !networkHandoff && _effectivePreferences.policy.failover
          ? candidates
          : candidates
              .where((p) => p.favoriteKey == _intendedProfile?.favoriteKey)
              .toList();
      final ranked = await _rankProfiles(List.of(checkCandidates), generation);
      if (ranked.isEmpty ||
          !_validIntent(generation) ||
          (networkHandoff && !_desktopNetworkOnline) ||
          AppUpdateService.instance.updateInProgress ||
          _connectionOperation ||
          _switchingServer) return;
      _connectionOperation = true;
      _publishQuickActions();
      if (mounted) setState(() => _switchingServer = true);
      try {
        await _runtime.disconnect();
      } catch (error) {
        _recordConnectionError(error);
      } finally {
        _connectionOperation = false;
        if (mounted) setState(() => _switchingServer = false);
      }
      if (_validIntent(generation)) _scheduleRecovery(immediate: true);
    } finally {
      _healthChecking = false;
      _publishQuickActions();
    }
  }

  Future<void> _inspectCurrentConnection() async {
    final state = _runtime.snapshot;
    final preferences = _sessionPreferences;
    if (preferences == null) {
      _showMessage('Переподключите VPN перед проверкой текущего соединения.');
      return;
    }
    final mode = preferences.mode;
    final profile = _selectedProfile;
    if (!_currentCheck.supports(mode, profile, state)) {
      _showMessage(
          'Для проверки в режиме прокси требуется активный локальный HTTP-порт. Прямой запрос не отправлен.');
      return;
    }
    final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Проверить IP и страну?'),
              content: const Text(
                  'Один HTTPS-запрос к ipwho.is покажет, какой IP видит сервис. Он получит IP этого запроса, но не данные подписки. При раздельной маршрутизации запрос может идти напрямую.'),
              actionsOverflowButtonSpacing: 8,
              actions: [
                FilledButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Отмена')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Проверить'))
              ],
            ));
    if (!mounted ||
        approved != true ||
        _runtime.snapshot.phase != VpnRuntimePhase.running ||
        !identical(_sessionPreferences, preferences) ||
        !identical(_selectedProfile, profile)) return;
    final result =
        await _currentCheck.inspect(mode, profile, _runtime.snapshot);
    if (!mounted ||
        _runtime.snapshot.phase != VpnRuntimePhase.running ||
        !identical(_sessionPreferences, preferences) ||
        !identical(_selectedProfile, profile)) return;
    await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Проверка соединения'),
              content: result == null
                  ? const Text('Не удалось получить ответ от сервиса проверки.')
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('HTTPS-запрос выполнен'),
                        const SizedBox(height: 8),
                        SelectableText('IP: ${result.ip}'),
                        Text(
                            'Страна: ${result.country ?? result.countryCode ?? '—'}'),
                        const SizedBox(height: 8),
                        const Text(
                            'Результат относится к маршруту этого запроса, а не ко всем приложениям.'),
                      ],
                    ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Закрыть'))
              ],
            ));
  }

  Widget _connectionCheckButton() => TextButton.icon(
      onPressed: _inspectCurrentConnection,
      icon: const Icon(Icons.public_rounded, size: 16),
      label: const Text('Проверить IP и соединение'));

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _publishQuickActions();
    if (!_connectionDesired) return;
    unawaited(_pollDesktopNetwork());
    final phase = _runtime.snapshot.phase;
    if (phase == VpnRuntimePhase.running) {
      unawaited(_checkConnectionHealth());
    } else {
      _scheduleRecovery(immediate: true);
    }
  }

  Future<void> _selectProfile(SubscriptionProfile profile) async {
    if (_savingConnectionSettings ||
        _connectionOperation ||
        !_connectionSettingsLoaded ||
        _subscriptionExpired(_activeSubscriptionKey) ||
        !_profiles.contains(profile) ||
        !(_subscriptionSets()[_activeSubscriptionKey]?.contains(profile) ??
            false)) {
      return;
    }
    final phase = _runtime.snapshot.phase;
    if (_savingConnectionSettings ||
        _connectionOperation ||
        _switchingServer ||
        phase == VpnRuntimePhase.starting ||
        phase == VpnRuntimePhase.stopping ||
        (identical(profile, _selectedProfile) &&
            phase == VpnRuntimePhase.running &&
            !_unidentifiedBackgroundSession)) {
      return;
    }

    final shouldStopFirst =
        phase == VpnRuntimePhase.running || phase == VpnRuntimePhase.error;
    _manualSource = true;
    _restoreSelection = false;
    _menu.select(_activeSubscriptionKey!, profile);
    _armConnectionIntent(profile);
    final generation = _intentGeneration;
    _connectionOperation = true;
    _publishQuickActions();
    setState(() {
      _selectedProfile = profile;
      _switchingServer = shouldStopFirst;
    });

    try {
      await _invalidateAndroidQuickConnect();
      if (shouldStopFirst) {
        await _runtime.disconnect();
        if (_runtime.snapshot.phase == VpnRuntimePhase.error) {
          throw VpnRuntimeException(
            _runtime.snapshot.errorMessage ?? 'Не удалось отключить VPN.',
          );
        }
      }
      await _connectIntended(profile, generation);
    } catch (error) {
      _recordConnectionError(error);
    } finally {
      _connectionOperation = false;
      if (mounted) setState(() => _switchingServer = false);
      _publishQuickActions();
      if (_validIntent(generation) &&
          _runtime.snapshot.phase != VpnRuntimePhase.running)
        _scheduleRecovery();
    }
  }

  Future<void> _selectSubscription(String key) async {
    final nextProfiles = _subscriptionSets()[key];
    final phase = _runtime.snapshot.phase;
    if (!_canRefreshSubscriptions || nextProfiles == null) return;
    if (key == _activeSubscriptionKey) {
      // The visible default may still be provisional during a slow read.
      if (!_menu.loaded && !_manualSource) {
        _manualSource = true;
        _menu.select(key);
      }
      return;
    }

    final wasRunning = phase == VpnRuntimePhase.running;
    if (wasRunning && (nextProfiles.isEmpty || _subscriptionExpired(key))) {
      _showMessage(_subscriptionExpired(key)
          ? 'Срок действия выбранной подписки истёк.'
          : 'В выбранной подписке нет доступных конфигураций.');
      return;
    }
    if (wasRunning && !_connectionSettingsLoaded) {
      _showMessage('Загружаем настройки подключения…');
      return;
    }

    _clearConnectionIntent();
    final switchGeneration = _intentGeneration;
    _connectionOperation = true;
    setState(() => _switchingServer = wasRunning);
    _publishQuickActions();
    try {
      await _invalidateAndroidQuickConnect();
      if (wasRunning) {
        await _runtime.disconnect();
        if (_runtime.snapshot.phase != VpnRuntimePhase.disconnected) {
          throw VpnRuntimeException(
            _runtime.snapshot.errorMessage ?? 'Не удалось отключить VPN.',
          );
        }
      }
      // A notification/tile stop during the switch must cancel reconnection.
      if (!mounted || switchGeneration != _intentGeneration) return;
      final profiles =
          List<SubscriptionProfile>.of(_subscriptionSets()[key] ?? const []);
      _manualSource = true;
      _restoreSelection = false;
      _menu.select(key);
      final profile = _menu.resolve(key, profiles) ?? profiles.firstOrNull;
      setState(() {
        _activeSubscriptionKey = key;
        _profiles = profiles;
        _selectedProfile = profile;
        _pingGeneration++;
        _pingResults.clear();
      });
      if (wasRunning && profile != null && !_subscriptionExpired(key)) {
        _armConnectionIntent(profile);
        await _connectIntended(profile, _intentGeneration);
      }
    } catch (error) {
      _recordConnectionError(error);
    } finally {
      _connectionOperation = false;
      if (mounted) setState(() => _switchingServer = false);
      _publishQuickActions();
      if (_connectionDesired &&
          _runtime.snapshot.phase != VpnRuntimePhase.running) {
        _scheduleRecovery();
      }
    }
  }

  Future<void> _pingProfile(SubscriptionProfile profile) async {
    if (!_pingingProfiles.add(profile)) return;
    setState(() {});
    final generation = _pingGeneration;
    final result = await _measureProfile(profile);
    if (mounted) {
      setState(() {
        if (generation == _pingGeneration) _pingResults[profile] = result;
        _pingingProfiles.remove(profile);
      });
    } else {
      _pingingProfiles.remove(profile);
    }
  }

  Future<int> _measureProfile(SubscriptionProfile profile) async {
    try {
      return await ProfilePingService.measure(
        profile: profile,
        mode: _effectivePreferences.pingMode,
        runtime: _runtime,
        httpTestUri: Uri.parse(_effectivePreferences.httpTarget),
      );
    } catch (_) {
      return -1;
    }
  }

  void _selectProfilePingMode(ProfilePingMode mode) {
    if (mode == _profilePingMode) return;
    unawaited(_saveConnectionSetting(
      () => _settingsStore.saveProfilePingMode(mode),
      () {
        _profilePingMode = mode;
        if (_sessionPreferences == null) {
          _pingGeneration++;
          _pingResults.clear();
        }
      },
    ).catchError((Object error) {
      _showMessage(error is VpnRuntimeException
          ? error.message
          : 'Не удалось сохранить способ проверки.');
    }));
  }

  Future<void> _pingAllProfiles() async {
    if (_pingingAll || _profiles.isEmpty || _pingingProfiles.isNotEmpty) return;
    setState(() => _pingingAll = true);
    try {
      await _pingProfiles(List<SubscriptionProfile>.of(_profiles));
    } finally {
      if (mounted) setState(() => _pingingAll = false);
      _publishQuickActions();
    }
  }

  Future<void> _pingGroupProfiles(
    List<SubscriptionProfile> profiles,
  ) async {
    if (_pingingAll || _pingingProfiles.isNotEmpty) return;
    await _pingProfiles(profiles);
  }

  Future<void> _pingProfiles(List<SubscriptionProfile> profiles) async {
    if (profiles.isEmpty || profiles.any(_pingingProfiles.contains)) return;
    setState(() {
      _pingingProfiles.addAll(profiles);
      for (final profile in profiles) {
        _pingResults.remove(profile);
      }
    });

    final generation = _pingGeneration;
    var nextIndex = 0;
    Future<void> worker() async {
      while (nextIndex < profiles.length && generation == _pingGeneration) {
        final profile = profiles[nextIndex++];
        final result = await _measureProfile(profile);
        if (!mounted) return;
        if (generation == _pingGeneration) {
          setState(() => _pingResults[profile] = result);
        }
      }
    }

    final workerCount = profiles.length < 3 ? profiles.length : 3;
    try {
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } finally {
      _pingingProfiles.removeAll(profiles);
      if (mounted) setState(() {});
      _publishQuickActions();
    }
  }

  Future<void> _updateSubscriptions() async {
    final authToken = widget.authToken;
    if (!_canRefreshSubscriptions) {
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _refreshingSubscriptions = true;
      _loadingExternal = true;
      _subscriptionError = null;
      _externalError = null;
    });

    try {
      await _invalidateAndroidQuickConnect();
      List<SubscriptionProfile>? refreshedPrimary;
      SubscriptionMetadata? refreshedPrimaryMetadata;
      AuthProfile? refreshedAccountProfile;
      String? primaryError;
      if (authToken != null) {
        try {
          final account = await _authApi.fetchProfile(authToken);
          refreshedAccountProfile = account;
          final loaded = await _loadMain(account.uuid, authToken);
          refreshedPrimary = loaded.profiles;
          refreshedPrimaryMetadata = loaded.metadata;
        } on AuthApiException catch (error) {
          primaryError = error.message;
          if (error.accessDenied) {
            try {
              await _profileCache
                  .evict(SubscriptionProfileCache.mainKey(authToken));
            } catch (_) {}
            _primaryProfiles.clear();
            _cachedSources.remove('oksana');
          } else if (error.retryable) {
            _cachedSources.add('oksana');
          }
        } on SubscriptionApiException catch (error) {
          primaryError = error.message;
        }
      }

      if (!_externalStoreLoaded) {
        try {
          final stored = await _subscriptionStore.readExternalSubscriptions();
          if (!mounted) return;
          _externalUrls = SubscriptionStore.withManagedFree(stored);
          _externalStoreLoaded = true;
        } catch (_) {
          // Retry again on the next explicit refresh without replacing saved URLs.
        }
      }
      final refreshedExternal = await _fetchExternal(_externalUrls);
      if (!mounted) return;

      setState(() {
        if (refreshedAccountProfile != null) {
          _accountProfile = refreshedAccountProfile;
          _accountError = null;
        }
        if (refreshedPrimary != null) {
          _primaryProfiles
            ..clear()
            ..addAll(refreshedPrimary);
          _primaryMetadata = refreshedPrimaryMetadata!;
          _primarySubscriptionError = null;
          _scheduleSubscriptionUpdate('oksana', refreshedPrimaryMetadata);
        } else if (authToken != null) {
          _primarySubscriptionError = primaryError;
          _scheduleSubscriptionUpdate('oksana', _primaryMetadata,
              delay: const Duration(minutes: 5));
        }
        _mergeExternalResults(refreshedExternal);
        _scheduleExternalUpdates(refreshedExternal);
        _pingResults.clear();
        _loadingExternal = false;
        _selectAvailableSubscription();
        _refreshingSubscriptions = false;
        if (primaryError != null) _subscriptionError = primaryError;
        if (_externalError != null) _subscriptionError ??= _externalError;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _subscriptionError = 'Не удалось обновить подписки.');
      }
    } finally {
      if (mounted && (_loadingExternal || _refreshingSubscriptions)) {
        setState(() {
          _loadingExternal = false;
          _refreshingSubscriptions = false;
          _selectAvailableSubscription();
        });
      }
    }
  }

  Future<void> _addExternalSubscription() async {
    if (!_canModifySubscriptions) return;
    final String url;
    try {
      url = ProfileImportParser.sourceFromInput(_externalUrlController.text);
    } on FormatException catch (error) {
      setState(() => _externalError = error.message);
      return;
    }
    if (url.isEmpty ||
        SubscriptionStore.isManagedFree(url) ||
        _externalUrls.contains(url) ||
        !_canModifySubscriptions) {
      return;
    }
    final urls = SubscriptionStore.withManagedFree([..._externalUrls, url]);
    setState(() {
      _loadingExternal = true;
      _externalError = null;
    });
    try {
      await _invalidateAndroidQuickConnect();
      final loaded = await _loadExternal(url, importing: true);
      await _subscriptionStore.saveExternalSubscriptions(urls);
      await _profileCache.save(
          SubscriptionProfileCache.externalKey(url), loaded);
      if (!mounted) return;
      _externalUrlController.clear();
      setState(() {
        _externalUrls = urls;
        _externalProfilesByUrl[url] = loaded.profiles;
        _externalMetadataByUrl[url] = loaded.metadata;
        _scheduleSubscriptionUpdate('external:$url', loaded.metadata);
        _pingResults.clear();
        _selectAvailableSubscription();
        _loadingExternal = false;
      });
    } on SubscriptionApiException catch (error) {
      if (mounted) {
        setState(() {
          _externalError = error.message;
          _loadingExternal = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _externalError = 'Не удалось сохранить ссылку подписки.';
          _loadingExternal = false;
        });
      }
    }
  }

  Future<void> _removeExternalSubscription(String url) async {
    if (!_canModifySubscriptions ||
        SubscriptionStore.isManagedFree(url) ||
        !_externalUrls.contains(url)) {
      return;
    }
    final key = 'external:$url';
    bool removesConnection() =>
        _runtime.snapshot.phase == VpnRuntimePhase.running &&
        (_activeSubscriptionKey == key ||
            _intendedSubscriptionKey == key ||
            _unidentifiedBackgroundSession);
    final needsDisconnect = removesConnection();
    if (needsDisconnect) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Удалить активную подписку?'),
          content: const Text(
              'Перед удалением текущее VPN-подключение будет отключено.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Отключить и удалить'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    if (!_canModifySubscriptions ||
        !_externalUrls.contains(url) ||
        (!needsDisconnect && removesConnection())) {
      return;
    }

    final disconnect = removesConnection();
    final urls = SubscriptionStore.withManagedFree(
        _externalUrls.where((value) => value != url));
    if (disconnect || _intendedSubscriptionKey == key) {
      _clearConnectionIntent();
    }
    if (disconnect) _connectionOperation = true;
    setState(() {
      _loadingExternal = true;
      _externalError = null;
      if (disconnect) _switchingServer = true;
    });
    _publishQuickActions();
    try {
      await _invalidateAndroidQuickConnect();
      if (disconnect) {
        await _runtime.disconnect();
        if (_runtime.snapshot.phase != VpnRuntimePhase.disconnected) {
          throw const VpnRuntimeException(
              'Не удалось отключить VPN. Подписка не удалена.');
        }
      }
      await _subscriptionStore.saveExternalSubscriptions(urls);
      _menu.remove(key);
      final removedFallback = _fallbackUrls.remove(url);
      _cachedSources.remove(url);
      _fallbackActive.remove(url);
      _subscriptionTimers.remove(key)?.cancel();
      try {
        await _profileCache.evict(SubscriptionProfileCache.externalKey(url));
      } catch (_) {}
      if (removedFallback != null) {
        try {
          await _fallbackStore.save(_fallbackUrls);
        } catch (_) {}
      }
      if (_favoriteProfilesBySubscription.remove(key) != null) {
        try {
          await _subscriptionStore.saveFavoriteProfiles(
            _favoriteProfilesBySubscription
                .map((key, value) => MapEntry(key, Set<String>.of(value))),
          );
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _externalUrls = urls;
        _mergeExternalResults(const {});
        _pingGeneration++;
        _pingResults.clear();
        if (disconnect) _switchingServer = false;
        _selectAvailableSubscription();
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _externalError = error is VpnRuntimeException
              ? error.message
              : 'Не удалось сохранить список подписок.';
        });
      }
    } finally {
      if (disconnect) _connectionOperation = false;
      if (mounted) {
        setState(() {
          _loadingExternal = false;
          if (disconnect) _switchingServer = false;
        });
      }
      _publishQuickActions();
    }
  }

  Future<void> _logout() async {
    final authToken = widget.authToken;
    if (authToken == null) return;
    _quickConnectRevoked = true;
    await _invalidateAndroidQuickConnect();
    _clearConnectionIntent();
    try {
      await _profileCache.clearMain();
    } catch (_) {}
    if (_runtime.snapshot.phase != VpnRuntimePhase.disconnected) {
      await _runtime.disconnect();
    }
    await _authApi.logout(authToken);
    await _menu.clear();
    await _authStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil<void>(
      MaterialPageRoute<void>(
        builder: (_) => SubscriptionScreen(
          themeMode: _selectedThemeMode,
          onThemeModeChanged: widget.onThemeModeChanged,
        ),
      ),
      (_) => false,
    );
  }

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _reconnectNotice;

  void _showReconnectNotice() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (_reconnectNotice != null) messenger.removeCurrentSnackBar();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final media = MediaQuery.of(context);
    final homeVisible = ModalRoute.of(context)?.isCurrent ?? false;
    final compactNavigation = homeVisible && media.size.width < 1180;
    final width = (media.size.width - 32).clamp(0.0, 520.0);
    final horizontal = (media.size.width - width) / 2;
    final controller = messenger.showSnackBar(SnackBar(
      key: const ValueKey('reconnect-settings-notice'),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 5),
      dismissDirection: DismissDirection.horizontal,
      backgroundColor: Colors.transparent,
      elevation: 0,
      padding: EdgeInsets.zero,
      margin: EdgeInsets.fromLTRB(horizontal, 0, horizontal,
          16 + media.viewPadding.bottom + (compactNavigation ? 54 : 0)),
      content: Container(
        key: const ValueKey('reconnect-settings-card'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: theme.cardTheme.color ?? colors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.outline),
        ),
        child: Row(children: [
          Icon(Icons.info_outline_rounded, color: colors.primary),
          const SizedBox(width: 12),
          Expanded(
              child: Text(_reconnectSettingsMessage,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: colors.onSurface))),
        ]),
      ),
    ));
    _reconnectNotice = controller;
    controller.closed.then((_) {
      if (identical(_reconnectNotice, controller)) _reconnectNotice = null;
    });
  }

  void _selectProfileTab() {
    if (_selectedTab != 2) setState(() => _selectedTab = 2);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    _reconnectNotice = null;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openExternalLink(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme.toLowerCase()) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      _showMessage('Ссылка подписки некорректна.');
      return;
    }
    try {
      final opened = await _deepLinkChannel.invokeMethod<bool>(
        'openExternalUrl',
        uri.toString(),
      );
      if (opened != true) _showMessage('Не удалось открыть ссылку.');
    } on PlatformException {
      _showMessage('Не удалось открыть ссылку.');
    }
  }

  Future<void> _changeMode(VpnMode mode) async {
    if (mode == _selectedMode) return;
    if (!_runtime.supports(mode)) {
      throw const VpnRuntimeException('Этот режим недоступен на устройстве.');
    }
    await _saveConnectionSetting(
        () => _settingsStore.saveVpnMode(mode), () => _selectedMode = mode);
  }

  void _setModeFromDesktop(VpnMode mode) {
    unawaited(_changeMode(mode).catchError((Object error) {
      _showMessage(error is VpnRuntimeException
          ? error.message
          : 'Не удалось изменить режим VPN.');
    }));
  }

  Future<void> _changeRoutingSettings(VpnRoutingSettings settings) async {
    if (_canonicalRoutingSettings(_routingSettings) ==
        _canonicalRoutingSettings(settings)) {
      return;
    }
    await _saveConnectionSetting(
        () => _settingsStore.saveRoutingSettings(settings),
        () => _routingSettings = settings);
  }

  Future<void> _changeLocalSocksAuthSettings(
    LocalSocksAuthSettings settings,
  ) async {
    if (_localSocksAuthSettings.encode() == settings.encode()) return;
    if (settings.enabled && settings.validationError != null) {
      throw VpnRuntimeException(settings.validationError!);
    }
    await _saveConnectionSetting(
        () => _settingsStore.saveLocalSocksAuthSettings(settings),
        () => _localSocksAuthSettings = settings);
  }

  Future<void> _changeGlobalDnsSettings(GlobalDnsSettings settings) async {
    if (_globalDnsSettings.encode() == settings.encode()) return;
    await _saveConnectionSetting(
        () => _settingsStore.saveGlobalDnsSettings(settings),
        () => _globalDnsSettings = settings);
  }

  String _canonicalRoutingSettings(VpnRoutingSettings settings) =>
      VpnRoutingSettings(
        enabled: settings.enabled,
        templates: settings.templates.isEmpty
            ? [settings.activeTemplate]
            : settings.templates,
        activeTemplateId: settings.activeTemplate.id,
        perAppProxyMode: settings.perAppProxyMode,
        perAppProxyApps: settings.perAppProxyApps,
        windowsAppProxy: settings.windowsAppProxy,
      ).encode();

  Future<void> _saveConnectionSetting(
      Future<void> Function() persist, VoidCallback update) async {
    if (!_connectionSettingsLoaded) {
      throw const VpnRuntimeException('Загружаем настройки подключения…');
    }
    final phase = _runtime.snapshot.phase;
    if (_savingConnectionSettings ||
        _connectionOperation ||
        _switchingServer ||
        phase == VpnRuntimePhase.starting ||
        phase == VpnRuntimePhase.stopping) {
      throw const VpnRuntimeException(
          'Дождитесь завершения текущего действия.');
    }
    setState(() => _savingConnectionSettings = true);
    _publishQuickActions();
    try {
      await _invalidateAndroidQuickConnect();
      await persist();
      if (!mounted) return;
      setState(update);
      if (_hasPendingConnectionSettings &&
          (_runtime.snapshot.phase == VpnRuntimePhase.running ||
              _connectionDesired)) {
        _showReconnectNotice();
      } else if (_runtime.snapshot.phase == VpnRuntimePhase.running) {
        _showMessage('Настройки сохранены. Переподключение не требуется.');
      } else {
        _showMessage(
            'Настройки сохранены. Будут использованы при подключении.');
      }
    } finally {
      if (mounted) setState(() => _savingConnectionSettings = false);
      _publishQuickActions();
    }
  }

  void _changeThemeMode(ThemeMode mode) {
    setState(() => _selectedThemeMode = mode);
    widget.onThemeModeChanged(mode);
  }

  Future<void> _changeConnectionPolicy(ConnectionPolicy value) async {
    if (_connectionPolicy.encode() == value.encode()) return;
    await _saveConnectionSetting(
        () => _settingsStore.saveConnectionPolicy(value),
        () => _connectionPolicy = value);
  }

  Future<void> _changeHttpPingTarget(String target) async {
    final normalized = normalizeHttpPingTarget(target);
    if (normalized == null) {
      throw const VpnRuntimeException('Некорректный адрес HTTP-проверки.');
    }
    if (normalized == _httpPingTarget) return;
    await _saveConnectionSetting(
        () => _settingsStore.saveHttpPingTarget(normalized), () {
      _httpPingTarget = normalized;
      if (_sessionPreferences == null) {
        _pingGeneration++;
        _pingResults.clear();
      }
    });
  }

  void _openSettings() {
    Navigator.of(context).push<void>(
      settingsPageRoute<void>(
        context,
        builder: (_) => SettingsScreen(
          vpnMode: _selectedMode,
          currentVpnMode: () => _selectedMode,
          hasPendingConnectionSettings: () => _hasPendingConnectionSettings,
          onVpnModeChanged: _changeMode,
          runtime: _runtime,
          themeMode: _selectedThemeMode,
          onThemeModeChanged: _changeThemeMode,
          connectionPolicy: _connectionPolicy,
          onConnectionPolicyChanged: _changeConnectionPolicy,
          httpPingTarget: _httpPingTarget,
          onHttpPingTargetChanged: _changeHttpPingTarget,
          supportsTun: _runtime.supports(VpnMode.tun),
          routingSettings: _routingSettings,
          currentRoutingSettings: () => _routingSettings,
          onRoutingSettingsChanged: _changeRoutingSettings,
          globalDnsSettings: _globalDnsSettings,
          currentGlobalDnsSettings: () => _globalDnsSettings,
          onGlobalDnsSettingsChanged: _changeGlobalDnsSettings,
          localSocksAuthSettings: _localSocksAuthSettings,
          currentLocalSocksAuthSettings: () => _localSocksAuthSettings,
          onLocalSocksAuthSettingsChanged: _changeLocalSocksAuthSettings,
          onOpenProfile: () {
            Navigator.of(context).pop();
            _selectProfileTab();
          },
          onManageSubscriptions: () {
            Navigator.of(context).pop();
            setState(() => _selectedTab = 1);
          },
        ),
      ),
    );
  }

  // A row tap is already an explicit intent. A power/tray/tile action must
  // wait until the source of the displayed default is known.
  bool get _selectionReady =>
      _menu.loaded && (!_restoreSelection || _manualSource);

  bool get _canQuickConnect =>
      _selectionReady &&
      !windowsUpdateHandoffActive &&
      !AppUpdateService.instance.updateInProgress &&
      _connectionSettingsLoaded &&
      !_savingConnectionSettings &&
      !_switchingServer &&
      !_connectionOperation &&
      !_pinging &&
      !_connectionDesired &&
      _selectedProfile != null &&
      !_subscriptionExpired(_activeSubscriptionKey) &&
      (_subscriptionSets()[_activeSubscriptionKey]
              ?.contains(_selectedProfile) ??
          false) &&
      _runtime.supports(_selectedMode) &&
      (_runtime.snapshot.phase == VpnRuntimePhase.disconnected ||
          _runtime.snapshot.phase == VpnRuntimePhase.error);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<VpnRuntimeSnapshot>(
      stream: _runtime.changes,
      initialData: _runtime.snapshot,
      builder: (context, runtimeSnapshot) {
        final state = runtimeSnapshot.data ?? _runtime.snapshot;
        final phase = state.phase;
        _publishQuickActions();
        final isBusy = _preparing ||
            phase == VpnRuntimePhase.starting ||
            phase == VpnRuntimePhase.stopping;
        final isRunning = phase == VpnRuntimePhase.running;

        final canUpdate = phase == VpnRuntimePhase.disconnected &&
            !_switchingServer &&
            !_refreshingSubscriptions;
        final colors = Theme.of(context).colorScheme;
        return Scaffold(
          body: LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth >= 1180;
              final content = switch (_selectedTab) {
                0 => _buildConnectionView(
                    state: state,
                    isBusy: isBusy,
                    isRunning: isRunning,
                  ),
                1 => _buildSubscriptionsView(
                    canUpdate: _canRefreshSubscriptions,
                    desktop: isDesktop,
                  ),
                _ => _buildProfileView(
                    canUpdate: canUpdate,
                    desktop: isDesktop,
                  ),
              };

              final header = _buildShellHeader(
                desktop: isDesktop,
              );
              if (isDesktop) {
                return SafeArea(
                  child: Column(
                    children: [
                      header,
                      Expanded(
                        child: Row(
                          children: [
                            _buildDesktopSidebar(
                                background: colors.surface,
                                settingsEnabled: !isBusy && !_switchingServer),
                            Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(24, 8, 24, 0),
                                child: content,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }

              return Stack(
                children: [
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 680),
                        child: Column(
                          children: [
                            header,
                            Expanded(child: ClipRect(child: content)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: SizedBox(
                          height: 42,
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Material(
                                color: colors.surface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(24),
                                  side: BorderSide(
                                    color: colors.outlineVariant,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _CompactNavItem(
                                        icon: Icons.home_outlined,
                                        selectedIcon: Icons.home_rounded,
                                        label: 'Главная',
                                        selected: _selectedTab == 0,
                                        onTap: () =>
                                            setState(() => _selectedTab = 0),
                                      ),
                                      const SizedBox(width: 4),
                                      _CompactNavItem(
                                        icon: Icons.credit_card_outlined,
                                        selectedIcon: Icons.credit_card_rounded,
                                        label: 'Подписки',
                                        selected: _selectedTab == 1,
                                        onTap: () =>
                                            setState(() => _selectedTab = 1),
                                      ),
                                      const SizedBox(width: 4),
                                      _CompactNavItem(
                                        icon: Icons.settings_outlined,
                                        selectedIcon: Icons.settings_rounded,
                                        label: 'Настройки',
                                        selected: false,
                                        onTap: !isBusy && !_switchingServer
                                            ? _openSettings
                                            : null,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  /// Fixed shared header on the three main tabs, independent of their scroll.
  Widget _buildShellHeader({
    required bool desktop,
  }) =>
      Material(
        key: const ValueKey('main-shell-header'),
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Padding(
          padding:
              EdgeInsets.fromLTRB(desktop ? 24 : 10, 8, desktop ? 24 : 10, 8),
          child: Row(
            children: [
              const BrandLogo(size: 34),
              const SizedBox(width: 10),
              const Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: BrandWordmark(),
                ),
              ),
              IconButton(
                tooltip: 'Профиль',
                onPressed: _selectProfileTab,
                icon: Icon(_selectedTab == 2
                    ? Icons.person_rounded
                    : Icons.person_outline_rounded),
              ),
            ],
          ),
        ),
      );

  Widget _buildDesktopSidebar(
      {required Color background, required bool settingsEnabled}) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 240,
      decoration: BoxDecoration(
        color: background,
        border: Border(right: BorderSide(color: colors.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          _DesktopNavItem(
            icon: Icons.home_outlined,
            selectedIcon: Icons.home_rounded,
            label: 'Главная',
            selected: _selectedTab == 0,
            onTap: () => setState(() => _selectedTab = 0),
          ),
          _DesktopNavItem(
            icon: Icons.credit_card_outlined,
            selectedIcon: Icons.credit_card_rounded,
            label: 'Подписки',
            selected: _selectedTab == 1,
            onTap: () => setState(() => _selectedTab = 1),
          ),
          _DesktopNavItem(
            icon: Icons.settings_outlined,
            selectedIcon: Icons.settings_rounded,
            label: 'Настройки',
            selected: false,
            onTap: settingsEnabled ? _openSettings : null,
          ),
        ],
      ),
    );
  }

  Widget _buildConnectionView({
    required VpnRuntimeSnapshot state,
    required bool isBusy,
    required bool isRunning,
  }) =>
      LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 820;
          if (wide && constraints.maxHeight >= 560) {
            return _buildDesktopConnectionView(
              state: state,
              isBusy: isBusy,
              isRunning: isRunning,
            );
          }
          // Short desktop windows need a scrollable connection section too;
          // retain the desktop mode switch instead of hiding it.
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: _buildCompactConnectionView(
                state: state,
                isBusy: isBusy,
                isRunning: isRunning,
                showModeSelector: wide,
              ),
            ),
          );
        },
      );

  Widget _pendingSettingsNotice(ThemeData theme) {
    final current = _sessionPreferences?.mode;
    final activeMode = current == null || current == _selectedMode
        ? ''
        : ' Текущий режим: ${current == VpnMode.tun ? 'TUN' : 'Proxy'}.';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        'Переподключите VPN для применения сохранённых настроек.$activeMode',
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.primary, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildDesktopConnectionView({
    required VpnRuntimeSnapshot state,
    required bool isBusy,
    required bool isRunning,
  }) {
    final theme = Theme.of(context);
    final canConnect =
        (isRunning || _selectionReady) && _runtime.supports(_selectedMode);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _desktopModeSelector(),
                    const SizedBox(height: 8),
                    const AppUpdateBanner(),
                    const SizedBox(height: 40),
                    _PowerControl(
                      phase:
                          _preparing ? VpnRuntimePhase.starting : state.phase,
                      enabled: state.networkRecovering ||
                          (!isBusy &&
                              ((_recoveringConnection && _connectionDesired) ||
                                  (!_switchingServer &&
                                      !_pinging &&
                                      canConnect &&
                                      (isRunning || _selectedProfile != null)))),
                      onPressed: _toggleConnection,
                      size: 152,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _connectionHeadline(state),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (_lastDiagnostic != null ||
                        state.phase == VpnRuntimePhase.error)
                      _connectionError(state),
                    const SizedBox(height: 8),
                    _desktopSelectedProfileName(theme),
                    if (isRunning) _connectionCheckButton(),
                    if (isRunning && _hasPendingConnectionSettings)
                      _pendingSettingsNotice(theme),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 20),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: _buildSelectedSubscriptionPanel(
                  canRefresh: _canRefreshSubscriptions,
                  configurationsEnabled:
                      !isBusy && !_switchingServer && !_pinging,
                  isRunning: isRunning,
                  bottomPadding: 14,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _desktopModeSelector() {
    if (!_runtime.supports(VpnMode.proxy) || !_runtime.supports(VpnMode.tun)) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    final canChangeMode = _connectionSettingsLoaded &&
        !_savingConnectionSettings &&
        !_switchingServer &&
        _runtime.snapshot.phase != VpnRuntimePhase.starting &&
        _runtime.snapshot.phase != VpnRuntimePhase.stopping;

    Widget modeButton(VpnMode mode, String label) {
      final selected = _selectedMode == mode;
      final enabled = canChangeMode && _runtime.supports(mode);
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          enabled: enabled,
          label: label,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: enabled ? () => _setModeFromDesktop(mode) : null,
              borderRadius: BorderRadius.circular(14),
              child: Center(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: selected
                            ? colors.onPrimary
                            : enabled
                                ? colors.onSurface
                                : colors.onSurface.withValues(alpha: 0.38),
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: 260,
      height: 34,
      child: Container(
        foregroundDecoration: BoxDecoration(
          border: Border.all(
              color: colors.primary.withValues(alpha: 0.5), width: 2),
          borderRadius: BorderRadius.circular(16),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              children: [
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  top: 0,
                  bottom: 0,
                  left: _selectedMode == VpnMode.proxy
                      ? 0
                      : constraints.maxWidth * 0.45,
                  width: constraints.maxWidth * 0.55,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.primary,
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                Row(
                  children: [
                    modeButton(VpnMode.proxy, 'Proxy'),
                    modeButton(VpnMode.tun, 'TUN'),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopSelectedProfileName(ThemeData theme) {
    final profileName = _unidentifiedBackgroundSession
        ? 'Фоновое подключение'
        : _selectedProfile?.name;
    if (profileName == null) {
      return Text(
        'Нет выбранной конфигурации',
        textAlign: TextAlign.center,
        style:
            theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
      );
    }

    final leadingEmoji = _leadingEmoji(profileName);
    final displayName = leadingEmoji == null
        ? profileName
        : profileName.trimLeft().characters.skip(1).toString().trimLeft();
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (leadingEmoji != null)
          PlatformEmoji(value: leadingEmoji, size: 18)
        else
          Icon(
            _metadataIcon(_selectedProfile?.icon, Icons.public_rounded),
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        const SizedBox(width: 7),
        if (displayName.isNotEmpty)
          Flexible(
            child: PlatformEmojiText(
              value: displayName,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  String _connectionHeadline(VpnRuntimeSnapshot state) {
    if (_choosingFastest) return 'Выбираем быстрый сервер…';
    if (state.networkRecovering || _recovery.pending || _recoveringConnection) {
      return 'Переподключение…';
    }
    if (_preparing && state.phase != VpnRuntimePhase.starting) {
      return 'Подготовка подключения…';
    }
    if (_switchingServer) return 'Подключается';
    return switch (state.phase) {
      VpnRuntimePhase.starting => 'Подключается',
      VpnRuntimePhase.stopping => 'Отключается',
      VpnRuntimePhase.running => 'Подключен',
      VpnRuntimePhase.error => 'Ошибка подключения',
      VpnRuntimePhase.disconnected => 'Не подключен',
    };
  }

  Widget _buildCompactConnectionView({
    required VpnRuntimeSnapshot state,
    required bool isBusy,
    required bool isRunning,
    bool showModeSelector = false,
  }) {
    final theme = Theme.of(context);
    final canConnect =
        (isRunning || _selectionReady) && _runtime.supports(_selectedMode);
    return CustomScrollView(
      key: const PageStorageKey('home-connection-scroll'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          sliver: SliverToBoxAdapter(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showModeSelector) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 8),
                  child: Center(child: _desktopModeSelector()),
                ),
              ],
              const AppUpdateBanner(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 40, 16, 8),
                child: Column(
                  children: [
                    RepaintBoundary(
                        child: _PowerControl(
                      phase:
                          _preparing ? VpnRuntimePhase.starting : state.phase,
                      enabled: state.networkRecovering ||
                          (!isBusy &&
                              ((_recoveringConnection && _connectionDesired) ||
                                  (!_switchingServer &&
                                      !_pinging &&
                                      canConnect &&
                                      (isRunning || _selectedProfile != null)))),
                      onPressed: _toggleConnection,
                    )),
                    const SizedBox(height: 12),
                    Text(
                      _connectionHeadline(state),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: state.phase == VpnRuntimePhase.error
                            ? theme.colorScheme.error
                            : theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_lastDiagnostic != null ||
                        state.phase == VpnRuntimePhase.error)
                      _connectionError(state),
                    const SizedBox(height: 8),
                    _desktopSelectedProfileName(theme),
                    if (isRunning) _connectionCheckButton(),
                    if (isRunning && _hasPendingConnectionSettings)
                      _pendingSettingsNotice(theme),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _buildSelectedSubscriptionPanel(
                canRefresh: _canRefreshSubscriptions,
                configurationsEnabled:
                    !isBusy && !_switchingServer && !_pinging,
                isRunning: isRunning,
                includeConfigurations: false,
              ),
            ],
          )),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          sliver: DecoratedSliver(
            decoration: BoxDecoration(
              color: theme.cardTheme.color ?? theme.colorScheme.surface,
              border: Border(
                left: BorderSide(color: theme.colorScheme.outline),
                right: BorderSide(color: theme.colorScheme.outline),
                bottom: BorderSide(color: theme.colorScheme.outline),
              ),
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(18)),
            ),
            sliver: SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              sliver: _configurationSliver(
                enabled: !isBusy && !_switchingServer && !_pinging,
                isRunning: isRunning,
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 72)),
      ],
    );
  }

  List<SubscriptionProfile>? _sortedProfilesSource;
  List<List<SubscriptionProfile>>? _sortedGroupsCache;

  List<List<SubscriptionProfile>> _sortedProfileGroups() {
    if (identical(_sortedProfilesSource, _profiles)) return _sortedGroupsCache!;
    final grouped = <String, List<SubscriptionProfile>>{};
    final firstGroupIndex = <String, int>{};
    for (var i = 0; i < _profiles.length; i++) {
      final profile = _profiles[i];
      firstGroupIndex.putIfAbsent(profile.groupKey, () => i);
      grouped.putIfAbsent(profile.groupKey, () => []).add(profile);
    }

    final defaultGroupProfiles = _profiles
        .where((profile) =>
            profile.groupIsDefault && profile.groupKey != 'ungrouped')
        .toList()
      ..sort((a, b) {
        final orderComparison =
            _compareGroupOrders(a.groupSortOrder, b.groupSortOrder);
        if (orderComparison != 0) return orderComparison;
        return firstGroupIndex[a.groupKey]!
            .compareTo(firstGroupIndex[b.groupKey]!);
      });
    if (defaultGroupProfiles.isNotEmpty) {
      final ungrouped = grouped.remove('ungrouped');
      if (ungrouped != null) {
        grouped[defaultGroupProfiles.first.groupKey]!.addAll(ungrouped);
      }
    }

    final groups = grouped.values.toList()
      ..sort((a, b) {
        final orderComparison = _compareGroupOrders(
          _groupMetadataProfile(a).groupSortOrder,
          _groupMetadataProfile(b).groupSortOrder,
        );
        if (orderComparison != 0) return orderComparison;
        final aDefault = a.any((profile) => profile.groupIsDefault) ||
            a.first.groupKey == 'ungrouped';
        final bDefault = b.any((profile) => profile.groupIsDefault) ||
            b.first.groupKey == 'ungrouped';
        if (aDefault != bDefault) return aDefault ? 1 : -1;
        return firstGroupIndex[a.first.groupKey]!
            .compareTo(firstGroupIndex[b.first.groupKey]!);
      });
    for (final group in groups) {
      group.sort((a, b) {
        final orderComparison = a.sortOrder.compareTo(b.sortOrder);
        if (orderComparison != 0) return orderComparison;
        return a.index.compareTo(b.index);
      });
    }
    _sortedProfilesSource = _profiles;
    return _sortedGroupsCache = groups;
  }

  SubscriptionProfile _groupMetadataProfile(
    List<SubscriptionProfile> profiles,
  ) =>
      profiles.firstWhere(
        (profile) => profile.groupKey != 'ungrouped',
        orElse: () => profiles.first,
      );

  Widget _buildConfigurationList({
    required bool enabled,
    required bool isRunning,
  }) {
    final groups = _sortedProfileGroups();
    final favorites = _profiles.where(_isFavorite).toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_profiles.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(_emptySubscriptionMessage()),
          ),
        if (favorites.isNotEmpty) ...[
          _favoritesHeader(favorites.length),
          if (_favoritesExpanded)
            ..._configurationRows(
              favorites,
              enabled: enabled,
              favoriteEnabled: !_savingFavorites,
              isRunning: isRunning,
            ),
          const SizedBox(height: _MenuMetrics.gap),
          const Divider(
            height: 1,
            thickness: 1,
            color: Color(0xFFE7E7EA),
          ),
        ],
        if (groups.length == 1 && groups.single.first.groupKey == 'ungrouped')
          ..._configurationRows(
            groups.single,
            enabled: enabled,
            favoriteEnabled: !_savingFavorites,
            isRunning: isRunning,
          )
        else
          for (var i = 0; i < groups.length; i++) ...[
            if (i == 0)
              const SizedBox(height: _MenuMetrics.gap)
            else ...[
              const SizedBox(height: _MenuMetrics.gap),
              const Divider(
                height: 1,
                thickness: 1,
                color: Color(0xFFE7E7EA),
              ),
              const SizedBox(height: _MenuMetrics.gap),
            ],
            _configurationGroup(
              groups[i],
              enabled: enabled,
              favoriteEnabled: !_savingFavorites,
              isRunning: isRunning,
            ),
          ],
      ],
    );
  }

  Widget _favoritesHeader(int count) => Padding(
        padding: const EdgeInsets.only(top: _MenuMetrics.gap),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            splashFactory: NoSplash.splashFactory,
            mouseCursor: SystemMouseCursors.click,
            overlayColor: WidgetStateProperty.resolveWith((states) {
              final colors = Theme.of(context).colorScheme;
              if (states.contains(WidgetState.pressed)) {
                return colors.primary.withValues(alpha: 0.08);
              }
              if (states.contains(WidgetState.hovered)) {
                return colors.onSurface.withValues(alpha: 0.045);
              }
              if (states.contains(WidgetState.focused)) {
                return colors.primary.withValues(alpha: 0.05);
              }
              return Colors.transparent;
            }),
            onTap: () =>
                setState(() => _menu.toggleFavorites(_activeSubscriptionKey!)),
            child: Padding(
              padding: _MenuMetrics.header(context),
              child: ConstrainedBox(
                  constraints: BoxConstraints(
                      minHeight: _MenuMetrics.touch(context) ? 48 : 26),
                  child: Row(children: [
                    Icon(Icons.star_rounded,
                        size: 17, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 6),
                    Text('Избранное',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text('$count',
                        style: Theme.of(context).textTheme.labelSmall),
                    const SizedBox(width: 6),
                    Icon(
                      _favoritesExpanded
                          ? Icons.expand_less
                          : Icons.expand_more,
                      size: 18,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ])),
            ),
          ),
        ),
      );

  // Flatten the visible groups into independently built sliver children.
  Widget _configurationSliver(
      {required bool enabled, required bool isRunning}) {
    final entries = <WidgetBuilder>[];
    void addRows(List<SubscriptionProfile> profiles) {
      for (var i = 0; i < profiles.length; i++) {
        final profile = profiles[i];
        final first = i == 0;
        entries.add((context) => Column(
              mainAxisSize: MainAxisSize.min,
              children: _configurationRows([profile],
                  enabled: enabled,
                  favoriteEnabled: !_savingFavorites,
                  isRunning: isRunning,
                  first: first),
            ));
      }
    }

    final favorites = _profiles.where(_isFavorite).toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    if (_profiles.isEmpty) {
      entries.add((_) => Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(_emptySubscriptionMessage()),
          ));
    }
    if (favorites.isNotEmpty) {
      entries.add((_) => _favoritesHeader(favorites.length));
      if (_favoritesExpanded) addRows(favorites);
      entries.add((_) => const Padding(
            padding: EdgeInsets.only(top: _MenuMetrics.gap),
            child: Divider(height: 1, thickness: 1, color: Color(0xFFE7E7EA)),
          ));
    }
    final groups = _sortedProfileGroups();
    if (groups.length == 1 && groups.single.first.groupKey == 'ungrouped') {
      addRows(groups.single);
    } else {
      for (var i = 0; i < groups.length; i++) {
        final group = groups[i];
        final first = _groupMetadataProfile(group);
        final gap = i == 0;
        entries.add((_) => Padding(
              padding: EdgeInsets.only(
                  top: _MenuMetrics.gap, bottom: gap ? 0 : _MenuMetrics.gap),
              child: gap
                  ? const SizedBox.shrink()
                  : const Divider(
                      height: 1, thickness: 1, color: Color(0xFFE7E7EA)),
            ));
        entries.add((_) => _configurationGroup(group,
            enabled: enabled,
            favoriteEnabled: !_savingFavorites,
            isRunning: isRunning,
            includeRows: false));
        if (_menu.expanded(_activeSubscriptionKey!, first)) {
          addRows(group);
        }
      }
    }
    return SliverList(
        delegate: SliverChildBuilderDelegate(
      (context, index) => entries[index](context),
      childCount: entries.length,
    ));
  }

  List<Widget> _configurationRows(
    List<SubscriptionProfile> profiles, {
    required bool enabled,
    required bool favoriteEnabled,
    required bool isRunning,
    double indent = 0,
    bool first = true,
  }) =>
      [
        for (var i = 0; i < profiles.length; i++) ...[
          SizedBox(
              height: i == 0 && first
                  ? _MenuMetrics.gap
                  : _MenuMetrics.rowGap(context)),
          Padding(
            padding: EdgeInsets.only(left: indent),
            child: _ServerOption(
              profile: profiles[i],
              selected: identical(profiles[i], _selectedProfile),
              connected: isRunning &&
                  !_unidentifiedBackgroundSession &&
                  identical(profiles[i], _selectedProfile),
              pingMs: _pingResults[profiles[i]],
              pinging: _pingingProfiles.contains(profiles[i]),
              pingModeLabel:
                  _profilePingModeLabel(_effectivePreferences.pingMode),
              enabled: enabled,
              favorite: _isFavorite(profiles[i]),
              favoriteEnabled: favoriteEnabled,
              onToggleFavorite: () => unawaited(_toggleFavorite(profiles[i])),
              onTap: () => _selectProfile(profiles[i]),
              onPing: () => unawaited(_pingProfile(profiles[i])),
            ),
          ),
        ],
      ];

  Widget _configurationGroup(
    List<SubscriptionProfile> profiles, {
    required bool enabled,
    required bool favoriteEnabled,
    required bool isRunning,
    bool includeRows = true,
  }) {
    final first = _groupMetadataProfile(profiles);
    final expanded = _menu.expanded(_activeSubscriptionKey!, first);
    final colors = Theme.of(context).colorScheme;
    final groupPinging = profiles.any(_pingingProfiles.contains);
    return Column(children: [
      LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return OverflowBox(
            alignment: Alignment.centerLeft,
            minWidth: width,
            maxWidth: width + 8,
            fit: OverflowBoxFit.deferToChild,
            child: Transform.translate(
              offset: const Offset(-8, 0),
              child: SizedBox(
                width: width + 8,
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    splashFactory: NoSplash.splashFactory,
                    mouseCursor: SystemMouseCursors.click,
                    overlayColor: WidgetStateProperty.resolveWith((states) {
                      if (states.contains(WidgetState.pressed)) {
                        return colors.primary.withValues(alpha: 0.08);
                      }
                      if (states.contains(WidgetState.hovered)) {
                        return colors.onSurface.withValues(alpha: 0.045);
                      }
                      if (states.contains(WidgetState.focused)) {
                        return colors.primary.withValues(alpha: 0.05);
                      }
                      return Colors.transparent;
                    }),
                    onTap: () => setState(() =>
                        _menu.toggleGroup(_activeSubscriptionKey!, first)),
                    child: Padding(
                      padding: _MenuMetrics.header(context),
                      child: Row(children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(first.groupName,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(fontWeight: FontWeight.w600)),
                              if (first.groupDescription != null)
                                Text(first.groupDescription!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Проверить серверы категории',
                          style: _MenuMetrics.action(context, group: true),
                          onPressed: enabled && !groupPinging
                              ? () => unawaited(_pingGroupProfiles(profiles))
                              : null,
                          icon: groupPinging
                              ? const _PingLoadingIcon(size: 16)
                              : const Icon(Icons.speed_rounded, size: 18),
                        ),
                        const SizedBox(width: 6),
                        Icon(expanded ? Icons.expand_less : Icons.expand_more,
                            size: 18,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
      if (expanded && includeRows)
        ..._configurationRows(
          profiles,
          enabled: enabled,
          favoriteEnabled: favoriteEnabled,
          isRunning: isRunning,
          indent: 0,
        ),
    ]);
  }

  Widget _buildSubscriptionsView({
    required bool canUpdate,
    required bool desktop,
  }) {
    final sets = _subscriptionSets();
    final canModify = _canModifySubscriptions;
    return ListView(
      padding: EdgeInsets.fromLTRB(
          desktop ? 0 : 10, 0, desktop ? 0 : 10, desktop ? 24 : 72),
      children: [
        Row(children: [
          Expanded(
              child: Text('Подписки',
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w800))),
          IconButton(
            tooltip: 'Обновить подписки',
            onPressed:
                canUpdate && !_loadingExternal ? _updateSubscriptions : null,
            icon: _refreshingSubscriptions
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ]),
        const SizedBox(height: 8),
        if (sets.isEmpty)
          Card(
              child: Padding(
            padding: const EdgeInsets.all(18),
            child: Text(_primarySubscriptionError ??
                'Добавьте подписку, чтобы загрузить конфигурации.'),
          )),
        for (final entry in sets.entries)
          _subscriptionCard(entry.key, entry.value,
              selected: entry.key == _activeSubscriptionKey,
              enabled: canUpdate),
        if (_subscriptionError != null)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_subscriptionError!,
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error))),
        const SizedBox(height: 10),
        _buildExternalSubscriptionManager(canModify: canModify),
      ],
    );
  }

  Widget _subscriptionCard(
    String key,
    List<SubscriptionProfile> profiles, {
    required bool selected,
    required bool enabled,
  }) {
    final metadata = _metadataFor(key);
    final own = key == 'oksana';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: enabled ? () => unawaited(_selectSubscription(key)) : null,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(own ? Icons.shield_outlined : Icons.link_rounded,
                  color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(_subscriptionName(key),
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (!own)
                      Text(
                          key == 'external:$freeSubscriptionUrl'
                              ? 'Встроенная подписка'
                              : 'Сторонняя подписка',
                          style: Theme.of(context).textTheme.bodySmall),
                  ])),
              if (selected)
                Icon(Icons.check_circle_rounded,
                    color: Theme.of(context).colorScheme.primary),
              if (!selected) const Icon(Icons.chevron_right_rounded),
            ]),
            if (own ||
                metadata.uploadBytes != null ||
                metadata.downloadBytes != null ||
                metadata.totalBytes != null ||
                metadata.devicesUsed != null ||
                metadata.devicesLimit != null ||
                metadata.expiresAt != null) ...[
              const Divider(height: 20),
              _subscriptionMetadataLines(
                metadata,
                isPrimarySubscription: own,
              ),
            ],
            if (_providerStatus(key) != null)
              Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_providerStatus(key)!,
                      style: Theme.of(context).textTheme.bodySmall)),
            if (profiles.isEmpty)
              const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Нет доступных конфигураций')),
          ]),
        ),
      ),
    );
  }

  Widget _buildSelectedSubscriptionPanel({
    required bool canRefresh,
    required bool configurationsEnabled,
    required bool isRunning,
    double bottomPadding = 14,
    bool includeConfigurations = true,
  }) {
    final theme = Theme.of(context);
    final metadata = _metadataFor(_activeSubscriptionKey);
    final activeName = _activeSubscriptionKey == null
        ? 'Нет выбранной подписки'
        : _subscriptionName(_activeSubscriptionKey!);

    return Card(
      margin: EdgeInsets.zero,
      shape: includeConfigurations
          ? null
          : RoundedRectangleBorder(
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(18)),
              side: BorderSide(color: theme.colorScheme.outline),
            ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, includeConfigurations ? bottomPadding : 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    activeName,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: _refreshingSubscriptions
                      ? 'Обновляем подписки…'
                      : 'Обновить подписки',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 36, height: 36),
                  padding: EdgeInsets.zero,
                  onPressed: _refreshingSubscriptions || !canRefresh
                      ? null
                      : _updateSubscriptions,
                  icon: _refreshingSubscriptions
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: _pingingAll
                      ? 'Проверяем все подключения…'
                      : 'Проверить все серверы (${_profilePingModeLabel(_effectivePreferences.pingMode)})',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 36, height: 36),
                  padding: EdgeInsets.zero,
                  onPressed: _profiles.isEmpty || _pingingAll || _pinging
                      ? null
                      : () => unawaited(_pingAllProfiles()),
                  icon: _pingingAll
                      ? const _PingLoadingIcon(size: 18)
                      : const Icon(Icons.speed_rounded),
                ),
                PopupMenuButton<ProfilePingMode>(
                  tooltip:
                      'Способ проверки: ${_profilePingModeLabel(_profilePingMode)}',
                  onSelected: _pinging ? null : _selectProfilePingMode,
                  itemBuilder: (context) => [
                    CheckedPopupMenuItem(
                      value: ProfilePingMode.http,
                      checked: _profilePingMode == ProfilePingMode.http,
                      child: const Text('HTTP через профиль'),
                    ),
                    CheckedPopupMenuItem(
                      value: ProfilePingMode.tcp,
                      checked: _profilePingMode == ProfilePingMode.tcp,
                      child: const Text('TCP до сервера'),
                    ),
                    CheckedPopupMenuItem(
                      value: ProfilePingMode.icmp,
                      checked: _profilePingMode == ProfilePingMode.icmp,
                      child: const Text('ICMP до сервера'),
                    ),
                  ],
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(Icons.tune_rounded, size: 19),
                  ),
                ),
                const SizedBox(width: 4),
                PopupMenuButton<String>(
                  tooltip: 'Ещё',
                  borderRadius: BorderRadius.circular(20),
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(Icons.more_vert_rounded, size: 20),
                  ),
                  onSelected: (value) {
                    if (value == 'subscriptions') {
                      setState(() => _selectedTab = 1);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem<String>(
                      value: 'subscriptions',
                      child: Row(
                        children: [
                          Icon(Icons.credit_card_outlined, size: 18),
                          SizedBox(width: 10),
                          Text('Управлять подписками'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
            if (_activeSubscriptionKey != null &&
                _providerStatus(_activeSubscriptionKey!) != null)
              Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_providerStatus(_activeSubscriptionKey!)!,
                      style: theme.textTheme.bodySmall)),
            if (_activeSubscriptionKey == 'oksana' ||
                metadata.updateInterval != null ||
                metadata.webPageUrl != null ||
                metadata.announceUrl != null ||
                metadata.telegramUrl != null ||
                metadata.supportUrl != null ||
                metadata.devicesLimit != null ||
                metadata.devicesUsed != null ||
                metadata.totalBytes != null ||
                metadata.expiresAt != null ||
                metadata.uploadBytes != null ||
                metadata.downloadBytes != null) ...[
              const SizedBox(height: 10),
              _subscriptionMetadataLines(
                metadata,
                isPrimarySubscription: _activeSubscriptionKey == 'oksana',
              ),
            ],
            if (isRunning &&
                !_unidentifiedBackgroundSession &&
                _selectedProfile != null &&
                !(_subscriptionSets()[_activeSubscriptionKey]
                        ?.contains(_selectedProfile) ??
                    false)) ...[
              const SizedBox(height: 8),
              Text(
                'Текущая конфигурация сохранена до переподключения.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_subscriptionError != null) ...[
              const SizedBox(height: 8),
              Text(_subscriptionError!,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 8),
            const Divider(height: 1),
            if (includeConfigurations)
              _buildConfigurationList(
                enabled: configurationsEnabled,
                isRunning: isRunning,
              ),
          ],
        ),
      ),
    );
  }

  Widget _subscriptionMetadataLines(
    SubscriptionMetadata metadata, {
    bool isPrimarySubscription = false,
  }) {
    final hasTrafficData = metadata.uploadBytes != null ||
        metadata.downloadBytes != null ||
        metadata.totalBytes != null;
    final details = <Widget>[];
    final links = <Widget>[];
    if (metadata.expiresAt != null && metadata.expiresAt! > 0) {
      final date = DateTime.fromMillisecondsSinceEpoch(
        metadata.expiresAt! * 1000,
      ).toLocal();
      details.add(_metadataChip(
        Icons.event_available_rounded,
        'Действует до',
        '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}',
      ));
    }
    if (metadata.devicesLimit != null || metadata.devicesUsed != null) {
      details.add(_metadataChip(
        Icons.devices_rounded,
        'Устройства',
        '${metadata.devicesUsed ?? 0}/${metadata.devicesLimit ?? '∞'}',
      ));
    }
    if (metadata.refreshInterval != null) {
      details.add(_metadataChip(
        Icons.autorenew_rounded,
        'Автообновление',
        '${metadata.refreshInterval!.inHours} ч',
      ));
    } else if (metadata.updateInterval != null) {
      details.add(_metadataChip(
        Icons.autorenew_rounded,
        'Интервал обновления',
        metadata.updateInterval!,
      ));
    }
    if (metadata.webPageUrl != null) {
      links.add(_metadataLink(
        icon: Icons.language_rounded,
        label: 'Сайт',
        url: metadata.webPageUrl!,
      ));
    }
    final telegramUrl = metadata.telegramUrl ??
        (isPrimarySubscription ? 'https://t.me/OksanaVpnBot' : null);
    if (telegramUrl != null) {
      links.add(_metadataLink(
        icon: Icons.send_rounded,
        label: 'Бот',
        url: telegramUrl,
      ));
    }
    if (metadata.announceUrl != null) {
      links.add(_metadataLink(
        icon: Icons.campaign_outlined,
        label: 'Канал',
        url: metadata.announceUrl!,
      ));
    }
    if (metadata.supportUrl != null) {
      links.add(_metadataLink(
        icon: Icons.support_agent_rounded,
        label: 'Помощь',
        url: metadata.supportUrl!,
      ));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasTrafficData) _trafficUsage(metadata),
        if (details.isNotEmpty) ...[
          if (hasTrafficData) const SizedBox(height: 6),
          Wrap(
            spacing: 14,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: details,
          ),
        ],
        if (links.isNotEmpty) ...[
          if (hasTrafficData || details.isNotEmpty) const SizedBox(height: 6),
          Wrap(
            spacing: 7,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: links,
          ),
        ],
      ],
    );
  }

  Widget _trafficUsage(SubscriptionMetadata metadata) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final uploaded = metadata.uploadBytes ?? 0;
    final downloaded = metadata.downloadBytes ?? 0;
    final used = uploaded + downloaded;
    final limit = metadata.totalBytes;
    final hasLimit = limit != null && limit > 0;
    final limitLabel = hasLimit ? _formatBytes(limit) : '∞';
    final ratio = hasLimit ? (used / limit).clamp(0.0, 1.0).toDouble() : 0.0;

    return Tooltip(
      message:
          'Отправлено: ${_formatBytes(uploaded)}\nПолучено: ${_formatBytes(downloaded)}',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 21,
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: colors.surfaceContainerHighest),
                if (ratio > 0)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: constraints.maxWidth * ratio,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              colors.onSurfaceVariant.withValues(alpha: 0.45),
                              colors.onSurfaceVariant.withValues(alpha: 0.2),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                Center(
                  child: Text(
                    '${_formatBytes(used)} / $limitLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _metadataChip(IconData icon, String label, String value) {
    return Tooltip(
      message: label,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 6),
            Text(value, style: Theme.of(context).textTheme.labelMedium),
          ],
        ),
      ),
    );
  }

  Widget _metadataLink({
    required IconData icon,
    required String label,
    required String url,
  }) {
    final colors = Theme.of(context).colorScheme;
    return OutlinedButton(
      onPressed: () => unawaited(_openExternalLink(url)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16),
          const SizedBox(width: 4),
          Text(
            label,
            style:
                Theme.of(context).textTheme.labelMedium?.copyWith(fontSize: 12),
          ),
        ],
      ),
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.primary,
        side: BorderSide(color: colors.primary.withValues(alpha: 0.7)),
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: Size.zero,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    const units = ['КБ', 'МБ', 'ГБ', 'ТБ'];
    var value = bytes / 1024;
    var unitIndex = 0;
    while (value >= 1024 && unitIndex < units.length - 1) {
      value /= 1024;
      unitIndex++;
    }
    return '${value.toStringAsFixed(value >= 10 ? 0 : 1)} ${units[unitIndex]}';
  }

  Future<void> _editFallback(String primary) async {
    if (!_canModifySubscriptions ||
        ProfileImportParser.isLocalSource(primary) ||
        SubscriptionStore.isManagedFree(primary)) {
      return;
    }
    final controller =
        TextEditingController(text: _fallbackUrls[primary] ?? '');
    String? error;
    final result = await showDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('Резервная ссылка подписки'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text(
                        'Используется только при временной недоступности основной ссылки. Авторизация на резервный адрес не переносится.'),
                    const SizedBox(height: 12),
                    TextField(
                        controller: controller,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: InputDecoration(
                            labelText: 'Резервная HTTPS-ссылка',
                            errorText: error)),
                  ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Отмена')),
                    FilledButton(
                        onPressed: () {
                          final raw = controller.text.trim();
                          final validated = SubscriptionFallbackStore.validate(
                              raw,
                              primaryUrl: primary);
                          if (raw.isNotEmpty && validated == null) {
                            update(() => error =
                                'Укажите другую корректную HTTPS-ссылку.');
                            return;
                          }
                          Navigator.pop(context, validated ?? '');
                        },
                        child: const Text('Сохранить'))
                  ],
                )));
    controller.dispose();
    if (!mounted ||
        result == null ||
        !_canModifySubscriptions ||
        !_externalUrls.contains(primary)) {
      return;
    }
    final next = Map<String, String>.of(_fallbackUrls);
    if (result.isEmpty) {
      next.remove(primary);
    } else {
      next[primary] = result;
    }
    setState(() => _loadingExternal = true);
    try {
      await _invalidateAndroidQuickConnect();
      await _fallbackStore.save(next);
      if (mounted)
        setState(() {
          _fallbackUrls
            ..clear()
            ..addAll(next);
          _fallbackActive.remove(primary);
        });
    } catch (_) {
      _showMessage('Не удалось сохранить резервную ссылку.');
    } finally {
      if (mounted) setState(() => _loadingExternal = false);
    }
  }

  String? _providerStatus(String key) {
    final source = key.startsWith('external:') ? key.substring(9) : key;
    if (_cachedSources.contains(source))
      return 'Сохранённые конфигурации (нет свежего ответа)';
    if (_fallbackActive.contains(source))
      return 'Используется резервная ссылка';
    return null;
  }

  Widget _buildExternalSubscriptionManager({required bool canModify}) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Добавить подписку',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            for (var i = 0; i < _externalUrls.length; i++)
              if (!SubscriptionStore.isManagedFree(_externalUrls[i]))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.link_rounded),
                  title: Text(
                    ProfileImportParser.isLocalSource(_externalUrls[i])
                        ? ProfileImportParser.displayLabel(_externalUrls[i])
                        : _externalMetadataByUrl[_externalUrls[i]]?.title ??
                            'Сторонняя подписка ${i + 1}',
                  ),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (!ProfileImportParser.isLocalSource(_externalUrls[i]))
                      IconButton(
                        tooltip: 'Резервная ссылка',
                        icon: Icon(_fallbackUrls.containsKey(_externalUrls[i])
                            ? Icons.alt_route_rounded
                            : Icons.add_link_rounded),
                        onPressed: canModify && !_loadingExternal
                            ? () => _editFallback(_externalUrls[i])
                            : null,
                      ),
                    IconButton(
                      tooltip: 'Удалить подписку',
                      onPressed: !canModify || _loadingExternal
                          ? null
                          : () => unawaited(
                              _removeExternalSubscription(_externalUrls[i])),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ]),
                ),
            TextField(
              controller: _externalUrlController,
              enabled: canModify && !_loadingExternal,
              autocorrect: false,
              keyboardType: TextInputType.multiline,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.none,
              decoration: const InputDecoration(
                labelText: 'HTTPS-ссылка, ключ или JSON',
                prefixIcon: Icon(Icons.add_link_rounded),
              ),
            ),
            ProfileImportInputActions(
                controller: _externalUrlController,
                enabled: canModify && !_loadingExternal),
            if (_externalError != null) ...[
              const SizedBox(height: 8),
              Text(_externalError!,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: canModify && !_loadingExternal
                  ? _addExternalSubscription
                  : null,
              icon: _loadingExternal
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add_rounded),
              label:
                  Text(_loadingExternal ? 'Загружаем…' : 'Добавить подписку'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileView({
    required bool canUpdate,
    required bool desktop,
  }) {
    final theme = Theme.of(context);
    final account = _accountProfile;
    final expiry =
        account?.subscriptionExpiresAt ?? _metadataExpiry(_primaryMetadata);
    final isActive = account?.hasActiveAccess ??
        (expiry != null && expiry.isAfter(DateTime.now()));
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final activeStatusColor =
        dark ? const Color(0xFF86EFAC) : const Color(0xFF166534);
    final activeStatusBackground =
        dark ? const Color(0xFF17362B) : const Color(0xFFDCFCE7);

    return ListView(
      padding: EdgeInsets.fromLTRB(
          desktop ? 0 : 10, 0, desktop ? 0 : 10, desktop ? 24 : 72),
      children: [
        if (widget.authToken != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Подписка',
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: _refreshingAccount
                            ? 'Обновляем данные аккаунта…'
                            : 'Обновить данные аккаунта',
                        onPressed: _refreshingAccount ? null : _refreshAccount,
                        icon: _refreshingAccount
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
                  if (account == null) ...[
                    if (_refreshingAccount)
                      const LinearProgressIndicator()
                    else ...[
                      Text(
                        _accountError ?? 'Данные подписки ещё не загружены.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _accountError == null
                              ? colors.onSurfaceVariant
                              : colors.error,
                        ),
                      ),
                      if (_accountError != null)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: _refreshAccount,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Повторить'),
                          ),
                        ),
                    ],
                  ] else ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isActive
                            ? activeStatusBackground
                            : colors.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isActive
                                ? Icons.check_circle_rounded
                                : Icons.error_outline_rounded,
                            color: isActive
                                ? activeStatusColor
                                : colors.onErrorContainer,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isActive
                                      ? 'Подписка активна'
                                      : 'Подписка не активна',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: isActive
                                        ? activeStatusColor
                                        : colors.onErrorContainer,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  expiry == null
                                      ? (isActive
                                          ? 'Срок окончания не указан.'
                                          : 'Оформите или продлите подписку, чтобы получить доступ.')
                                      : '${isActive ? 'Действует до' : 'Дата окончания'} ${_formatAccountDate(expiry)}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: isActive
                                        ? activeStatusColor
                                        : colors.onErrorContainer,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final width = (constraints.maxWidth - 8) / 2;
                        final metrics = <(IconData, String, String)>[
                          (
                            Icons.account_balance_wallet_outlined,
                            'Баланс',
                            _formatRubles(account.balance),
                          ),
                          (
                            Icons.percent_rounded,
                            'Скидка',
                            '${_formatNumber(account.totalDiscountPercent)}%',
                          ),
                        ];
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final metric in metrics)
                              SizedBox(
                                width: width,
                                child: _accountMetric(
                                  metric.$1,
                                  metric.$2,
                                  metric.$3,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                    if (_hasSubscriptionTraffic(_primaryMetadata)) ...[
                      const SizedBox(height: 12),
                      const Divider(height: 1),
                      const SizedBox(height: 10),
                      Text(
                        'Использование трафика',
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      _trafficUsage(_primaryMetadata),
                    ],
                    if (_primaryMetadata.devicesLimit != null ||
                        _primaryMetadata.devicesUsed != null) ...[
                      const SizedBox(height: 8),
                      _metadataChip(
                        Icons.devices_rounded,
                        'Устройства',
                        '${_primaryMetadata.devicesUsed ?? 0}/${_primaryMetadata.devicesLimit ?? '∞'}',
                      ),
                    ],
                    if (account.hasMoneyForNextSubscriptionMonth == false &&
                        isActive) ...[
                      const SizedBox(height: 10),
                      _accountNotice(
                        Icons.info_outline_rounded,
                        'На следующее продление может не хватить средств. Лучше пополнить баланс заранее.',
                      ),
                    ],
                    if (_accountError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _accountError!,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: colors.error),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Профиль',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                if (widget.authToken == null) ...[
                  const Text(
                      'Войдите, чтобы посмотреть статус подписки и данные аккаунта.'),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: canUpdate
                        ? () =>
                            Navigator.of(context).pushReplacement<void, void>(
                              MaterialPageRoute<void>(
                                builder: (_) => SubscriptionScreen(
                                  themeMode: _selectedThemeMode,
                                  onThemeModeChanged: widget.onThemeModeChanged,
                                ),
                              ),
                            )
                        : null,
                    icon: const Icon(Icons.login_rounded),
                    label: const Text('Войти'),
                  ),
                ] else ...[
                  Text(
                    account?.name.isNotEmpty == true
                        ? account!.name
                        : widget.accountName.isEmpty
                            ? 'Вход выполнен'
                            : widget.accountName,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (account?.telegram != null) ...[
                    const SizedBox(height: 8),
                    _accountDetail(
                      Icons.alternate_email_rounded,
                      'Telegram',
                      account!.telegram!.startsWith('@')
                          ? account.telegram!
                          : '@${account.telegram}',
                    ),
                  ],
                  if (account?.telegramId != null) ...[
                    const SizedBox(height: 6),
                    _accountDetail(
                      Icons.tag_rounded,
                      'Telegram ID',
                      account!.telegramId!,
                    ),
                  ],
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: canUpdate ? _logout : null,
                    icon: const Icon(Icons.logout_rounded),
                    label: const Text('Выйти из аккаунта'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _accountMetric(IconData icon, String label, String value) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.primary),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
                Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountDetail(IconData icon, String label, String value) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 17, color: colors.onSurfaceVariant),
        const SizedBox(width: 8),
        Text('$label: ', style: Theme.of(context).textTheme.bodySmall),
        Expanded(
          child: Text(
            value,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
        ),
      ],
    );
  }

  Widget _accountNotice(IconData icon, String message) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: colors.tertiaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: colors.onTertiaryContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onTertiaryContainer,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  DateTime? _metadataExpiry(SubscriptionMetadata metadata) {
    final expiresAt = metadata.expiresAt;
    if (expiresAt == null || expiresAt <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000).toLocal();
  }

  bool _hasSubscriptionTraffic(SubscriptionMetadata metadata) =>
      metadata.uploadBytes != null ||
      metadata.downloadBytes != null ||
      metadata.totalBytes != null;

  String _formatAccountDate(DateTime date) {
    const months = [
      'января',
      'февраля',
      'марта',
      'апреля',
      'мая',
      'июня',
      'июля',
      'августа',
      'сентября',
      'октября',
      'ноября',
      'декабря',
    ];
    final local = date.toLocal();
    return '${local.day} ${months[local.month - 1]} ${local.year}';
  }

  String _formatRubles(num value) {
    final amount = value % 1 == 0
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(2).replaceAll('.', ',');
    return '$amount ₽';
  }

  String _formatNumber(num value) => value % 1 == 0
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1).replaceAll('.', ',');
}

class _DesktopNavItem extends StatefulWidget {
  const _DesktopNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  State<_DesktopNavItem> createState() => _DesktopNavItemState();
}

class _DesktopNavItemState extends State<_DesktopNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground =
        widget.selected ? colors.onPrimaryContainer : colors.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = widget.onTap != null),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          color: widget.selected
              ? colors.primaryContainer
              : _hovered
                  ? colors.onSurface.withValues(alpha: .07)
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: widget.onTap,
            mouseCursor: widget.onTap == null
                ? SystemMouseCursors.basic
                : SystemMouseCursors.click,
            borderRadius: BorderRadius.circular(12),
            child: Semantics(
              button: true,
              enabled: widget.onTap != null,
              selected: widget.selected,
              label: widget.label,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    Icon(
                      widget.selected ? widget.selectedIcon : widget.icon,
                      size: 20,
                      color: foreground,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        widget.label,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                              color: foreground,
                              fontWeight: widget.selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactNavItem extends StatefulWidget {
  const _CompactNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  State<_CompactNavItem> createState() => _CompactNavItemState();
}

class _CompactNavItemState extends State<_CompactNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final emphasized = widget.selected || _hovered;
    final foreground = widget.selected
        ? colors.primary
        : _hovered
            ? colors.onSurface
            : colors.onSurfaceVariant;

    return Semantics(
      label: widget.label,
      button: true,
      enabled: widget.onTap != null,
      selected: widget.selected,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          onHover: (hovered) {
            if (_hovered != hovered && widget.onTap != null)
              setState(() => _hovered = hovered);
          },
          mouseCursor: widget.onTap == null
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          borderRadius: BorderRadius.circular(20),
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          focusColor: Colors.transparent,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              border: Border.all(
                color: !emphasized
                    ? Colors.transparent
                    : widget.selected
                        ? colors.primary
                        : colors.outlineVariant,
              ),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  widget.selected ? widget.selectedIcon : widget.icon,
                  size: 18,
                  color: foreground,
                ),
                const SizedBox(width: 6),
                Text(
                  widget.label,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: foreground,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PowerControl extends StatelessWidget {
  const _PowerControl({
    required this.phase,
    required this.enabled,
    required this.onPressed,
    this.size = 110,
  });

  final VpnRuntimePhase phase;
  final bool enabled;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = phase == VpnRuntimePhase.running;
    final busy =
        phase == VpnRuntimePhase.starting || phase == VpnRuntimePhase.stopping;
    final active = running || phase == VpnRuntimePhase.stopping;
    final color = colors.primary;
    final iconSize = size * 0.42;

    return SizedBox.square(
      key: const ValueKey('vpn-power-control'),
      dimension: size,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: running ? 0.26 : 0.08),
              blurRadius: running ? 28 : 16,
              spreadRadius: running ? 2 : 0,
            ),
          ],
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            IconButton(
              onPressed: enabled ? onPressed : null,
              icon: Icon(Icons.power_settings_new_rounded, size: iconSize),
              style: IconButton.styleFrom(
                fixedSize: Size(size, size),
                backgroundColor: active ? color : Colors.transparent,
                disabledBackgroundColor:
                    active ? color.withValues(alpha: 0.65) : Colors.transparent,
                foregroundColor: active ? colors.onPrimary : color,
                disabledForegroundColor: active
                    ? colors.onPrimary.withValues(alpha: 0.7)
                    : color.withValues(alpha: 0.6),
                side: active
                    ? BorderSide.none
                    : BorderSide(color: color, width: 2),
                shape: const CircleBorder(),
              ),
            ),
            if (busy)
              Positioned.fill(
                child: IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: CircularProgressIndicator(
                      strokeWidth: 4,
                      color: color,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PingLoadingIcon extends StatelessWidget {
  const _PingLoadingIcon({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: SizedBox.square(
          dimension: size,
          child: const CircularProgressIndicator(strokeWidth: 2),
        ),
      );
}

abstract final class _MenuMetrics {
  static const gap = 4.0;
  static double rowGap(BuildContext context) => touch(context) ? 0 : 2;

  static bool touch(BuildContext context) =>
      switch (Theme.of(context).platform) {
        TargetPlatform.iOS ||
        TargetPlatform.android ||
        TargetPlatform.fuchsia =>
          true,
        _ => false,
      };

  static EdgeInsets header(BuildContext context) =>
      EdgeInsets.symmetric(horizontal: 8, vertical: touch(context) ? 0 : 2);

  static ButtonStyle action(BuildContext context, {bool group = false}) {
    final mobile = touch(context);
    return IconButton.styleFrom(
      // Preserve the original horizontal padding of the desktop actions.
      padding: group || mobile
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 8),
      minimumSize: mobile ? const Size.square(48) : const Size(32, 26),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

class _ServerOption extends StatelessWidget {
  const _ServerOption({
    required this.profile,
    required this.selected,
    required this.connected,
    required this.pingMs,
    required this.pinging,
    required this.pingModeLabel,
    required this.enabled,
    required this.favorite,
    required this.favoriteEnabled,
    required this.onTap,
    required this.onPing,
    required this.onToggleFavorite,
  });

  final SubscriptionProfile profile;
  final bool selected;
  final bool connected;
  final int? pingMs;
  final bool pinging;
  final String pingModeLabel;
  final bool enabled;
  final bool favorite;
  final bool favoriteEnabled;
  final VoidCallback onTap;
  final VoidCallback onPing;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final leadingEmoji = _leadingEmoji(profile.name);
    final displayName = leadingEmoji == null
        ? profile.name
        : profile.name.trimLeft().characters.skip(1).toString().trimLeft();
    final title = displayName.isEmpty ? profile.name : displayName;

    return Material(
      color: selected
          ? colors.primary.withValues(alpha: 0.16)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: selected
            ? BorderSide(color: colors.primary.withValues(alpha: 0.7))
            : BorderSide.none,
      ),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: EdgeInsets.fromLTRB(10, _MenuMetrics.touch(context) ? 0 : 1,
              6, _MenuMetrics.touch(context) ? 0 : 1),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: leadingEmoji == null
                    ? Icon(
                        _metadataIcon(profile.icon, Icons.public_rounded),
                        size: 20,
                        color:
                            selected ? colors.primary : colors.onSurfaceVariant,
                      )
                    : PlatformEmoji(value: leadingEmoji, size: 20),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      selected: selected,
                      value: connected ? 'Подключён' : null,
                      child: PlatformEmojiText(
                        value: title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    if (profile.description != null)
                      Text(profile.description!,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant)),
                  ],
                ),
              ),
              if (!pinging && pingMs != null)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    pingMs! < 0 ? '—' : '${pingMs!} мс',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color:
                          pingMs! < 0 ? colors.error : colors.onSurfaceVariant,
                    ),
                  ),
                ),
              IconButton(
                tooltip: 'Проверить доступность ($pingModeLabel)',
                style: _MenuMetrics.action(context),
                onPressed: enabled && !pinging ? onPing : null,
                icon: pinging
                    ? const _PingLoadingIcon(size: 16)
                    : const Icon(Icons.speed_rounded, size: 18),
              ),
              IconButton(
                tooltip:
                    favorite ? 'Убрать из избранного' : 'Добавить в избранное',
                style: _MenuMetrics.action(context),
                onPressed: favoriteEnabled ? onToggleFavorite : null,
                icon: Icon(
                  favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                  size: 19,
                  color: favorite ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String? _leadingEmoji(String name) {
  final trimmed = name.trimLeft();
  if (trimmed.isEmpty) return null;

  final first = trimmed.characters.first;
  final codePoints = first.runes.toList(growable: false);
  final hasEmoji = codePoints.any(_isEmojiCodePoint) ||
      codePoints.contains(0x20E3); // keycap emoji
  return hasEmoji ? first : null;
}

bool _isEmojiCodePoint(int codePoint) {
  return (codePoint >= 0x1F000 && codePoint <= 0x1FAFF) ||
      (codePoint >= 0x2600 && codePoint <= 0x27FF) ||
      (codePoint >= 0x2300 && codePoint <= 0x23FF) ||
      (codePoint >= 0x2B00 && codePoint <= 0x2BFF) ||
      const {
        0x00A9,
        0x00AE,
        0x203C,
        0x2049,
        0x2122,
        0x2139,
        0x3030,
        0x303D,
        0x3297,
        0x3299,
      }.contains(codePoint);
}

IconData _metadataIcon(String? value, IconData fallback) => switch (value) {
      'bolt' || 'automatic' => Icons.bolt_rounded,
      'wifi' || '🛜' || '📡' => Icons.wifi_rounded,
      'cellular' || 'signal' || '📶' => Icons.signal_cellular_alt_rounded,
      'layers' || 'servers' => Icons.layers_outlined,
      'link' || 'bypass' => Icons.link_rounded,
      'chat' || 'messengers' => Icons.chat_bubble_outline_rounded,
      'shield' => Icons.shield_outlined,
      _ => fallback,
    };
