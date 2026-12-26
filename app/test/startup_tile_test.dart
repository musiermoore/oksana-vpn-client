import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/app_startup.dart';
import 'package:oksana_vpn_desktop/widgets/startup_tile.dart';

class FakeStartup extends AppStartup {
  StartupStatus status = StartupStatus.off;
  bool mac = false;
  @override
  bool get isMacOS => mac;
  int reads = 0;
  final edits = <bool>[];
  bool fail = false;
  bool ignore = false;
  Completer<void>? gate;

  @override
  Future<StartupStatus> read() async {
    reads++;
    return status;
  }

  @override
  Future<void> setEnabled(bool value) async {
    edits.add(value);
    await gate?.future;
    if (fail) throw PlatformException(code: 'denied');
    if (!ignore) status = value ? StartupStatus.on : StartupStatus.off;
  }
}

void main() {
  testWidgets(
      'row, switch and cold start read back system state, ignoring repeats',
      (tester) async {
    final service = FakeStartup();
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: StartupTile(service: service))));
      await tester.pumpAndSettle();
    }

    bool value() => tester.widget<Switch>(find.byType(Switch)).value;
    await open();
    expect(value(), isFalse);
    expect(service.edits, isEmpty);
    service.gate = Completer();
    await tester.tap(find.text('Автозапуск'));
    await tester.pump();
    await tester.tap(find.byType(Switch));
    expect(service.edits, [true]);
    expect(value(), isFalse);
    service.gate!.complete();
    await tester.pumpAndSettle();
    expect(value(), isTrue);
    await open();
    expect(value(), isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(value(), isFalse);
    expect(service.edits, [true, false]);
    expect(service.reads, 4);

    for (final failure in [true, false]) {
      service.fail = failure;
      service.ignore = !failure;
      await tester.tap(find.text('Автозапуск'));
      await tester.pumpAndSettle();
      expect(value(), isFalse);
      expect(find.textContaining('Не удалось изменить'), findsOneWidget);
    }
    for (final state in [
      StartupStatus.blocked,
      StartupStatus.conflict,
      StartupStatus.moved,
      StartupStatus.on
    ]) {
      service.status = state;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(value(), state == StartupStatus.on);
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged == null,
          [StartupStatus.blocked, StartupStatus.conflict].contains(state));
    }
    expect(service.edits, [true, false, true, true]);
  });

  testWidgets(
      'macOS startup uses system status and does not fake unsupported OS',
      (tester) async {
    final service = FakeStartup()..mac = true;
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: StartupTile(service: service))));
    await tester.pumpAndSettle();
    expect(find.textContaining('macOS'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(service.edits, [true]);
    service.status = StartupStatus.unavailable;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    expect(find.textContaining('macOS 13'), findsOneWidget);
  });

  testWidgets('channel accepts only enable and disable decisions',
      (tester) async {
    const service = AppStartup();
    const channel = MethodChannel('oksanavpn/startup');
    final messenger = tester.binding.defaultBinaryMessenger;
    var active = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') return active ? 'on' : 'off';
      expect(call.method, 'setEnabled');
      active = call.arguments as bool;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await service.read(), StartupStatus.off);
    await service.setEnabled(true);
    expect(await service.read(), StartupStatus.on);
    await service.setEnabled(false);
    expect(await service.read(), StartupStatus.off);
  });
}
