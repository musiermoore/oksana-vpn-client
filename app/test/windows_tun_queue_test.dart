import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';
import 'package:oksana_vpn_desktop/vpn/windows_tun_runtime.dart';

void main() {
  testWidgets(
      'a late poll cannot undo stop and the gate recovers after failure',
      (tester) async {
    const channel = MethodChannel('oksanavpn/vpn_runtime');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final commands = <String>[];
    final delayed = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final command = call.arguments['command'] as String;
      commands.add(command);
      if (commands.length == 2) await delayed.future;
      if (commands.length == 3) {
        throw PlatformException(code: 'transport_unknown');
      }
      return {
        'ok': true,
        'state': commands.length <= 2 ? 'running' : 'disconnected'
      };
    });
    final runtime = WindowsTunRuntime();
    addTearDown(() {
      runtime.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pump();
    expect(runtime.snapshot.phase, VpnRuntimePhase.running);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 6));
    expect(commands, ['status', 'status']);
    final failure =
        expectLater(runtime.disconnect(), throwsA(isA<PlatformException>()));
    await tester.pump();
    expect(runtime.snapshot.phase, VpnRuntimePhase.stopping);
    delayed.complete();
    await tester.pump();
    await failure;
    expect(runtime.snapshot.phase, VpnRuntimePhase.error);
    await tester.pump(const Duration(seconds: 2));
    expect(commands, ['status', 'status', 'stop', 'status']);
    expect(runtime.snapshot.phase, VpnRuntimePhase.disconnected);
    await tester.pump(const Duration(seconds: 4));
    expect(commands, hasLength(4));
  });
}
