import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/settings_screen.dart';
import 'package:oksana_vpn_desktop/services/app_startup.dart';
import 'package:oksana_vpn_desktop/widgets/startup_tile.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

class _Startup extends AppStartup {
  const _Startup(this.supported);
  @override
  final bool supported;
  @override
  Future<StartupStatus> read() async => StartupStatus.off;
}

void main() {
  testWidgets('shows only supported routing and connection features',
      (tester) async {
    tester.view.physicalSize = const Size(450, 2500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final runtime =
        _FeatureRuntime(appRouting: true, exclusions: true, proxy: false);
    await tester.pumpWidget(MaterialApp(
      home: SettingsScreen(
        startup: const _Startup(true),
        vpnMode: VpnMode.tun,
        currentVpnMode: () => VpnMode.tun,
        onVpnModeChanged: (_) async {},
        runtime: runtime,
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
        supportsTun: true,
        routingSettings: const VpnRoutingSettings(),
        currentRoutingSettings: () => const VpnRoutingSettings(),
        onRoutingSettingsChanged: (_) async {},
        globalDnsSettings: const GlobalDnsSettings(),
        currentGlobalDnsSettings: () => const GlobalDnsSettings(),
        onGlobalDnsSettingsChanged: (_) async {},
        localSocksAuthSettings: const LocalSocksAuthSettings(),
        currentLocalSocksAuthSettings: () => const LocalSocksAuthSettings(),
        onLocalSocksAuthSettingsChanged: (_) async {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(StartupTile), findsOneWidget);
    final tiles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => tile.title)
        .whereType<Text>()
        .map((title) => title.data)
        .toList();
    expect(tiles, contains('Управление подписками'));
    expect(tiles.indexOf('Автозапуск'),
        tiles.indexOf('Управление подписками') + 1);
    expect(tester.getTopLeft(find.text('Автозапуск')).dy,
        lessThan(tester.getTopLeft(find.text('О приложении')).dy));
    expect(find.text('Proxy'), findsNothing);
    expect(find.text('Локальный SOCKS5'), findsNothing);
    final exclusions = find.text('Прокси по приложениям');
    final apps = find.text('Роутинг приложения');
    final config = find.text('Роутинг конфига');
    expect(exclusions, findsOneWidget);
    expect(apps, findsOneWidget);
    expect(config, findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Прокси по приложениям'),
        matching: find.byIcon(Icons.filter_alt_outlined),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Роутинг приложения'),
        matching: find.byIcon(Icons.account_tree_outlined),
      ),
      findsOneWidget,
    );
    expect(
        tester.getTopLeft(exclusions).dy, lessThan(tester.getTopLeft(apps).dy));
    expect(tester.getTopLeft(apps).dy, lessThan(tester.getTopLeft(config).dy));

    await tester.pumpWidget(MaterialApp(
      home: SettingsScreen(
        vpnMode: VpnMode.tun,
        currentVpnMode: () => VpnMode.tun,
        onVpnModeChanged: (_) async {},
        key: const ValueKey('desktop-application-routing'),
        runtime:
            _FeatureRuntime(appRouting: true, exclusions: false, proxy: true),
        coreVersionReader: (_) async => '26.11.9',
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
        supportsTun: true,
        routingSettings: const VpnRoutingSettings(),
        currentRoutingSettings: () => const VpnRoutingSettings(),
        onRoutingSettingsChanged: (_) async {},
        globalDnsSettings: const GlobalDnsSettings(),
        currentGlobalDnsSettings: () => const GlobalDnsSettings(),
        onGlobalDnsSettingsChanged: (_) async {},
        localSocksAuthSettings: const LocalSocksAuthSettings(),
        currentLocalSocksAuthSettings: () => const LocalSocksAuthSettings(),
        onLocalSocksAuthSettingsChanged: (_) async {},
      ),
    ));
    expect(find.text('Роутинг приложения'), findsNothing);
    expect(find.text('Прокси по приложениям'), findsOneWidget);
    await tester.tap(find.text('Прокси по приложениям'));
    await tester.pumpAndSettle();
    expect(
        find.widgetWithText(AppBar, 'Прокси по приложениям'), findsOneWidget);
    expect(find.text('ВЫКЛ'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.pumpWidget(MaterialApp(
      home: SettingsScreen(
        vpnMode: VpnMode.tun,
        currentVpnMode: () => VpnMode.tun,
        onVpnModeChanged: (_) async {},
        key: const ValueKey('without-application-routing'),
        startup: const _Startup(false),
        runtime:
            _FeatureRuntime(appRouting: false, exclusions: false, proxy: false),
        coreVersionReader: (_) async => '26.11.9',
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
        supportsTun: true,
        routingSettings: const VpnRoutingSettings(),
        currentRoutingSettings: () => const VpnRoutingSettings(),
        onRoutingSettingsChanged: (_) async {},
        globalDnsSettings: const GlobalDnsSettings(),
        currentGlobalDnsSettings: () => const GlobalDnsSettings(),
        onGlobalDnsSettingsChanged: (_) async {},
        localSocksAuthSettings: const LocalSocksAuthSettings(),
        currentLocalSocksAuthSettings: () => const LocalSocksAuthSettings(),
        onLocalSocksAuthSettingsChanged: (_) async {},
      ),
    ));
    expect(find.text('Прокси по приложениям'), findsNothing);
    expect(find.text('Роутинг приложения'), findsNothing);
    expect(find.text('Роутинг конфига'), findsOneWidget);
    expect(find.byType(StartupTile), findsNothing);
    final version = find.text(Platform.isMacOS
        ? 'Версия ядра Xray (установлено для TUN)'
        : 'Версия ядра Xray');
    await tester.scrollUntilVisible(version, 250,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(version, findsOneWidget);
    expect(find.text('26.11.9'), findsOneWidget);
  });
}

class _FeatureRuntime extends _FakeRuntime implements VpnPlatformFeatures {
  _FeatureRuntime(
      {required this.appRouting,
      required this.exclusions,
      required this.proxy});
  final bool appRouting;
  final bool exclusions;
  final bool proxy;

  @override
  bool get supportsAppRouting => appRouting;
  @override
  bool get supportsAppExclusions => exclusions;
  @override
  bool supports(VpnMode mode) => mode == VpnMode.tun || proxy;
}

class _FakeRuntime implements VpnRuntime {
  @override
  VpnRuntimeSnapshot get snapshot =>
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);

  @override
  Stream<VpnRuntimeSnapshot> get changes => const Stream.empty();

  @override
  bool supports(VpnMode mode) => true;

  @override
  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  }) async {}

  @override
  Future<void> disconnect() async {}

  @override
  void dispose() {}
}
