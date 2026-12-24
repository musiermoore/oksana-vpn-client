import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/vpn/android_vpn_runtime.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android UI can detach and reattach without stopping a live VPN',
      () async {
    const commands = MethodChannel('oksanavpn/android_vpn');
    const events = EventChannel('oksanavpn/android_vpn_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var nativeState = <String, Object>{
      'state': 'running',
      'ports': <int>[10808],
    };
    final sent = <String>[];
    final detached = Completer<void>();
    final detachedAgain = Completer<void>();

    messenger.setMockMethodCallHandler(commands, (call) async {
      sent.add(call.method);
      expect(call.method, 'stop');
      nativeState = {'state': 'disconnected'};
      return nativeState;
    });
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, sink) => sink.success(nativeState),
        onCancel: (_) {
          if (!detached.isCompleted) {
            detached.complete();
          } else {
            detachedAgain.complete();
          }
        },
      ),
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(commands, null);
      messenger.setMockStreamHandler(events, null);
    });

    final first = AndroidVpnRuntime();
    addTearDown(first.dispose);
    final connected = await first.changes.first;
    expect(connected.phase, VpnRuntimePhase.running);
    expect(connected.localProxyPorts, [10808]);

    first.dispose();
    await detached.future;
    expect(sent, isEmpty);
    expect(nativeState['state'], 'running');

    final reopened = AndroidVpnRuntime();
    addTearDown(reopened.dispose);
    expect((await reopened.changes.first).phase, VpnRuntimePhase.running);
    expect(sent, isEmpty);

    await reopened.disconnect();
    expect(reopened.snapshot.phase, VpnRuntimePhase.disconnected);
    expect(sent, ['stop']);
    reopened.dispose();
    await detachedAgain.future;
  });
}
