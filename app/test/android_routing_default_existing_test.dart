import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/russian_service_apps.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/secure_app_state_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({'vpn_mode': 'tun'});

  test(
      'existing install with no routing key is not silently switched to bypass',
      () async {
    const store = AppSettingsStore();
    final initial = await store.readRoutingSettings(isAndroid: true);
    expect(initial.perAppProxyMode, PerAppProxyMode.bypass);
    expect(initial.perAppProxyApps, unorderedEquals(russianServiceApps.keys));
    expect(await SecureAppStateStore.read('android_russian_bypass_v1'), '1');

    const edited = VpnRoutingSettings(
      perAppProxyMode: PerAppProxyMode.on,
      perAppProxyApps: ['com.example.manual'],
    );
    await store.saveRoutingSettings(edited);
    expect((await store.readRoutingSettings(isAndroid: true)).encode(),
        edited.encode());

    await store.saveRoutingSettings(const VpnRoutingSettings());
    expect((await store.readRoutingSettings(isAndroid: true)).perAppProxyMode,
        PerAppProxyMode.off);
  });
}
