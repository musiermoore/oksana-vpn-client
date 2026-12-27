import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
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
    expect(initial.perAppProxyMode, PerAppProxyMode.off);
    expect(initial.perAppProxyApps, isEmpty);
    expect(await SecureAppStateStore.read('vpn_routing_settings'), isNull);

    const edited = VpnRoutingSettings(
      perAppProxyMode: PerAppProxyMode.on,
      perAppProxyApps: ['com.example.manual'],
    );
    await store.saveRoutingSettings(edited);
    expect((await store.readRoutingSettings(isAndroid: true)).encode(),
        edited.encode());
  });
}
