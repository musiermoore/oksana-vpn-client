import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/auth_api.dart';

import 'free_subscription_test.dart'
    show FakeAuthApi, FakeRuntime, FakeSubscriptionApi, FakeSubscriptionStore;

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  for (final theme in [AppTheme.light, AppTheme.dark]) {
    for (final active in [true, false]) {
      testWidgets('Android profile: ${theme.brightness}, active=$active',
          (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final runtime = FakeRuntime();
        final profile = AuthProfile(
          uuid: '11111111-2222-3333-4444-555555555555',
          name: 'Test',
          hasActiveAccess: active,
          subscriptionExpiresAt:
              active ? DateTime(2036, 7, 24) : DateTime(2020),
          balance: 50,
          hasMoneyForNextSubscriptionMonth: active,
          totalDiscountPercent: 0,
        );
        await tester.pumpWidget(MaterialApp(
          theme: theme,
          home: VpnHomeScreen(
            profiles: const [],
            accountName: 'Test',
            themeMode: theme.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            onThemeModeChanged: (_) {},
            initialTab: 2,
            authToken: 'fake-token',
            accountProfile: profile,
            authApi: FakeAuthApi(),
            primaryMetadata: const SubscriptionMetadata(
              uploadBytes: 1024,
              downloadBytes: 2048,
              totalBytes: 0,
              devicesLimit: 50,
              devicesUsed: 0,
            ),
            runtime: runtime,
            subscriptionApi: FakeSubscriptionApi(),
            subscriptionStore: FakeSubscriptionStore([]),
          ),
        ));
        await tester.pumpAndSettle();
        final title =
            find.text(active ? 'Подписка активна' : 'Подписка не активна');
        final expiry =
            find.textContaining(active ? 'Действует до' : 'Дата окончания');
        expect(title, findsOneWidget);
        expect(expiry, findsOneWidget);
        final statusColor = active
            ? (theme.brightness == Brightness.dark
                ? const Color(0xFF86EFAC)
                : const Color(0xFF166534))
            : theme.colorScheme.onErrorContainer;
        expect(tester.widget<Text>(title).style?.color, statusColor);
        expect(tester.widget<Text>(expiry).style?.color, statusColor);
        expect(find.text('Баланс'), findsOneWidget);
        expect(find.text('Скидка'), findsOneWidget);
        expect(find.text('На следующее продление'), findsNothing);
        expect(find.text('Хватит средств'), findsNothing);
        expect(find.text('Может не хватить'), findsNothing);
        expect(find.byIcon(Icons.event_available_rounded), findsNothing);
        expect(find.text('Использование трафика'), findsOneWidget);
        expect(find.text('0/50'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(runtime.connectCalls, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
