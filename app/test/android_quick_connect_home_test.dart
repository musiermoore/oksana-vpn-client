import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/screens/settings_screen.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/vpn/android_vpn_runtime.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'free_subscription_test.dart' show DelayedFreeApi, FakeSubscriptionStore;

void main() {
  testWidgets(
      'a prepared tile session starts without app connect and pins applied settings',
      (tester) async {
    const commands = MethodChannel('oksanavpn/android_vpn');
    const events = EventChannel('oksanavpn/android_vpn_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    FlutterSecureStorage.setMockInitialValues({});
    await const AppSettingsStore().saveVpnMode(VpnMode.tun);
    late MockStreamHandlerEventSink nativeEvents;
    messenger.setMockMethodCallHandler(commands, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockStreamHandler(events, MockStreamHandler.inline(
      onListen: (_, sink) {
        nativeEvents = sink;
        sink.success({'state': 'disconnected'});
      },
    ));
    addTearDown(() {
      messenger.setMockMethodCallHandler(commands, null);
      messenger.setMockStreamHandler(events, null);
    });
    final runtime = AndroidVpnRuntime();
    const profile = SubscriptionProfile(index: 1, configuration: {
      'remarks': 'Synthetic tile profile',
      'inbounds': [
        {
          'tag': 'socks',
          'protocol': 'socks',
          'listen': '127.0.0.1',
          'port': 10808
        },
      ],
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'socks'},
        {'tag': 'direct', 'protocol': 'freedom'},
      ],
    });
    final expires =
        DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
            1000;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: VpnHomeScreen(
        profiles: const [profile],
        primaryMetadata: SubscriptionMetadata(expiresAt: expires),
        accountName: '',
        themeMode: ThemeMode.light,
        onThemeModeChanged: (_) {},
        runtime: runtime,
        subscriptionApi: DelayedFreeApi(),
        subscriptionStore: FakeSubscriptionStore([]),
      ),
    ));
    await tester.pumpAndSettle();
    final ready = calls.where((c) => c.method == 'prepareQuickConnect').last;
    final id = ready.arguments['quickConnectId'] as String;
    expect(ready.arguments['expiresAt'], expires * 1000);
    expect(ready.arguments['tun'], isTrue);
    expect(calls.where((c) => c.method == 'start'), isEmpty);
    nativeEvents.success({'state': 'starting', 'quickConnectId': id});
    await tester.pump();
    nativeEvents.success({'state': 'running', 'quickConnectId': id});
    await tester.pumpAndSettle();
    expect(runtime.snapshot.phase, VpnRuntimePhase.running);
    expect(find.text('Подключен'), findsOneWidget);
    expect(
        find.textContaining('Переподключите VPN для применения'), findsNothing);
    expect(find.byType(VpnHomeScreen), findsOneWidget);
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    final settings = tester.widget<SettingsScreen>(find.byType(SettingsScreen));
    expect(settings.hasPendingConnectionSettings!(), isFalse);
    await settings.onVpnModeChanged(VpnMode.proxy);
    await tester.pumpAndSettle();
    final next = calls.where((c) => c.method == 'prepareQuickConnect').last;
    expect(next.arguments['quickConnectId'], isNot(id));
    expect(next.arguments['tun'], isFalse);
    expect(settings.hasPendingConnectionSettings!(), isTrue);
    expect(
        calls.where((c) => c.method == 'start' || c.method == 'stop'), isEmpty);
    nativeEvents.success({'state': 'disconnected', 'userInitiated': true});
    await tester.pumpAndSettle();
    expect(runtime.snapshot.phase, VpnRuntimePhase.disconnected);
    expect(settings.hasPendingConnectionSettings!(), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
