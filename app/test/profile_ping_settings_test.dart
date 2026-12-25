import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oksana_vpn_desktop/models/profile_ping_target.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'free_subscription_test.dart'
    show FakeRuntime, FakeSubscriptionApi, FakeSubscriptionStore;

class FakeProbeRuntime extends FakeRuntime implements VpnConnectivityProbe {
  final targets = <Uri>[];
  @override
  Future<int> probeConnectivity(
      SubscriptionProfile profile, Uri testUri) async {
    targets.add(testUri);
    return 42;
  }
}

Future<void> openSubscriptions(WidgetTester tester, FakeSubscriptionApi api,
    FakeSubscriptionStore store, FakeRuntime runtime,
    {required int initialTab, required Size size}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
      home: VpnHomeScreen(
          profiles: [],
          accountName: '',
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          initialTab: initialTab,
          subscriptionApi: api,
          subscriptionStore: store,
          runtime: runtime)));
  await tester.pumpAndSettle();
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  test('HTTP ping target validates and normalizes safe HTTP(S) addresses', () {
    expect(normalizeHttpPingTarget('example.test'), 'https://example.test/');
    expect(normalizeHttpPingTarget('9.9.9.9'), 'https://9.9.9.9/');
    expect(normalizeHttpPingTarget('::1'), 'https://[::1]/');
    expect(normalizeHttpPingTarget('http://example.test:8080/probe'),
        'http://example.test:8080/probe');
    for (final invalid in [
      '',
      'ftp://example.test',
      'https://user:pass@example.test',
      'https://example.test#fragment',
      'https://bad host',
      'https://example.test:99999',
      'https://999.999.999.999',
      '--help',
      'file:///tmp/test'
    ]) {
      expect(normalizeHttpPingTarget(invalid), isNull);
    }
  });

  testWidgets(
      'HTTP ping address saved in Settings reaches selected profile probe on mobile and desktop',
      (tester) async {
    const store = AppSettingsStore();
    for (final size in [const Size(420, 900), const Size(1400, 1000)]) {
      await store.saveHttpPingTarget(defaultHttpPingTarget);
      final runtime = FakeProbeRuntime();
      final api = FakeSubscriptionApi();
      await openSubscriptions(tester, api, FakeSubscriptionStore([]), runtime,
          initialTab: 0, size: size);
      await tester.tap(find.byTooltip('Проверить все серверы (HTTP)'));
      await tester.pumpAndSettle();
      expect(runtime.targets.single.toString(), defaultHttpPingTarget);
      await tester.tap(find.text('Настройки').first);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Адрес проверки HTTP'), 300,
          scrollable: find
              .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable))
              .first);
      await tester.tap(find.text('Адрес проверки HTTP'));
      await tester.pumpAndSettle();
      final field = find.byType(TextFormField);
      expect(tester.widget<TextFormField>(field).controller?.text,
          defaultHttpPingTarget);
      await tester.enterText(field, 'https://user:pass@example.test');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Укажите корректный HTTP(S)-адрес без логина и пароля.'),
          findsOneWidget);
      await tester.enterText(field, 'https://example.test/probe');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(await store.readHttpPingTarget(), 'https://example.test/probe');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Проверить все серверы (HTTP)'));
      await tester.pumpAndSettle();
      expect(runtime.targets.map((uri) => uri.toString()),
          [defaultHttpPingTarget, 'https://example.test/probe']);
      expect(runtime.connectCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await store.saveHttpPingTarget(defaultHttpPingTarget);
      await tester.pump();
    }
  });
}
