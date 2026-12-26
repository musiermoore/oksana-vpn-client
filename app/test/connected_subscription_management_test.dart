import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/services/server_menu.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'package:oksana_vpn_desktop/widgets/platform_emoji.dart';

import 'free_subscription_test.dart'
    show ConnectedFakeRuntime, DelayedFreeApi, FakeSubscriptionStore;

const firstUrl = 'https://example.test/one';
const secondUrl = 'https://example.test/two';

// Each scenario starts from a fresh installation. SecureAppStateStore
// otherwise retains the preceding test's explicit subscription in memory.
class _FreshMenuStore extends ServerMenuStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String data) async {}
}

class CountingRuntime extends ConnectedFakeRuntime {
  int disconnectCalls = 0;
  bool failDisconnect = false;
  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    if (failDisconnect) throw const VpnRuntimeException('Test failure');
    await super.disconnect();
  }
}

class ExpiredSubscriptionApi extends DelayedFreeApi {
  @override
  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    final result = await super.fetchExternalProfiles(input);
    if (input != secondUrl) return result;
    return SubscriptionLoadResult(
      profiles: result.profiles,
      metadata: const SubscriptionMetadata(title: secondUrl, expiresAt: 1),
    );
  }
}

Future<void> openHome(
  WidgetTester tester,
  CountingRuntime runtime,
  DelayedFreeApi api,
  FakeSubscriptionStore store,
  Size size,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light,
    home: VpnHomeScreen(
      profiles: const [],
      accountName: '',
      themeMode: ThemeMode.light,
      onThemeModeChanged: (_) {},
      runtime: runtime,
      subscriptionApi: api,
      subscriptionStore: store,
      menuStore: _FreshMenuStore(),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> tab(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).first);
  await tester.pumpAndSettle();
}

Future<void> tapSubscription(WidgetTester tester, String title) async {
  final card = find.text(title).first;
  await tester.ensureVisible(card);
  await tester.tap(card);
  await tester.pumpAndSettle();
}

Finder deleteFor(String title) => find.descendant(
    of: find.widgetWithText(ListTile, title),
    matching: find.byTooltip('Удалить подписку'));

Future<void> deleteSubscription(WidgetTester tester, String title) async {
  final button = deleteFor(title);
  if (button.evaluate().isEmpty) {
    await tester.scrollUntilVisible(button, 150,
        scrollable: find.byType(Scrollable).first);
  } else {
    await tester.ensureVisible(button);
  }
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  for (final size in [const Size(420, 900), const Size(1400, 1000)]) {
    testWidgets('connected subscription switch, refresh, delete at $size',
        (tester) async {
      final runtime = CountingRuntime();
      final api = DelayedFreeApi();
      final store = FakeSubscriptionStore([firstUrl, secondUrl]);
      await openHome(tester, runtime, api, store, size);
      await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
      await tester.pumpAndSettle();
      expect(runtime.connectCalls, 1);
      expect(runtime.snapshot.phase, VpnRuntimePhase.running);
      expect(runtime.connectedProfiles.last.configuration['source'],
          freeSubscriptionUrl);

      await tab(tester, 'Подписки');
      await tapSubscription(tester, firstUrl);
      expect(runtime.disconnectCalls, 1);
      expect(runtime.connectCalls, 2);
      expect(runtime.connectedProfiles.last.configuration['source'], firstUrl);

      final beforeRefresh = api.requested.length;
      await tester.tap(find.byTooltip('Обновить подписки'));
      await tester.pumpAndSettle();
      expect(api.requested.length, greaterThan(beforeRefresh));
      expect(runtime.connectCalls, 2);
      expect(runtime.disconnectCalls, 1);

      await deleteSubscription(tester, secondUrl);
      expect(store.urls, isNot(contains(secondUrl)));
      expect(runtime.snapshot.phase, VpnRuntimePhase.running);
      expect(runtime.disconnectCalls, 1);

      await deleteSubscription(tester, firstUrl);
      expect(find.text('Удалить активную подписку?'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(store.urls, contains(firstUrl));
      expect(runtime.disconnectCalls, 1);

      await deleteSubscription(tester, firstUrl);
      await tester.tap(find.text('Отключить и удалить'));
      await tester.pumpAndSettle();
      expect(store.urls, isNot(contains(firstUrl)));
      expect(store.urls, contains(freeSubscriptionUrl));
      expect(runtime.disconnectCalls, 2);
      expect(runtime.connectCalls, 2);
      expect(runtime.snapshot.phase, VpnRuntimePhase.disconnected);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a refresh keeps the live configuration until reconnect',
      (tester) async {
    final api = DelayedFreeApi();
    final runtime = CountingRuntime();
    await openHome(
        tester, runtime, api, FakeSubscriptionStore([]), const Size(420, 900));
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.connectedProfiles.last.name, 'Free-1');
    api.freeResponse = Completer<SubscriptionLoadResult>();
    await tester.tap(find.byTooltip('Обновить подписки'));
    await tester.pump();
    api.freeResponse!
        .complete(api.source('Refreshed Free', freeSubscriptionUrl));
    api.freeResponse = null;
    await tester.pumpAndSettle();
    expect(runtime.disconnectCalls, 0);
    expect(runtime.connectCalls, 1);
    expect(
        find.byWidgetPredicate(
            (w) => w is PlatformEmojiText && w.value == 'Free-1'),
        findsWidgets);
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.connectedProfiles.last.name, 'Refreshed Free');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('expired target and failed active deletion retain the old VPN',
      (tester) async {
    final api = ExpiredSubscriptionApi();
    final runtime = CountingRuntime();
    final store = FakeSubscriptionStore([firstUrl, secondUrl]);
    await openHome(tester, runtime, api, store, const Size(1400, 1000));
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    await tab(tester, 'Подписки');
    await tapSubscription(tester, firstUrl);
    expect(runtime.connectCalls, 2);
    expect(runtime.disconnectCalls, 1);
    await tapSubscription(tester, secondUrl);
    expect(runtime.connectCalls, 2);
    expect(runtime.disconnectCalls, 1);
    runtime.failDisconnect = true;
    await deleteSubscription(tester, firstUrl);
    await tester.tap(find.text('Отключить и удалить'));
    await tester.pumpAndSettle();
    expect(runtime.disconnectCalls, 2);
    expect(runtime.snapshot.phase, VpnRuntimePhase.running);
    expect(store.urls, contains(firstUrl));
    expect(runtime.connectCalls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
