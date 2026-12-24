import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/vpn/android_xray_configuration.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  const profile = SubscriptionProfile(index: 1, configuration: {
    'inbounds': [
      {'tag': 'socks', 'protocol': 'socks', 'listen': '0.0.0.0', 'port': 10808},
      {'tag': 'http', 'protocol': 'http', 'listen': '::', 'port': 10809},
    ],
    'outbounds': [
      {'tag': 'proxy', 'protocol': 'socks'},
      {'tag': 'direct', 'protocol': 'freedom'},
    ],
    'routing': {
      'rules': [
        {
          'type': 'field',
          'inboundTag': ['socks', 'http'],
          'ip': ['geoip:private'],
          'outboundTag': 'direct',
        },
      ],
    },
    'env': {'xray.tun.fd': '0'},
    'log': {'loglevel': 'debug', 'access': 'access.log'},
  });

  Map<String, Object?> prepare(
    VpnMode mode, [
    VpnRoutingSettings rules = const VpnRoutingSettings(),
    GlobalDnsSettings dns = const GlobalDnsSettings(),
  ]) =>
      AndroidXrayConfiguration.prepare(
        profile,
        mode,
        rules,
        dns,
        const LocalSocksAuthSettings(
            enabled: true, username: 'test', password: 'secret'),
      );

  test('proxy keeps profile ports, binds to loopback and applies SOCKS auth',
      () {
    final request = prepare(VpnMode.proxy);
    final config = jsonDecode(request['config']! as String) as Map;
    expect(request['ports'], [10808, 10809]);
    expect(request['tun'], false);
    expect(config['inbounds'].map((inbound) => inbound['listen']),
        everyElement('127.0.0.1'));
    expect(config['inbounds'][0]['settings']['accounts'], [
      {'user': 'test', 'pass': 'secret'},
    ]);
    expect(config['inbounds'][1]['settings'], isNull);
    expect(config['env'], isNull);
    expect(config['log']['access'], 'none');
  });

  test('TUN remaps the profile and routes Android DNS to an Xray resolver', () {
    final request = prepare(VpnMode.tun);
    final config = jsonDecode(request['config']! as String) as Map;
    final inbound = (config['inbounds'] as List).single as Map;
    final rules = config['routing']['rules'] as List;
    expect(inbound['protocol'], 'tun');
    expect(inbound['settings']['autoSystemRoutingTable'], isNull);
    expect(inbound['sniffing']['routeOnly'], true);
    expect(rules.first['ip'], [AndroidXrayConfiguration.tunnelDns]);
    expect(rules.last['inboundTag'], ['oksana-tun']);
    expect(config['dns']['servers'], isNotEmpty);
  });

  const appRule = VpnRoutingRule(
    type: RoutingTargetType.process,
    value: 'com.android.chrome',
    action: RoutingAction.proxy,
  );
  test('legacy exclusions migrate and explicit off preserves selections', () {
    final legacy = VpnRoutingSettings.decode(
      '{"enabled":false,"excludedApps":["com.example.app"]}',
    );
    expect(legacy.perAppProxyMode, PerAppProxyMode.bypass);
    expect(legacy.perAppProxyApps, ['com.example.app']);
    for (final mode in PerAppProxyMode.values) {
      final restored = VpnRoutingSettings.decode(VpnRoutingSettings(
        perAppProxyMode: mode,
        perAppProxyApps: const ['com.example.app'],
      ).encode());
      expect(restored.perAppProxyMode, mode);
      expect(restored.perAppProxyApps, ['com.example.app']);
    }
    expect(const VpnRoutingSettings().perAppProxyMode, PerAppProxyMode.off);
    final unknown = VpnRoutingSettings.decode(
      '{"perAppProxyMode":"unknown","perAppProxyApps":["com.example.app"]}',
    );
    expect(unknown.perAppProxyMode, PerAppProxyMode.off);
    expect(unknown.perAppProxyApps, ['com.example.app']);
  });

  test('per-app off, on, bypass apply native filters only with TUN', () {
    for (final mode in PerAppProxyMode.values) {
      final routing = VpnRoutingSettings(
        perAppProxyMode: mode,
        perAppProxyApps: const ['com.example.app'],
      );
      final request = prepare(VpnMode.tun, routing);
      if (mode == PerAppProxyMode.off) {
        expect(request['apps'], isNull);
        expect(request['allowApps'], isNull);
      } else {
        expect(request['apps'], ['com.example.app']);
        expect(request['allowApps'], mode == PerAppProxyMode.on);
      }
      expect(prepare(VpnMode.proxy, routing)['apps'], isNull);
    }
    expect(
      () => prepare(VpnMode.tun, const VpnRoutingSettings(
        perAppProxyMode: PerAppProxyMode.on,
      )),
      throwsA(isA<VpnRuntimeException>()),
    );
  });

  test('per-app allowlist intersects template allowlist', () {
    final request = prepare(VpnMode.tun, const VpnRoutingSettings(
      enabled: true,
      perAppProxyMode: PerAppProxyMode.on,
      perAppProxyApps: ['com.android.chrome', 'com.example.other'],
      templates: [RoutingTemplate(
        id: 'list',
        name: 'Apps',
        defaultAction: RoutingAction.direct,
        rules: [appRule],
      )],
    ));
    expect(request['allowApps'], true);
    expect(request['apps'], ['com.android.chrome']);
  });

  test('per-app allowlist subtracts template direct applications', () {
    final request = prepare(VpnMode.tun, const VpnRoutingSettings(
      enabled: true,
      perAppProxyMode: PerAppProxyMode.on,
      perAppProxyApps: ['com.android.chrome', 'com.example.other'],
      templates: [RoutingTemplate(
        id: 'list',
        name: 'Apps',
        defaultAction: RoutingAction.proxy,
        rules: [VpnRoutingRule(
          type: RoutingTargetType.process,
          value: 'com.android.chrome',
          action: RoutingAction.direct,
        )],
      )],
    ));
    expect(request['allowApps'], true);
    expect(request['apps'], ['com.example.other']);
  });

  test('an app-only VPN allowlist is installed by Android', () {
    final request = prepare(
        VpnMode.tun,
        const VpnRoutingSettings(
          enabled: true,
          templates: [
            RoutingTemplate(
              id: 'list',
              name: 'App list',
              defaultAction: RoutingAction.direct,
              rules: [appRule],
            )
          ],
        ));
    final config = jsonDecode(request['config']! as String) as Map;
    expect(request['allowApps'], true);
    expect(request['apps'], ['com.android.chrome']);
    expect(request['processRules'], isNull);
    expect(
        (config['routing']['rules'] as List)
            .any((rule) => rule['process'] != null),
        false);
  });

  test('exclusions apply even when template routing is disabled', () {
    final request = prepare(
      VpnMode.tun,
      const VpnRoutingSettings(excludedApps: ['com.example.app']),
    );
    expect(request['allowApps'], false);
    expect(request['apps'], ['com.example.app']);
    expect(request['processRules'], isNull);
    expect(
        VpnRoutingSettings.decode(
          const VpnRoutingSettings(excludedApps: ['com.example.app']).encode(),
        ).excludedApps,
        ['com.example.app']);
  });

  test('exclusions are removed from an Android allowlist', () {
    final request = prepare(
      VpnMode.tun,
      const VpnRoutingSettings(
        enabled: true,
        excludedApps: ['com.android.chrome'],
        templates: [
          RoutingTemplate(
            id: 'list',
            name: 'Apps',
            defaultAction: RoutingAction.direct,
            rules: [
              appRule,
              VpnRoutingRule(
                type: RoutingTargetType.process,
                value: 'com.example.other',
                action: RoutingAction.proxy,
              )
            ],
          )
        ],
      ),
    );
    expect(request['allowApps'], true);
    expect(request['apps'], ['com.example.other']);
  });

  test('an empty effective allowlist cannot silently capture all apps', () {
    expect(
      () => prepare(
          VpnMode.tun,
          const VpnRoutingSettings(
            enabled: true,
            excludedApps: ['com.android.chrome'],
            templates: [
              RoutingTemplate(
                id: 'list',
                name: 'Apps',
                defaultAction: RoutingAction.direct,
                rules: [appRule],
              )
            ],
          )),
      throwsA(isA<VpnRuntimeException>()),
    );
  });

  test('application rules precede general rules and profile rules', () {
    final request = prepare(
        VpnMode.tun,
        const VpnRoutingSettings(
          enabled: true,
          templates: [
            RoutingTemplate(
              id: 'mixed',
              name: 'Mixed',
              rules: [
                VpnRoutingRule(
                    type: RoutingTargetType.port,
                    value: '443',
                    action: RoutingAction.direct),
                appRule,
              ],
            )
          ],
        ));
    final rules = (jsonDecode(request['config']! as String) as Map)['routing']
        ['rules'] as List;
    final appIndex = rules.indexWhere((rule) => rule['process'] != null);
    final portIndex = rules.indexWhere((rule) => rule['port'] == '443');
    final profileIndex = rules.indexWhere(
        (rule) => (rule['ip'] as List?)?.contains('geoip:private') == true);
    expect(appIndex, lessThan(portIndex));
    expect(portIndex, lessThan(profileIndex));
  });

  test('mixed application rules are sent to the UID matcher in TUN', () {
    const routing = VpnRoutingSettings(
      enabled: true,
      templates: [
        RoutingTemplate(
          id: 'mixed',
          name: 'Mixed',
          defaultAction: RoutingAction.direct,
          rules: [
            appRule,
            VpnRoutingRule(
                type: RoutingTargetType.port,
                value: '443',
                action: RoutingAction.proxy),
          ],
        )
      ],
    );
    final request = prepare(VpnMode.tun, routing);
    final config = jsonDecode(request['config']! as String) as Map;
    expect(request['apps'], isNull);
    expect(request['processRules'], true);
    expect(
        (config['routing']['rules'] as List).any((rule) =>
            rule['process'] is List &&
            rule['process'].contains('com.android.chrome')),
        true);
    expect(() => prepare(VpnMode.proxy, routing),
        throwsA(isA<VpnRuntimeException>()));
  });

  test('exclusions still bypass mixed application and config rules', () {
    final request = prepare(
        VpnMode.tun,
        const VpnRoutingSettings(
          enabled: true,
          excludedApps: ['com.android.chrome'],
          templates: [
            RoutingTemplate(
              id: 'mixed',
              name: 'Mixed',
              rules: [
                appRule,
                VpnRoutingRule(type: RoutingTargetType.port, value: '443'),
              ],
            )
          ],
        ));
    expect(request['processRules'], true);
    expect(request['allowApps'], false);
    expect(request['apps'], ['com.android.chrome']);
  });
}
