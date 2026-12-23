import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/profile_import_parser.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/services/subscription_store.dart';

import 'free_subscription_test.dart' show FakeRuntime, loaded;

const _link =
    'trojan://synthetic-password@example.test:443?sni=example.test#Imported%20VPN';

class _LocalOnlyApi extends SubscriptionApi {
  @override
  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    if (SubscriptionStore.isManagedFree(input)) return loaded('Free Fixture');
    if (!ProfileImportParser.isLocalSource(input)) {
      throw StateError('Unexpected external request in import test.');
    }
    return super.fetchExternalProfiles(input);
  }
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});

  testWidgets(
      'subscription manager imports a link and reloads it from secure store',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const store = SubscriptionStore();
    final runtime = FakeRuntime();
    Future<void> open(FakeRuntime runtime) async {
      await tester.pumpWidget(MaterialApp(
        home: VpnHomeScreen(
          profiles: const [],
          accountName: '',
          initialTab: 1,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          runtime: runtime,
          subscriptionApi: _LocalOnlyApi(),
          subscriptionStore: store,
        ),
      ));
      await tester.pumpAndSettle();
    }

    await open(runtime);
    final field = find.byWidgetPredicate((widget) =>
        widget is TextField &&
        widget.decoration?.labelText == 'HTTPS-ссылка, ключ или JSON');
    await tester.ensureVisible(field);
    await tester.enterText(field, _link);
    final button = find.widgetWithText(OutlinedButton, 'Добавить подписку');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final sources = await store.readExternalSubscriptions();
    final local = sources.singleWhere(ProfileImportParser.isLocalSource);
    expect(ProfileImportParser.decodeLocalSource(local).single.name,
        'Imported VPN');
    expect(find.text('Imported VPN'), findsWidgets);
    expect(runtime.connectCalls, 0);
    expect(find.textContaining('synthetic-password'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    final restoredRuntime = FakeRuntime();
    await open(restoredRuntime);
    expect(find.text('Imported VPN'), findsWidgets);
    expect(restoredRuntime.connectCalls, 0);
    expect(find.textContaining('synthetic-password'), findsNothing);
    expect(find.byTooltip('Удалить подписку'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
