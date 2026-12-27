import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/application_routing_screen.dart';
import 'package:oksana_vpn_desktop/screens/routing_settings_screen.dart';
import 'package:oksana_vpn_desktop/screens/windows_application_proxy_screen.dart';

void main() {
  testWidgets('all routing headers share the reference style in both themes',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const screens = <Widget>[
      RoutingSettingsScreen(settings: VpnRoutingSettings()),
      ApplicationRoutingScreen(
          settings: VpnRoutingSettings(), exclusions: true),
      ApplicationRoutingScreen(
        settings: VpnRoutingSettings(),
        exclusions: false,
        title: 'Роутинг приложения',
      ),
      WindowsApplicationProxyScreen(settings: VpnRoutingSettings()),
    ];
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      for (final screen in screens) {
        await tester.pumpWidget(MaterialApp(theme: theme, home: screen));
        await tester.pumpAndSettle();
        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(appBar.backgroundColor, theme.scaffoldBackgroundColor);
        expect(appBar.surfaceTintColor, Colors.transparent);
        expect(appBar.centerTitle, false);
        expect(appBar.leadingWidth, 48);
        expect(appBar.titleSpacing, 0);
        final divider = (appBar.bottom as PreferredSize).child as Divider;
        expect(divider.color, theme.dividerColor);
        expect(divider.thickness, 1);
        expect(tester.takeException(), isNull);
      }
    }
  });
}
