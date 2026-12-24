import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/vpn/android_vpn_runtime.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prepares only valid selection without starting; invalidation wins',
      () async {
    const commands = MethodChannel('oksanavpn/android_vpn');
    const events = EventChannel('oksanavpn/android_vpn_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    final detached = Completer<void>();
    late MockStreamHandlerEventSink nativeEvents;
    messenger.setMockMethodCallHandler(commands, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, sink) {
          nativeEvents = sink;
          sink.success({'state': 'disconnected'});
        },
        onCancel: (_) => detached.complete(),
      ),
    );
    final runtime = AndroidVpnRuntime();
    addTearDown(() {
      runtime.dispose();
      messenger.setMockMethodCallHandler(commands, null);
      messenger.setMockStreamHandler(events, null);
    });
    await runtime.changes.first;
    const profile = SubscriptionProfile(index: 1, configuration: {
      'inbounds': [
        {
          'tag': 'socks',
          'protocol': 'socks',
          'listen': '127.0.0.1',
          'port': 10808
        },
      ],
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'socks'},
        {'tag': 'direct', 'protocol': 'freedom'},
      ],
    });
    final expired = DateTime.now().subtract(const Duration(minutes: 1));
    await runtime.prepareQuickConnect(profile, VpnMode.tun, expiresAt: expired);
    expect(calls.map((e) => e.method), ['invalidateQuickConnect']);
    final expires = DateTime.now().add(const Duration(minutes: 5));
    calls.clear();
    await runtime.prepareQuickConnect(profile, VpnMode.tun,
        expiresAt: expires, quickConnectId: "test-id");
    expect(calls.map((e) => e.method), [
      'invalidateQuickConnect',
      'prepareQuickConnect',
    ]);
    expect(calls.last.arguments['expiresAt'], expires.millisecondsSinceEpoch);
    expect(calls.last.arguments['tun'], true);
    expect(calls.last.arguments['quickConnectId'], 'test-id');
    for (final phase in ['starting', 'running', 'stopping', 'disconnected']) {
      final update = runtime.changes.first;
      nativeEvents.success({'state': phase, 'quickConnectId': 'test-id'});
      expect((await update).quickConnectId,
          ['starting', 'running'].contains(phase) ? 'test-id' : null);
    }
    calls.clear();
    final pending = runtime.prepareQuickConnect(profile, VpnMode.tun);
    await runtime.invalidateQuickConnect();
    await pending;
    expect(calls.map((e) => e.method), [
      'invalidateQuickConnect',
      'invalidateQuickConnect',
    ]);
    runtime.dispose();
    await detached.future;
  });
}
