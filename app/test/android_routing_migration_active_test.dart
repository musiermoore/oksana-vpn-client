import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/secure_app_state_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const original = VpnRoutingSettings(
    perAppProxyMode: PerAppProxyMode.on,
    perAppProxyApps: ['com.example.onlyThisApp'],
  );
  FlutterSecureStorage.setMockInitialValues({
    'vpn_routing_settings': original.encode(),
  });

  test(
      'active VPN-only selection is untouched and later disabling is respected',
      () async {
    const store = AppSettingsStore();
    final migrated = await store.readRoutingSettings(isAndroid: true);
    expect(migrated.encode(), original.encode());
    expect(await SecureAppStateStore.read('android_russian_bypass_v1'), '1');

    await store.saveRoutingSettings(const VpnRoutingSettings(
      perAppProxyMode: PerAppProxyMode.bypass,
      perAppProxyApps: ['com.example.manual'],
    ));
    expect((await store.readRoutingSettings(isAndroid: true)).perAppProxyApps,
        ['com.example.manual']);

    await store.saveRoutingSettings(const VpnRoutingSettings());
    expect((await store.readRoutingSettings(isAndroid: true)).perAppProxyMode,
        PerAppProxyMode.off);
  });
}
