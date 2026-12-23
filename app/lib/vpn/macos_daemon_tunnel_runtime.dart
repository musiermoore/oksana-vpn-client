import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import '../models/local_socks_auth_settings.dart';
import '../models/subscription_profile.dart';
import '../models/vpn_routing_settings.dart';
import '../services/routing_geo_data_loader.dart';
import '../services/xray_global_dns_configuration.dart';
import '../services/xray_routing_configuration.dart';
import 'vpn_runtime.dart';
import 'vpn_diagnostic.dart';
import 'macos_helper_install_diagnostics.dart';

class MacosDaemonTunnelRuntime implements VpnRuntime {
  static const _socketPath = '/var/run/com.oksana1984.oksanaVpnDesktop.sock';
  static const _maximumResponseWait = Duration(seconds: 30);

  final StreamController<VpnRuntimeSnapshot> _changes =
      StreamController<VpnRuntimeSnapshot>.broadcast();

  VpnRuntimePhase _phase = VpnRuntimePhase.disconnected;
  String? _errorMessage;
  VpnDiagnostic? _diagnostic;
  int? _installedHelperVersion;
  MacosHelperManifest? _bundledManifest;

  VpnDiagnostic _withVersions(VpnDiagnostic diagnostic) =>
      diagnostic.withHelperVersions(
          expected: requiredMacosHelperVersion,
          installed: _installedHelperVersion,
          bundled: _bundledManifest?.apiVersion,
          core: _bundledManifest?.coreVersion);

  Never _installFailure(String code,
      {String stage = 'install_preflight', int? systemCode}) {
    final diagnostic = _withVersions(
        VpnDiagnostic.fromCode(code, stage: stage, systemCode: systemCode));
    throw VpnRuntimeException(diagnostic.summary, diagnostic: diagnostic);
  }

  int? _helperVersion(Map<String, dynamic> status) {
    final value = status['apiVersion'];
    return value is int && value > 0 && value <= 1000 ? value : null;
  }

  Timer? _statusTimer;
  bool _statusCheckInProgress = false;
  bool _disposed = false;

  MacosDaemonTunnelRuntime() {
    unawaited(_loadInitialStatus());
  }

  @override
  VpnRuntimeSnapshot get snapshot => VpnRuntimeSnapshot(
        phase: _phase,
        errorMessage: _errorMessage,
        diagnostic: _diagnostic,
      );

  @override
  Stream<VpnRuntimeSnapshot> get changes => _changes.stream;

  @override
  bool supports(VpnMode mode) =>
      mode == VpnMode.tun &&
      Platform.isMacOS &&
      Abi.current() == Abi.macosArm64;

  @override
  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  }) async {
    if (!supports(mode)) {
      throw const VpnRuntimeException(
          'Режим TUN недоступен на этом устройстве.');
    }
    if (_phase == VpnRuntimePhase.running ||
        _phase == VpnRuntimePhase.starting) {
      throw const VpnRuntimeException('VPN-туннель уже запущен.');
    }

    _setPhase(VpnRuntimePhase.starting);
    _errorMessage = null;
    _diagnostic = null;
    _publish();
    var stage = 'geodata';
    try {
      final rawGeoData = routingSettings.enabled
          ? await RoutingGeoDataLoader.download(routingSettings.activeTemplate)
          : const <String, List<int>>{};
      final geoData = rawGeoData.map(
        (key, bytes) => MapEntry(key, base64Encode(bytes)),
      );
      stage = 'prepare_config';
      final configuration = jsonEncode(
        _prepareConfiguration(profile, routingSettings, globalDnsSettings),
      );
      stage = 'install_service';
      await _ensureServiceInstalled();
      stage = 'service_start';
      final response = await _request({
        'command': 'start',
        'configuration': configuration,
        ...geoData,
      });
      _applyStatus(response['state'] as String? ?? 'running');
      _startStatusPolling();
    } on VpnRuntimeException catch (error) {
      _diagnostic = _withVersions(
          error.diagnostic ?? VpnDiagnostic.fromError(error, stage: stage));
      _setPhase(VpnRuntimePhase.error);
      _errorMessage = error.message;
      _publish();
      rethrow;
    } on SocketException catch (error) {
      _diagnostic = _withVersions(VpnDiagnostic.fromError(error, stage: stage));
      _setPhase(VpnRuntimePhase.error);
      _errorMessage = 'Не удалось связаться со службой VPN.';
      _publish();
      throw VpnRuntimeException(_errorMessage!);
    } on ProcessException catch (error) {
      _diagnostic = _withVersions(VpnDiagnostic.fromError(error, stage: stage));
      _setPhase(VpnRuntimePhase.error);
      _errorMessage = 'Не удалось установить компонент VPN.';
      _publish();
      throw VpnRuntimeException(_errorMessage!);
    } catch (error) {
      _diagnostic = _withVersions(VpnDiagnostic.fromError(error, stage: stage));
      _setPhase(VpnRuntimePhase.error);
      _errorMessage = 'Не удалось запустить TUN-туннель.';
      _publish();
      throw VpnRuntimeException(_errorMessage!);
    }
  }

  @override
  Future<void> disconnect() async {
    if (_phase == VpnRuntimePhase.disconnected) return;
    _setPhase(VpnRuntimePhase.stopping);
    _publish();
    try {
      final response = await _request({'command': 'stop'});
      _applyStatus(response['state'] as String? ?? 'disconnected');
      _statusTimer?.cancel();
      _statusTimer = null;
    } on VpnRuntimeException catch (error) {
      _diagnostic = error.diagnostic ??
          VpnDiagnostic.fromError(error, stage: 'service_stop');
      _setPhase(VpnRuntimePhase.error);
      _errorMessage = error.message;
      _publish();
      rethrow;
    } on SocketException catch (error) {
      _diagnostic = VpnDiagnostic.fromError(error, stage: 'service_stop');
      _setPhase(VpnRuntimePhase.error);
      _errorMessage = 'Не удалось связаться со службой VPN.';
      _publish();
      throw VpnRuntimeException(_errorMessage!);
    }
  }

  Map<String, dynamic> _prepareConfiguration(
    SubscriptionProfile profile,
    VpnRoutingSettings routingSettings,
    GlobalDnsSettings globalDnsSettings,
  ) {
    final configuration =
        jsonDecode(jsonEncode(profile.toRuntimeConfiguration()))
            as Map<String, dynamic>;
    if (configuration['outbounds'] is! List ||
        (configuration['outbounds'] as List).isEmpty) {
      throw const VpnRuntimeException('В профиле отсутствуют Xray outbounds.');
    }

    final inbounds = configuration['inbounds'] is List
        ? (configuration['inbounds'] as List).whereType<Map>().toList()
        : <Map>[];
    final existingTags =
        inbounds.map((inbound) => inbound['tag']).whereType<String>().toSet();

    Map<String, dynamic>? existingSniffing;
    for (final inbound in inbounds) {
      final sniffing = inbound['sniffing'];
      if (sniffing is Map) {
        existingSniffing = Map<String, dynamic>.from(sniffing);
        break;
      }
    }

    final sniffing = existingSniffing ??
        <String, dynamic>{
          'enabled': true,
          'destOverride': ['http', 'tls', 'quic'],
        };
    final needsDomainSniffing = routingSettings.enabled &&
        (routingSettings.activeTemplate.usesFakeDns ||
            routingSettings.activeTemplate.rules
                .any((rule) => rule.hasDomainTarget));
    if (needsDomainSniffing) {
      final overrides = sniffing['destOverride'] is List
          ? (sniffing['destOverride'] as List).whereType<String>().toList()
          : <String>[];
      for (final protocol in ['http', 'tls', 'quic']) {
        if (!overrides.contains(protocol)) overrides.add(protocol);
      }
      if (routingSettings.activeTemplate.usesFakeDns &&
          !overrides.contains('fakedns')) {
        overrides.add('fakedns');
      }
      sniffing
        ..['enabled'] = true
        ..['routeOnly'] = true
        ..['destOverride'] = overrides;
    }

    configuration['inbounds'] = [
      {
        'tag': 'oksana-tun',
        'protocol': 'tun',
        'port': 0,
        'settings': {
          'mtu': 1500,
          'autoSystemRoutingTable': ['0.0.0.0/0', '::/0'],
          'autoOutboundsInterface': 'auto',
        },
        'sniffing': sniffing,
      },
    ];

    final routing = configuration['routing'];
    if (routing is Map && routing['rules'] is List) {
      for (final value in routing['rules'] as List) {
        if (value is! Map) continue;
        final inboundTags = value['inboundTag'];
        if (inboundTags is String && existingTags.contains(inboundTags)) {
          value['inboundTag'] = 'oksana-tun';
        } else if (inboundTags is List) {
          final tags = inboundTags.whereType<String>().toList();
          if (tags.any(existingTags.contains)) {
            value['inboundTag'] = [
              ...tags.where((tag) => !existingTags.contains(tag)),
              'oksana-tun',
            ];
          }
        }
      }
    }

    if (routingSettings.enabled) {
      XrayRoutingConfiguration.apply(
        configuration,
        routingSettings,
        inboundTags: const ['oksana-tun'],
      );
    }
    XrayGlobalDnsConfiguration.apply(
      configuration,
      globalDnsSettings,
      routingSettings: routingSettings,
      inboundTags: const ['oksana-tun'],
    );
    return configuration;
  }

  Future<void> _ensureServiceInstalled() async {
    _bundledManifest = null;
    _installedHelperVersion = null;
    final resourceDirectory = _resourceDirectory;
    final manifestFile = File('$resourceDirectory/vpn-helper-manifest.json');
    try {
      _bundledManifest =
          MacosHelperManifest.parse(await manifestFile.readAsString());
    } on FileSystemException {
      // A stale native app may not contain the new manifest at all.
    }
    try {
      final status = await _request({'command': 'status'});
      _installedHelperVersion = _helperVersion(status);
      if (_installedHelperVersion == requiredMacosHelperVersion) return;
    } on SocketException {
      // First install or stopped helper; preflight the complete bundle below.
    }

    final manifest = _bundledManifest;
    if (manifest == null || manifest.apiVersion != requiredMacosHelperVersion) {
      _installFailure('install_bundle_stale');
    }
    for (final name in [
      'vpn-helper',
      'xray',
      'geoip.dat',
      'geosite.dat',
      'install_vpn_daemon.sh',
      'com.oksana1984.oksanaVpnDesktop.daemon.plist'
    ]) {
      if (!await File('$resourceDirectory/$name').exists()) {
        _installFailure('install_resource_missing');
      }
    }
    final hashResult = await Process.run(
        '/usr/bin/shasum', ['-a', '256', '$resourceDirectory/vpn-helper']);
    final digest = RegExp(r'^([a-f0-9]{64})\s')
        .firstMatch(hashResult.stdout as String)
        ?.group(1);
    if (hashResult.exitCode != 0 || !manifest.accepts(digest ?? '')) {
      _installFailure('install_bundle_stale',
          systemCode: hashResult.exitCode != 0 ? hashResult.exitCode : null);
    }
    final installerPath = '$resourceDirectory/install_vpn_daemon.sh';
    final uidResult = await Process.run('/usr/bin/id', ['-u']);
    if (uidResult.exitCode != 0) {
      _installFailure('install_owner_invalid',
          stage: 'install_owner', systemCode: uidResult.exitCode);
    }
    final uid = (uidResult.stdout as String).trim();
    if (!RegExp(r'^[1-9][0-9]*$').hasMatch(uid)) {
      _installFailure('install_owner_invalid', stage: 'install_owner');
    }

    const appleScript = '''
on run argv
  set installer to quoted form of (item 1 of argv)
  set ownerUID to item 2 of argv
  do shell script installer & " " & ownerUID with prompt "Установить системный компонент Oksana VPN?" with administrator privileges
end run
''';
    final result = await Process.run(
        '/usr/bin/osascript', ['-e', appleScript, installerPath, uid]);
    if (result.exitCode != 0) {
      final diagnostic = _withVersions(classifyMacosInstallerFailure(
          result.stderr as String, result.exitCode));
      throw VpnRuntimeException(diagnostic.summary, diagnostic: diagnostic);
    }

    // Delay after every unsuccessful poll (including an old-version reply).
    bool responded = false;
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        final status = await _request({'command': 'status'});
        responded = true;
        _installedHelperVersion = _helperVersion(status);
        if (_installedHelperVersion == requiredMacosHelperVersion) return;
      } on SocketException {
        // launchd may still be starting the new service.
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _installFailure(
        responded ? 'install_version_mismatch' : 'install_status_timeout',
        stage: 'install_verify');
  }

  Future<Map<String, dynamic>> _request(Map<String, Object?> request) async {
    Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress(_socketPath, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 3),
      );
    } on SocketException {
      rethrow;
    }

    try {
      socket.write('${jsonEncode(request)}\n');
      await socket.flush();
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(_maximumResponseWait);
      final response = jsonDecode(line) as Map<String, dynamic>;
      if (response['ok'] != true) {
        final structured = response['diagnostic'];
        final diagnostic = structured is Map
            ? VpnDiagnostic.fromNativePayload(structured)
            : VpnDiagnostic.fromNativeMessage(response['error'] as String?,
                stage: request['command'] == 'start'
                    ? 'service_start'
                    : request['command'] == 'stop'
                        ? 'service_stop'
                        : 'status');
        throw VpnRuntimeException(diagnostic.summary, diagnostic: diagnostic);
      }
      return response;
    } on TimeoutException {
      throw const VpnRuntimeException('VPN-служба не ответила вовремя.');
    } on FormatException {
      throw const VpnRuntimeException('VPN-служба вернула неверный ответ.');
    } finally {
      socket.destroy();
    }
  }

  String get _resourceDirectory {
    final executable = File(Platform.resolvedExecutable);
    return '${executable.parent.parent.path}/Resources';
  }

  void _startStatusPolling() {
    _statusTimer?.cancel();
    _statusTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_statusCheckInProgress || _disposed) return;
      _statusCheckInProgress = true;
      try {
        final response = await _request({'command': 'status'});
        _applyStatus(response['state'] as String? ?? 'disconnected');
      } on Object {
        if (_phase == VpnRuntimePhase.running) {
          _setPhase(VpnRuntimePhase.error);
          _errorMessage = 'Потеряна связь со службой VPN.';
          _publish();
        }
      } finally {
        _statusCheckInProgress = false;
      }
    });
  }

  Future<void> _loadInitialStatus() async {
    try {
      final response = await _request({'command': 'status'});
      if (_disposed) return;
      _applyStatus(response['state'] as String? ?? 'disconnected');
      if (_phase == VpnRuntimePhase.running) _startStatusPolling();
    } on SocketException catch (error) {
      // A genuinely uninstalled daemon is known disconnected. An installed
      // but unreachable component is unknown, not safe to update blindly.
      if (!_disposed &&
          error.osError?.errorCode == 2 &&
          !await File('/Library/Application Support/OksanaVPN/vpn-helper')
              .exists()) {
        _applyStatus('disconnected');
      }
    } catch (_) {
      // Leave state unconfirmed when an installed service cannot be queried.
    }
  }

  void _applyStatus(String state) {
    switch (state) {
      case 'running':
        _setPhase(VpnRuntimePhase.running);
        break;
      case 'starting':
        _setPhase(VpnRuntimePhase.starting);
        break;
      case 'stopping':
        _setPhase(VpnRuntimePhase.stopping);
        break;
      default:
        _setPhase(VpnRuntimePhase.disconnected);
        _statusTimer?.cancel();
        _statusTimer = null;
        break;
    }
    _publish();
  }

  void _setPhase(VpnRuntimePhase phase) {
    _phase = phase;
    if (phase == VpnRuntimePhase.running ||
        phase == VpnRuntimePhase.disconnected) {
      _errorMessage = null;
      _diagnostic = null;
    }
  }

  void _publish() {
    if (!_disposed && !_changes.isClosed) _changes.add(snapshot);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _statusTimer?.cancel();
    unawaited(_changes.close());
  }
}
