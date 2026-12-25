import 'dart:io';

import 'package:flutter/services.dart';

/// The network-facing product name identifies this client, not the device.
/// Release builds use the version packaged with the currently running app.
class AppHttpIdentity {
  const AppHttpIdentity._();

  static const product = 'OksanaVPN-Client';
  static const _platformChannel = MethodChannel('oksanavpn/app_updates');
  static final _semanticVersion = RegExp(r'^\d+\.\d+\.\d+$');
  static final _manifestVersion = RegExp(
    r'^version:[ \t]*(\d+\.\d+\.\d+)(?:\+\d+)?[ \t]*$',
    multiLine: true,
  );
  static Future<String>? _cachedAgent;

  static Future<String> get userAgent => _cachedAgent ??= _readUserAgent();

  static Future<String> _readUserAgent() async {
    // Android already exposes installed package version metadata via the
    // updater bridge. The packaged pubspec is the desktop release manifest
    // and is also a fallback if the Android bridge is temporarily unavailable.
    if (Platform.isAndroid) {
      try {
        final info = await _platformChannel
            .invokeMapMethod<String, Object?>('info')
            .timeout(const Duration(seconds: 2));
        final version = info?['version'];
        if (version is String && _semanticVersion.hasMatch(version)) {
          return '$product/$version';
        }
      } catch (_) {
        // Metadata is optional; never prevent loading a subscription.
      }
    }
    try {
      final manifest = await rootBundle.loadString('pubspec.yaml');
      final version = _manifestVersion.firstMatch(manifest)?.group(1);
      if (version != null) return '$product/$version';
    } catch (_) {
      // Do not invent a version or block network requests.
    }
    return product;
  }
}
