import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/application_catalog.dart';
import 'package:oksana_vpn_desktop/screens/application_routing_screen.dart';
import 'package:oksana_vpn_desktop/screens/windows_application_proxy_screen.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

void main() {
  test('toggling an unfiltered row reuses the visible order and search keys',
      () {
    final catalog = ApplicationCatalog();
    for (final id in ['b', 'a', 'c']) {
      catalog.entries[id] = VpnApplication(id: id, name: 'Same');
    }
    catalog.rebuild();
    final selected = {'b'};
    List<VpnApplication> visible(bool only) =>
        catalog.visible('same', only, selected.contains);
    final all = visible(false);
    expect(all.map((app) => app.id), ['a', 'b', 'c']);
    selected.add('a');
    catalog.selectionChanged();
    expect(visible(false), same(all));
    expect(visible(true).length, 2);
    selected.remove('a');
    catalog.selectionChanged();
    expect(visible(true).single.id, 'b');
  });

  test('in-flight icons are shared and scrolling bounds pending work',
      () async {
    final first = Completer<Uint8List?>();
    var calls = 0;
    final icons = ApplicationIcons((_) {
      calls++;
      return first.future;
    });
    final request = icons.get('first');
    expect(icons.get('first'), same(request));
    final waiting = List.generate(1000, (i) => icons.get('$i'));
    expect(calls, 4);
    expect(icons.get('first'), same(request));
    icons.clear();
    final refreshed = icons.get('first');
    expect(refreshed, isNot(same(request)));
    expect(calls, 4);
    first.complete(null);
    await Future.wait([...waiting, refreshed]);
    expect(calls, 5);
  });

  testWidgets('manual Android editor shares the pending request and caches it',
      (tester) async {
    var reads = 0;
    final catalog = Completer<List<VpnApplication>>();
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: ApplicationRoutingScreen(
        settings:
            const VpnRoutingSettings(perAppProxyMode: PerAppProxyMode.bypass),
        exclusions: true,
        loadApplications: () {
          reads++;
          return catalog.future;
        },
      ),
    ));
    await tester.tap(find.byIcon(Icons.add_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('Выбрать установленное приложение'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(reads, 1);
    catalog.complete(const [
      VpnApplication(id: 'org.local.browser', name: 'Browser'),
    ]);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'LOCAL');
    await tester.pump();
    await tester.tap(find.text('Browser').last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'org.local.browser'),
        findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'org.local.manual');
    await tester.tap(find.text('Добавить'));
    await tester.pumpAndSettle();
    expect(find.text('org.local.manual'), findsOneWidget);
    expect(reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final windows in [false, true]) {
    testWidgets(
        'catalog $windows delays, fails, retries and refreshes during search',
        (tester) async {
      final first = Completer<List<VpnApplication>>();
      final refresh = Completer<List<VpnApplication>>();
      var loads = 0;
      var icons = 0;
      String id(int i) => windows ? 'C:/Test/App$i.exe' : 'org.test.app$i';
      Future<Uint8List?> icon(String _) async {
        icons++;
        return null;
      }

      Future<List<VpnApplication>> load() async {
        loads++;
        if (loads == 1) return first.future;
        if (loads == 2) {
          return List.generate(
              1000,
              (i) => VpnApplication(
                  id: id(i), name: 'Example ${i.toString().padLeft(4, '0')}'));
        }
        return refresh.future;
      }

      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark,
        home: windows
            ? WindowsApplicationProxyScreen(
                settings: const VpnRoutingSettings(),
                loadApplications: load,
                loadIcon: icon,
                pickPaths: () async => [])
            : ApplicationRoutingScreen(
                settings: const VpnRoutingSettings(),
                exclusions: true,
                loadApplications: load,
                loadIcon: icon),
      ));
      if (!windows) {
        expect(loads, 0);
        await tester.tap(find.text('Обход'));
        await tester.pump();
      }
      expect(loads, 1);
      first.completeError(StateError('offline'));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle();
      expect(loads, 2);
      final row = find.widgetWithText(CheckboxListTile, 'Example 0000');
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pump();
      expect(tester.widget<CheckboxListTile>(row).value, isTrue);
      expect(loads, 2);
      expect(icons, lessThan(64));
      await tester.pumpAndSettle();
      await tester.drag(
          find.byType(CustomScrollView).first, const Offset(0, 600));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'APP0');
      refresh.complete([]);
      await tester.pumpAndSettle();
      expect(find.text(id(0)), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'app1');
      await tester.pumpAndSettle();
      expect(find.text(id(1)), findsNothing);
      expect(loads, 3);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('catalog $windows ignores completion after the editor closes',
        (tester) async {
      final result = Completer<List<VpnApplication>>();
      var reads = 0;
      Future<List<VpnApplication>> load() async {
        reads++;
        return result.future;
      }

      const settings =
          VpnRoutingSettings(perAppProxyMode: PerAppProxyMode.bypass);
      await tester.pumpWidget(MaterialApp(
        home: windows
            ? WindowsApplicationProxyScreen(
                settings: settings, loadApplications: load)
            : ApplicationRoutingScreen(
                settings: settings, exclusions: true, loadApplications: load),
      ));
      await tester.pump();
      expect(reads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      result.complete(const [VpnApplication(id: 'missing', name: 'Absent')]);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('catalog $windows empty response and cancel manual dialog',
        (tester) async {
      const settings =
          VpnRoutingSettings(perAppProxyMode: PerAppProxyMode.bypass);
      await tester.pumpWidget(MaterialApp(
        home: windows
            ? WindowsApplicationProxyScreen(
                settings: settings,
                loadApplications: () async => const [],
                pickPaths: () async => [])
            : ApplicationRoutingScreen(
                settings: settings,
                exclusions: true,
                loadApplications: () async => const []),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('Приложения не найдены'), findsOneWidget);
      if (windows) {
        await tester.tap(find.byIcon(Icons.folder_open_rounded));
        await tester.pumpAndSettle();
        expect(find.textContaining('Выбрано: 0'), findsOneWidget);
      }
      expect(find.byType(AlertDialog), findsNothing);
    });
  }
}
