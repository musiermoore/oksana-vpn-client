import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/russian_service_apps.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/application_routing_screen.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  test('Russian preset uses exact verified app IDs', () {
    expect(russianServiceApps.length, greaterThan(100));
    expect(
        russianServiceApps.keys,
        containsAll([
          'ru.ozon.app.android',
          'com.wildberries.ru',
          'ru.rostel',
          'ru.sberbankmobile',
          'com.idamob.tinkoff.android',
        ]));
    expect(
        russianServiceApps.keys,
        everyElement(matches(
          r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$',
        )));
    expect(russianServiceApps.keys, isNot(contains('com.android.chrome')));
  });

  testWidgets('Android bypass preset adds exact packages and preserves edits',
      (tester) async {
    VpnRoutingSettings? saved;
    const manual = 'com.example.manual';
    const ozon = 'ru.ozon.app.android';
    const bank = 'ru.sberbankmobile';
    const missing = 'ru.rostel';

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            saved = await Navigator.of(context).push<VpnRoutingSettings>(
              MaterialPageRoute(
                builder: (_) => ApplicationRoutingScreen(
                  settings: const VpnRoutingSettings(
                    perAppProxyMode: PerAppProxyMode.bypass,
                    perAppProxyApps: [manual],
                  ),
                  exclusions: true,
                  loadApplications: () async => const [
                    VpnApplication(id: manual, name: 'Manual'),
                    VpnApplication(id: ozon, name: 'Ozon'),
                    VpnApplication(id: bank, name: 'Сбербанк Онлайн'),
                    VpnApplication(id: 'com.example.browser', name: 'Browser'),
                  ],
                ),
              ),
            );
          },
          child: const Text('Открыть'),
        ),
      ),
    ));
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('android-russian-service-preset')));
    await tester.pumpAndSettle();

    final ozonRow = find.byKey(const ValueKey('android-app-$ozon'));
    await tester.ensureVisible(ozonRow);
    expect(tester.widget<CheckboxListTile>(ozonRow).value, true);
    expect(find.byKey(const ValueKey('android-app-$missing')), findsNothing);
    await tester.tap(ozonRow);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), missing);
    await tester.pumpAndSettle();
    final missingRow = find.byKey(const ValueKey('android-app-$missing'));
    expect(tester.widget<CheckboxListTile>(missingRow).value, true);

    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!.perAppProxyMode, PerAppProxyMode.bypass);
    expect(saved!.perAppProxyApps, containsAll([manual, bank, missing]));
    expect(saved!.perAppProxyApps, isNot(contains(ozon)));
    expect(saved!.perAppProxyApps, isNot(contains('com.example.browser')));
    expect(VpnRoutingSettings.decode(saved!.encode()).perAppProxyApps,
        unorderedEquals(saved!.perAppProxyApps));
  });

  testWidgets('Android preset enables bypass explicitly, not VPN-only',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: ApplicationRoutingScreen(
        settings: VpnRoutingSettings(),
        exclusions: true,
      ),
    ));
    final preset = find.byKey(const ValueKey('android-russian-service-preset'));
    expect(preset, findsOneWidget);
    await tester.tap(find.text('ВКЛ'));
    await tester.pumpAndSettle();
    expect(preset, findsNothing);
    await tester.tap(find.text('ВЫКЛ'));
    await tester.pumpAndSettle();
    await tester.tap(preset);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<SegmentedButton<PerAppProxyMode>>(
                find.byType(SegmentedButton<PerAppProxyMode>))
            .selected,
        {PerAppProxyMode.bypass});
  });

  testWidgets(
      'Android installed catalog multi-check, search and selected filter',
      (tester) async {
    final iconRequests = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: ApplicationRoutingScreen(
        settings: const VpnRoutingSettings(),
        exclusions: true,
        loadApplications: () async => const [
          VpnApplication(id: 'com.example.browser', name: 'Browser'),
          VpnApplication(id: 'com.example.other', name: 'Other'),
          VpnApplication(id: 'com.example.third', name: 'Third'),
        ],
        loadIcon: (id) async {
          iconRequests.add(id);
          return base64Decode(
              "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a7v0AAAAASUVORK5CYII=");
        },
      ),
    ));
    await tester.tap(find.text('\u041e\u0431\u0445\u043e\u0434'));
    await tester.pumpAndSettle();
    final browser =
        find.byKey(const ValueKey('android-app-com.example.browser'));
    final other = find.byKey(const ValueKey('android-app-com.example.other'));
    await tester.ensureVisible(browser);
    await tester.tap(browser);
    await tester.ensureVisible(other);
    await tester.tap(other);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(browser).value, true);
    expect(tester.widget<CheckboxListTile>(other).value, true);
    expect(iconRequests, contains('com.example.browser'));
    expect(find.descendant(of: browser, matching: find.byType(Image)),
        findsOneWidget);
    final filter = find.byKey(const ValueKey('android-selected-apps-filter'));
    await tester.ensureVisible(filter);
    expect(
        tester.widget<CheckboxListTile>(filter).tileColor, Colors.transparent);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(find.text('Third'), findsNothing);
    await tester.enterText(find.byType(TextField), 'com.example.other');
    await tester.pumpAndSettle();
    expect(find.text('Browser'), findsNothing);
    expect(other, findsOneWidget);
    expect(tester.takeException(), isNull);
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
    await tester.tap(find.text('Обход'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Добавить приложение'));
    await tester.tap(find.byTooltip('Добавить приложение'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.enterText(find.byType(TextFormField), 'com.example.app');
    await tester.tap(find.text('Добавить'));
    await tester.pumpAndSettle();
    expect(find.text('com.example.app'), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!.perAppProxyMode, PerAppProxyMode.bypass);
    expect(saved!.excludedApps, ['com.example.app']);
    expect(saved!.enabled, isFalse);
  });

  testWidgets('per-app mode keeps selection and prevents empty allowlist',
      (tester) async {
    VpnRoutingSettings? saved;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
          builder: (context) => TextButton(
                onPressed: () async {
                  saved = await Navigator.of(context).push<VpnRoutingSettings>(
                    MaterialPageRoute(
                        builder: (_) => const ApplicationRoutingScreen(
                              settings: VpnRoutingSettings(
                                perAppProxyMode: PerAppProxyMode.off,
                                perAppProxyApps: ['com.example.app'],
                              ),
                              exclusions: true,
                            )),
                  );
                },
                child: const Text('Открыть'),
              )),
    ));
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.text('com.example.app'), findsNothing);
    await tester.tap(find.text('ВКЛ'));
    await tester.pumpAndSettle();
    expect(find.text('com.example.app'), findsOneWidget);
    await tester.ensureVisible(
        find.byKey(const ValueKey('android-app-com.example.app')));
    await tester.tap(find.byKey(const ValueKey('android-app-com.example.app')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Сохранить'))
            .onPressed,
        isNull);
    await tester.tap(find.text('Обход'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Сохранить'))
            .onPressed,
        isNotNull);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!.perAppProxyMode, PerAppProxyMode.bypass);
    expect(saved!.perAppProxyApps, isEmpty);
  });

  testWidgets('three modes fit narrow Android screens in both app themes',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(theme.brightness),
        theme: theme,
        home: const ApplicationRoutingScreen(
          settings: VpnRoutingSettings(),
          exclusions: true,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('ВЫКЛ'), findsOneWidget);
      expect(find.text('ВКЛ'), findsOneWidget);
      expect(find.text('Обход'), findsOneWidget);
      for (final label in ['ВКЛ', 'Обход', 'ВЫКЛ']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    }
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

  testWidgets('restoring Android per-app settings leaves without warning',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const ApplicationRoutingScreen(
                      settings: VpnRoutingSettings(
                        perAppProxyMode: PerAppProxyMode.bypass,
                        perAppProxyApps: [
                          'com.example.first',
                          'com.example.second'
                        ],
                      ),
                      exclusions: true,
                    ),
                  )),
                  child: const Text('Open'),
                )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('\u0412\u041a\u041b'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('\u041e\u0431\u0445\u043e\u0434'));
    await tester.pumpAndSettle();
    final remove = find.byKey(const ValueKey('android-app-com.example.first'));
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byIcon(Icons.add_rounded));
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'com.example.first');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('different final Android mode still warns before exit',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const ApplicationRoutingScreen(
                      settings: VpnRoutingSettings(),
                      exclusions: true,
                    ),
                  )),
                  child: const Text('Open'),
                )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('\u041e\u0431\u0445\u043e\u0434'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });
}
