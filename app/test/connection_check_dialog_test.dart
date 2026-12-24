import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/current_connection_checker.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

import 'free_subscription_test.dart'
    show ConnectedFakeRuntime, DelayedFreeApi, FakeSubscriptionStore;

class _FakeChecker extends CurrentConnectionChecker {
  int calls = 0;
  @override
  Future<CurrentConnectionResult?> inspect(VpnMode mode,
      SubscriptionProfile? profile, VpnRuntimeSnapshot state) async {
    calls++;
    return const CurrentConnectionResult('192.0.2.1', 'Test', 'ZZ');
  }
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  for (final (theme, size) in [
    (AppTheme.dark, const Size(540, 500)),
    (AppTheme.light, const Size(360, 780)),
  ]) {
    testWidgets(
        'equal IP dialog buttons and explicit consent in ${theme.brightness}',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final checker = _FakeChecker();
      final runtime = ConnectedFakeRuntime();
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: VpnHomeScreen(
          profiles: const [],
          accountName: '',
          themeMode: ThemeMode.system,
          onThemeModeChanged: (_) {},
          runtime: runtime,
          connectionChecker: checker,
          subscriptionApi: DelayedFreeApi(),
          subscriptionStore: FakeSubscriptionStore([]),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
      await tester.pumpAndSettle();
      final inspect = find.text('Проверить IP и соединение');
      await tester.ensureVisible(inspect);
      await tester.tap(inspect);
      await tester.pumpAndSettle();
      final cancel = find.widgetWithText(FilledButton, 'Отмена');
      final confirm = find.widgetWithText(FilledButton, 'Проверить');
      expect(cancel, findsOneWidget);
      expect(confirm, findsOneWidget);
      expect(tester.getSize(cancel), tester.getSize(confirm));
      expect(tester.getTopLeft(cancel).dx, tester.getTopLeft(confirm).dx);
      expect(tester.getTopLeft(confirm).dy,
          greaterThan(tester.getBottomLeft(cancel).dy));
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(checker.calls, 0);
      await tester.tap(inspect);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(checker.calls, 1);
      expect(find.text('Проверка соединения'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
