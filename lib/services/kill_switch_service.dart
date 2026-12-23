import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android owns the lockdown preference and enforces it in the OS, even when
/// the VPN process dies. A null flag means there is no trustworthy OS reading.
class KillSwitchStatus {
  const KillSwitchStatus({
    this.statusSupported,
    this.alwaysOn,
    this.lockdownEnabled,
    this.awaitingProfile = false,
  });

  final bool? statusSupported;
  final bool? alwaysOn;
  final bool? lockdownEnabled;
  final bool awaitingProfile;

  factory KillSwitchStatus.fromNative(Map<Object?, Object?>? state) {
    bool? flag(String name) {
      final value = state?[name];
      return value is bool ? value : null;
    }

    return KillSwitchStatus(
      statusSupported: flag('statusSupported'),
      alwaysOn: flag('alwaysOn'),
      lockdownEnabled: flag('lockdownEnabled'),
      awaitingProfile: flag('awaitingProfile') == true,
    );
  }
}

class KillSwitchService {
  const KillSwitchService({
    TargetPlatform? platform,
    MethodChannel channel = const MethodChannel('oksanavpn/android_vpn'),
  })  : _platform = platform,
        _channel = channel;

  final TargetPlatform? _platform;
  final MethodChannel _channel;

  bool get isSupported =>
      !kIsWeb && (_platform ?? defaultTargetPlatform) == TargetPlatform.android;

  Future<KillSwitchStatus> status() async {
    if (!isSupported) return const KillSwitchStatus(statusSupported: false);
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>(
        'killSwitchStatus',
      );
      return KillSwitchStatus.fromNative(result);
    } on PlatformException {
      return const KillSwitchStatus();
    } on MissingPluginException {
      return const KillSwitchStatus();
    }
  }

  Future<bool> openSystemSettings() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('openVpnSettings') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
