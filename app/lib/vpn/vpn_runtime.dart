import 'dart:async';
import 'dart:typed_data';

import 'vpn_diagnostic.dart';

import '../models/local_socks_auth_settings.dart';
import '../models/subscription_profile.dart';
import '../models/vpn_routing_settings.dart';

enum VpnMode { proxy, tun }

enum VpnRuntimePhase { disconnected, starting, running, stopping, error }

class VpnRuntimeSnapshot {
  const VpnRuntimeSnapshot({
    required this.phase,
    this.errorMessage,
    this.userInitiated = false,
    this.networkRecovering = false,
    this.diagnostic,
    this.localProxyPorts = const [],
    this.quickConnectId,
  });

  final VpnRuntimePhase phase;
  final String? errorMessage;
  final bool userInitiated;
  final bool networkRecovering;
  final VpnDiagnostic? diagnostic;
  final List<int> localProxyPorts;

  /// Opaque, process-local identifier of an Android tile-prepared start.
  final String? quickConnectId;
}

abstract interface class VpnRuntime {
  VpnRuntimeSnapshot get snapshot;
  Stream<VpnRuntimeSnapshot> get changes;
  bool supports(VpnMode mode);

  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  });
  Future<void> disconnect();
  void dispose();
}

abstract interface class VpnConnectivityProbe {
  Future<int> probeConnectivity(SubscriptionProfile profile, Uri testUri);
}

/// Optional platform features beyond the basic connection modes.
abstract interface class VpnPlatformFeatures {
  bool get supportsAppRouting;
  bool get supportsAppExclusions;
}

class VpnApplication {
  const VpnApplication({required this.id, required this.name});

  final String id;
  final String name;
}

abstract interface class VpnApplicationCatalog {
  Future<List<VpnApplication>> installedApplications();
}

abstract interface class AndroidApplicationCatalog
    implements VpnApplicationCatalog {
  Future<Uint8List?> applicationIcon(String packageId);
}

abstract interface class WindowsApplicationCatalog
    implements VpnApplicationCatalog {
  Future<Uint8List?> applicationIcon(String path);
}

class VpnRuntimeException implements Exception {
  const VpnRuntimeException(this.message, {this.diagnostic});

  final VpnDiagnostic? diagnostic;

  final String message;

  @override
  String toString() => message;
}
