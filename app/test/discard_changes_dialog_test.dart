import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/application_routing_screen.dart';
import 'package:oksana_vpn_desktop/screens/routing_settings_screen.dart';

void main() {
  for (final (name, screen) in [
    (
      'applications',
      const ApplicationRoutingScreen(
        settings: VpnRoutingSettings(enabled: false),
        exclusions: false,
      ),
    ),
    (
      'routing',
      const RoutingSettingsScreen(settings: VpnRoutingSettings(enabled: false)),
    ),
  ]) {
    for (final (theme, size) in [
      (AppTheme.dark, const Size(540, 500)),
      (AppTheme.light, const Size(360, 780)),
    ]) {
      testWidgets('$name discard actions are equal in ${theme.brightness}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        bool closed = false;
        VpnRoutingSettings? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await Navigator.of(context)
                        .push<VpnRoutingSettings>(
                          MaterialPageRoute(builder: (_) => screen),
                        );
                    closed = true;
                  },
                  child: const Text('Open editor'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open editor'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(SwitchListTile).first);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SwitchListTile>(find.byType(SwitchListTile).first)
              .value,
          isTrue,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        final stay = find.widgetWithText(FilledButton, 'Остаться');
        final leave = find.widgetWithText(FilledButton, 'Выйти');
        expect(stay, findsOneWidget);
        expect(leave, findsOneWidget);
        expect(tester.getSize(stay), tester.getSize(leave));
        expect(tester.getTopLeft(stay).dx, tester.getTopLeft(leave).dx);
        expect(
          tester.getTopLeft(leave).dy,
          greaterThan(tester.getBottomLeft(stay).dy),
        );
        expect(tester.takeException(), isNull);
        await tester.tap(stay);
        await tester.pumpAndSettle();
        expect(closed, isFalse);
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          tester
              .widget<SwitchListTile>(find.byType(SwitchListTile).first)
              .value,
          isTrue,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(leave);
        await tester.pumpAndSettle();
        expect(closed, isTrue);
        expect(result, isNull);
        expect(find.text('Open editor'), findsOneWidget);
      });
    }
  }
}
