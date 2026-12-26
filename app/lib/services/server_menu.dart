import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/subscription_profile.dart';
import 'secure_app_state_store.dart';
import 'subscription_profile_cache.dart';

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

final _opaque = RegExp(r'^[0-9a-f]{64}$');

String? _profileKey(SubscriptionProfile profile) {
  final id = profile.stableId;
  if (id != null) return _digest('id:$id');
  final name = profile.configuration['remarks'];
  if (name is! String || name.trim().isEmpty) return null;
  final normalized = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  return _digest(jsonEncode([profile.groupKey, normalized]));
}

class ServerMenuStore {
  const ServerMenuStore();
  Future<String?> read(String key) => SecureAppStateStore.read(key);
  Future<void> write(String key, String data) =>
      SecureAppStateStore.write(key, data);
  Future<void> delete(String key) => SecureAppStateStore.delete(key);
}

class _SourceMenu {
  String? profile;
  bool? favorites;
  final groups = <String, bool>{};

  Map<String, dynamic> toJson() => {
        if (profile != null) 'profile': profile,
        if (favorites != null) 'favorites': favorites,
        'groups': groups,
      };
}

/// UI preferences only. Explicit edits made during the initial read take
/// precedence, including false values and removals.
class ServerMenu {
  ServerMenu(String? token, this.store) : _key = _storageKey(token);

  static String _storageKey(String? token) {
    final owner = token == null
        ? 'guest'
        : SubscriptionProfileCache.mainKey(token) ?? 'main:$token';
    return 'server_menu_v1_${_digest(owner)}';
  }

  final ServerMenuStore store;
  final String _key;
  final _sources = <String, _SourceMenu>{};
  final _removed = <String>{};
  final _ids = <String, String>{};
  String? _active;
  bool _dirty = false;
  bool _cleared = false;
  bool loaded = false;
  Future<void> _pending = Future.value();

  String _id(String source) => _ids.putIfAbsent(source, () {
        if (source.startsWith('external:')) {
          final url = source.substring('external:'.length);
          // Local imports are intentionally excluded from the profile cache.
          return _digest(SubscriptionProfileCache.externalKey(url) ?? source);
        }
        return _digest(source);
      });

  _SourceMenu _edit(String source) =>
      _sources.putIfAbsent(_id(source), _SourceMenu.new);

  Future<void> restore() async {
    try {
      final raw = await store.read(_key);
      if (raw == null || _cleared) return;
      final data = jsonDecode(raw);
      if (data is! Map || data['version'] != 1 || data['sources'] is! Map) {
        return;
      }
      for (final entry in (data['sources'] as Map).entries) {
        final key = entry.key as String;
        final value = entry.value;
        if (!_opaque.hasMatch(key) || _removed.contains(key) || value is! Map) {
          continue;
        }
        final source = _sources.putIfAbsent(key, _SourceMenu.new);
        final profile = value['profile'];
        if (profile is String && _opaque.hasMatch(profile)) {
          source.profile ??= profile;
        }
        if (value['favorites'] is bool) {
          source.favorites ??= value['favorites'] as bool;
        }
        final groups = value['groups'];
        if (groups is Map) {
          for (final group in groups.entries) {
            if (group.value is bool && _opaque.hasMatch(group.key as String)) {
              source.groups
                  .putIfAbsent(group.key as String, () => group.value as bool);
            }
          }
        }
      }
      final active = data['active'];
      if (_sources.containsKey(active)) _active ??= active as String;
    } catch (_) {
      // The menu is optional, including on a locked or damaged keychain.
    } finally {
      loaded = true;
      if (_dirty) _save();
    }
  }

  String? preferredSource(Iterable<String> keys) =>
      keys.where((key) => _id(key) == _active).firstOrNull;

  SubscriptionProfile? resolve(
      String source, List<SubscriptionProfile> profiles) {
    final choice = _sources[_id(source)]?.profile;
    if (choice == null) return null;
    final matches =
        profiles.where((p) => _profileKey(p) == choice).take(2).toList();
    return matches.length == 1 ? matches.single : null;
  }

  bool expanded(String source, SubscriptionProfile group) =>
      _sources[_id(source)]?.groups[_digest(group.groupKey)] ??
      group.groupExpandedByDefault;
  bool favorites(String source) => _sources[_id(source)]?.favorites ?? true;

  void select(String source, [SubscriptionProfile? profile]) {
    _active = _id(source);
    final state = _edit(source);
    if (profile != null) state.profile = _profileKey(profile);
    _save();
  }

  void toggleGroup(String source, SubscriptionProfile group) {
    _edit(source).groups[_digest(group.groupKey)] = !expanded(source, group);
    _save();
  }

  void toggleFavorites(String source) {
    _edit(source).favorites = !favorites(source);
    _save();
  }

  void remove(String source) {
    final id = _id(source);
    _ids.remove(source);
    _removed.add(id);
    _sources.remove(id);
    if (_active == id) _active = null;
    _save();
  }

  void _save() {
    if (_cleared) return;
    if (!loaded) {
      _dirty = true;
      return;
    }
    final encoded =
        jsonEncode({'version': 1, 'active': _active, 'sources': _sources});
    _pending = _pending
        .then((_) => store.write(_key, encoded))
        .catchError((Object _) {});
  }

  Future<void> clear() {
    _cleared = true;
    return _pending.then((_) => store.delete(_key)).catchError((Object _) {});
  }
}
