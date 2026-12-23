import 'dart:convert';
import 'dart:io';

import '../models/subscription_profile.dart';
import '../vpn/vpn_runtime.dart';

class CurrentConnectionResult {
  const CurrentConnectionResult(this.ip, this.country, this.countryCode);
  final String ip;
  final String? country;
  final String? countryCode;
}

/// Measures the route of this explicit request. In TUN mode split routing may
/// deliberately bypass the tunnel; never equate a response with leak safety.
/// Proxy mode must use a verified currently active HTTP loopback inbound.
class CurrentConnectionChecker {
  const CurrentConnectionChecker();
  static final _geoEndpoint =
      Uri.https('ipwho.is', '/', {'fields': 'success,ip,country,country_code'});

  static int? activeHttpProxyPort(
      SubscriptionProfile? profile, VpnRuntimeSnapshot state) {
    if (profile == null) return null;
    for (final inbound in profile.inbounds) {
      final port = inbound['port'];
      if (inbound['protocol'] == 'http' &&
          inbound['listen'] == '127.0.0.1' &&
          port is int &&
          port > 0 &&
          port <= 65535 &&
          state.localProxyPorts.contains(port)) return port;
    }
    return null;
  }

  bool supports(VpnMode mode, SubscriptionProfile? profile,
          VpnRuntimeSnapshot state) =>
      state.phase == VpnRuntimePhase.running &&
      (mode == VpnMode.tun || activeHttpProxyPort(profile, state) != null);

  HttpClient? _client(
      VpnMode mode, SubscriptionProfile? profile, VpnRuntimeSnapshot state) {
    if (!supports(mode, profile, state)) return null;
    final port =
        mode == VpnMode.proxy ? activeHttpProxyPort(profile, state) : null;
    return HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..findProxy = (_) => port == null ? 'DIRECT' : 'PROXY 127.0.0.1:$port';
  }

  Future<bool?> checkConnectivity(VpnMode mode, SubscriptionProfile? profile,
      VpnRuntimeSnapshot state, Uri target) async {
    final client = _client(mode, profile, state);
    if (client == null) return null;
    try {
      final request =
          await client.getUrl(target).timeout(const Duration(seconds: 8));
      request.followRedirects = false;
      request.headers
          .set(HttpHeaders.userAgentHeader, 'OksanaVPN-Connectivity');
      final response =
          await request.close().timeout(const Duration(seconds: 8));
      return response.statusCode >= 200 && response.statusCode < 400;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Called only after explicit user consent, never in background recovery.
  Future<CurrentConnectionResult?> inspect(VpnMode mode,
      SubscriptionProfile? profile, VpnRuntimeSnapshot state) async {
    final client = _client(mode, profile, state);
    if (client == null) return null;
    try {
      final request =
          await client.getUrl(_geoEndpoint).timeout(const Duration(seconds: 8));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers
          .set(HttpHeaders.userAgentHeader, 'OksanaVPN-Connectivity');
      final response =
          await request.close().timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 8))) {
        if (bytes.length + chunk.length > 4096) return null;
        bytes.addAll(chunk);
      }
      return parseResult(utf8.decode(bytes));
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static CurrentConnectionResult? parseResult(String body) {
    try {
      final data = jsonDecode(body);
      if (data is! Map || data['success'] != true) return null;
      final ip = data['ip'];
      if (ip is! String || InternetAddress.tryParse(ip) == null) return null;
      final country = data['country'];
      final code = data['country_code'];
      return CurrentConnectionResult(
          ip,
          country is String &&
                  country.length < 100 &&
                  !RegExp(r'[\x00-\x1f\x7f]').hasMatch(country)
              ? country
              : null,
          code is String && RegExp(r'^[A-Z]{2}$').hasMatch(code) ? code : null);
    } catch (_) {
      return null;
    }
  }
}
