import '../models/vpn_routing_settings.dart';
import '../vpn/vpn_runtime.dart';

/// Global Windows TUN process routing. Explicitly saved policy outranks
/// template/profile traffic routes but retains DNS and blocking rules.
class WindowsAppProxyConfiguration {
  static const _inbound = 'oksana-tun';
  static const _overheads = {'freedom', 'blackhole', 'dns', 'loopback'};

  static bool _isVpn(Map outbound) =>
      outbound['protocol'] is String &&
      !_overheads.contains(outbound['protocol']);

  static bool _tunDefault(Map rule) {
    final tags = rule['inboundTag'];
    final forTunnel = tags == null ||
        tags == _inbound ||
        (tags is List && tags.contains(_inbound));
    final network = rule['network'];
    return forTunnel &&
        (network == null || network == 'tcp,udp' || network == 'udp,tcp') &&
        rule.keys.every(const {
          'type',
          'inboundTag',
          'network',
          'ruleTag',
          'balancerTag',
          'outboundTag'
        }.contains);
  }

  /// Capture the profile default before a local routing template replaces it.
  static Map<String, dynamic>? profileDefault(Map<String, dynamic> config) {
    final routing = config['routing'];
    if (routing is! Map || routing['rules'] is! List) return null;
    for (final rule in (routing['rules'] as List).whereType<Map>()) {
      if (_tunDefault(rule)) {
        if (rule['outboundTag'] is String) {
          return {'outboundTag': rule['outboundTag']};
        }
        if (rule['balancerTag'] is String) {
          return {'balancerTag': rule['balancerTag']};
        }
      }
    }
    return null;
  }

  static void apply(Map<String, dynamic> config, WindowsAppProxySettings policy,
      {Map<String, dynamic>? preferredVpnTarget}) {
    final paths = WindowsAppProxySettings.normalizedPaths(policy.paths);
    if (policy.mode == PerAppProxyMode.on && paths.isEmpty) {
      throw const VpnRuntimeException(
          'Выбери хотя бы одно приложение для режима «Только выбранные».');
    }
    final selective = policy.mode != PerAppProxyMode.off && paths.isNotEmpty;
    final dns = config['dns'];
    if (selective &&
        (config['fakedns'] != null ||
            (dns is Map &&
                dns['servers'] is List &&
                (dns['servers'] as List).any((server) =>
                    server == 'fakedns' ||
                    (server is Map && server['address'] == 'fakedns'))))) {
      throw const VpnRuntimeException(
          'Прокси по выбранным приложениям пока несовместим с FakeDNS. Выбери обычный DNS.');
    }

    final outbounds = (config['outbounds'] as List)
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final tags = outbounds.map((o) => o['tag']).whereType<String>().toSet();
    String unique(String base) {
      var tag = base;
      var index = 2;
      while (!tags.add(tag)) {
        tag = '$base-${index++}';
      }
      return tag;
    }

    for (final outbound in outbounds) {
      if (outbound['tag'] is! String || outbound['tag'] == '') {
        outbound['tag'] = unique('oksana-app-outbound');
      }
    }
    final vpn = outbounds.where(_isVpn).toList();
    if (vpn.isEmpty) {
      throw const VpnRuntimeException('В конфигурации не найден VPN-выход.');
    }
    final vpnTags = vpn.map((o) => o['tag'] as String).toSet();
    final routing = config['routing'] is Map
        ? Map<String, dynamic>.from(config['routing'] as Map)
        : <String, dynamic>{};
    if (routing['script'] is String &&
        (routing['script'] as String).isNotEmpty) {
      throw const VpnRuntimeException(
          'Скриптовая маршрутизация несовместима с общим режимом приложений.');
    }
    // A dedicated freedom outbound avoids inheriting redirected destinations
    // or chained proxy options from a profile's freedom outbound.
    final directTag = unique('oksana-app-direct');
    outbounds.add({
      'tag': directTag,
      'protocol': 'freedom',
      'settings': <String, dynamic>{}
    });
    config['outbounds'] = outbounds;
    bool usableBalancer(String tag) {
      final balancers = routing['balancers'];
      if (balancers is! List) return false;
      for (final balancer in balancers.whereType<Map>()) {
        if (balancer['tag'] != tag || balancer['selector'] is! List) continue;
        final selectors = (balancer['selector'] as List).whereType<String>();
        final selected = outbounds
            .where((o) => selectors
                .any((selector) => (o['tag'] as String).startsWith(selector)))
            .toList();
        final fallback = balancer['fallbackTag'];
        return selected.isNotEmpty &&
            selected.every(_isVpn) &&
            (fallback == null || fallback == '' || vpnTags.contains(fallback));
      }
      return false;
    }

    final preferred = preferredVpnTarget ?? profileDefault(config);
    final vpnTarget = preferred != null &&
            (vpnTags.contains(preferred['outboundTag']) ||
                (preferred['balancerTag'] is String &&
                    usableBalancer(preferred['balancerTag'] as String)))
        ? preferred
        : <String, dynamic>{'outboundTag': vpn.first['tag']};

    final rules =
        (routing['rules'] is List ? routing['rules'] as List : const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
    final infrastructureTags = outbounds
        .where((o) => o['protocol'] == 'dns' || o['protocol'] == 'blackhole')
        .map((o) => o['tag'])
        .toSet();
    final infrastructure = rules
        .where((r) =>
            infrastructureTags.contains(r['outboundTag']) ||
            r['port']?.toString() == '53')
        .toList();
    final direct = <String, dynamic>{'outboundTag': directTag};
    Map<String, dynamic> target(bool useVpn) => useVpn ? vpnTarget : direct;
    routing['rules'] = [
      ...infrastructure,
      if (selective)
        {
          'type': 'field',
          'inboundTag': [_inbound],
          'network': 'tcp,udp',
          'process': paths,
          ...target(policy.mode == PerAppProxyMode.on),
        },
      {
        'type': 'field',
        'inboundTag': [_inbound],
        'network': 'tcp,udp',
        ...target(policy.mode != PerAppProxyMode.on),
      },
      // Non-TUN traffic (internal DNS resolver tags etc.) still uses its
      // profile rules. The preceding catch-all applies only to actual TUN.
      ...rules.where((r) => !infrastructure.contains(r)),
    ];
    config['routing'] = routing;
    if (selective && config['inbounds'] is List) {
      for (final inbound in (config['inbounds'] as List).whereType<Map>()) {
        if (inbound['tag'] == _inbound && inbound['sniffing'] is Map) {
          final sniff = inbound['sniffing'] as Map;
          if (sniff['enabled'] == true) sniff['routeOnly'] = true;
        }
      }
    }
  }
}
