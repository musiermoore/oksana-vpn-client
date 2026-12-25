import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/connection_policy.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/settings_screen.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/current_connection_checker.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'free_subscription_test.dart' show DelayedFreeApi, FakeSubscriptionStore;

class _Runtime implements VpnRuntime {
  final events = StreamController<VpnRuntimeSnapshot>.broadcast();
  VpnRuntimeSnapshot _snapshot = const VpnRuntimeSnapshot(
    phase: VpnRuntimePhase.disconnected,
  );
  final modes = <VpnMode>[];
  final routing = <VpnRoutingSettings>[];
  final dns = <GlobalDnsSettings>[];
  final socks = <LocalSocksAuthSettings>[];
  int stops = 0;
  @override
  VpnRuntimeSnapshot get snapshot => _snapshot;
  @override
  Stream<VpnRuntimeSnapshot> get changes => events.stream;
  @override
  bool supports(VpnMode mode) => true;
  void _emit(VpnRuntimePhase phase) {
    _snapshot = VpnRuntimeSnapshot(phase: phase);
    events.add(_snapshot);
  }

  void drop() => _emit(VpnRuntimePhase.disconnected);
  @override
  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  }) async {
    modes.add(mode);
    routing.add(routingSettings);
    dns.add(globalDnsSettings);
    socks.add(localSocksAuthSettings);
    _emit(VpnRuntimePhase.running);
  }

  @override
  Future<void> disconnect() async {
    stops++;
    _emit(VpnRuntimePhase.disconnected);
  }

  @override
  void dispose() {
    unawaited(events.close());
  }
}

class _Checker extends CurrentConnectionChecker {
  final modes = <VpnMode>[];
  @override
  bool supports(
    VpnMode mode,
    SubscriptionProfile? profile,
    VpnRuntimeSnapshot state,
  ) =>
      state.phase == VpnRuntimePhase.running;
  @override
  Future<bool?> checkConnectivity(
    VpnMode mode,
    SubscriptionProfile? profile,
    VpnRuntimeSnapshot state,
    Uri target,
  ) async =>
      true;
  @override
  Future<CurrentConnectionResult?> inspect(
    VpnMode mode,
    SubscriptionProfile? profile,
    VpnRuntimeSnapshot state,
  ) async {
    modes.add(mode);
    return const CurrentConnectionResult('192.0.2.1', 'Test', 'ZZ');
  }
}

const store = AppSettingsStore();
const pending = 'Переподключите VPN для применения сохранённых настроек.';

Future<void> _open(
  WidgetTester tester,
  _Runtime runtime,
  _Checker checker, {
  bool recovery = false,
  List<ThemeMode>? themes,
  bool dark = false,
  double scale = 1,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  await store.saveVpnMode(VpnMode.tun);
  await store.saveGlobalDnsSettings(const GlobalDnsSettings());
  await store.saveConnectionPolicy(ConnectionPolicy(reconnect: recovery));
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.dark : AppTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: VpnHomeScreen(
        profiles: const [],
        accountName: '',
        themeMode: ThemeMode.light,
        onThemeModeChanged: (mode) => themes?.add(mode),
        runtime: runtime,
        connectionChecker: checker,
        subscriptionApi: DelayedFreeApi(),
        subscriptionStore: FakeSubscriptionStore([]),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
  await tester.pumpAndSettle();
  expect(runtime.modes, [VpnMode.tun]);
}

Future<SettingsScreen> _settings(WidgetTester tester) async {
  await tester.tap(find.text('Настройки').first);
  await tester.pumpAndSettle();
  return tester.widget<SettingsScreen>(find.byType(SettingsScreen));
}

void main() {
  testWidgets('reconnect card lifetime, swipe and replacement', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final dark in [false, true]) {
      for (final direction in [AxisDirection.left, AxisDirection.right]) {
        final runtime = _Runtime();
        await _open(tester, runtime, _Checker(), dark: dark, scale: 1.4);
        final settings = await _settings(tester);
        await settings.onVpnModeChanged(VpnMode.proxy);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final card = find.byKey(const ValueKey('reconnect-settings-card'));
        expect(card, findsOneWidget);
        expect(tester.getRect(card).left, closeTo(16, 1));
        await tester.pump(const Duration(seconds: 4));
        expect(card, findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 500));
        expect(card, findsNothing);
        await settings.onGlobalDnsSettingsChanged(
            const GlobalDnsSettings(provider: RoutingDnsProvider.cloudflare));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(card, findsOneWidget);
        await tester.fling(card,
            Offset(direction == AxisDirection.left ? -500 : 500, 0), 1200);
        await tester.pumpAndSettle();
        expect(card, findsNothing);
        expect(settings.hasPendingConnectionSettings!(), isTrue);
        expect(runtime.modes, [VpnMode.tun]);
        expect(runtime.stops, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }
    final runtime = _Runtime();
    await _open(tester, runtime, _Checker());
    final settings = await _settings(tester);
    await settings.onVpnModeChanged(VpnMode.proxy);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await settings.onGlobalDnsSettingsChanged(
        const GlobalDnsSettings(provider: RoutingDnsProvider.cloudflare));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 4));
    expect(
        find.byKey(const ValueKey('reconnect-settings-card')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('reconnect-settings-card')), findsNothing);
    expect(settings.hasPendingConnectionSettings!(), isTrue);
    expect(runtime.stops, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
