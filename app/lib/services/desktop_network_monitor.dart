import 'dart:io';

enum DesktopNetworkChange { unchanged, offline, changed }

/// Best-effort desktop interface/IP handoff detection. No DNS lookups or
/// external requests, and no changes to OS routes/firewall. The UI separately
/// verifies the active tunnel before requesting a same-profile recovery.
class DesktopNetworkMonitor {
  DesktopNetworkMonitor({Future<String?> Function()? readSignature})
      : _readSignature = readSignature ?? readInterfaceSignature;

  final Future<String?> Function() _readSignature;
  String? _previous;
  int _generation = 0;

  void reset() {
    _previous = null;
    _generation++;
  }

  Future<DesktopNetworkChange> sample() async {
    final generation = _generation;
    final current = await _readSignature();
    if (generation != _generation || current == null) {
      return DesktopNetworkChange.unchanged;
    }
    final previous = _previous;
    _previous = current;
    if (current.isEmpty) return DesktopNetworkChange.offline;
    if (previous != null && current != previous) {
      return DesktopNetworkChange.changed;
    }
    return DesktopNetworkChange.unchanged;
  }

  static bool isTunnelAddress(String address) =>
      address == '172.19.0.1' ||
      address == '172.19.0.2' ||
      address.toLowerCase().startsWith('fdfe:dcba:9876:');

  static bool isVirtualName(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('utun') ||
        lower.startsWith('tun') ||
        lower.startsWith('tap') ||
        lower.startsWith('loopback') ||
        lower.contains('wintun') ||
        lower.contains('oksanavpn');
  }

  static Future<String?> readInterfaceSignature() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
      );
      final entries = <String>[];
      for (final interface in interfaces) {
        if (isVirtualName(interface.name) ||
            interface.addresses.any((ip) => isTunnelAddress(ip.address))) {
          continue;
        }
        for (final ip in interface.addresses) {
          entries.add('${interface.index}:${ip.address}');
        }
      }
      entries.sort();
      return entries.join('|');
    } catch (_) {
      // An unobservable network is not proof of a loss or a handoff.
      return null;
    }
  }
}
