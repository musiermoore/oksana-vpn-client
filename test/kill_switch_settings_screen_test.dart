import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/screens/kill_switch_settings_screen.dart';
import 'package:oksana_vpn_desktop/services/kill_switch_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('oksanavpn/android_vpn');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => messenger.setMockMethodCallHandler(channel, null));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  const android = KillSwitchService(platform: TargetPlatform.android);

  testWidgets(
      'reads real Android status and opens OS settings, not a local toggle',
      (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var enabled = false;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'killSwitchStatus') {
        return {
          'statusSupported': true,
          'alwaysOn': true,
          'lockdownEnabled': enabled
        };
      }
      if (call.method == 'openVpnSettings') return true;
      fail('Unexpected method: ${call.method}');
    });
    await tester.pumpWidget(
        const MaterialApp(home: KillSwitchSettingsScreen(service: android)));
    await tester.pumpAndSettle();
    expect(find.text('Системная блокировка выключена'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    await tester.ensureVisible(find.text('Настройки VPN Android'));
    await tester.tap(find.text('Настройки VPN Android'));
    expect(calls, contains('openVpnSettings'));
    enabled = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Системная блокировка включена'), findsOneWidget);
    expect(calls.where((call) => call == 'killSwitchStatus').length,
        greaterThanOrEqualTo(2));
  });

  testWidgets('old Android or unavailable service never advertises protection',
      (tester) async {
    messenger.setMockMethodCallHandler(channel,
        (_) async => {'statusSupported': false, 'awaitingProfile': true});
    await tester.pumpWidget(
        const MaterialApp(home: KillSwitchSettingsScreen(service: android)));
    await tester.pumpAndSettle();
    expect(find.text('Состояние не удалось подтвердить'), findsOneWidget);
    expect(
        find.textContaining('интернет может быть недоступен'), findsOneWidget);
    expect(find.text('Системная блокировка включена'), findsNothing);
  });

  testWidgets('desktop does not expose a fake toggle or call Android channel',
      (tester) async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      fail('Desktop must not call Android');
    });
    await tester.pumpWidget(const MaterialApp(
        home: KillSwitchSettingsScreen(
            service: KillSwitchService(platform: TargetPlatform.windows))));
    await tester.pumpAndSettle();
    expect(find.text('На этой платформе Kill Switch пока недоступен.'),
        findsOneWidget);
    expect(find.text('Настройки VPN Android'), findsNothing);
    expect(find.byType(Switch), findsNothing);
  });

  test('malformed/absent native fields remain unknown', () {
    final status = KillSwitchStatus.fromNative(
        {'statusSupported': 'yes', 'alwaysOn': 1, 'lockdownEnabled': 'true'});
    expect(status.statusSupported, isNull);
    expect(status.alwaysOn, isNull);
    expect(status.lockdownEnabled, isNull);
  });

  test('system settings failure is safe and native status remains unknown',
      () async {
    messenger.setMockMethodCallHandler(channel,
        (_) async => throw PlatformException(code: 'settings_unavailable'));
    expect((await android.status()).lockdownEnabled, isNull);
    expect(await android.openSystemSettings(), isFalse);
  });
}
