import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/vpn/macos_helper_install_diagnostics.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_diagnostic.dart';

Map<String, dynamic> profileConfig(Object settings,
        {String type = 'leastPing'}) =>
    {
      'log': {'loglevel': 'none'},
      'outbounds': [
        {'tag': 'synthetic-first', 'protocol': 'freedom'},
      ],
      'observatory': {
        'subjectSelector': ['synthetic-first'],
        'probeURL': 'http://127.0.0.1:1',
        'probeInterval': '1h'
      },
      'routing': {
        'balancers': [
          {
            'tag': 'synthetic-balancer',
            'selector': ['synthetic-first'],
            'strategy': {'type': type, 'settings': settings}
          },
        ],
        'rules': [
          {
            'type': 'field',
            'network': 'tcp,udp',
            'balancerTag': 'synthetic-balancer'
          },
        ],
      },
    };

Object? strategySettings(Map<String, dynamic> config) =>
    config['routing']['balancers'][0]['strategy']['settings'];

void main() {
  test(
      'legacy leastPing empty settings only is normalized without mutating source',
      () {
    final old = profileConfig([]);
    final profile = SubscriptionProfile(configuration: old, index: 0);
    final result = profile.toRuntimeConfiguration();
    expect(strategySettings(result), isA<Map>());
    expect(strategySettings(result), isEmpty);
    expect(strategySettings(old), isA<List>());
    expect(strategySettings(old), isEmpty);
    expect(result['routing']['rules'], old['routing']['rules']);
    for (final config in [
      profileConfig([1]),
      profileConfig({'x': 1}),
      profileConfig([], type: 'random')
    ]) {
      expect(
          SubscriptionProfile(configuration: config, index: 0)
              .toRuntimeConfiguration(),
          config);
    }
  });

  const xray = String.fromEnvironment('XRAY_TEST_BINARY');
  test(
      'actual Xray -test rejects synthetic array and accepts normalized result',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('oksana-synthetic-xray-');
    try {
      final old = profileConfig([]);
      final oldFile = await File('${directory.path}/old.json')
          .writeAsString(jsonEncode(old));
      final fixedFile = await File('${directory.path}/fixed.json')
          .writeAsString(jsonEncode(
              SubscriptionProfile(configuration: old, index: 0)
                  .toRuntimeConfiguration()));
      final invalid =
          await Process.run(xray, ['run', '-test', '-config', oldFile.path]);
      final valid =
          await Process.run(xray, ['run', '-test', '-config', fixedFile.path]);
      expect(invalid.exitCode, isNot(0));
      expect(
          '${invalid.stdout}${invalid.stderr}'.contains(
              'cannot unmarshal array into Go value of type conf.strategyEmptyConfig'),
          isTrue);
      expect(valid.exitCode, 0,
          reason: 'Normalized synthetic config should pass parsing');
    } finally {
      await directory.delete(recursive: true);
    }
  }, skip: xray.isEmpty);

  test('manifest requires expected helper version and matching signed hash',
      () {
    final hash = List.filled(64, 'a').join();
    final valid = MacosHelperManifest.parse(jsonEncode({
      'apiVersion': requiredMacosHelperVersion,
      'helperSHA256': hash,
      'coreVersion': '26.11.9'
    }));
    expect(valid?.accepts(hash), isTrue);
    expect(valid?.accepts(List.filled(64, 'b').join()), isFalse);
    final stale = MacosHelperManifest.parse(jsonEncode(
        {'apiVersion': 2, 'helperSHA256': hash, 'coreVersion': 'secret-url'}));
    expect(stale?.accepts(hash), isFalse);
    expect(stale?.coreVersion, isNull);
    expect(MacosHelperManifest.parse('garbage'), isNull);
  });

  test(
      'installer errors distinguish cancellation, denial and explicit launch codes',
      () {
    final cancel = classifyMacosInstallerFailure(
        'execution error: User canceled. (-128)', 1);
    expect(cancel.code, 'install_cancelled');
    expect(cancel.systemCode, -128);
    final denied =
        classifyMacosInstallerFailure('authorization denied (-60005)', 1);
    expect(denied.code, 'install_denied');
    expect(denied.systemCode, -60005);
    final missing = classifyMacosInstallerFailure(
        'missing fake-secret\nOKSANA_INSTALL_ERROR:install_resources:1 (1)', 1);
    expect(missing.code, 'install_resource_missing');
    expect(missing.stage, 'install_resources');
    expect(missing.description, isNot(contains('fake-secret')));
    final launch = classifyMacosInstallerFailure(
        'OKSANA_INSTALL_ERROR:install_bootstrap:5 (1)', 1);
    expect(launch.code, 'install_launch_failed');
    expect(launch.systemCode, 5);
    final unknown =
        classifyMacosInstallerFailure('unknown text with private url (-1)', 1);
    expect(unknown.code, 'install_script_failed');
    expect(unknown.description, isNot(contains('private url')));
  });

  test('balancer strategy diagnostic shows safe path and helper/core versions',
      () {
    final report = VpnDiagnostic.fromNativePayload({
      'code': 'xray_exit',
      'stage': 'xray_start',
      'cause': 'xray_balancer_settings_array',
      'status': 23,
      'termination': 'exit'
    }).withHelperVersions(
        expected: 3, installed: 3, bundled: 3, core: '26.11.9');
    expect(
        report.description, contains('routing.balancers[].strategy.settings'));
    expect(report.description, contains('ожидается объект, получен массив'));
    expect(report.description, contains('Код: xray_exit:23'));
    expect(report.description,
        contains('VPN helper: установлен 3, в сборке 3, требуется 3'));
    expect(report.description, contains('Xray (в сборке): 26.11.9'));
  });
}
