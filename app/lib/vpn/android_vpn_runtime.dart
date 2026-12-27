import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/local_socks_auth_settings.dart';
import '../models/subscription_profile.dart';
import '../models/vpn_routing_settings.dart';
import '../services/routing_geo_data_loader.dart';
import 'android_xray_configuration.dart';
import 'vpn_runtime.dart';
import 'vpn_diagnostic.dart';

class AndroidVpnRuntime
    implements
        VpnRuntime,
        VpnConnectivityProbe,
        VpnPlatformFeatures,
        AndroidApplicationCatalog {
  AndroidVpnRuntime() {
    _subscription = _events.listen(_acceptState, onError: (Object error) {
      _update(VpnRuntimeSnapshot(
        diagnostic: VpnDiagnostic.fromError(error, stage: 'status'),
        phase: VpnRuntimePhase.error,
        errorMessage: 'Потеряна связь со службой Android VPN.',
      ));
    });
  }

  static const _channel = MethodChannel('oksanavpn/android_vpn');
  static final _events = const EventChannel('oksanavpn/android_vpn_events')
      .receiveBroadcastStream();

  final _changes = StreamController<VpnRuntimeSnapshot>.broadcast();
  late final StreamSubscription<dynamic> _subscription;
  VpnRuntimeSnapshot _snapshot =
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
  bool _disposed = false;
  bool _preparing = false;
  int _operation = 0;
  int _quickPreparation = 0;

  @override
  VpnRuntimeSnapshot get snapshot => _snapshot;

  @override
  Stream<VpnRuntimeSnapshot> get changes => _changes.stream;

  @override
  bool supports(VpnMode mode) => true;

  @override
  bool get supportsAppRouting => true;

  @override
  bool get supportsAppExclusions => true;

  @override
  Future<Uint8List?> applicationIcon(String packageId) async {
    if (packageId.length > 255 ||
        packageId != 'android' &&
            !RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$')
                .hasMatch(packageId)) {
      return null;
    }
    try {
      final icon =
          await _channel.invokeMethod<Uint8List>('applicationIcon', packageId);
      return icon != null && icon.length <= 64 * 1024 ? icon : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<VpnApplication>> installedApplications() async {
    final result = await _channel.invokeListMethod<Object?>('installedApps');
    return (result ?? const [])
        .whereType<Map>()
        .where((entry) => entry['id'] is String && entry['name'] is String)
        .map((entry) => VpnApplication(
            id: entry['id'] as String, name: entry['name'] as String))
        .toList(growable: false);
  }

  /// Prepare one selected profile for an explicit Android Quick Settings tap.
  /// Native holds only a bounded memory copy and never uses it for auto-start.
  Future<void> prepareQuickConnect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
    DateTime? expiresAt,
    String? quickConnectId,
  }) async {
    if (_disposed) return;
    final generation = ++_quickPreparation;
    try {
      await _channel.invokeMethod<void>('invalidateQuickConnect');
      if (_disposed || generation != _quickPreparation) return;
      final expiry = expiresAt ?? DateTime.now().add(const Duration(hours: 12));
      if (!expiry.isAfter(DateTime.now())) return;
      final request = AndroidXrayConfiguration.prepare(
        profile,
        mode,
        routingSettings,
        globalDnsSettings,
        localSocksAuthSettings,
      );
      request['profileName'] = profile.name;
      request['expiresAt'] = expiry.millisecondsSinceEpoch;
      if (quickConnectId != null) request['quickConnectId'] = quickConnectId;
      final data =
          await RoutingGeoDataLoader.download(profile, routingSettings);
      for (final entry in data.entries) {
        request[entry.key] = entry.value is Uint8List
            ? entry.value
            : Uint8List.fromList(entry.value);
      }
      if (_disposed ||
          generation != _quickPreparation ||
          !expiry.isAfter(DateTime.now())) {
        return;
      }
      await _channel.invokeMethod<void>('prepareQuickConnect', request);
    } catch (_) {
      // Preparation is auxiliary; an unavailable profile falls back to UI.
    }
  }

  /// Invalidation wins over any asynchronous geodata preparation.
  Future<void> invalidateQuickConnect() async {
    ++_quickPreparation;
    try {
      await _channel.invokeMethod<void>('invalidateQuickConnect');
    } on PlatformException {
      // Native state may already be gone.
    } on MissingPluginException {
      // No native channel in host-only tests.
    }
  }

  @override
  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  }) async {
    if (_disposed ||
        snapshot.phase == VpnRuntimePhase.starting ||
        snapshot.phase == VpnRuntimePhase.running ||
        snapshot.phase == VpnRuntimePhase.stopping) {
      throw const VpnRuntimeException('Служба Android VPN уже занята.');
    }
    final operation = ++_operation;
    _preparing = true;
    _update(const VpnRuntimeSnapshot(phase: VpnRuntimePhase.starting));
    var stage = 'prepare_config';
    try {
      final request = AndroidXrayConfiguration.prepare(
        profile,
        mode,
        routingSettings,
        globalDnsSettings,
        localSocksAuthSettings,
      );
      request['profileName'] = profile.name;
      stage = 'geodata';
      final data =
          await RoutingGeoDataLoader.download(profile, routingSettings);
      for (final entry in data.entries) {
        request[entry.key] = entry.value is Uint8List
            ? entry.value
            : Uint8List.fromList(entry.value);
      }
      if (_disposed || operation != _operation) return;
      _preparing = false;
      stage = 'native_start';
      final state =
          await _channel.invokeMapMethod<String, Object?>('start', request);
      if (operation == _operation) _acceptState(state);
    } catch (error) {
      if (_disposed || operation != _operation) return;
      _preparing = false;
      if (error is PlatformException && error.code == 'cancelled') {
        _update(const VpnRuntimeSnapshot(
          phase: VpnRuntimePhase.disconnected,
          userInitiated: true,
        ));
        return;
      }
      final message = error is VpnRuntimeException
          ? error.message
          : _message(error is PlatformException ? error.code : null);
      _update(VpnRuntimeSnapshot(
          phase: VpnRuntimePhase.error,
          userInitiated:
              error is PlatformException && error.code == 'permission',
          errorMessage: message,
          diagnostic: VpnDiagnostic.fromError(error, stage: stage)));
      throw VpnRuntimeException(message);
    }
  }

  @override
  Future<void> disconnect() async {
    if (_disposed) return;
    final operation = ++_operation;
    _preparing = false;
    _update(const VpnRuntimeSnapshot(phase: VpnRuntimePhase.stopping));
    try {
      final state = await _channel.invokeMapMethod<String, Object?>('stop');
      if (operation == _operation) _acceptState(state);
    } catch (error) {
      if (operation != _operation) return;
      const message = 'Не удалось отключить Android VPN.';
      _update(VpnRuntimeSnapshot(
          phase: VpnRuntimePhase.error,
          errorMessage: message,
          diagnostic: VpnDiagnostic.fromError(error, stage: 'disconnect')));
      throw const VpnRuntimeException(message);
    }
  }

  @override
  Future<int> probeConnectivity(
      SubscriptionProfile profile, Uri testUri) async {
    try {
      return await _channel.invokeMethod<int>('probe', {
            'config': jsonEncode(
                {'outbounds': profile.toRuntimeConfiguration()['outbounds']}),
            'url': testUri.toString(),
          }) ??
          -1;
    } catch (_) {
      return -1;
    }
  }

  void _acceptState(Object? value) {
    if (_preparing || value is! Map) return;
    final phase = switch (value['state']) {
      'starting' => VpnRuntimePhase.starting,
      'running' => VpnRuntimePhase.running,
      'stopping' => VpnRuntimePhase.stopping,
      'error' => VpnRuntimePhase.error,
      _ => VpnRuntimePhase.disconnected,
    };
    final ports = value['ports'];
    _update(VpnRuntimeSnapshot(
      phase: phase,
      quickConnectId: (phase == VpnRuntimePhase.starting ||
                  phase == VpnRuntimePhase.running) &&
              value['quickConnectId'] is String
          ? value['quickConnectId'] as String
          : null,
      userInitiated: value['userInitiated'] == true,
      networkRecovering: value['networkRecovering'] == true,
      localProxyPorts:
          ports is List ? ports.whereType<int>().toList() : const [],
      diagnostic: phase == VpnRuntimePhase.error
          ? VpnDiagnostic.fromCode(value['error'],
              stage: value['stage'] ?? 'native_start')
          : null,
      errorMessage:
          phase == VpnRuntimePhase.error ? _message(value['error']) : null,
    ));
  }

  static String _message(Object? code) => switch (code) {
        'permission' => 'Разрешите VPN в системном диалоге Android.',
        'lockdown_requires_tun' =>
          'При включённом постоянном VPN Android используйте режим TUN.',
        'service_destroyed' => 'Служба Android VPN была остановлена системой.',
        'unsupported' =>
          'Смешанные правила по приложениям требуют Android 11 или новее.',
        'app_rules' =>
          'Для правил используйте имена пакетов установленных приложений Android.',
        'proxy_port' =>
          'Не удалось открыть локальные SOCKS/HTTP-порты. Проверьте, свободны ли они.',
        'geodata' => 'Не удалось подготовить базы GeoIP и GeoSite.',
        'revoked' => 'Android отозвал разрешение VPN или запустил другой VPN.',
        'busy' => 'Служба Android VPN уже занята.',
        _ =>
          'Не удалось запустить Xray на Android. Проверьте профиль и настройки VPN.',
      };

  void _update(VpnRuntimeSnapshot value) {
    if (_disposed) return;
    _snapshot = value;
    _changes.add(value);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_subscription.cancel());
    unawaited(_changes.close());
  }
}
