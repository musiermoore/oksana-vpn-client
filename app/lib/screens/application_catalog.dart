import 'dart:async';
import 'dart:typed_data';

import '../vpn/vpn_runtime.dart';

/// Owns the searchable view for one open editor. The owner supplies platform
/// identity (exact package or case-insensitive path) as the map key.
class ApplicationCatalog {
  final entries = <String, VpnApplication>{};
  final _index = <({String key, String name, String id, VpnApplication app})>[];
  List<VpnApplication>? _visible;
  String _query = '';
  bool _selectedOnly = false;

  void rebuild() {
    _index.clear();
    for (final item in entries.entries) {
      final app = item.value;
      _index.add((
        key: item.key,
        name: app.name.toLowerCase(),
        id: app.id.toLowerCase(),
        app: app
      ));
    }
    _index.sort((a, b) {
      final order = a.name.compareTo(b.name);
      return order == 0 ? a.app.id.compareTo(b.app.id) : order;
    });
    _visible = null;
  }

  void selectionChanged() {
    if (_selectedOnly) _visible = null;
  }

  List<VpnApplication> visible(
      String query, bool selectedOnly, bool Function(String) selected) {
    if (query != _query || selectedOnly != _selectedOnly) {
      _query = query;
      _selectedOnly = selectedOnly;
      _visible = null;
    }
    return _visible ??= [
      for (final row in _index)
        if ((!selectedOnly || selected(row.key)) &&
            (row.name.contains(query) || row.id.contains(query)))
          row.app,
    ];
  }
}

/// Bound outstanding platform calls even when the editor scrolls faster
/// than the platform can extract icons. Dropped rows keep their fallback.
class ApplicationIcons {
  ApplicationIcons(this._load);

  final Future<Uint8List?> Function(String) _load;
  final _requests = <String, Future<Uint8List?>>{};
  final _queue = <String, Completer<Uint8List?>>{};
  final _inFlight = <Future<Uint8List?>>{};

  Future<Uint8List?> get(String id) {
    final existing = _requests[id];
    if (existing != null) return existing;
    // Keep active and queued requests deduplicated. Only settled entries
    // are eligible for eviction, including failed lookups.
    if (_requests.length >= 96) {
      final evict = _requests.keys.firstWhere((key) =>
          !_inFlight.contains(_requests[key]) && !_queue.containsKey(key));
      _requests.remove(evict);
    }
    if (_queue.length >= 32) {
      final oldest = _queue.keys.first;
      _requests.remove(oldest);
      _queue.remove(oldest)!.complete(null);
    }
    final result = Completer<Uint8List?>();
    _requests[id] = result.future;
    _queue[id] = result;
    _drain();
    return result.future;
  }

  void clear() {
    for (final entry in _queue.values) {
      entry.complete(null);
    }
    _queue.clear();
    _requests.clear();
  }

  void _drain() {
    while (_inFlight.length < 4 && _queue.isNotEmpty) {
      final id = _queue.keys.first;
      final result = _queue.remove(id)!;
      _inFlight.add(result.future);
      unawaited(_read(id, result));
    }
  }

  Future<void> _read(String id, Completer<Uint8List?> result) async {
    try {
      result.complete(await _load(id));
    } catch (_) {
      result.complete(null);
    } finally {
      _inFlight.remove(result.future);
      _drain();
    }
  }
}
