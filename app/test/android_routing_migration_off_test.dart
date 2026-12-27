import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/russian_service_apps.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/secure_app_state_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final saved = <String, Object?>{
    'enabled': true,
    'activeTemplateId': 'one',
    'templates': [
      {
        'id': 'one',
        'name': 'My template',
        'defaultAction': 'proxy',
        'rules': []
      }
    ],
    'perAppProxyMode': 'off',
    'perAppProxyApps': ['com.example.previouslySelected'],
    'unrelatedMetadata': {'keep': true},
  };
  final state = base64Encode(utf8.encode(jsonEncode({
    'vpn_routing_settings': jsonEncode(saved),
    'vpn_mode': 'tun',
  })));
  FlutterSecureStorage.setMockInitialValues({
    'auth_bearer_token': 'oksana-vpn-state-v1:$state',
  });

  test('0.3.5 disabled filter migrates without changing routing templates',
      () async {
    const store = AppSettingsStore();
    final migrated = await store.readRoutingSettings(isAndroid: true);
    expect(migrated.perAppProxyMode, PerAppProxyMode.bypass);
    expect(migrated.perAppProxyApps, unorderedEquals(russianServiceApps.keys));
    expect(migrated.perAppProxyApps,
        isNot(contains('com.example.previouslySelected')));

    final raw =
        jsonDecode((await SecureAppStateStore.read('vpn_routing_settings'))!)
            as Map;
    expect(raw['enabled'], saved['enabled']);
    expect(raw['templates'], saved['templates']);
    expect(raw['activeTemplateId'], saved['activeTemplateId']);
    expect(raw['unrelatedMetadata'], saved['unrelatedMetadata']);
    expect(await SecureAppStateStore.read('android_russian_bypass_v1'), '1');

    await store.saveRoutingSettings(const VpnRoutingSettings(
      perAppProxyMode: PerAppProxyMode.off,
    ));
    final disabled = await store.readRoutingSettings(isAndroid: true);
    expect(disabled.perAppProxyMode, PerAppProxyMode.off);
    expect(disabled.perAppProxyApps, isEmpty);

    final persisted =
        await const FlutterSecureStorage().read(key: 'auth_bearer_token');
    final envelope = jsonDecode(utf8.decode(
            base64Decode(persisted!.substring('oksana-vpn-state-v1:'.length))))
        as Map;
    expect(envelope['android_russian_bypass_v1'], '1');
    expect(
        VpnRoutingSettings.decode(envelope['vpn_routing_settings'])
            .perAppProxyMode,
        PerAppProxyMode.off);
  });
}
