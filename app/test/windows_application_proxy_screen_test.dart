import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/screens/windows_application_proxy_screen.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

const chrome = 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const chat = 'D:/Applications/Chat.exe';
const first = 'Всё через ВПН, кроме выбранного';
const second = 'Ничего через ВПН, кроме выбранного';
const third = 'Всё через ВПН';

void main() {
  testWidgets(
      'multiple app paths, icons, search, one global mode and persistence',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    VpnRoutingSettings? saved;
    final icons = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
          body: Builder(
              builder: (context) => TextButton(
                    child: const Text('Open'),
                    onPressed: () async {
                      saved =
                          await Navigator.of(context).push<VpnRoutingSettings>(
                        MaterialPageRoute(
                            builder: (_) => WindowsApplicationProxyScreen(
                                  settings: const VpnRoutingSettings(
                                      perAppProxyApps: ['com.example.keep']),
                                  loadApplications: () async => const [
                                    VpnApplication(id: chrome, name: 'Chrome'),
                                    VpnApplication(id: chat, name: 'Chat'),
                                  ],
                                  loadIcon: (path) async {
                                    icons.add(path);
                                    return null;
                                  },
                                  pickPaths: () async => [
                                    'D:/Program/First.exe',
                                    'D:/Program/Second.exe'
                                  ],
                                )),
                      );
                    },
                  ))),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Добавить приложение'), findsNothing);
    expect(find.textContaining('TUN: приоритет'), findsNothing);
    expect(find.textContaining('Все приложения подключаются'), findsNothing);
    final filterTile = find.byKey(const ValueKey('selected-apps-filter'));
    final filterCheck =
        find.descendant(of: filterTile, matching: find.byType(Checkbox));
    final chromeCheck = find.descendant(
        of: find.widgetWithText(CheckboxListTile, 'Chrome'),
        matching: find.byType(Checkbox));
    expect(tester.getCenter(filterCheck).dx,
        closeTo(tester.getCenter(chromeCheck).dx, 0.1));
    expect(tester.widget<CheckboxListTile>(filterTile).tileColor,
        Colors.transparent);
    expect(tester.getCenter(find.text(first)).dy,
        closeTo(tester.getCenter(find.text(second)).dy, 2));
    expect(tester.getCenter(find.text(first)).dx,
        lessThan(tester.getCenter(find.text(second)).dx));
    expect(tester.getCenter(find.text(second)).dx,
        lessThan(tester.getCenter(find.text(third)).dx));
    expect(find.text(chrome), findsOneWidget);
    expect(icons, containsAll([chrome, chat]));
    await tester.tap(find.text(second));
    await tester.pumpAndSettle();
    expect(find.textContaining('неопознанные процессы'), findsNothing);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Сохранить'))
            .onPressed,
        isNull);
    await tester.tap(find.text('Chrome'));
    await tester.pumpAndSettle();
    await tester.tap(filterTile);
    await tester.pumpAndSettle();
    expect(find.text('Chrome'), findsOneWidget);
    expect(find.text('Chat'), findsNothing);
    expect(tester.widget<Checkbox>(filterCheck).value, isTrue);
    await tester.tap(filterTile);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 2'), findsOneWidget);
    await tester.tap(find.text(third));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Выбрать EXE-файлы'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 4'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Chrome');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(CheckboxListTile, 'Chrome'), findsOneWidget);
    expect(find.text('Chat'), findsNothing);
    await tester.tap(find.text(first));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(saved!.windowsAppProxy!.mode, PerAppProxyMode.bypass);
    expect(
        saved!.windowsAppProxy!.paths,
        containsAll(
            [chrome, chat, 'D:/Program/First.exe', 'D:/Program/Second.exe']));
    expect(saved!.perAppProxyApps, ['com.example.keep']);
  });

  testWidgets('small window scrolls header and retains saved missing apps',
      (tester) async {
    tester.view.physicalSize = const Size(540, 457);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: WindowsApplicationProxyScreen(
        settings: const VpnRoutingSettings(
            windowsAppProxy: WindowsAppProxySettings(
                mode: PerAppProxyMode.bypass, paths: [chrome, chat])),
        loadApplications: () async => const [],
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(first), findsOneWidget);
    expect(find.text(second), findsOneWidget);
    expect(find.text(third), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(find.text(chrome), findsOneWidget);
    expect(find.text(chat), findsOneWidget);
    expect(find.widgetWithText(CheckboxListTile, 'chrome.exe'), findsOneWidget);
    expect(find.widgetWithText(CheckboxListTile, 'Chat.exe'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reverting final mode and selection needs no discard warning',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var popped = false;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () async {
                    await Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => WindowsApplicationProxyScreen(
                        settings: const VpnRoutingSettings(
                          windowsAppProxy: WindowsAppProxySettings(
                            mode: PerAppProxyMode.bypass,
                            paths: [chrome, chat],
                          ),
                        ),
                        loadApplications: () async => const [
                          VpnApplication(id: chrome, name: 'Chrome'),
                          VpnApplication(
                              id: 'D:/applications/chat.exe', name: 'Chat'),
                        ],
                      ),
                    ));
                    popped = true;
                  },
                  child: const Text('Open'),
                )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(second));
    await tester.pumpAndSettle();
    await tester.tap(find.text(first));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chrome'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chrome'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'missing search');
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(popped, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('different final settings still ask before discard',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => WindowsApplicationProxyScreen(
                      settings: const VpnRoutingSettings(
                        windowsAppProxy:
                            WindowsAppProxySettings(mode: PerAppProxyMode.off),
                      ),
                      loadApplications: () async => const [],
                    ),
                  )),
                  child: const Text('Open'),
                )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(second));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets(
      'catalog case changes and reordered selection preserve stored policy',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    VpnRoutingSettings? saved;
    const original = VpnRoutingSettings(
      windowsAppProxy: WindowsAppProxySettings(
        mode: PerAppProxyMode.bypass,
        paths: [chrome, chat],
      ),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () async {
                    saved =
                        await Navigator.of(context).push<VpnRoutingSettings>(
                      MaterialPageRoute(
                          builder: (_) => WindowsApplicationProxyScreen(
                                settings: original,
                                loadApplications: () async => const [
                                  VpnApplication(id: chrome, name: 'Chrome'),
                                  VpnApplication(
                                      id: 'D:/applications/chat.exe',
                                      name: 'Chat'),
                                ],
                              )),
                    );
                  },
                  child: const Text('Open'),
                )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chrome'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chrome'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(saved, same(original));
    expect(saved!.windowsAppProxy!.paths, [chrome, chat]);
    // Explicitly reselecting a differently cased path changes the Xray target.
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });
}
