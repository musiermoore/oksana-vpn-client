import 'dart:async';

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
import 'package:oksana_vpn_desktop/services/server_menu.dart';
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
    final menu = ServerMenu(null, const ServerMenuStore());
    await menu.restore();
    menu.select('oksana', profile);
    await tester.pump();
    final preliminary = SubscriptionProfile(index: 2, configuration: {
      ...profile.configuration,
      'remarks': 'Temporary default'
    });
    final expires =
        DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
            1000;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: VpnHomeScreen(
        profiles: [preliminary, profile],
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
    final prepared = calls.where((c) => c.method == 'prepareQuickConnect');
    expect(prepared, isNotEmpty);
    for (final call in prepared) {
      expect(call.arguments['profileName'], profile.name);
    }
    final ready = prepared.last;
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
    await tester.tap(find.text('Настройки').first);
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

  for (final outcome in ['running', 'permission', 'native stop']) {
    testWidgets('blocked quick connect invalidation: $outcome', (tester) async {
      final barrier = Completer<void>();
      final start = Completer<void>();
      var block = false;
      const commands = MethodChannel('oksanavpn/android_vpn');
      const events = EventChannel('oksanavpn/android_vpn_events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      FlutterSecureStorage.setMockInitialValues({});
      late MockStreamHandlerEventSink nativeEvents;
      messenger.setMockMethodCallHandler(commands, (call) async {
        calls.add(call);
        if (block && call.method == 'invalidateQuickConnect') {
          await barrier.future;
        }
        if (call.method == 'start') {
          await start.future;
          if (outcome == 'permission') {
            throw PlatformException(code: 'permission');
          }
          return {'state': 'running'};
        }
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
      expect(calls.any((call) => call.method == 'prepareQuickConnect'), isTrue);
      expect(calls.where((c) => c.method == 'start'), isEmpty);
      block = true;
      final power = find.byKey(const ValueKey('vpn-power-control'));
      await tester.tap(power);
      await tester.pump();
      final acknowledged =
          find.text('Подготовка подключения…').evaluate().isNotEmpty;
      expect(runtime.snapshot.phase, VpnRuntimePhase.disconnected);
      await tester.tap(power, warnIfMissed: false);
      await tester.pump(const Duration(seconds: 1));
      expect(calls.where((c) => c.method == 'start'), isEmpty);
      if (outcome == 'native stop') {
        nativeEvents.success({'state': 'disconnected', 'userInitiated': true});
        await tester.pump();
      }
      barrier.complete();
      await tester.pump();
      await tester.pump();
      if (outcome == 'native stop') {
        expect(calls.where((c) => c.method == 'start'), isEmpty);
        expect(find.text('Подготовка подключения…'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
      expect(find.text('Подключается'), findsOneWidget);
      expect(find.text('Подключен'), findsNothing);
      start.complete();
      expect(acknowledged, isTrue);
      await tester.pump(const Duration(milliseconds: 400));
      if (outcome == 'permission') {
        expect(runtime.snapshot.phase, VpnRuntimePhase.error);
        expect(find.text('Подключен'), findsNothing);
        expect(find.text('Подготовка подключения…'), findsNothing);
      } else {
        expect(find.text('Подключен'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
