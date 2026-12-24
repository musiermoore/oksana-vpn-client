import 'dart:convert';

import '../models/local_socks_auth_settings.dart';
import '../models/subscription_profile.dart';
import '../models/vpn_routing_settings.dart';
import '../services/xray_global_dns_configuration.dart';
import '../services/xray_routing_configuration.dart';
import '../services/xray_socks_authentication.dart';
import 'vpn_runtime.dart';

class AndroidXrayConfiguration {
  const AndroidXrayConfiguration._();

  static const tunTag = 'oksana-tun';
  static const tunnelDns = '172.19.0.2';

  static Map<String, Object?> prepare(
    SubscriptionProfile profile,
    VpnMode mode,
    VpnRoutingSettings routing,
    GlobalDnsSettings globalDns,
    LocalSocksAuthSettings socksAuth,
  ) {
    final config = jsonDecode(jsonEncode(profile.toRuntimeConfiguration()))
        as Map<String, dynamic>;
    if (config['outbounds'] is! List || (config['outbounds'] as List).isEmpty) {
      throw const VpnRuntimeException('В профиле отсутствуют Xray outbounds.');
    }
    config
      ..remove('env')
      ..remove('api')
      ..remove('metrics')
      ..remove('services')
      ..['log'] = {'loglevel': 'none', 'access': 'none', 'error': 'none'};
    final sourceInbounds = _objects(config['inbounds']);
    final tun = mode == VpnMode.tun;
    final template = routing.activeTemplate;
    final profileRules = _routingRules(config);
    final hasProfileAppRules =
        profileRules.any((rule) => rule.containsKey('process'));
    final appRules = routing.enabled
        ? template.rules.where((rule) => rule.hasProcessTarget).toList()
        : <VpnRoutingRule>[];
    if (!tun && (appRules.isNotEmpty || hasProfileAppRules)) {
      throw const VpnRuntimeException(
        'Для маршрутизации по приложениям выберите режим TUN.',
      );
    }
    final usePlatformAppFilter = tun &&
        !hasProfileAppRules &&
        appRules.isNotEmpty &&
        appRules.length == template.rules.length &&
        template.defaultAction != RoutingAction.block &&
        appRules.every((rule) =>
            rule.action != RoutingAction.block &&
            rule.action != template.defaultAction &&
            !rule.hasDomainTarget &&
            rule.ips.isEmpty &&
            rule.ports.isEmpty &&
            rule.networks.isEmpty &&
            rule.protocols.isEmpty);
    final selectedApps = routing.perAppProxyApps
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final perAppMode = tun ? routing.perAppProxyMode : PerAppProxyMode.off;
    final platformApps = usePlatformAppFilter
        ? appRules
            .expand((rule) =>
                rule.processes.isEmpty ? [rule.value] : rule.processes)
            .map((name) => name.trim())
            .where((name) => name.isNotEmpty)
            .toSet()
        : <String>{};
    final templateAllowsApps =
        usePlatformAppFilter && template.defaultAction == RoutingAction.direct;
    // Android permits one allowlist or one denylist. Preserve both filters.
    final allowApps = templateAllowsApps || perAppMode == PerAppProxyMode.on;
    switch (perAppMode) {
      case PerAppProxyMode.off:
        break;
      case PerAppProxyMode.bypass:
        if (templateAllowsApps) {
          platformApps.removeAll(selectedApps);
        } else {
          platformApps.addAll(selectedApps);
        }
        break;
      case PerAppProxyMode.on:
        if (templateAllowsApps) {
          platformApps.retainAll(selectedApps);
        } else {
          final templateExcluded = Set<String>.of(platformApps);
          platformApps
            ..clear()
            ..addAll(selectedApps.difference(templateExcluded));
        }
        break;
    }
    // An empty Android allowlist would otherwise capture every app.
    if (allowApps && platformApps.isEmpty) {
      throw const VpnRuntimeException(
        'Нет приложений для подключения через VPN. Проверьте списки приложений.',
      );
    }
    final inbounds = <Map<String, dynamic>>[];
    final tags = sourceInbounds
        .map((inbound) => inbound['tag'])
        .whereType<String>()
        .toSet();
    final inboundTags = <String>[];
    final ports = <int>{};
    if (tun) {
      final sniffing = sourceInbounds
          .map((inbound) => inbound['sniffing'])
          .whereType<Map>()
          .firstOrNull;
      inbounds.add({
        'tag': tunTag,
        'protocol': 'tun',
        'port': 0,
        'settings': {'name': 'OksanaVPN', 'mtu': 1500},
        'sniffing': _sniffing(sniffing,
            fakeDns: routing.enabled && template.usesFakeDns),
      });
      inboundTags.add(tunTag);
      for (final rule in profileRules) {
        final inbound = rule['inboundTag'];
        if (inbound is String && tags.contains(inbound)) {
          rule['inboundTag'] = tunTag;
        } else if (inbound is List && inbound.any(tags.contains)) {
          rule['inboundTag'] = [
            ...inbound.where((tag) => !tags.contains(tag)),
            tunTag,
          ];
        }
      }
      if (config['routing'] is Map && profileRules.isNotEmpty) {
        (config['routing'] as Map)['rules'] = profileRules;
      }
    } else {
      for (final inbound in sourceInbounds) {
        if (inbound['protocol'] != 'socks' && inbound['protocol'] != 'http') {
          continue;
        }
        final port = inbound['port'];
        if (port is! int || port < 1 || port > 65535) continue;
        inbound['listen'] = '127.0.0.1';
        XraySocksAuthentication.apply(inbound, socksAuth);
        final currentTag = inbound['tag'];
        final tag = currentTag is String && currentTag.isNotEmpty
            ? currentTag
            : _uniqueTag('oksana-local-proxy', tags);
        inbound['tag'] = tag;
        inboundTags.add(tag);
        ports.add(port);
        if (routing.enabled &&
            (template.usesFakeDns ||
                template.rules.any((rule) => rule.hasDomainTarget))) {
          inbound['sniffing'] =
              _sniffing(inbound['sniffing'], fakeDns: template.usesFakeDns);
        }
        inbounds.add(inbound);
      }
      if (ports.isEmpty) {
        throw const VpnRuntimeException(
            'В профиле нет локального SOCKS или HTTP proxy.');
      }
    }

    config['inbounds'] = inbounds;
    final effectiveRouting = usePlatformAppFilter
        ? VpnRoutingSettings(
            enabled: true,
            templates: [
              template.copyWith(rules: [], defaultAction: RoutingAction.proxy),
            ],
          )
        : routing;
    XrayRoutingConfiguration.apply(config, effectiveRouting,
        inboundTags: inboundTags);
    if (tun) {
      XrayGlobalDnsConfiguration.apply(
        config,
        globalDns,
        routingSettings: routing,
        inboundTags: inboundTags,
      );
      _configureTunnelDns(config);
    }
    final dns = config['dns'];
    final dnsServers = dns is Map ? dns['servers'] : null;
    final mixedAppRules =
        !usePlatformAppFilter && (hasProfileAppRules || appRules.isNotEmpty);
    if (mixedAppRules &&
        (config['fakedns'] != null ||
            dnsServers is List &&
                dnsServers.any((entry) =>
                    entry == 'fakedns' ||
                    entry is Map && entry['address'] == 'fakedns'))) {
      throw const VpnRuntimeException(
        'Xray на Android не поддерживает FakeDNS вместе со смешанными правилами по приложениям. Отключите FakeDNS или используйте список приложений.',
      );
    }
    return {
      'config': jsonEncode(config),
      'tun': tun,
      'ports': ports.toList(),
      if (mixedAppRules) 'processRules': true,
      if (tun && platformApps.isNotEmpty) ...{
        'allowApps': allowApps,
        'apps': platformApps.toList(),
      },
    };
  }

  static Map<String, dynamic> _sniffing(Object? source,
      {required bool fakeDns}) {
    final result =
        source is Map ? Map<String, dynamic>.from(source) : <String, dynamic>{};
    final existing = result['destOverride'];
    return result
      ..['enabled'] = true
      ..['routeOnly'] = true
      ..['destOverride'] = {
        if (existing is List) ...existing.whereType<String>(),
        'http',
        'tls',
        'quic',
        if (fakeDns) 'fakedns',
      }.toList();
  }

  static void _configureTunnelDns(Map<String, dynamic> config) {
    final dns = config['dns'];
    if (dns is! Map ||
        dns['servers'] is! List ||
        (dns['servers'] as List).isEmpty) {
      config['dns'] = {
        if (dns is Map) ...Map<String, dynamic>.from(dns),
        'servers': ['https://1.1.1.1/dns-query'],
      };
    }
    final outbounds = _objects(config['outbounds']);
    final rules = _routingRules(config);
    final dnsTags = outbounds
        .where((outbound) => outbound['protocol'] == 'dns')
        .map((outbound) => outbound['tag'])
        .whereType<String>()
        .toSet();
    final existing = rules.any((rule) {
      final inbound = rule['inboundTag'];
      final tunnelRule = inbound == null ||
          inbound == tunTag ||
          inbound is List && inbound.contains(tunTag);
      return tunnelRule &&
          rule['port'].toString() == '53' &&
          dnsTags.contains(rule['outboundTag']) &&
          rule['ip'] == null &&
          rule['domain'] == null &&
          rule['process'] == null;
    });
    if (existing) return;
    final tag = _uniqueTag(
      'oksana-android-dns',
      outbounds.map((outbound) => outbound['tag']).whereType<String>().toSet(),
    );
    config['outbounds'] = [
      ...outbounds,
      {'tag': tag, 'protocol': 'dns', 'settings': <String, Object>{}},
    ];
    config['routing'] = {
      if (config['routing'] is Map)
        ...Map<String, dynamic>.from(config['routing'] as Map),
      'rules': [
        {
          'type': 'field',
          'inboundTag': [tunTag],
          'network': 'tcp,udp',
          'ip': [tunnelDns],
          'port': '53',
          'outboundTag': tag,
        },
        ...rules,
      ],
    };
  }

  static List<Map<String, dynamic>> _routingRules(
          Map<String, dynamic> config) =>
      config['routing'] is Map
          ? _objects((config['routing'] as Map)['rules'])
          : [];

  static List<Map<String, dynamic>> _objects(Object? value) => value is List
      ? value.whereType<Map>().map(Map<String, dynamic>.from).toList()
      : [];

  static String _uniqueTag(String base, Set<String> used) {
    var tag = base;
    for (var index = 2; !used.add(tag); index++) {
      tag = '$base-$index';
    }
    return tag;
  }
}
