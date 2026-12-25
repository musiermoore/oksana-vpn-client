import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/connection_policy.dart';
import 'package:oksana_vpn_desktop/models/local_socks_auth_settings.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/app_settings_store.dart';
import 'package:oksana_vpn_desktop/services/app_update_service.dart';
import 'package:oksana_vpn_desktop/services/connection_recovery_scheduler.dart';
import 'package:oksana_vpn_desktop/services/current_connection_checker.dart';
import 'package:oksana_vpn_desktop/services/fastest_profile_selector.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/services/subscription_fallback.dart';
import 'package:oksana_vpn_desktop/services/subscription_store.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

SubscriptionProfile profile(String name, int index) =>
    SubscriptionProfile(index: index, configuration: {
      'remarks': name,
      'id': name,
      'outbounds': [
        {'protocol': 'freedom'}
      ]
    });

class FakeSources extends SubscriptionStore {
  @override
  Future<List<String>> readExternalSubscriptions() async =>
      [freeSubscriptionUrl, 'https://other.example.test/sub'];
  @override
  Future<Map<String, Set<String>>> readFavoriteProfiles() async => {};
}

class FakeApi extends SubscriptionApi {
  final calls = <String>[];
  final errors = <String, SubscriptionApiException>{};
  @override
  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    calls.add(input);
    if (errors[input] != null) throw errors[input]!;
    return SubscriptionLoadResult(
        profiles: input == freeSubscriptionUrl
            ? [
                profile('Free slow', 1),
                profile('Free fast', 2),
                profile('Free unavailable', 3)
              ]
            : [profile('Other source', 1)],
        metadata: const SubscriptionMetadata());
  }
}

class FakeRuntime implements VpnRuntime, VpnConnectivityProbe {
  final events = StreamController<VpnRuntimeSnapshot>.broadcast();
  VpnRuntimeSnapshot _state =
      const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected);
  final connected = <String>[];
  final probed = <String>[];
  int disconnects = 0;
  @override
  VpnRuntimeSnapshot get snapshot => _state;
  @override
  Stream<VpnRuntimeSnapshot> get changes => events.stream;
  @override
  bool supports(VpnMode mode) => true;
  void emit(VpnRuntimeSnapshot value) {
    _state = value;
    events.add(value);
  }

  @override
  Future<int> probeConnectivity(SubscriptionProfile profile, Uri target) async {
    probed.add(profile.name);
    return switch (profile.name) {
      'Free fast' => 10,
      'Free slow' => 90,
      'Other source' => 1,
      _ => -1
    };
  }

  @override
  Future<void> connect(SubscriptionProfile profile, VpnMode mode,
      {VpnRoutingSettings routingSettings = const VpnRoutingSettings(),
      GlobalDnsSettings globalDnsSettings = const GlobalDnsSettings(),
      LocalSocksAuthSettings localSocksAuthSettings =
          const LocalSocksAuthSettings()}) async {
    connected.add(profile.name);
    emit(const VpnRuntimeSnapshot(phase: VpnRuntimePhase.starting));
    emit(const VpnRuntimeSnapshot(phase: VpnRuntimePhase.running));
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
    emit(const VpnRuntimeSnapshot(phase: VpnRuntimePhase.disconnected));
  }

  void lose({bool deliberate = false}) => emit(VpnRuntimeSnapshot(
      phase: VpnRuntimePhase.disconnected, userInitiated: deliberate));
  @override
  void dispose() {
    unawaited(events.close());
  }
}

class FakeChecker extends CurrentConnectionChecker {
  int inspections = 0;
  @override
  Future<CurrentConnectionResult?> inspect(VpnMode mode,
      SubscriptionProfile? profile, VpnRuntimeSnapshot state) async {
    inspections++;
    return const CurrentConnectionResult('203.0.113.8', 'Test country', 'US');
  }

  @override
  Future<bool?> checkConnectivity(VpnMode mode, SubscriptionProfile? profile,
          VpnRuntimeSnapshot state, Uri target) async =>
      true;
}

void main() {
  FlutterSecureStorage.setMockInitialValues({});
  test(
      'connection automation defaults off and fastest filters unsuccessful probes',
      () async {
    final defaults = ConnectionPolicy.decode(null);
    expect(defaults.fastest, false);
    expect(defaults.reconnect, false);
    expect(defaults.failover, false);
    final candidates = [
      profile('slow', 1),
      profile('bad', 2),
      profile('fast', 3)
    ];
    final ranked = await const FastestProfileSelector().workingProfiles(
        candidates: candidates,
        probe: (p) async => p.name == 'bad'
            ? -1
            : p.name == 'slow'
                ? 50
                : 5,
        isCurrent: () => true);
    expect(ranked.map((p) => p.name), ['fast', 'slow']);
  });
  test(
      'fallback is explicit, never copies primary query and does not retry denial',
      () async {
    const primary = 'https://primary.example.test/sub?token=test-token';
    const fallback = 'https://backup.example.test/other?own=backup-token';
    final api = FakeApi();
    final loader = SubscriptionFallbackLoader(api);
    api.errors[primary] =
        const SubscriptionApiException('temporary', retryable: true);
    final result = await loader.external(primary, fallback);
    expect(result.usedFallback, true);
    expect(api.calls, [primary, fallback]);
    api.calls.clear();
    api.errors[primary] =
        const SubscriptionApiException('denied', accessDenied: true);
    await expectLater(loader.external(primary, fallback),
        throwsA(isA<SubscriptionApiException>()));
    expect(api.calls, [primary]);
    api.calls.clear();
    api.errors[primary] =
        const SubscriptionApiException('temporary', retryable: true);
    api.errors[fallback] =
        const SubscriptionApiException('backup denied', accessDenied: true);
    await expectLater(
        loader.external(primary, fallback),
        throwsA(isA<SubscriptionApiException>()
            .having((e) => e.retryable, 'primary retryable', true)));
    expect(
        SubscriptionFallbackLoader.trustedManagedEndpoint(
            'https://oksana1984.ru.attacker.test/x'),
        isNull);
  });
  test(
      'current connection checker accepts only bounded valid IP and explicit loopback HTTP port',
      () {
    expect(
        CurrentConnectionChecker.parseResult(
                '{"success":true,"ip":"203.0.113.8","country":"Test","country_code":"US"}')
            ?.countryCode,
        'US');
    expect(
        CurrentConnectionChecker.parseResult(
            '{"success":true,"ip":"localhost"}'),
        isNull);
    final p = SubscriptionProfile(index: 0, configuration: {
      'inbounds': [
        {'protocol': 'socks', 'listen': '127.0.0.1', 'port': 10808},
        {'protocol': 'http', 'listen': '127.0.0.1', 'port': 10809}
      ]
    });
    expect(
        CurrentConnectionChecker.activeHttpProxyPort(
            p,
            const VpnRuntimeSnapshot(
                phase: VpnRuntimePhase.running, localProxyPorts: [10808])),
        isNull);
    expect(
        CurrentConnectionChecker.activeHttpProxyPort(
            p,
            const VpnRuntimeSnapshot(
                phase: VpnRuntimePhase.running, localProxyPorts: [10809])),
        10809);
  });
  testWidgets(
      'opt-in via Settings, real HTTP probe selection/failover and deliberate disconnect cancellation',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final runtime = FakeRuntime();
    final checker = FakeChecker();
    await tester.pumpWidget(MaterialApp(
        home: VpnHomeScreen(
            profiles: [],
            accountName: '',
            themeMode: ThemeMode.light,
            onThemeModeChanged: (_) {},
            runtime: runtime,
            subscriptionApi: FakeApi(),
            subscriptionStore: FakeSources(),
            connectionChecker: checker)));
    await tester.pumpAndSettle();
    final power = find.byIcon(Icons.power_settings_new_rounded);
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(runtime.connected, ['Free slow']);
    expect(AppUpdateService.instance.installAllowed?.call(), isFalse);
    expect(AppUpdateService.instance.downloadAllowed?.call(), isTrue);
    expect(AppUpdateService.instance.connectedForUpdate, isTrue);
    expect(runtime.probed, isEmpty);
    runtime.lose();
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(runtime.connected, ['Free slow']);
    await tester.tap(find.text('Настройки').first);
    await tester.pumpAndSettle();
    for (final name in [
      'Самый быстрый сервер',
      'Автопереподключение',
      'Резервный сервер'
    ]) {
      final label = find.text(name);
      await tester.scrollUntilVisible(label, 200,
          scrollable: find
              .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable))
              .first);
      expect(
          tester
              .widget<SwitchListTile>(find.ancestor(
                  of: label, matching: find.byType(SwitchListTile)))
              .value,
          isFalse);
      await tester.tap(label);
      await tester.pumpAndSettle();
    }
    expect(
        (await const AppSettingsStore().readConnectionPolicy()).failover, true);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(runtime.connected.last, 'Free fast');
    expect(runtime.probed,
        containsAll(['Free slow', 'Free fast', 'Free unavailable']));
    expect(runtime.probed, isNot(contains('Other source')));
    await tester.tap(find.text('Проверить IP и соединение'));
    await tester.pumpAndSettle();
    expect(checker.inspections, 0);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(checker.inspections, 0);
    await tester.tap(find.text('Проверить IP и соединение'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Проверить'));
    await tester.pumpAndSettle();
    expect(checker.inspections, 1);
    expect(find.text('IP: 203.0.113.8'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    runtime.lose();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(runtime.connected.last, 'Free slow');
    expect(runtime.probed, isNot(contains('Other source')));
    final count = runtime.connected.length;
    runtime.lose(deliberate: true);
    await tester.pump();
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(runtime.connected.length, count);
    expect(AppUpdateService.instance.installAllowed?.call(), isTrue);
    expect(AppUpdateService.instance.downloadAllowed?.call(), isTrue);
    expect(AppUpdateService.instance.connectedForUpdate, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('recovery timer is cancellable and bounded', (tester) async {
    final scheduler =
        ConnectionRecoveryScheduler(delays: [const Duration(seconds: 1)]);
    var calls = 0;
    scheduler.arm();
    scheduler.schedule(() async {
      calls++;
    });
    scheduler.disarm();
    await tester.pump(const Duration(seconds: 2));
    expect(calls, 0);
    scheduler.arm();
    scheduler.schedule(() async {
      calls++;
    });
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 1);
    expect(scheduler.exhausted, true);
    expect(scheduler.schedule(() async {
      calls++;
    }), false);
  });
}
