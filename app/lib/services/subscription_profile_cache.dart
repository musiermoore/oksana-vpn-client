import 'dart:async';
import 'dart:convert';

import '../models/subscription_metadata.dart';
import '../models/subscription_profile.dart';
import 'secure_app_state_store.dart';
import 'subscription_api.dart';
import 'subscription_store.dart';

/// Last successfully fetched profiles, stored only in the platform's secure
/// app state. The cache is a fallback, not an authorization source. Never
/// print cache keys/contents (they may include subscription credentials).
class SubscriptionProfileCache {
  SubscriptionProfileCache({
    SubscriptionCacheStorage? storage,
    DateTime Function()? clock,
  })  : _storage = storage ?? const _SecureCacheStorage(),
        _clock = clock ?? DateTime.now,
        _operations = storage == null ? _secureOperations : _CacheOperations();

  static const storageKey = 'subscription_profile_cache_v1';
  static const maxAge = Duration(days: 7);
  static const maxEntryBytes = 96 * 1024;
  static const maxTotalBytes = 256 * 1024;
  static const maxEntries = 12;
  static const maxProfiles = 256;

  static final _secureOperations = _CacheOperations();
  final SubscriptionCacheStorage _storage;
  final DateTime Function() _clock;
  final _CacheOperations _operations;

  /// Use the same authenticated identity for writing and restoring Main. The
  /// bearer token can scope a fallback before the account profile is fetched.
  /// Keep it private; do not put this key in UI, diagnostics or log messages.
  static String? mainKey(String identity) {
    final value = identity.trim();
    if (value.isEmpty ||
        value.length > 8192 ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(value)) {
      return null;
    }
    return 'main:$value';
  }

  /// Distinct URLs, including their query credentials, must never share data.
  /// The managed Free endpoint is the only intentionally canonicalized source.
  static String? externalKey(String url) {
    final value = url.trim();
    if (value.isEmpty || value.length > 8192) return null;
    try {
      final uri = Uri.tryParse(value);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.port < 1 ||
          uri.port > 65535) {
        return null;
      }
      return 'external:${SubscriptionStore.isManagedFree(value) ? freeSubscriptionUrl : value}';
    } catch (_) {
      return null;
    }
  }

  static bool _validKey(String? key) {
    if (key == null) return false;
    if (key.startsWith('main:')) return mainKey(key.substring(5)) == key;
    if (key.startsWith('external:')) {
      return externalKey(key.substring(9)) == key;
    }
    return false;
  }

  /// Returns a fresh, decoded snapshot, or null if unavailable/stale. Cache
  /// read errors are not network errors and must not block subscription loading.
  Future<SubscriptionLoadResult?> read(String? key) async {
    if (!_validKey(key)) return null;
    return _operations.run(() async {
      try {
        final entries = await _readEntries();
        return entries[key]?.result;
      } catch (_) {
        return null;
      }
    });
  }

  /// Call only after a successful fetch. Empty, expired, malformed or overly
  /// large results never replace an existing usable entry. A storage failure
  /// cannot prevent the app from using the newly fetched in-memory profiles.
  Future<void> save(String? key, SubscriptionLoadResult result) async {
    if (!_validKey(key) || !_validResult(result, _clock())) return;
    await _operations.run(() async {
      try {
        // Encode/decode a snapshot to both detach mutable maps and validate
        // JSON compatibility before replacing an older useful entry.
        final snapshot =
            _decodeResult(jsonDecode(jsonEncode(_encodeResult(result))));
        final now = _clock();
        if (snapshot == null || !_validResult(snapshot, now)) return;
        final entry = _CacheEntry(now.millisecondsSinceEpoch, snapshot);
        if (_size(jsonEncode({key!: entry.encode()})) > maxEntryBytes) return;
        final entries = await _readEntries();
        entries[key] = entry;
        await _persist(_bounded(entries, preserve: key));
      } catch (_) {
        // Secure-storage implementations can be temporarily unavailable.
        // Never expose raw profile or key material in an error message.
      }
    });
  }

  /// Forget a removed subscription. Explicit eviction must not silently
  /// report success on storage failure; the caller can decide how to surface it.
  Future<void> evict(String? key) async {
    if (!_validKey(key)) return;
    await _operations.run(() async {
      final entries = await _readEntries();
      entries.remove(key);
      await _persist(entries);
    });
  }

  /// Logout invalidates all authenticated Main caches, not guest Free/external.
  Future<void> clearMain() async {
    await _operations.run(() async {
      final entries = await _readEntries();
      entries.removeWhere((key, _) => key.startsWith('main:'));
      await _persist(entries);
    });
  }

  /// Call only after a successful read/save of the user's subscription list.
  /// Free is always retained even if omitted by the caller.
  Future<void> retainExternal(Iterable<String> urls) async {
    final keys = {
      for (final url in urls) externalKey(url),
      externalKey(freeSubscriptionUrl)
    };
    await _operations.run(() async {
      final entries = await _readEntries();
      entries.removeWhere(
          (key, _) => key.startsWith('external:') && !keys.contains(key));
      await _persist(entries);
    });
  }

  Future<Map<String, _CacheEntry>> _readEntries() async {
    final raw = await _storage.read();
    if (raw == null || raw.isEmpty) return {};
    // Avoid parsing an unexpectedly large blob from a previous/corrupt version.
    if (raw.length > maxTotalBytes || _size(raw) > maxTotalBytes) {
      await _storage.delete();
      return {};
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      await _storage.delete();
      return {};
    }
    if (decoded is! Map ||
        decoded['version'] != 1 ||
        decoded['entries'] is! Map) {
      await _storage.delete();
      return {};
    }
    final source = decoded['entries'] as Map;
    final result = <String, _CacheEntry>{};
    final now = _clock();
    for (final item in source.entries) {
      final key = item.key;
      if (key is! String || !_validKey(key)) continue;
      final entry = _CacheEntry.decode(item.value);
      if (entry == null || !_validEntry(entry, now)) continue;
      if (_size(jsonEncode({key: entry.encode()})) > maxEntryBytes) continue;
      result[key] = entry;
    }
    final bounded = _bounded(result);
    if (bounded.length != source.length) {
      try {
        await _persist(bounded);
      } catch (_) {
        // A failed cleanup does not invalidate other readable, fresh entries.
        // Explicit eviction below still requires its own successful write.
      }
    }
    return bounded;
  }

  static int _size(String value) => utf8.encode(value).length;

  static String _encodeEntries(Map<String, _CacheEntry> entries) => jsonEncode({
        'version': 1,
        'entries': {
          for (final entry in entries.entries) entry.key: entry.value.encode()
        },
      });

  static Map<String, _CacheEntry> _bounded(Map<String, _CacheEntry> entries,
      {String? preserve}) {
    final sorted = entries.entries.toList()
      ..sort((a, b) {
        if (a.key == preserve) return -1;
        if (b.key == preserve) return 1;
        return b.value.savedAt.compareTo(a.value.savedAt);
      });
    final kept = <String, _CacheEntry>{};
    for (final entry in sorted) {
      if (kept.length >= maxEntries) break;
      kept[entry.key] = entry.value;
      if (_size(_encodeEntries(kept)) > maxTotalBytes) kept.remove(entry.key);
    }
    return kept;
  }

  Future<void> _persist(Map<String, _CacheEntry> entries) => entries.isEmpty
      ? _storage.delete()
      : _storage.write(_encodeEntries(entries));

  static bool _validEntry(_CacheEntry entry, DateTime now) {
    final age = now.millisecondsSinceEpoch - entry.savedAt;
    return age >= 0 &&
        age < maxAge.inMilliseconds &&
        _validResult(entry.result, now);
  }

  static bool _validResult(SubscriptionLoadResult result, DateTime now) {
    final expiry = result.metadata.expiresAt;
    if (expiry != null &&
        expiry > 0 &&
        expiry <= now.millisecondsSinceEpoch ~/ 1000) {
      return false;
    }
    return result.profiles.isNotEmpty &&
        result.profiles.length <= maxProfiles &&
        result.profiles.every((profile) => _validConfig(profile.configuration));
  }

  static bool _validConfig(Map config) {
    final outbounds = config['outbounds'];
    // Do not infer native-engine validity. Confirm only the minimum shape
    // needed for a usable cached profile and reject empty placeholder configs.
    return config.keys.every((key) => key is String) &&
        outbounds is List &&
        outbounds.isNotEmpty &&
        outbounds.every((outbound) =>
            outbound is Map &&
            outbound['protocol'] is String &&
            (outbound['protocol'] as String).trim().isNotEmpty);
  }

  static Map<String, Object?> _encodeResult(SubscriptionLoadResult result) => {
        'profiles': [
          for (final profile in result.profiles) profile.configuration
        ],
        'metadata': _encodeMetadata(result.metadata),
      };

  static SubscriptionLoadResult? _decodeResult(Object? value) {
    if (value is! Map ||
        value['profiles'] is! List ||
        value['metadata'] is! Map) {
      return null;
    }
    final profiles = value['profiles'] as List;
    if (profiles.isEmpty || profiles.length > maxProfiles) return null;
    final parsed = <SubscriptionProfile>[];
    for (final profile in profiles) {
      if (profile is! Map || !_validConfig(profile)) return null;
      parsed.add(SubscriptionProfile(
          configuration: Map<String, dynamic>.from(profile),
          index: parsed.length + 1));
    }
    final metadata = _decodeMetadata(value['metadata']);
    return metadata == null
        ? null
        : SubscriptionLoadResult(profiles: parsed, metadata: metadata);
  }

  static Map<String, Object?> _encodeMetadata(SubscriptionMetadata metadata) =>
      {
        if (metadata.title != null) 'title': metadata.title,
        if (metadata.updateInterval != null)
          'updateInterval': metadata.updateInterval,
        if (metadata.webPageUrl != null) 'webPageUrl': metadata.webPageUrl,
        if (metadata.announceUrl != null) 'announceUrl': metadata.announceUrl,
        if (metadata.telegramUrl != null) 'telegramUrl': metadata.telegramUrl,
        if (metadata.uploadBytes != null) 'uploadBytes': metadata.uploadBytes,
        if (metadata.downloadBytes != null)
          'downloadBytes': metadata.downloadBytes,
        if (metadata.totalBytes != null) 'totalBytes': metadata.totalBytes,
        if (metadata.expiresAt != null) 'expiresAt': metadata.expiresAt,
        if (metadata.supportUrl != null) 'supportUrl': metadata.supportUrl,
        if (metadata.devicesLimit != null)
          'devicesLimit': metadata.devicesLimit,
        if (metadata.devicesUsed != null) 'devicesUsed': metadata.devicesUsed,
      };

  static SubscriptionMetadata? _decodeMetadata(Object? raw) {
    if (raw is! Map) return null;
    const strings = {
      'title',
      'updateInterval',
      'webPageUrl',
      'announceUrl',
      'telegramUrl',
      'supportUrl'
    };
    const integers = {
      'uploadBytes',
      'downloadBytes',
      'totalBytes',
      'expiresAt',
      'devicesLimit',
      'devicesUsed'
    };
    for (final entry in raw.entries) {
      if (strings.contains(entry.key) &&
          (entry.value is! String || (entry.value as String).length > 8192)) {
        return null;
      }
      if (integers.contains(entry.key) && entry.value is! int) return null;
    }
    return SubscriptionMetadata(
      title: raw['title'] as String?,
      updateInterval: raw['updateInterval'] as String?,
      webPageUrl: raw['webPageUrl'] as String?,
      announceUrl: raw['announceUrl'] as String?,
      telegramUrl: raw['telegramUrl'] as String?,
      uploadBytes: raw['uploadBytes'] as int?,
      downloadBytes: raw['downloadBytes'] as int?,
      totalBytes: raw['totalBytes'] as int?,
      expiresAt: raw['expiresAt'] as int?,
      supportUrl: raw['supportUrl'] as String?,
      devicesLimit: raw['devicesLimit'] as int?,
      devicesUsed: raw['devicesUsed'] as int?,
    );
  }
}

/// Injection seam for tests. The production implementation uses the existing
/// secure app-state store; no ordinary files or preferences are involved.
abstract interface class SubscriptionCacheStorage {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class _SecureCacheStorage implements SubscriptionCacheStorage {
  const _SecureCacheStorage();
  @override
  Future<String?> read() =>
      SecureAppStateStore.read(SubscriptionProfileCache.storageKey);
  @override
  Future<void> write(String value) =>
      SecureAppStateStore.write(SubscriptionProfileCache.storageKey, value);
  @override
  Future<void> delete() =>
      SecureAppStateStore.delete(SubscriptionProfileCache.storageKey);
}

class _CacheEntry {
  const _CacheEntry(this.savedAt, this.result);
  final int savedAt;
  final SubscriptionLoadResult result;

  static _CacheEntry? decode(Object? value) {
    if (value is! Map || value['savedAt'] is! int) return null;
    final result = SubscriptionProfileCache._decodeResult(value['result']);
    return result == null ? null : _CacheEntry(value['savedAt'] as int, result);
  }

  Map<String, Object?> encode() => {
        'savedAt': savedAt,
        'result': SubscriptionProfileCache._encodeResult(result)
      };
}

/// Serialize read-modify-write to prevent concurrent subscription refreshes
/// losing entries or resurrecting a removed source.
class _CacheOperations {
  Future<void>? _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final previous = _tail;
    final operation = previous == null
        ? Future<T>.sync(action)
        : previous.then((_) => action());
    late final Future<void> pending;
    void finish() {
      if (identical(_tail, pending)) _tail = null;
    }

    pending = operation.then<void>((_) => finish(),
        onError: (Object _, StackTrace __) => finish());
    _tail = pending;
    return operation;
  }
}
