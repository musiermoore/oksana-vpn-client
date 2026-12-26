import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/screens/vpn_home_screen.dart';
import 'package:oksana_vpn_desktop/services/server_menu.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart'
    show freeSubscriptionUrl;
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'package:oksana_vpn_desktop/widgets/platform_emoji.dart';

import 'free_subscription_test.dart'
    show
        FakeAuthApi,
        FakeRuntime,
        FakeSubscriptionApi,
        FakeSubscriptionStore,
        DelayedFreeApi,
        loaded;

class MemoryStore extends ServerMenuStore {
  final values = <String, String>{};
  Completer<void>? gate;
  @override
  Future<String?> read(String key) async {
    await gate?.future;
    return values[key];
  }

  @override
  Future<void> write(String key, String data) async {
    await Future<void>.value();
    values[key] = data;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _WithFavorite extends FakeSubscriptionStore {
  _WithFavorite(super.urls);
  @override
  Future<Map<String, Set<String>>> readFavoriteProfiles() async => {
        mainKey: {sweden.favoriteKey}
      };
}

SubscriptionProfile item(String name, int index,
        {String? id,
        String group = 'Countries',
        int groupId = 1,
        bool expanded = true,
        String? description}) =>
    SubscriptionProfile(index: index, configuration: {
      if (id != null) 'uuid': id,
      'remarks': name,
      if (description != null) 'description': description,
      'group': {'name': group, 'id': groupId, 'defaultExpanded': expanded},
    });

final sweden = item('Швеция', 2, id: 'unique-secret');
final spain = item('Испания', 1, id: 'other');
const external = 'external:https://example.invalid/private-source';
const mainKey = 'oksana';

Finder label(String value) =>
    find.byWidgetPredicate((w) => w is PlatformEmojiText && w.value == value);
Finder line(String value) =>
    find.ancestor(of: label(value).last, matching: find.byType(Row)).first;

Future<FakeRuntime> home(WidgetTester tester, MemoryStore storage,
    List<SubscriptionProfile> profiles,
    {TargetPlatform? platform,
    double width = 1280,
    double scale = 1,
    bool guest = false,
    bool favorite = false,
    FakeSubscriptionApi? api,
    List<String> urls = const [],
    FakeRuntime? runtime}) async {
  tester.view.physicalSize = Size(width, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fake = runtime ?? FakeRuntime();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
          platform: platform ??
              (width < 600 ? TargetPlatform.android : TargetPlatform.windows),
          materialTapTargetSize: width < 600
              ? MaterialTapTargetSize.padded
              : MaterialTapTargetSize.shrinkWrap),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: VpnHomeScreen(
        profiles: profiles,
        authToken: guest ? null : 'token',
        forceFreeOnEntry: guest,
        authApi: FakeAuthApi(),
        accountName: '',
        themeMode: ThemeMode.light,
        onThemeModeChanged: (_) {},
        runtime: fake,
        menuStore: storage,
        subscriptionApi: api ?? FakeSubscriptionApi(),
        subscriptionStore:
            favorite ? _WithFavorite(urls) : FakeSubscriptionStore(urls),
      )));
  await tester.pumpAndSettle();
  return fake;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test(
      'opaque, scoped choices survive reordering, loss, collisions and removal',
      () async {
    final store = MemoryStore();
    final menu = ServerMenu('secret-token', store);
    await menu.restore();
    menu.select(mainKey, sweden);
    menu.toggleGroup(mainKey, sweden);
    menu.toggleFavorites(mainKey);
    menu.select(external, spain);
    await pumpEventQueue();
    final raw = store.values.toString();
    for (final secret in [
      'secret-token',
      'private-source',
      'unique-secret',
      'Швеция',
      'Countries',
      'https://'
    ]) {
      expect(raw, isNot(contains(secret)));
    }
    final next = ServerMenu('secret-token', store);
    await next.restore();
    final renamed = item('New', 7, id: 'unique-secret', group: 'Renamed');
    expect(next.resolve(mainKey, [renamed, spain]), same(renamed));
    expect(next.resolve(mainKey, [renamed, sweden]), isNull);
    expect(next.resolve(mainKey, [spain]), isNull);
    expect(next.resolve(mainKey, []), isNull);
    expect(next.expanded(mainKey, renamed), isFalse);
    expect(next.expanded(external, renamed), isTrue);
    expect(next.favorites(mainKey), isFalse);
    expect(next.favorites(external), isTrue);
    expect(next.preferredSource([mainKey, external]), external);
    expect(next.preferredSource([mainKey]), isNull);
    for (final owner in [null, 'other']) {
      final different = ServerMenu(owner, store);
      await different.restore();
      expect(different.resolve(mainKey, [sweden]), isNull);
      expect(different.expanded(mainKey, sweden), isTrue);
    }
    next.remove(external);
    await pumpEventQueue();
    final last = ServerMenu('secret-token', store);
    await last.restore();
    expect(last.resolve(external, [spain]), isNull);
    expect(last.resolve(mainKey, [sweden]), sweden);
    await last.clear();
    expect(store.values, isEmpty);
  });
  test(
      'no index fallback, defaults, corrupted or old records and delayed edits',
      () async {
    final store = MemoryStore();
    final initial = ServerMenu('token', store);
    await initial.restore();
    final old = item('Long   Name', 0, expanded: false);
    expect(initial.expanded(mainKey, old), isFalse);
    initial.toggleGroup(mainKey, old);
    initial.select(mainKey, old);
    await pumpEventQueue();
    final reordered = item(' long name ', 8);
    final next = ServerMenu('token', store);
    store.gate = Completer();
    final reading = next.restore();
    next.toggleGroup(mainKey, reordered);
    next.select(mainKey, sweden);
    next.select(mainKey, spain);
    next.toggleFavorites(mainKey);
    store.gate!.complete();
    await reading;
    await pumpEventQueue();
    expect(initial.resolve(mainKey, [spain, reordered]), reordered);
    expect(initial.resolve(mainKey, [old, reordered]), isNull);
    expect(
        initial.resolve(mainKey, [item('Long Name', 0, groupId: 2)]), isNull);
    final latest = ServerMenu('token', store);
    await latest.restore();
    expect(latest.resolve(mainKey, [sweden, spain]), spain);
    expect(latest.expanded(mainKey, reordered), isFalse);
    expect(latest.favorites(mainKey), isFalse);
    for (final raw in [
      '{',
      '',
      jsonEncode({'version': 0, 'sources': {}}),
      '{"version":1,"sources":{"bad":42}}'
    ]) {
      store.values[store.values.keys.single] = raw;
      final damaged = ServerMenu('token', store);
      await damaged.restore();
      expect(damaged.resolve(mainKey, [sweden]), isNull);
    }
  });
  for (final width in [900.0, 1280.0, 420.0, 390.0]) {
    testWidgets('row pitch and independent actions at $width', (tester) async {
      final profiles = [
        spain,
        sweden,
        item('Poland', 3),
        item('Long title ' * 16, 4, description: 'Many words ' * 12)
      ];
      final runtime = await home(tester, MemoryStore(), profiles,
          width: width, platform: width == 900 ? TargetPlatform.macOS : null);
      final y = [
        for (final name in ['Испания', 'Швеция', 'Poland'])
          tester.getCenter(label(name).last).dy
      ];
      for (var i = 1; i < y.length; i++) {
        expect(y[i] - y[i - 1],
            width < 600 ? inInclusiveRange(48, 49) : inInclusiveRange(29, 31));
      }
      final buttons = find.descendant(
          of: line('Швеция'), matching: find.byType(IconButton));
      expect(buttons, findsNWidgets(2));
      final ping = tester.getRect(buttons.first);
      final star = tester.getRect(buttons.last);
      expect(ping.overlaps(star), isFalse);
      expect(ping.width, greaterThanOrEqualTo(width < 600 ? 48 : 34));
      expect(ping.height, greaterThanOrEqualTo(width < 600 ? 48 : 26));
      await tester.ensureVisible(buttons.first);
      await tester.tap(buttons.first);
      await tester.pumpAndSettle();
      expect(find.descendant(of: line('Швеция'), matching: find.text('—')),
          findsOneWidget);
      await tester.tap(buttons.last);
      await tester.pumpAndSettle();
      expect(label('Швеция'), findsNWidgets(2));
      expect(runtime.connectCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets(
      'scaled description grows, saved choice survives a cold UI and collapsed groups',
      (tester) async {
    final store = MemoryStore();
    final auto = item('Wi-Fi', 0, group: 'Авто', groupId: 2);
    final bypass = item('Long title ' * 10, 3,
        group: 'Обход', groupId: 3, description: 'Long description ' * 12);
    final runtime = await home(tester, store, [auto, spain, sweden, bypass],
        width: 920, scale: 1.65);
    expect(tester.getSize(line(bypass.name)).height, greaterThan(60));
    for (final target in [
      label('Швеция').last,
      find.text('Авто'),
      find.text('Обход'),
      find.text('Countries')
    ]) {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    expect(runtime.connectCalls, 1);
    final renamed = item('Швеция', 7, id: 'unique-secret', group: 'Страны');
    final fresh = await home(tester, store, [
      auto,
      renamed,
      item(spain.name, 8, id: 'other', group: renamed.groupName),
      bypass
    ]);
    expect(label('Wi-Fi'), findsNothing);
    expect(label(bypass.name), findsNothing);
    expect(label('Испания'), findsNothing);
    expect(label('Швеция'), findsOneWidget);
    await tester.tap(find.text('Страны'));
    await tester.pumpAndSettle();
    expect(label('Швеция'), findsNWidgets(2));
    expect(fresh.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'Android cold launch preserves server, groups and favorites without connecting',
      (tester) async {
    final store = MemoryStore();
    final saved = ServerMenu('token', store);
    await saved.restore();
    saved.select(mainKey, sweden);
    saved.toggleGroup(mainKey, sweden);
    saved.toggleFavorites(mainKey);
    await tester.pump();
    final first =
        await home(tester, store, [spain, sweden], width: 390, favorite: true);
    expect(label(sweden.name), findsOneWidget);
    expect(label(spain.name), findsNothing);
    final again =
        await home(tester, store, [sweden, spain], width: 390, favorite: true);
    expect(label(sweden.name), findsOneWidget);
    expect(label(spain.name), findsNothing);
    await tester.ensureVisible(find.text('Countries'));
    await tester.tap(find.text('Countries'));
    await tester.pumpAndSettle();
    expect(label(sweden.name), findsNWidgets(2));
    expect(first.connectCalls + again.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'favorites collapse, deleted profile fallback and recovery without an extra connect',
      (tester) async {
    final store = MemoryStore();
    final seed = ServerMenu('token', store);
    await seed.restore();
    seed.select(mainKey, sweden);
    await tester.pump();
    final runtime = await home(tester, store, [spain, sweden], favorite: true);
    expect(label(sweden.name), findsNWidgets(3));
    await tester.tap(find.text('Избранное'));
    await tester.pumpAndSettle();
    expect(label(sweden.name), findsNWidgets(2));
    final missing = await home(tester, store, [spain]);
    expect(label(spain.name), findsNWidgets(2));
    final fresh = await home(tester, store, [spain, sweden], favorite: true);
    expect(label(sweden.name), findsNWidgets(2));
    await tester.tap(find.text('Избранное'));
    await tester.pumpAndSettle();
    expect(label(sweden.name), findsNWidgets(3));
    expect(
        [runtime, missing, fresh].map((r) => r.connectCalls), everyElement(0));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'pending external source waits for its own data, absent source falls back safely',
      (tester) async {
    final store = MemoryStore();
    final seed = ServerMenu('token', store);
    await seed.restore();
    seed.select(external, sweden);
    await tester.pump();
    final missing = await home(tester, store, [spain, sweden]);
    expect(label(spain.name), findsNWidgets(2));
    final api = DelayedFreeApi()..freeResponse = Completer();
    final source = 'external:$freeSubscriptionUrl';
    seed.select(source);
    await tester.pump();
    final pending = await home(tester, store, [spain, sweden], api: api);
    expect(label(spain.name), findsNothing);
    api.freeResponse!.complete(loaded('Test Free'));
    await tester.pumpAndSettle();
    expect(label('Test Free'), findsNWidgets(2));
    expect(pending.connectCalls + missing.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('pending menu and late provider cannot replace a manual choice',
      (tester) async {
    final store = MemoryStore();
    final seed = ServerMenu('token', store);
    await seed.restore();
    seed.select(external, sweden);
    await tester.pump();
    store.gate = Completer();
    final api = DelayedFreeApi()..freeResponse = Completer();
    final runtime = await home(tester, store, [spain, sweden],
        api: api, urls: [external.substring(9)]);
    await tester.tap(label('Швеция').last);
    await tester.pumpAndSettle();
    store.gate!.complete();
    api.freeResponse!.complete(loaded('Free'));
    await tester.pumpAndSettle();
    expect(label('Швеция'), findsNWidgets(2));
    expect(runtime.connectCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'registered provider, explicit Free guest and unidentified running session',
      (tester) async {
    final store = MemoryStore();
    for (final token in ['token', null]) {
      final seed = ServerMenu(token, store);
      await seed.restore();
      seed.select(external);
      await tester.pump();
    }
    final url = external.substring(9);
    final restored = await home(tester, store, [sweden], urls: [url]);
    expect(label(url), findsNWidgets(2));
    expect(restored.connectCalls, 0);
    final guest = await home(tester, store, [], guest: true, urls: [url]);
    expect(label('Имя от сервера'), findsNWidgets(2));
    expect(guest.connectCalls, 0);
    final running = FakeRuntime(phase: VpnRuntimePhase.running);
    await home(tester, store, [sweden], runtime: running, urls: [url]);
    expect(find.text('Фоновое подключение'), findsWidgets);
    expect(running.connectCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
