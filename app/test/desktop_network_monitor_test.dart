import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/desktop_network_monitor.dart';

void main() {
  test(
      'desktop monitor detects change, loss and return without treating read errors as loss',
      () async {
    String? signature = '1:192.168.1.2';
    final monitor = DesktopNetworkMonitor(readSignature: () async => signature);
    expect(await monitor.sample(), DesktopNetworkChange.unchanged);
    signature = null;
    expect(await monitor.sample(), DesktopNetworkChange.unchanged);
    signature = '2:10.0.0.2';
    expect(await monitor.sample(), DesktopNetworkChange.changed);
    expect(await monitor.sample(), DesktopNetworkChange.unchanged);
    signature = '';
    expect(await monitor.sample(), DesktopNetworkChange.offline);
    signature = '2:10.0.0.2';
    expect(await monitor.sample(), DesktopNetworkChange.changed);
    monitor.reset();
    expect(await monitor.sample(), DesktopNetworkChange.unchanged);
  });
  test('own tunnel interfaces and addresses do not look like a handoff', () {
    expect(DesktopNetworkMonitor.isVirtualName('utun2'), isTrue);
    expect(DesktopNetworkMonitor.isVirtualName('OksanaVPN'), isTrue);
    expect(DesktopNetworkMonitor.isVirtualName('en0'), isFalse);
    expect(DesktopNetworkMonitor.isTunnelAddress('172.19.0.1'), isTrue);
    expect(DesktopNetworkMonitor.isTunnelAddress('fdfe:dcba:9876::1'), isTrue);
    expect(DesktopNetworkMonitor.isTunnelAddress('192.168.1.1'), isFalse);
  });
}
