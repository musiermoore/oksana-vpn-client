import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';

import '../models/local_socks_auth_settings.dart';
import '../models/subscription_profile.dart';
import '../models/vpn_routing_settings.dart';
import 'vpn_runtime.dart';
import 'windows_proxy_runtime.dart';
import 'windows_tun_runtime.dart';

class WindowsVpnRuntime
    implements
        VpnRuntime,
        VpnConnectivityProbe,
        VpnPlatformFeatures,
        WindowsApplicationCatalog {
  final WindowsProxyRuntime _proxy = WindowsProxyRuntime();
  final WindowsTunRuntime _tunnel = WindowsTunRuntime();
  final StreamController<VpnRuntimeSnapshot> _changes =
      StreamController<VpnRuntimeSnapshot>.broadcast();
  VpnRuntime? _active;
  StreamSubscription<VpnRuntimeSnapshot>? _activeChanges;
  late final StreamSubscription<VpnRuntimeSnapshot> _initialTunnelChanges;
  VpnRuntimeSnapshot _snapshot =
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
  bool _disposed = false;

  WindowsVpnRuntime() {
    _initialTunnelChanges = _tunnel.changes.listen((value) {
      if (_active != null && !identical(_active, _tunnel)) return;
      if (value.phase == VpnRuntimePhase.disconnected) {
        _active = null;
      } else {
        _active = _tunnel;
      }
      _snapshot = value;
      _publish();
    });
  }

  @override
  VpnRuntimeSnapshot get snapshot => _snapshot;

  @override
  Stream<VpnRuntimeSnapshot> get changes => _changes.stream;

  @override
  bool supports(VpnMode mode) =>
      Platform.isWindows && (_proxy.supports(mode) || _tunnel.supports(mode));

  @override
  bool get supportsAppRouting => supports(VpnMode.tun);

  @override
  bool get supportsAppExclusions => false;

  static const _catalog = MethodChannel('oksanavpn/vpn_runtime');

  Future<List<VpnApplication>>? _catalogRequest;

  @override
  Future<List<VpnApplication>> installedApplications() =>
      _catalogRequest ??= _readApplications().whenComplete(() {
        _catalogRequest = null;
      });

  Future<List<VpnApplication>> _readApplications() async {
    final entries =
        await _catalog.invokeListMethod<Object?>('listWindowsApplications');
    return (entries ?? const [])
        .whereType<Map>()
        .where((entry) => entry['id'] is String && entry['name'] is String)
        .map((entry) => VpnApplication(
            id: entry['id'] as String, name: entry['name'] as String))
        .toList(growable: false);
  }

  @override
  Future<Uint8List?> applicationIcon(String path) async =>
      _catalog.invokeMethod<Uint8List>('windowsApplicationIcon', path);

  @override
  Future<int> probeConnectivity(
      SubscriptionProfile profile, Uri testUri) async {
    // Probes must not mutate or stop the user's active proxy instance.
    final probeRuntime = WindowsProxyRuntime();
    try {
      return await probeRuntime.probeConnectivity(profile, testUri);
    } finally {
      probeRuntime.dispose();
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
    final runtime = switch (mode) {
      VpnMode.proxy => _proxy,
      VpnMode.tun => _tunnel,
    };
    if (!runtime.supports(mode)) {
      throw const VpnRuntimeException('Этот режим VPN сейчас недоступен.');
    }
    // Proxy starts outside the native TUN queue. Cover both manual and
    // recovery connects with the same window-thread exit reservation.
    if (await _catalog.invokeMethod<bool>('beginVpnStart') != true) {
      throw const VpnRuntimeException('Выполняется выход из Oksana VPN.');
    }
    try {
      await _activeChanges?.cancel();
      _active = runtime;
      _snapshot = runtime.snapshot;
      _activeChanges = runtime.changes.listen((value) {
        _snapshot = value;
        if (value.phase == VpnRuntimePhase.disconnected) _active = null;
        _publish();
      });
      _publish();
      try {
        await runtime.connect(
          profile,
          mode,
          routingSettings: routingSettings,
          globalDnsSettings: globalDnsSettings,
          localSocksAuthSettings: localSocksAuthSettings,
        );
      } finally {
        _snapshot = runtime.snapshot;
        _publish();
      }
    } finally {
      await _catalog.invokeMethod<void>('endVpnStart');
    }
  }

  @override
  Future<void> disconnect() async {
    final runtime = _active;
    if (runtime == null) return;
    await runtime.disconnect();
    _snapshot = runtime.snapshot;
    if (_snapshot.phase == VpnRuntimePhase.disconnected) _active = null;
    _publish();
  }

  void _publish() {
    if (!_disposed && !_changes.isClosed) _changes.add(_snapshot);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_initialTunnelChanges.cancel());
    unawaited(_activeChanges?.cancel());
    _proxy.dispose();
    _tunnel.dispose();
    unawaited(_changes.close());
  }
}
