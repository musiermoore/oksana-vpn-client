import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/services/subscription_profile_cache.dart';
import 'package:oksana_vpn_desktop/widgets/platform_emoji.dart';
import 'free_subscription_test.dart' show FakeRuntime, FakeSubscriptionStore;

class CachedApi extends SubscriptionApi {
  SubscriptionApiException? error;
  @override
  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    if (error != null) throw error!;
    return const SubscriptionLoadResult(profiles: [
      SubscriptionProfile(index: 1, configuration: {
        'remarks': 'Cached test Free',
        'outbounds': [
          {'protocol': 'freedom'}
        ]
      })
    ], metadata: SubscriptionMetadata());
  }
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  testWidgets(
      'Free secure cache restores only on transient refresh failure and is evicted on denial',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<void> open(CachedApi api) async {
      await tester.pumpWidget(MaterialApp(
          home: VpnHomeScreen(
              profiles: [],
              accountName: '',
              themeMode: ThemeMode.light,
              onThemeModeChanged: (_) {},
              runtime: FakeRuntime(),
              subscriptionApi: api,
              subscriptionStore: FakeSubscriptionStore([]))));
      await tester.pumpAndSettle();
    }

    final title = find.byWidgetPredicate(
        (w) => w is PlatformEmojiText && w.value == 'Cached test Free');
    await open(CachedApi());
    expect(title, findsWidgets);
    final key = SubscriptionProfileCache.externalKey(freeSubscriptionUrl);
    expect((await SubscriptionProfileCache().read(key))?.profiles.single.name,
        'Cached test Free');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final offline = CachedApi()
      ..error = const SubscriptionApiException('network', retryable: true);
    await open(offline);
    expect(title, findsWidgets);
    expect(find.text('Сохранённые конфигурации (нет свежего ответа)'),
        findsOneWidget);
    offline.error =
        const SubscriptionApiException('denied', accessDenied: true);
    await tester.tap(find.byTooltip('Обновить подписки'));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(await SubscriptionProfileCache().read(key), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
