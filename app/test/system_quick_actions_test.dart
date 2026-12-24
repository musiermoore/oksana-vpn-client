import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/system_quick_actions.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('oksanavpn/quick_actions_test');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> sent;
  late List<SystemQuickAction> received;
  late SystemQuickActions controls;

  Future<void> trigger(Object? action) async {
    final completer = Completer<void>();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall('action', action)),
      (_) => completer.complete(),
    );
    await completer.future;
  }

  setUp(() async {
    sent = [];
    received = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return null;
    });
    controls = SystemQuickActions(channel: channel);
    await controls.start(onAction: (action) async => received.add(action));
  });

  tearDown(() {
    controls.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('publishes the phase and eligibility once per state', () async {
    await controls.update(
        phase: VpnRuntimePhase.disconnected, canConnect: false);
    await controls.update(
        phase: VpnRuntimePhase.disconnected, canConnect: false);
    await controls.update(
        phase: VpnRuntimePhase.disconnected, canConnect: true);
    expect(sent.map((call) => call.method), ['ready', 'update', 'update']);
    expect(sent.last.arguments, {
      'phase': 'disconnected',
      'canConnect': true,
      'canQuit': false,
    });
  });

  test('quit is explicit and re-published when its guard changes', () async {
    await controls.update(
        phase: VpnRuntimePhase.disconnected, canConnect: false);
    await controls.update(
      phase: VpnRuntimePhase.disconnected,
      canConnect: false,
      canQuit: true,
    );
    await controls.update(
      phase: VpnRuntimePhase.disconnected,
      canConnect: false,
      canQuit: true,
    );
    await controls.update(
      phase: VpnRuntimePhase.running,
      canConnect: false,
      canQuit: true,
    );
    expect(
      sent
          .where((call) => call.method == 'update')
          .map((call) => (call.arguments as Map<dynamic, dynamic>)['canQuit']),
      [false, true, false],
    );
  });

  test('guards connect and disconnect against stale states and invalid actions',
      () async {
    await trigger('connect');
    await controls.update(
        phase: VpnRuntimePhase.disconnected, canConnect: false);
    await trigger('connect');
    await controls.update(
        phase: VpnRuntimePhase.disconnected, canConnect: true);
    await trigger('disconnect');
    await trigger('connect');
    await trigger('invalid');
    await controls.update(phase: VpnRuntimePhase.starting, canConnect: true);
    await trigger('connect');
    await trigger('disconnect');
    await controls.update(phase: VpnRuntimePhase.running, canConnect: true);
    await trigger('connect');
    await trigger('disconnect');
    expect(received, [SystemQuickAction.connect, SystemQuickAction.disconnect]);
  });

  test('old screen disposal does not disable a replacement controller',
      () async {
    final replacement = SystemQuickActions(channel: channel);
    await replacement.start(onAction: (action) async => received.add(action));
    controls.dispose();
    await replacement.update(phase: VpnRuntimePhase.error, canConnect: true);
    await trigger('connect');
    expect(received, [SystemQuickAction.connect]);
    expect(sent.where((call) => call.method == 'unready'), isEmpty);
    replacement.dispose();
  });
}
