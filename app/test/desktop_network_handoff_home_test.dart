import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/connection_policy.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/desktop_network_monitor.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'connection_policy_test.dart'
    show FakeApi, FakeSources, FakeRuntime, FakeChecker;

class HandoffChecker extends FakeChecker {
  bool healthy = true;
  int checks = 0;

  @override
  Future<bool?> checkConnectivity(VpnMode mode, SubscriptionProfile? profile,
      VpnRuntimeSnapshot state, Uri target) async {
    checks++;
    return healthy;
  }
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  testWidgets(
      'network change recovers same desktop profile, not a healthy session or deliberate stop',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await const AppSettingsStore()
        .saveConnectionPolicy(const ConnectionPolicy());
    final runtime = FakeRuntime();
    final checker = HandoffChecker();
    var signature = 'wifi';
    final monitor = DesktopNetworkMonitor(readSignature: () async => signature);
    await tester.pumpWidget(MaterialApp(
        home: VpnHomeScreen(
      profiles: [],
      accountName: '',
      themeMode: ThemeMode.light,
      onThemeModeChanged: (_) {},
      runtime: runtime,
      subscriptionApi: FakeApi(),
      subscriptionStore: FakeSources(),
      connectionChecker: checker,
      desktopNetworkMonitor: monitor,
    )));
    await tester.pumpAndSettle();
    final power = find.byIcon(Icons.power_settings_new_rounded);
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(runtime.connected, ['Free slow']);

    signature = 'ethernet';
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(checker.checks, greaterThanOrEqualTo(1));
    expect(runtime.disconnects, 0);

    checker.healthy = false;
    signature = 'mobile';
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(runtime.disconnects, 0);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(runtime.disconnects, 1);
    expect(runtime.connected, ['Free slow', 'Free slow']);
    expect(runtime.probed, ['Free slow']);

    await tester.tap(power);
    await tester.pumpAndSettle();
    signature = 'wifi';
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(runtime.connected, ['Free slow', 'Free slow']);
    expect(runtime.disconnects, 2);
    await tester.pumpWidget(const SizedBox());
  });
}
