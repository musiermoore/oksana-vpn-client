import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/application_routing_screen.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  testWidgets('selects an installed application from the catalog',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: ApplicationRoutingScreen(
        settings: const VpnRoutingSettings(),
        exclusions: true,
        loadApplications: () async => const [
          VpnApplication(id: 'com.example.browser', name: 'Браузер'),
          VpnApplication(id: 'com.example.other', name: 'Другое'),
        ],
      ),
    ));
    await tester.tap(find.text('Добавить приложение'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать установленное приложение'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'браузер');
    await tester.pumpAndSettle();
    expect(find.text('Другое'), findsNothing);
    await tester.tap(find.text('Браузер'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField))
            .controller!
            .text,
        'com.example.browser');
    await tester.tap(find.text('Добавить'));
    await tester.pumpAndSettle();
    expect(find.text('com.example.browser'), findsOneWidget);
  });

  testWidgets('exclusions are saved independently of template routing',
      (tester) async {
    VpnRoutingSettings? saved;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
      builder: (context) => TextButton(
          onPressed: () async {
            saved = await Navigator.of(context)
                .push<VpnRoutingSettings>(MaterialPageRoute(
              builder: (_) => const ApplicationRoutingScreen(
                settings: VpnRoutingSettings(enabled: false),
                exclusions: true,
              ),
            ));
          },
          child: const Text('Открыть')),
    )));
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить приложение'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.enterText(find.byType(TextFormField), 'com.example.app');
    await tester.tap(find.text('Добавить'));
    await tester.pumpAndSettle();
    expect(find.text('com.example.app'), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!.excludedApps, ['com.example.app']);
    expect(saved!.enabled, isFalse);
  });

  testWidgets('app rules preserve existing config rules and exclusions',
      (tester) async {
    VpnRoutingSettings? saved;
    const settings = VpnRoutingSettings(
      excludedApps: ['com.example.skip'],
      templates: [
        RoutingTemplate(id: 'test', name: 'Шаблон', rules: [
          VpnRoutingRule(type: RoutingTargetType.domain, value: 'example.com'),
        ])
      ],
    );
    await tester.pumpWidget(MaterialApp(
        home: Builder(
      builder: (context) => TextButton(
          onPressed: () async {
            saved = await Navigator.of(context)
                .push<VpnRoutingSettings>(MaterialPageRoute(
              builder: (_) => const ApplicationRoutingScreen(
                  settings: settings, exclusions: false),
            ));
          },
          child: const Text('Открыть')),
    )));
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить приложение'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'chrome');
    await tester.ensureVisible(find.text('Добавить'));
    await tester.tap(find.text('Добавить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!.enabled, isTrue);
    expect(saved!.excludedApps, ['com.example.skip']);
    expect(saved!.activeTemplate.rules.map((rule) => rule.value),
        ['chrome', 'example.com']);
  });
}
