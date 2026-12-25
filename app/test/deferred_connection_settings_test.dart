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
  VpnRuntimeSnapshot _snapshot =
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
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
  bool supports(VpnMode mode, SubscriptionProfile? profile,
          VpnRuntimeSnapshot state) =>
      state.phase == VpnRuntimePhase.running;
  @override
  Future<bool?> checkConnectivity(VpnMode mode, SubscriptionProfile? profile,
          VpnRuntimeSnapshot state, Uri target) async =>
      true;
  @override
  Future<CurrentConnectionResult?> inspect(VpnMode mode,
      SubscriptionProfile? profile, VpnRuntimeSnapshot state) async {
    modes.add(mode);
    return const CurrentConnectionResult('192.0.2.1', 'Test', 'ZZ');
  }
}

const store = AppSettingsStore();
const pending = 'Переподключите VPN для применения сохранённых настроек.';

Future<void> _open(WidgetTester tester, _Runtime runtime, _Checker checker,
    {bool recovery = false, List<ThemeMode>? themes}) async {
  FlutterSecureStorage.setMockInitialValues({});
  await store.saveVpnMode(VpnMode.tun);
  await store.saveConnectionPolicy(ConnectionPolicy(reconnect: recovery));
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light,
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
  ));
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
  testWidgets(
      'mode, DNS, routing, auth, policy and ping are saved but not applied before explicit reconnect',
      (tester) async {
    tester.view.physicalSize = const Size(540, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final runtime = _Runtime();
    final checker = _Checker();
    final themes = <ThemeMode>[];
    await _open(tester, runtime, checker, recovery: true, themes: themes);
    final settings = await _settings(tester);
    // Change the mode through the real settings UI.
    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    expect(runtime.modes, [VpnMode.tun]);
    expect(runtime.stops, 0);
    expect(find.textContaining('Переподключите VPN'), findsWidgets);
    // Other preference callbacks are identical to the ones used by subpages.
    const routing = VpnRoutingSettings(
        windowsAppProxy: WindowsAppProxySettings(
            mode: PerAppProxyMode.bypass, paths: ['C:/Apps/Test.exe']));
    const dns = GlobalDnsSettings(provider: RoutingDnsProvider.cloudflare);
    const socks = LocalSocksAuthSettings(
        enabled: true, username: 'test', password: 'synthetic-password');
    await settings.onRoutingSettingsChanged(routing);
    await settings.onGlobalDnsSettingsChanged(dns);
    await settings.onLocalSocksAuthSettingsChanged(socks);
    await settings.onConnectionPolicyChanged!(const ConnectionPolicy());
    await settings
        .onHttpPingTargetChanged!('https://example.test/generate_204');
    await tester.pumpAndSettle();
    expect(await store.readVpnMode(), VpnMode.proxy);
    expect((await store.readRoutingSettings()).windowsAppProxy!.paths,
        ['C:/Apps/Test.exe']);
    expect((await store.readGlobalDnsSettings()).provider,
        RoutingDnsProvider.cloudflare);
    expect((await store.readLocalSocksAuthSettings()).encode(), socks.encode());
    expect((await store.readConnectionPolicy()).reconnect, isFalse);
    expect(
        await store.readHttpPingTarget(), 'https://example.test/generate_204');
    expect(runtime.modes, [VpnMode.tun]);
    expect(runtime.stops, 0);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining(pending), findsOneWidget);
    final ip = find.text('Проверить IP и соединение');
    await tester.ensureVisible(ip);
    await tester.tap(ip);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Проверить'));
    await tester.pumpAndSettle();
    expect(checker.modes, [VpnMode.tun]); // saved Proxy is not the active mode.
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    // An unsolicited drop uses the OLD recovery policy and runtime settings.
    runtime.drop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(runtime.modes, [VpnMode.tun, VpnMode.tun]);
    expect(runtime.routing.last.windowsAppProxy, isNull);
    expect(runtime.dns.last.provider, RoutingDnsProvider.internal);
    // Explicit disconnect/connect adopts the latest saved settings.
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.stops, 1);
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.modes, [VpnMode.tun, VpnMode.tun, VpnMode.proxy]);
    expect(runtime.routing.last.windowsAppProxy!.paths, ['C:/Apps/Test.exe']);
    expect(runtime.dns.last.provider, RoutingDnsProvider.cloudflare);
    expect(runtime.socks.last.encode(), socks.encode());
    expect(find.textContaining(pending), findsNothing);
    final nextSettings = await _settings(tester);
    await nextSettings.onVpnModeChanged(VpnMode.tun);
    await tester.pumpAndSettle();
    expect(nextSettings.hasPendingConnectionSettings!(), isTrue);
    await nextSettings.onVpnModeChanged(VpnMode.proxy);
    await tester.pumpAndSettle();
    expect(nextSettings.hasPendingConnectionSettings!(), isFalse);
    nextSettings.onThemeModeChanged(ThemeMode.dark);
    await tester.pumpAndSettle();
    expect(themes, [ThemeMode.dark]);
    expect(nextSettings.hasPendingConnectionSettings!(), isFalse);
    expect(runtime.modes.length, 3);
    expect(runtime.stops, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
