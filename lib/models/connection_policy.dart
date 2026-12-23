import 'dart:convert';

/// Opt-in features. A missing or malformed preference always means disabled.
class ConnectionPolicy {
  const ConnectionPolicy(
      {this.fastest = false, this.reconnect = false, this.failover = false});
  final bool fastest;
  final bool reconnect;
  final bool failover;

  bool get recoveryEnabled => reconnect || failover;

  ConnectionPolicy copyWith({bool? fastest, bool? reconnect, bool? failover}) =>
      ConnectionPolicy(
        fastest: fastest ?? this.fastest,
        reconnect: reconnect ?? this.reconnect,
        failover: failover ?? this.failover,
      );
  String encode() => jsonEncode(
      {'fastest': fastest, 'reconnect': reconnect, 'failover': failover});
  static ConnectionPolicy decode(String? raw) {
    try {
      final value = jsonDecode(raw ?? '');
      if (value is Map)
        return ConnectionPolicy(
            fastest: value['fastest'] == true,
            reconnect: value['reconnect'] == true,
            failover: value['failover'] == true);
    } catch (_) {}
    return const ConnectionPolicy();
  }
}
