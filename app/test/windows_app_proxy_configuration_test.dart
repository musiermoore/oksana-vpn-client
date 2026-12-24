import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/services/windows_app_proxy_configuration.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

const chrome = 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const other = 'D:/Apps/Other.exe';

Map<String, dynamic> fixture() => {
      'log': {'loglevel': 'none'},
      'inbounds': [
        {
          'tag': 'oksana-tun',
          'protocol': 'socks',
          'listen': '127.0.0.1',
          'port': 31819,
          'settings': {'udp': true}
        },
      ],
      'outbounds': [
        {
          'tag': 'vpn-a',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '127.0.0.1', 'port': 9}
            ]
          }
        },
        {
          'tag': 'vpn-b',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '127.0.0.1', 'port': 9}
            ]
          }
        },
        {'tag': 'direct', 'protocol': 'freedom'},
        {'tag': 'blocked', 'protocol': 'blackhole'},
        {'tag': 'dns-out', 'protocol': 'dns'},
      ],
      'routing': {
        'balancers': [
          {
            'tag': 'auto',
            'selector': ['vpn-']
          }
        ],
        'rules': [
          {
            'type': 'field',
            'inboundTag': ['oksana-tun'],
            'port': '53',
            'network': 'tcp,udp',
            'outboundTag': 'dns-out'
          },
          {
            'type': 'field',
            'domain': ['domain:blocked.invalid'],
            'outboundTag': 'blocked'
          },
          {
            'type': 'field',
            'domain': ['domain:direct.invalid'],
            'outboundTag': 'direct'
          },
          {
            'type': 'field',
            'inboundTag': ['dns-resolver'],
            'outboundTag': 'direct'
          },
          {
            'type': 'field',
            'inboundTag': ['oksana-tun'],
            'network': 'tcp,udp',
            'balancerTag': 'auto'
          },
        ],
      },
    };

void main() {
  test('legacy and Android selections coexist independently', () {
    final old = VpnRoutingSettings.decode(
        '{"enabled":true,"perAppProxyMode":"bypass","perAppProxyApps":["com.example.app"]}');
    expect(old.windowsAppProxy, isNull);
    expect(old.perAppProxyMode, PerAppProxyMode.bypass);
    final settings = VpnRoutingSettings(
      perAppProxyMode: old.perAppProxyMode,
      perAppProxyApps: old.perAppProxyApps,
      windowsAppProxy: const WindowsAppProxySettings(
          mode: PerAppProxyMode.on, paths: [chrome, other]),
    );
    final decoded = VpnRoutingSettings.decode(settings.encode());
    expect(decoded.windowsAppProxy!.mode, PerAppProxyMode.on);
    expect(decoded.windowsAppProxy!.paths, [chrome, other]);
    expect(decoded.perAppProxyApps, ['com.example.app']);
    expect(decoded.perAppProxyMode, PerAppProxyMode.bypass);
    expect(
        WindowsAppProxySettings.normalizedPaths([
          chrome,
          chrome.toLowerCase(),
          r'D:\Apps\Other.exe',
          'chrome.exe',
          r'\\server\share\remote.exe',
          'C:/../test.exe',
          'C:/Apps/*',
          'self/',
          'C:/Apps/program.dll'
        ]),
        [chrome, other]);
  });

  for (final mode in PerAppProxyMode.values) {
    test('global $mode preserves DNS/block and routes selected/default', () {
      final config = fixture();
      WindowsAppProxyConfiguration.apply(config,
          WindowsAppProxySettings(mode: mode, paths: const [chrome, other]));
      final rules = (config['routing']['rules'] as List).cast<Map>();
      expect(rules[0]['outboundTag'], 'dns-out');
      expect(rules[1]['outboundTag'], 'blocked');
      final direct = (config['outbounds'] as List).last['tag'];
      expect(direct, 'oksana-app-direct');
      if (mode == PerAppProxyMode.off) {
        expect(rules[2]['process'], isNull);
        expect(rules[2]['balancerTag'], 'auto');
      } else {
        expect(rules[2]['process'], [chrome, other]);
        expect(
            rules[2]
                [mode == PerAppProxyMode.on ? 'balancerTag' : 'outboundTag'],
            mode == PerAppProxyMode.on ? 'auto' : direct);
        expect(rules[3]['process'], isNull);
        expect(
            rules[3]
                [mode == PerAppProxyMode.on ? 'outboundTag' : 'balancerTag'],
            mode == PerAppProxyMode.on ? direct : 'auto');
        expect(rules[3]['inboundTag'], ['oksana-tun']);
        expect(rules[3]['network'], 'tcp,udp');
      }
      expect(rules.last['balancerTag'], 'auto');
      expect(
          rules.any((r) =>
              (r['inboundTag'] as List?)?.contains('dns-resolver') == true),
          isTrue);
    });
  }

  test('unsafe balancer falls back to actual VPN outbound, not direct', () {
    final config = fixture();
    config['routing']['balancers'][0]['selector'] = [''];
    WindowsAppProxyConfiguration.apply(config, const WindowsAppProxySettings());
    expect(config['routing']['rules'][2]['outboundTag'], 'vpn-a');
  });

  test('only-selected rejects empty and mixed FakeDNS fails clearly', () {
    expect(
        () => WindowsAppProxyConfiguration.apply(
            fixture(), const WindowsAppProxySettings(mode: PerAppProxyMode.on)),
        throwsA(isA<VpnRuntimeException>()));
    final config = fixture()
      ..['fakedns'] = {'ipPool': '198.18.0.0/15', 'poolSize': 65535};
    expect(
        () => WindowsAppProxyConfiguration.apply(
            config,
            const WindowsAppProxySettings(
                mode: PerAppProxyMode.bypass, paths: [chrome])),
        throwsA(isA<VpnRuntimeException>()));
  });

  test('bundled Xray accepts each routing configuration', () async {
    final xray = File('build/windows-runtime/xray.exe');
    if (!Platform.isWindows || !xray.existsSync()) return;
    final temp =
        await Directory.systemTemp.createTemp('oksana-app-route-test-');
    try {
      for (final mode in PerAppProxyMode.values) {
        final config = fixture();
        WindowsAppProxyConfiguration.apply(config,
            WindowsAppProxySettings(mode: mode, paths: const [chrome, other]));
        final file = File.fromUri(temp.uri.resolve('fixture.json'));
        await file.writeAsString(jsonEncode(config));
        final result = await Process.run(
            xray.absolute.path, ['run', '-test', '-config', file.path]);
        expect(result.exitCode, 0,
            reason: result.stdout.toString() + result.stderr.toString());
      }
    } finally {
      final file = File.fromUri(temp.uri.resolve('fixture.json'));
      if (await file.exists()) await file.delete();
      await temp.delete();
    }
  });
}
