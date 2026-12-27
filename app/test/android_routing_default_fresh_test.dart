import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/russian_service_apps.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/secure_app_state_store.dart';
import 'package:oksana_vpn_desktop/vpn/android_xray_configuration.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  test('fresh Android installation stores preset once and preserves user edits',
      () async {
    const store = AppSettingsStore();
    // An ordinary desktop read must not set Android exclusions.
    expect((await store.readRoutingSettings(isAndroid: false)).perAppProxyMode,
        PerAppProxyMode.off);

    final initial = await store.readRoutingSettings(isAndroid: true);
    expect(initial.perAppProxyMode, PerAppProxyMode.bypass);
    expect(initial.perAppProxyApps, unorderedEquals(russianServiceApps.keys));
    expect(initial.enabled, isFalse);
    expect(await SecureAppStateStore.read('vpn_routing_settings'),
        initial.encode());

    const profile = SubscriptionProfile(index: 1, configuration: {
      'inbounds': [
        {'tag': 'socks', 'protocol': 'socks', 'port': 10808},
      ],
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'socks'},
        {'tag': 'direct', 'protocol': 'freedom'},
      ],
    });
    final tun = AndroidXrayConfiguration.prepare(
      profile,
      VpnMode.tun,
      initial,
      const GlobalDnsSettings(),
      const LocalSocksAuthSettings(),
    );
    expect(tun['allowApps'], isFalse);
    expect(tun['apps'], unorderedEquals(russianServiceApps.keys));
    final proxy = AndroidXrayConfiguration.prepare(
      profile,
      VpnMode.proxy,
      initial,
      const GlobalDnsSettings(),
      const LocalSocksAuthSettings(),
    );
    expect(proxy['apps'], isNull);

    await store.saveRoutingSettings(const VpnRoutingSettings(
      perAppProxyMode: PerAppProxyMode.off,
      perAppProxyApps: ['com.example.manual'],
    ));
    final edited = await store.readRoutingSettings(isAndroid: true);
    expect(edited.perAppProxyMode, PerAppProxyMode.off);
    expect(edited.perAppProxyApps, ['com.example.manual']);
    await store.saveRoutingSettings(const VpnRoutingSettings());
    expect((await store.readRoutingSettings(isAndroid: true)).perAppProxyApps,
        isEmpty);
  });
}
