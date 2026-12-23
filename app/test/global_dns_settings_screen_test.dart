import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/settings_screen.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  testWidgets('opens subscription management and the repository',
      (tester) async {
    tester.view.physicalSize = const Size(450, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var openedSubscriptions = false;
    MethodCall? openedPage;
    const channel = MethodChannel('oksanavpn/deep_links');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      openedPage = call;
      return true;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MaterialApp(
      home: SettingsScreen(
        vpnMode: VpnMode.tun,
        currentVpnMode: () => VpnMode.tun,
        onVpnModeChanged: (_) async {},
        runtime: _FakeRuntime(),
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
        onManageSubscriptions: () => openedSubscriptions = true,
      ),
    ));
    await tester.scrollUntilVisible(find.text('Управление подписками'), 300);
    await tester.tap(find.text('Управление подписками'));
    expect(openedSubscriptions, isTrue);

    await tester.scrollUntilVisible(find.text('GitHub'), 300);
    await tester.pumpAndSettle();
    final manifest = await rootBundle.loadString('pubspec.yaml');
    final version = RegExp(r'^version:\s*(\S+)', multiLine: true)
        .firstMatch(manifest)!
        .group(1)!;
    expect(find.text(version), findsOneWidget);
    await tester.tap(find.text('GitHub'));
    await tester.pump();
    expect(openedPage?.method, 'openExternalUrl');
    expect(openedPage?.arguments,
        'https://github.com/musiermoore/oksana-vpn-client');
  });

  testWidgets('selects and saves a global DNS provider', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var currentDns = const GlobalDnsSettings();
    GlobalDnsSettings? savedDns;
    await tester.pumpWidget(MaterialApp(
      home: SettingsScreen(
        vpnMode: VpnMode.tun,
        currentVpnMode: () => VpnMode.tun,
        onVpnModeChanged: (_) async {},
        runtime: _FakeRuntime(),
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
        supportsTun: true,
        routingSettings: const VpnRoutingSettings(),
        currentRoutingSettings: () => const VpnRoutingSettings(),
        onRoutingSettingsChanged: (_) async {},
        globalDnsSettings: currentDns,
        currentGlobalDnsSettings: () => currentDns,
        onGlobalDnsSettingsChanged: (settings) async {
          currentDns = settings;
          savedDns = settings;
        },
        localSocksAuthSettings: const LocalSocksAuthSettings(),
        currentLocalSocksAuthSettings: () => const LocalSocksAuthSettings(),
        onLocalSocksAuthSettingsChanged: (_) async {},
      ),
    ));

    await tester.ensureVisible(find.text('Системный DNS'));
    await tester.tap(find.text('Системный DNS'));
    await tester.pumpAndSettle();
    expect(find.text('Системный DNS для TUN'), findsOneWidget);
    expect(tester.widget<AppBar>(find.byType(AppBar)).elevation, 0);
    expect(find.text('https://dns.google/dns-query'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    expect(
        find.byType(DropdownButtonFormField<RoutingDnsProvider>), findsNothing);
    await tester.ensureVisible(find.text('Cloudflare'));
    await tester.tap(find.text('Cloudflare'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
          of: find.byWidgetPredicate(
              (widget) => widget is ListTile && widget.selected),
          matching: find.text('https://cloudflare-dns.com/dns-query')),
      findsOneWidget,
    );

    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(savedDns?.provider, RoutingDnsProvider.cloudflare);
  });

  testWidgets('validates custom DNS fields on a small screen', (tester) async {
    tester.view.physicalSize = const Size(360, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    GlobalDnsSettings? savedDns;
    await tester.pumpWidget(MaterialApp(
      home: SettingsScreen(
        vpnMode: VpnMode.tun,
        currentVpnMode: () => VpnMode.tun,
        onVpnModeChanged: (_) async {},
        runtime: _FakeRuntime(),
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
        supportsTun: true,
        routingSettings: const VpnRoutingSettings(),
        currentRoutingSettings: () => const VpnRoutingSettings(),
        onRoutingSettingsChanged: (_) async {},
        globalDnsSettings: const GlobalDnsSettings(),
        currentGlobalDnsSettings: () => const GlobalDnsSettings(),
        onGlobalDnsSettingsChanged: (settings) async => savedDns = settings,
        localSocksAuthSettings: const LocalSocksAuthSettings(),
        currentLocalSocksAuthSettings: () => const LocalSocksAuthSettings(),
        onLocalSocksAuthSettingsChanged: (_) async {},
      ),
    ));
    await tester.scrollUntilVisible(find.text('Системный DNS'), 250);
    await tester.tap(find.text('Системный DNS'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Свой DNS'));
    await tester.tap(find.text('Свой DNS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(savedDns, isNull);
    expect(find.text('Укажите IP-адрес или HTTPS-ссылку DoH.'), findsOneWidget);

    await tester.ensureVisible(find.byType(TextFormField).first);
    await tester.enterText(
        find.byType(TextFormField).first, 'https://dns.example/dns-query');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(savedDns, isNull);
    expect(
        find.text(
            'Для DoH-ссылки с доменом укажите IP для первого подключения.'),
        findsOneWidget);
    final bootstrap = find.byType(TextFormField).last;
    await tester.ensureVisible(bootstrap);
    await tester.enterText(bootstrap, '9.9.9.9');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(savedDns?.customBootstrapIp, '9.9.9.9');

    savedDns = null;
    await tester.ensureVisible(find.text('Системный DNS'));
    await tester.tap(find.text('Системный DNS'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Свой DNS'));
    await tester.tap(find.text('Свой DNS'));
    await tester.pumpAndSettle();
    final server = find.byType(TextFormField).first;
    await tester.ensureVisible(server);
    await tester.enterText(server, '9.9.9.9');
    final directBootstrap = find.byType(TextFormField).last;
    await tester.ensureVisible(directBootstrap);
    await tester.enterText(directBootstrap, '');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(savedDns?.customServer, '9.9.9.9');
    expect(savedDns?.customBootstrapIp, isNull);
  });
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
