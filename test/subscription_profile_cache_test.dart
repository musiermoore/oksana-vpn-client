import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_metadata.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/services/subscription_profile_cache.dart';

class FakeCacheStorage implements SubscriptionCacheStorage {
  String? value;
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<String?> read() async {
    if (failRead) throw StateError('unavailable');
    return value;
  }

  @override
  Future<void> write(String value) async {
    if (failWrite) throw StateError('unavailable');
    this.value = value;
  }

  @override
  Future<void> delete() async {
    if (failWrite) throw StateError('unavailable');
    value = null;
  }
}

SubscriptionLoadResult validResult(String label,
        {SubscriptionMetadata? metadata, String? padding}) =>
    SubscriptionLoadResult(
      profiles: [
        SubscriptionProfile(
          configuration: {
            'remarks': label,
            'outbounds': [
              {'protocol': 'freedom', 'settings': <String, Object?>{}},
            ],
            if (padding != null) 'padding': padding,
          },
          index: 1,
        ),
      ],
      metadata: metadata ?? const SubscriptionMetadata(title: 'Example'),
    );

void main() {
  late FakeCacheStorage storage;
  late DateTime clock;
  late SubscriptionProfileCache cache;
  final main = SubscriptionProfileCache.mainKey('example-account-token')!;
  final otherMain =
      SubscriptionProfileCache.mainKey('different-account-token')!;
  final free = SubscriptionProfileCache.externalKey(freeSubscriptionUrl)!;
  final external = SubscriptionProfileCache.externalKey(
      'https://example.test/config?token=test-only')!;
  final otherExternal = SubscriptionProfileCache.externalKey(
      'https://example.test/config?token=other-test-only')!;

  setUp(() {
    storage = FakeCacheStorage();
    clock = DateTime.utc(2026, 12, 23);
    cache = SubscriptionProfileCache(storage: storage, clock: () => clock);
  });

  test('restores profiles and metadata from durable storage in a fresh cache',
      () async {
    final metadata = SubscriptionMetadata(
      title: 'Cached subscription',
      updateInterval: '2',
      webPageUrl: 'https://example.test/info',
      announceUrl: 'https://example.test/announcement',
      telegramUrl: 'https://example.test/bot',
      uploadBytes: 15,
      downloadBytes: 20,
      totalBytes: 100,
      expiresAt:
          clock.add(const Duration(days: 3)).millisecondsSinceEpoch ~/ 1000,
      supportUrl: 'https://example.test/support',
      devicesLimit: 5,
      devicesUsed: 2,
    );
    await cache.save(main, validResult('Main example', metadata: metadata));
    final restored =
        await SubscriptionProfileCache(storage: storage, clock: () => clock)
            .read(main);
    expect(restored?.profiles.single.name, 'Main example');
    expect(restored?.metadata.title, metadata.title);
    expect(restored?.metadata.refreshInterval, const Duration(hours: 2));
    expect(restored?.metadata.webPageUrl, metadata.webPageUrl);
    expect(restored?.metadata.announceUrl, metadata.announceUrl);
    expect(restored?.metadata.telegramUrl, metadata.telegramUrl);
    expect(restored?.metadata.uploadBytes, metadata.uploadBytes);
    expect(restored?.metadata.downloadBytes, metadata.downloadBytes);
    expect(restored?.metadata.totalBytes, metadata.totalBytes);
    expect(restored?.metadata.expiresAt, metadata.expiresAt);
    expect(restored?.metadata.supportUrl, metadata.supportUrl);
    expect(restored?.metadata.devicesLimit, metadata.devicesLimit);
    expect(restored?.metadata.devicesUsed, metadata.devicesUsed);
    restored!.profiles.single.configuration['remarks'] = 'Mutated in memory';
    expect((await cache.read(main))?.profiles.single.name, 'Main example');
  });

  test('separates Main accounts, external credentials and canonical Free',
      () async {
    await Future.wait([
      cache.save(main, validResult('Main')),
      cache.save(otherMain, validResult('Other account')),
      cache.save(free, validResult('Free')),
      cache.save(external, validResult('External')),
      cache.save(otherExternal, validResult('Other external')),
    ]);
    expect((await cache.read(main))?.profiles.single.name, 'Main');
    expect(
        (await cache.read(otherMain))?.profiles.single.name, 'Other account');
    expect((await cache.read(external))?.profiles.single.name, 'External');
    expect((await cache.read(otherExternal))?.profiles.single.name,
        'Other external');
    expect(SubscriptionProfileCache.externalKey('$freeSubscriptionUrl/'), free);
    expect((await cache.read(free))?.profiles.single.name, 'Free');
    expect(SubscriptionProfileCache.externalKey('http://example.test'), isNull);
    expect(
        SubscriptionProfileCache.externalKey('https://name:test@example.test'),
        isNull);
    expect(SubscriptionProfileCache.mainKey(''), isNull);
    expect(await cache.read('invalid-source'), isNull);
  });

  test(
      'never overwrites a useful snapshot with empty, invalid or expired results',
      () async {
    await cache.save(free, validResult('Working'));
    await cache.save(
        free,
        const SubscriptionLoadResult(
            profiles: [], metadata: SubscriptionMetadata()));
    await cache.save(
        free,
        SubscriptionLoadResult(
          profiles: [
            SubscriptionProfile(configuration: {'outbounds': []}, index: 1)
          ],
          metadata: const SubscriptionMetadata(),
        ));
    await cache.save(
        free,
        validResult('Expired',
            metadata: SubscriptionMetadata(
                expiresAt: clock.millisecondsSinceEpoch ~/ 1000)));
    expect((await cache.read(free))?.profiles.single.name, 'Working');
  });

  test('evicts expired metadata, aged snapshots and future timestamps',
      () async {
    await cache.save(
        free,
        validResult('Free',
            metadata: SubscriptionMetadata(
                expiresAt: clock
                        .add(const Duration(hours: 1))
                        .millisecondsSinceEpoch ~/
                    1000)));
    await cache.save(main, validResult('Main'));
    clock = clock.add(const Duration(hours: 1));
    expect(await cache.read(free), isNull);
    expect(await cache.read(main), isNotNull);
    clock = clock.add(const Duration(days: 7));
    expect(await cache.read(main), isNull);
    expect(storage.value, isNull);
    await cache.save(free, validResult('Future'));
    clock = clock.subtract(const Duration(minutes: 1));
    expect(await cache.read(free), isNull);
  });

  test('logout, external removal and retained-source pruning are independent',
      () async {
    await Future.wait([
      cache.save(main, validResult('Main')),
      cache.save(otherMain, validResult('Other account')),
      cache.save(free, validResult('Free')),
      cache.save(external, validResult('External')),
      cache.save(otherExternal, validResult('Other external')),
    ]);
    await cache.clearMain();
    expect(await cache.read(main), isNull);
    expect(await cache.read(otherMain), isNull);
    expect(await cache.read(free), isNotNull);
    expect(await cache.read(external), isNotNull);
    await cache.retainExternal(['https://example.test/config?token=test-only']);
    expect(await cache.read(otherExternal), isNull);
    expect(await cache.read(free), isNotNull);
    await cache.evict(external);
    expect(await cache.read(external), isNull);
    expect(await cache.read(free), isNotNull);
  });

  test('bounds individual UTF8 entries, aggregate bytes and number of sources',
      () async {
    await cache.save(main, validResult('Old good'));
    await cache.save(main,
        validResult('Too large', padding: List.filled(50000, '界').join()));
    expect((await cache.read(main))?.profiles.single.name, 'Old good');
    final padding = List.filled(24000, '界').join();
    for (var i = 0; i < 15; i++) {
      clock = clock.add(const Duration(seconds: 1));
      await cache.save(
          SubscriptionProfileCache.externalKey('https://example.test/$i'),
          validResult('Large $i', padding: padding));
    }
    expect(utf8.encode(storage.value!).length,
        lessThanOrEqualTo(SubscriptionProfileCache.maxTotalBytes));
    expect((jsonDecode(storage.value!)['entries'] as Map).length,
        lessThanOrEqualTo(SubscriptionProfileCache.maxEntries));
    expect(
        (await cache.read(SubscriptionProfileCache.externalKey(
                'https://example.test/14')))
            ?.profiles
            .single
            .name,
        'Large 14');
    expect(
        await cache.read(
            SubscriptionProfileCache.externalKey('https://example.test/0')),
        isNull);
    for (var i = 0; i < 20; i++) {
      clock = clock.add(const Duration(seconds: 1));
      await cache.save(
          SubscriptionProfileCache.externalKey('https://example.test/small-$i'),
          validResult('Small $i'));
    }
    expect((jsonDecode(storage.value!)['entries'] as Map).length,
        SubscriptionProfileCache.maxEntries);
  });

  test('drops corrupt data and validates cached profile and metadata shape',
      () async {
    storage.value = 'not-json';
    expect(await cache.read(free), isNull);
    expect(storage.value, isNull);
    await cache.save(main, validResult('Valid'));
    await cache.save(free, validResult('Invalid'));
    final decoded = jsonDecode(storage.value!) as Map;
    decoded['entries'][free]['result']['metadata']['uploadBytes'] = 'invalid';
    storage.value = jsonEncode(decoded);
    expect(await cache.read(free), isNull);
    expect((await cache.read(main))?.profiles.single.name, 'Valid');
    expect((jsonDecode(storage.value!)['entries'] as Map).containsKey(free),
        isFalse);
  });

  test(
      'handles unavailable secure storage and does not claim eviction succeeded',
      () async {
    storage.failWrite = true;
    await cache.save(main, validResult('A'));
    expect(await cache.read(main), isNull);
    storage.failWrite = false;
    await cache.save(main, validResult('B'));
    storage.failWrite = true;
    await expectLater(cache.evict(main), throwsStateError);
    storage.failWrite = false;
    storage.failRead = true;
    expect(await cache.read(main), isNull);
    storage.failRead = false;
    expect((await cache.read(main))?.profiles.single.name, 'B');
  });
}
