import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/subscription_screen.dart';
import 'package:oksana_vpn_desktop/screens/settings_screen.dart';
import 'package:oksana_vpn_desktop/widgets/brand_header.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/auth_api.dart';
import 'package:oksana_vpn_desktop/services/app_update_service.dart';
import 'package:oksana_vpn_desktop/widgets/app_update_checker.dart';
import 'package:oksana_vpn_desktop/services/auth_store.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/services/subscription_store.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_diagnostic.dart';
import 'package:oksana_vpn_desktop/widgets/platform_emoji.dart';

class HomeUpdateService extends AppUpdateService {
  HomeUpdateService()
      : super(manifestUrl: 'https://updates.example.test/manifest.json');
  @override
  Future<AppUpdateTarget?> currentTarget() async => const AppUpdateTarget(
      'android', 'universal', AppReleaseVersion(0, 2, 2, 2003));
  @override
  Future<AppUpdateRelease?> check({AppUpdateTarget? target}) async =>
      AppUpdateRelease(
          target: 'android',
          arch: 'universal',
          version: const AppReleaseVersion(0, 2, 3, 2004),
          format: 'apk',
          url: Uri.parse('https://updates.example.test/new.apk'),
          size: 12,
          sha256Digest: List.filled(64, '0').join(),
          notes: '');
}

class FakeAuthStore extends AuthStore {
  @override
  Future<String?> readToken() async => null;
}

class FakeSubscriptionStore extends SubscriptionStore {
  FakeSubscriptionStore(this.urls);
  List<String> urls;
  @override
  Future<List<String>> readExternalSubscriptions() async => List.of(urls);
  @override
  Future<void> saveExternalSubscriptions(List<String> value) async {
    urls = SubscriptionStore.withManagedFree(value);
  }

  @override
  Future<Map<String, Set<String>>> readFavoriteProfiles() async => {};
}

SubscriptionLoadResult loaded(String title, {String? interval}) =>
    SubscriptionLoadResult(
      profiles: [
        SubscriptionProfile(
            configuration: {'remarks': title, 'outbounds': []}, index: 1)
      ],
      metadata: SubscriptionMetadata(title: title, updateInterval: interval),
    );

class FakeAuthApi extends AuthApi {
  @override
  Future<AuthProfile> fetchProfile(String token) async => const AuthProfile(
      uuid: '11111111-2222-3333-4444-555555555555', name: 'Demo');
}

class FakeSubscriptionApi extends SubscriptionApi {
  final requested = <String>[];
  final requestedMain = <String>[];
  @override
  Future<SubscriptionLoadResult> fetchProfiles(String input) async {
    requestedMain.add(input);
    return loaded('Иное имя основной');
  }

  bool freeOffline = false;
  String? interval;
  @override
  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    requested.add(input);
    if (input == freeSubscriptionUrl && freeOffline) {
      throw const SubscriptionApiException('Сервис недоступен.',
          retryable: true);
    }
    return loaded(input == freeSubscriptionUrl ? 'Имя от сервера' : input,
        interval: interval);
  }
}

class FakeRuntime implements VpnRuntime {
  FakeRuntime({this.phase = VpnRuntimePhase.disconnected});
  final VpnRuntimePhase phase;
  int connectCalls = 0;
  final connectedProfiles = <SubscriptionProfile>[];
  @override
  VpnRuntimeSnapshot get snapshot => VpnRuntimeSnapshot(phase: phase);
  @override
  Stream<VpnRuntimeSnapshot> get changes => const Stream.empty();
  @override
  bool supports(VpnMode mode) => true;
  @override
  Future<void> connect(SubscriptionProfile profile, VpnMode mode,
      {VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
      GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
      LocalSocksAuthSettings localSocksAuthSettings =
          const LocalSocksAuthSettings()}) async {
    connectCalls++;
    connectedProfiles.add(profile);
  }

  @override
  Future<void> disconnect() async {}
  @override
  void dispose() {}
}

class DelayedFreeApi extends FakeSubscriptionApi {
  Completer<SubscriptionLoadResult>? freeResponse;
  bool emptyFree = false;
  String intervalValue = '1';
  int loadGeneration = 0;
  @override
  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    requested.add(input);
    if (input == freeSubscriptionUrl && freeResponse != null) {
      return freeResponse!.future;
    }
    if (input == freeSubscriptionUrl && emptyFree) {
      return const SubscriptionLoadResult(
          profiles: [], metadata: SubscriptionMetadata());
    }
    final isFree = input == freeSubscriptionUrl;
    return source(
        isFree ? 'Free-${++loadGeneration}' : 'Profile for $input', input);
  }

  SubscriptionLoadResult source(String name, String url) =>
      SubscriptionLoadResult(
        profiles: [
          SubscriptionProfile(configuration: {
            'remarks': name,
            'id': 'same-id',
            'source': url,
            'outbounds': []
          }, index: 1)
        ],
        metadata:
            SubscriptionMetadata(title: url, updateInterval: intervalValue),
      );
}

class ConnectedFakeRuntime extends FakeRuntime {
  final events = StreamController<VpnRuntimeSnapshot>.broadcast();
  VpnRuntimeSnapshot _snapshot =
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
  @override
  VpnRuntimeSnapshot get snapshot => _snapshot;
  @override
  Stream<VpnRuntimeSnapshot> get changes => events.stream;
  @override
  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  }) async {
    await super.connect(profile, mode,
        routingSettings: routingSettings,
        globalDnsSettings: globalDnsSettings,
        localSocksAuthSettings: localSocksAuthSettings);
    _snapshot = const VpnRuntimeSnapshot(phase: VpnRuntimePhase.running);
    events.add(_snapshot);
  }

  @override
  Future<void> disconnect() async {
    _snapshot = const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
    events.add(_snapshot);
  }

  @override
  void dispose() {
    unawaited(events.close());
  }
}

class FailingRuntime extends FakeRuntime {
  final events = StreamController<VpnRuntimeSnapshot>.broadcast();
  VpnRuntimeSnapshot _snapshot =
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
  @override
  VpnRuntimeSnapshot get snapshot => _snapshot;
  @override
  Stream<VpnRuntimeSnapshot> get changes => events.stream;
  @override
  Future<void> connect(
    SubscriptionProfile profile,
    VpnMode mode, {
    VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
    GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
    LocalSocksAuthSettings localSocksAuthSettings =
        const LocalSocksAuthSettings(),
  }) async {
    connectCalls++;
    _snapshot = const VpnRuntimeSnapshot(phase: VpnRuntimePhase.starting);
    events.add(_snapshot);
    _snapshot = VpnRuntimeSnapshot(
        phase: VpnRuntimePhase.error,
        errorMessage: 'private raw error: ss://secret@example.test',
        diagnostic: VpnDiagnostic.fromCode('xray_config',
            stage: 'xray_start', systemCode: 23));
    events.add(_snapshot);
    events.add(_snapshot);
    events.add(_snapshot);
    throw const VpnRuntimeException(
        'private raw error: ss://secret@example.test');
  }

  @override
  void dispose() {
    unawaited(events.close());
  }
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  test('built-in Free is deduplicated and preserved with two external URLs',
      () async {
    const store = SubscriptionStore();
    const first = 'https://example.test/one';
    const second = 'https://example.test/two';
    expect(await store.readExternalSubscriptions(), [freeSubscriptionUrl]);
    await store.saveExternalSubscriptions(
        [first, second, freeSubscriptionUrl, '$freeSubscriptionUrl/']);
    expect(await store.readExternalSubscriptions(),
        [first, second, freeSubscriptionUrl]);
    await store.saveExternalSubscriptions([first, second]);
    expect(await store.readExternalSubscriptions(),
        [first, second, freeSubscriptionUrl]);
    expect(
        SubscriptionStore.isManagedFree('https://example.test/free'), isFalse);
  });

  test('main endpoint uses app path, old UUID query, HTTPS', () {
    const uuid = '11111111-2222-3333-4444-555555555555';
    final uri = SubscriptionApi.mainSubscriptionUri(uuid);
    expect(uri.toString(), 'https://connect.oksana1984.ru/app?token=$uuid');
    expect(() => SubscriptionApi.mainSubscriptionUri('bad'),
        throwsA(isA<SubscriptionApiException>()));
  });

  testWidgets('login offers instant guest access and uses new login URL',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const channel = MethodChannel('oksanavpn/deep_links');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
        home: SubscriptionScreen(
      themeMode: ThemeMode.light,
      onThemeModeChanged: (_) {},
      authStore: FakeAuthStore(),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Открыть бесплатную подписку без входа'), findsOneWidget);
    final telegramButton = find.text('Войти через Telegram');
    await tester.ensureVisible(telegramButton);
    await tester.tap(telegramButton);
    await tester.pumpAndSettle();
    expect(calls.single.arguments, 'https://oksana1984.ru/login?desktop=1');
  });

  Future<void> openSubscriptions(WidgetTester tester, FakeSubscriptionApi api,
      FakeSubscriptionStore store, FakeRuntime runtime,
      {bool signedIn = false,
      int initialTab = 1,
      Size size = const Size(1400, 1000),
      AppUpdateService? updateService}) async {
    tester.view.resetPhysicalSize();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: nav,
        builder: updateService == null
            ? null
            : (_, child) => AppUpdateChecker(
                navigatorKey: nav, service: updateService, child: child!),
        home: VpnHomeScreen(
          profiles: signedIn ? loaded('Иное имя основной').profiles : [],
          primaryMetadata:
              const SubscriptionMetadata(title: 'Иное имя основной'),
          accountName: '',
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          authToken: signedIn ? 'fake-token' : null,
          authApi: FakeAuthApi(),
          accountProfile: signedIn
              ? const AuthProfile(
                  uuid: '11111111-2222-3333-4444-555555555555', name: 'Demo')
              : null,
          initialTab: initialTab,
          subscriptionApi: api,
          subscriptionStore: store,
          runtime: runtime,
        )));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'offline Free stays listed, retries and retains loaded profiles on failure',
      (tester) async {
    final api = FakeSubscriptionApi()..freeOffline = true;
    final runtime = FakeRuntime();
    await openSubscriptions(tester, api, FakeSubscriptionStore([]), runtime);
    expect(find.text('Бесплатная подписка'), findsOneWidget);
    expect(find.text('Нет доступных конфигураций'), findsOneWidget);
    expect(find.byTooltip('Удалить подписку'), findsNothing);
    expect(api.requested, [freeSubscriptionUrl]);
    api.freeOffline = false;
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(api.requested, [freeSubscriptionUrl, freeSubscriptionUrl]);
    expect(find.text('Нет доступных конфигураций'), findsNothing);
    expect(find.text('Сервис недоступен.'), findsNothing);
    api.freeOffline = true;
    await tester.pump(const Duration(hours: 1));
    await tester.pumpAndSettle();
    expect(api.requested, hasLength(3));
    expect(find.text('Нет доступных конфигураций'), findsNothing);
    expect(runtime.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'main label is fixed; existing external imports retain delete controls but Free has none',
      (tester) async {
    const first = 'https://example.test/one';
    const second = 'https://example.test/two';
    final api = FakeSubscriptionApi()..interval = '2';
    final runtime = FakeRuntime();
    await openSubscriptions(
        tester,
        api,
        FakeSubscriptionStore(
            [first, second, freeSubscriptionUrl, freeSubscriptionUrl]),
        runtime,
        signedIn: true);
    expect(
        api.requested, unorderedEquals([first, second, freeSubscriptionUrl]));
    expect(find.text('Основная подписка'), findsOneWidget);
    expect(find.text('Иное имя основной'), findsNothing);
    expect(find.text('Бесплатная подписка'), findsOneWidget);
    expect(find.byTooltip('Удалить подписку'), findsNWidgets(2));
    expect(
        api.requested.where((url) => url == freeSubscriptionUrl), hasLength(1));
    // Provider interval wins over the default one-hour refresh.
    await tester.pump(const Duration(hours: 1));
    await tester.pumpAndSettle();
    expect(
        api.requested.where((url) => url == freeSubscriptionUrl), hasLength(1));
    expect(runtime.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'connected configuration keeps full title width and accessible state',
      (tester) async {
    final title = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.child is PlatformEmojiText &&
        (widget.child as PlatformEmojiText).value == 'Имя от сервера');
    await openSubscriptions(
        tester, FakeSubscriptionApi(), FakeSubscriptionStore([]), FakeRuntime(),
        initialTab: 0, size: const Size(420, 900));
    expect(title, findsOneWidget);
    final disconnectedWidth = tester.getSize(title).width;
    await tester.pumpWidget(const SizedBox.shrink());

    final runningRuntime = ConnectedFakeRuntime();
    await openSubscriptions(tester, FakeSubscriptionApi(),
        FakeSubscriptionStore([]), runningRuntime,
        initialTab: 0, size: const Size(420, 900));
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(tester.getSize(title).width, disconnectedWidth);
    expect(tester.widget<Semantics>(title).properties.value, 'Подключён');
    expect(tester.widget<Semantics>(title).properties.selected, isTrue);
    expect(find.text('Подключён'), findsNothing);
    expect(find.text('Подключен'), findsWidgets);
    expect(runningRuntime.connectCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());

    // A native connection restored independently of its UI must not claim
    // that the selected profile is the actual running connection.
    final restored = FakeRuntime(phase: VpnRuntimePhase.running);
    await openSubscriptions(
        tester, FakeSubscriptionApi(), FakeSubscriptionStore([]), restored,
        initialTab: 0, size: const Size(420, 900));
    expect(find.text('Фоновое подключение'), findsOneWidget);
    expect(title, findsOneWidget);
    expect(
        tester.widget<Semantics>(title).properties.value, isNot('Подключен'));
    expect(restored.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('diagnostics accept only known codes and never retain raw credentials',
      () {
    const secret =
        'https://example.test/app?token=11111111-2222-3333-4444-555555555555 password: abc';
    final known = VpnDiagnostic.fromError(PlatformException(
        code: 'xray_config',
        message: secret,
        details: {'stage': 'xray_start', 'config': secret}));
    expect(known.code, 'xray_config');
    expect(known.stage, 'xray_start');
    expect(known.description, isNot(contains('example.test')));
    final unknown = VpnDiagnostic.fromError(PlatformException(
        code: secret, message: secret, details: {'stage': secret}));
    expect(unknown.code, 'unknown');
    expect(unknown.stage, 'runtime');
    expect(unknown.description, isNot(contains('password')));
    final mac = VpnDiagnostic.fromError(const VpnRuntimeException(
        'Xray exited during startup (code 23). Check the selected server profile.'));
    expect(mac.code, 'xray_exit');
    expect(mac.systemCode, 23);
  });

  for (final size in [
    const Size(360, 640),
    const Size(1400, 800),
    const Size(1400, 530)
  ]) {
    testWidgets(
        'fixed header, glow clearance and home-only update banner at $size',
        (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      addTearDown(tester.view.resetPadding);
      await openSubscriptions(
          tester,
          FakeSubscriptionApi(),
          FakeSubscriptionStore([]),
          FakeRuntime(phase: VpnRuntimePhase.running),
          initialTab: 0,
          size: size,
          updateService: HomeUpdateService());
      final header = find.byKey(const ValueKey('main-shell-header'));
      final power = find.byKey(const ValueKey('vpn-power-control'));
      final banner = find.byKey(const ValueKey('app-update-banner'));
      final headerRect = tester.getRect(header);
      expect(tester.getRect(power).top - headerRect.bottom,
          greaterThanOrEqualTo(40));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Позже'));
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);
      expect(
          tester.getRect(banner).top, greaterThanOrEqualTo(headerRect.bottom));
      expect(tester.getRect(power).top - tester.getRect(banner).bottom,
          greaterThanOrEqualTo(40));
      if (size.width < 820) {
        await tester.drag(
            find.byType(CustomScrollView).first, const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(tester.getRect(header), headerRect);
        await tester.drag(
            find.byType(CustomScrollView).first, const Offset(0, 400));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Подписки').first);
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(tester.getRect(header), headerRect);
      await tester.tap(find.text('Главная').first);
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);
      await tester.tap(find.byTooltip('Скрыть уведомление об обновлении'));
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(tester.getRect(header), headerRect);
      expect(tester.getRect(power).top - headerRect.bottom,
          greaterThanOrEqualTo(40));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final size in [const Size(420, 900), const Size(1400, 1000)]) {
    testWidgets(
        'failed start shows and copies private-safe diagnostics at $size',
        (tester) async {
      final runtime = FailingRuntime();
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await openSubscriptions(
          tester, FakeSubscriptionApi(), FakeSubscriptionStore([]), runtime,
          initialTab: 0, size: size);
      await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
      await tester.pumpAndSettle();
      expect(runtime.connectCalls, 1);
      expect(find.text('Подробнее'), findsOneWidget);
      expect(find.textContaining('ss://secret'), findsNothing);
      await tester.tap(find.text('Подробнее'));
      await tester.pumpAndSettle();
      expect(find.text('Диагностика подключения'), findsOneWidget);
      await tester.tap(find.text('Скопировать'));
      await tester.pumpAndSettle();
      expect(copied, contains('Этап: xray_start'));
      expect(copied, contains('Код: xray_config'));
      expect(copied, contains('Системный код: 23'));
      expect(copied, contains('VPN: starting'));
      expect(copied, contains('VPN: error'));
      expect('xray_start: xray_config:23'.allMatches(copied!).length, 1);
      expect(copied, isNot(contains('secret')));
      expect(runtime.connectCalls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  const firstUrl = 'https://example.test/one';
  const secondUrl = 'https://example.test/two';
  testWidgets(
      'guest Free login ignores faster external providers with matching IDs',
      (tester) async {
    final api = DelayedFreeApi()
      ..freeResponse = Completer<SubscriptionLoadResult>();
    final runtime = FakeRuntime();
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: SubscriptionScreen(
            themeMode: ThemeMode.light,
            onThemeModeChanged: (_) {},
            authStore: FakeAuthStore(),
            guestRuntime: runtime,
            guestSubscriptionApi: api,
            guestSubscriptionStore:
                FakeSubscriptionStore([firstUrl, secondUrl]))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Открыть бесплатную подписку без входа'));
    await tester.pumpAndSettle();
    expect(api.requested,
        unorderedEquals([firstUrl, secondUrl, freeSubscriptionUrl]));
    expect(find.text('Бесплатная подписка'), findsOneWidget);
    expect(find.text('Загружаем бесплатную подписку…'), findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (w) => w is PlatformEmojiText && w.value.startsWith('Profile for')),
        findsNothing);
    expect(
        tester
            .widget<IconButton>(find.ancestor(
                of: find.byIcon(Icons.power_settings_new_rounded),
                matching: find.byType(IconButton)))
            .onPressed,
        isNull);
    api.freeResponse!
        .complete(api.source('Free actual profile', freeSubscriptionUrl));
    api.freeResponse = null;
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.connectedProfiles.single.configuration['source'],
        freeSubscriptionUrl);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'explicit Free selection stays empty, does not connect another provider',
      (tester) async {
    final api = DelayedFreeApi()..emptyFree = true;
    final runtime = FakeRuntime();
    await openSubscriptions(
        tester, api, FakeSubscriptionStore([firstUrl, secondUrl]), runtime,
        signedIn: true);
    await tester.tap(find.text('Бесплатная подписка'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Главная'));
    await tester.pumpAndSettle();
    expect(find.text('Бесплатная подписка'), findsOneWidget);
    expect(find.text('В бесплатной подписке нет доступных конфигураций.'),
        findsOneWidget);
    expect(
        tester
            .widget<IconButton>(find.ancestor(
                of: find.byIcon(Icons.power_settings_new_rounded),
                matching: find.byType(IconButton)))
            .onPressed,
        isNull);
    expect(runtime.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'Free auto and manual refresh preserve explicitly selected external with same ID',
      (tester) async {
    final api = DelayedFreeApi();
    final runtime = FakeRuntime();
    await openSubscriptions(
        tester, api, FakeSubscriptionStore([firstUrl, secondUrl]), runtime,
        signedIn: true);
    await tester.tap(find.text(secondUrl).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Главная'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(hours: 1));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(api.requested.where((url) => url == freeSubscriptionUrl).length,
        greaterThan(1));
    expect(find.text(secondUrl), findsOneWidget);
    await tester.tap(find.byTooltip('Обновить подписки'));
    await tester.pumpAndSettle();
    expect(find.text(secondUrl), findsOneWidget);
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.connectedProfiles.single.configuration['source'], secondUrl);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'in-flight refresh preserves actual running Free config until disconnect',
      (tester) async {
    final api = DelayedFreeApi();
    final runtime = ConnectedFakeRuntime();
    await openSubscriptions(tester, api, FakeSubscriptionStore([]), runtime,
        initialTab: 0);
    expect(
        find.byWidgetPredicate(
            (w) => w is PlatformEmojiText && w.value == 'Free-1'),
        findsWidgets);
    api.freeResponse = Completer<SubscriptionLoadResult>();
    await tester.pump(const Duration(hours: 1));
    await tester.pumpAndSettle();
    expect(api.requested.where((u) => u == freeSubscriptionUrl), hasLength(2));
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.connectedProfiles.single.name, 'Free-1');
    api.freeResponse!
        .complete(api.source('Free refreshed', freeSubscriptionUrl));
    api.freeResponse = null;
    await tester.pumpAndSettle();
    expect(runtime.connectCalls, 1);
    expect(
        find.byWidgetPredicate(
            (w) => w is PlatformEmojiText && w.value == 'Free refreshed'),
        findsNothing);
    expect(
        find.byWidgetPredicate(
            (w) => w is PlatformEmojiText && w.value == 'Free-1'),
        findsWidgets);
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(
        find.byWidgetPredicate(
            (w) => w is PlatformEmojiText && w.value == 'Free refreshed'),
        findsWidgets);
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(runtime.connectedProfiles.last.name, 'Free refreshed');
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test(
      'macOS helper payload shows exit or signal, specific cause, and rejects raw values',
      () {
    final result = VpnDiagnostic.fromNativePayload({
      'code': 'xray_exit',
      'stage': 'xray_start',
      'cause': 'xray_config_outbound',
      'status': 23,
      'termination': 'exit',
      'raw': 'secret://user:password@example.test',
    });
    expect(result.summary, contains('outbounds'));
    expect(result.description, contains('Код: xray_exit:23'));
    expect(result.description, contains('Причина: xray_config_outbound'));
    expect(result.description, contains('Код выхода Xray: 23'));
    expect(result.description, isNot(contains('password')));
    final signal = VpnDiagnostic.fromNativePayload({
      'code': 'xray_exit',
      'stage': 'xray_start',
      'cause': 'xray_output_empty',
      'status': 9,
      'termination': 'signal',
    });
    expect(signal.description, contains('Сигнал завершения Xray: 9'));
    final rejected = VpnDiagnostic.fromNativePayload({
      'code': 'https://secret.test',
      'stage': 'password',
      'cause': 'privateKey',
      'status': 'fake-secret',
      'termination': 'Bearer secret',
    });
    expect(rejected.code, 'unknown');
    expect(rejected.stage, 'runtime');
    expect(rejected.causeCode, isNull);
    expect(rejected.systemCode, isNull);
    expect(rejected.termination, isNull);
    expect(rejected.description, isNot(contains('secret')));
  });
  testWidgets(
      'diagnostic logs start collapsed, expand, and copy full report even when collapsed',
      (tester) async {
    final runtime = FailingRuntime();
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await openSubscriptions(
        tester, FakeSubscriptionApi(), FakeSubscriptionStore([]), runtime,
        initialTab: 0, size: const Size(420, 900));
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Подробнее'));
    await tester.pumpAndSettle();
    expect(find.text('Развернуть'), findsOneWidget);
    String logText() => tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .last
        .data!;
    expect(logText().split('\n').length, 5);
    expect(logText(), isNot(contains('VPN: disconnected')));
    await tester.tap(find.text('Развернуть'));
    await tester.pumpAndSettle();
    expect(logText(), contains('VPN: disconnected'));
    expect(
        tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .last
            .style
            ?.fontFamily,
        'monospace');
    await tester.tap(find.text('Свернуть'));
    await tester.pumpAndSettle();
    expect(logText(), isNot(contains('VPN: disconnected')));
    await tester.tap(find.text('Скопировать'));
    await tester.pumpAndSettle();
    expect(copied, contains('VPN: disconnected'));
    expect(copied, contains('Подписка: Free'));
    expect(copied, contains('Клиент:'));
    expect(copied, isNot(contains('Сырые данные конфигурации')));
    expect(copied, isNot(contains('ss://secret')));
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final size in [const Size(420, 900), const Size(1400, 1000)]) {
    for (final signedIn in [false, true]) {
      testWidgets('navigation and profile at $size signedIn=$signedIn', (
        tester,
      ) async {
        final runtime = FakeRuntime();
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        addTearDown(tester.view.resetPadding);
        await openSubscriptions(
          tester,
          FakeSubscriptionApi(),
          FakeSubscriptionStore([]),
          runtime,
          signedIn: signedIn,
          initialTab: 0,
          size: size,
        );
        final header = find.byKey(const ValueKey('main-shell-header'));
        final profile = find.byTooltip('Профиль');
        final settings = find.text('Настройки').first;
        final rect = tester.getRect(header);
        expect(find.byType(BrandWordmark), findsOneWidget);
        expect(find.text('Главная').first, findsOneWidget);
        expect(find.text('Подписки').first, findsOneWidget);
        await tester.tap(profile);
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.person_rounded), findsWidgets);
        expect(tester.getRect(header), rect);
        await tester.tap(profile);
        await tester.pumpAndSettle();
        await tester.tap(settings);
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        final profileTile = find.widgetWithText(ListTile, 'Профиль');
        final appearance = find.text('Внешний вид');
        await tester.ensureVisible(profileTile);
        expect(
          tester.getTopLeft(profileTile).dy,
          lessThan(tester.getTopLeft(appearance).dy),
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsNothing);
        expect(find.byIcon(Icons.person_rounded), findsWidgets);
        await tester.tap(settings);
        await tester.pumpAndSettle();
        await tester.tap(profileTile);
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsNothing);
        expect(find.byIcon(Icons.person_rounded), findsWidgets);
        await tester.tap(find.text('Подписки').first);
        await tester.pumpAndSettle();
        expect(tester.getRect(header), rect);
        await tester.tap(settings);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(runtime.connectCalls, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets(
      'long grouped server list builds rows lazily and scrolls both ways',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final runtime = FakeRuntime();
    final profiles = List.generate(
        240,
        (i) => SubscriptionProfile(
              index: i,
              configuration: {
                'remarks': 'Server $i',
                'id': 'test-$i',
                'group': {'id': i ~/ 80, 'name': 'Group ${i ~/ 80}'},
              },
            ));
    await tester.pumpWidget(MaterialApp(
        home: VpnHomeScreen(
      profiles: profiles,
      accountName: '',
      authToken: 'fake-token',
      authApi: FakeAuthApi(),
      themeMode: ThemeMode.light,
      onThemeModeChanged: (_) {},
      runtime: runtime,
      subscriptionApi: FakeSubscriptionApi(),
      subscriptionStore: FakeSubscriptionStore([]),
    )));
    await tester.pumpAndSettle();
    final scroll = find.byType(CustomScrollView).first;
    final last = find.byWidgetPredicate(
        (w) => w is PlatformEmojiText && w.value == 'Server 239');
    expect(last, findsNothing);
    await tester.ensureVisible(find.byTooltip('Добавить в избранное').first);
    await tester.tap(find.byTooltip('Добавить в избранное').first);
    await tester.pumpAndSettle();
    await tester.drag(scroll, const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.text('Избранное'), findsOneWidget);
    await tester.scrollUntilVisible(last, 1100,
        scrollable:
            find.descendant(of: scroll, matching: find.byType(Scrollable)),
        maxScrolls: 100);
    expect(last, findsOneWidget);
    await tester.scrollUntilVisible(find.text('Group 0'), -1100,
        scrollable:
            find.descendant(of: scroll, matching: find.byType(Scrollable)),
        maxScrolls: 100);
    expect(find.text('Group 0'), findsOneWidget);
    expect(runtime.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('settings disabled during a transition', (tester) async {
    final runtime = ConnectedFakeRuntime();
    await openSubscriptions(
      tester,
      FakeSubscriptionApi(),
      FakeSubscriptionStore([]),
      runtime,
      initialTab: 0,
      size: const Size(420, 900),
    );
    runtime._snapshot = const VpnRuntimeSnapshot(
      phase: VpnRuntimePhase.starting,
    );
    runtime.events.add(runtime._snapshot);
    await tester.pump();
    final item = find.text('Настройки').first;
    await tester.tap(item);
    await tester.pump();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(runtime.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
