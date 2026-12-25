import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/app_update_service.dart';
import 'package:oksana_vpn_desktop/widgets/app_update_checker.dart';

const _target =
    AppUpdateTarget('windows', 'x64', AppReleaseVersion(0, 1, 0, 1));
final _release = AppUpdateRelease(
    target: 'windows',
    arch: 'x64',
    version: const AppReleaseVersion(0, 2, 0, 2),
    format: 'installer-exe',
    url: Uri.parse('https://updates.example.test/setup.exe'),
    size: 12,
    sha256Digest: List.filled(64, '0').join(),
    notes: 'Тестовое обновление');

class _UpdateService extends AppUpdateService {
  _UpdateService()
      : super(manifestUrl: 'https://updates.example.test/manifest.json');
  int checks = 0;
  int installs = 0;
  bool requireRetry = false;
  bool available = true;
  bool? retryConfirmed;
  @override
  Future<AppUpdateTarget?> currentTarget() async => _target;
  @override
  Future<AppUpdateRelease?> check({AppUpdateTarget? target}) async {
    checks++;
    return available ? _release : null;
  }

  @override
  Future<void> install(AppUpdateRelease release, AppUpdateTarget target,
      {void Function(double)? onProgress,
      Future<bool> Function()? confirmRetryWithoutVpn}) async {
    installs++;
    if (requireRetry) {
      retryConfirmed = await confirmRetryWithoutVpn?.call();
      if (retryConfirmed != true) {
        throw const AppUpdateDownloadException(
            'Не удалось скачать обновление.');
      }
    }
    onProgress?.call(1);
  }
}

void main() {
  Future<void> openBanner(WidgetTester tester, _UpdateService service) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: nav,
        builder: (_, child) => AppUpdateChecker(
            navigatorKey: nav, service: service, child: child!),
        home: const Scaffold(
            body: Column(children: [AppUpdateBanner(), Text('Home')]))));
    expect(find.byKey(const ValueKey('app-update-banner')), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    if (service.available) {
      expect(find.text('Доступна новая версия 0.2.0'), findsOneWidget);
      expect(service.installs, 0);
      await tester.tap(find.text('Позже'));
      await tester.pumpAndSettle();
    }
  }

  testWidgets(
      'background discovery retains banner after the initial consent prompt',
      (tester) async {
    final service = _UpdateService();
    await openBanner(tester, service);
    expect(service.checks, 1);
    expect(service.installs, 0);
    expect(find.text('Доступно обновление'), findsOneWidget);
    expect(find.text('Версия 0.2.0 · Обновить'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('Доступно обновление'));
    await tester.pumpAndSettle();
    expect(find.text('Доступна новая версия 0.2.0'), findsOneWidget);
    expect(service.checks, 1);
    expect(service.installs, 0);
    await tester.tap(find.text('Позже'));
    await tester.pumpAndSettle();
    expect(service.installs, 0);
    expect(find.text('Доступно обновление'), findsOneWidget);
    await tester.tap(find.byTooltip('Скрыть уведомление об обновлении'));
    await tester.pumpAndSettle();
    expect(find.text('Доступно обновление'), findsNothing);
    expect(service.installs, 0);
  });

  for (final dx in [-350.0, 350.0]) {
    testWidgets('banner is dismissible horizontally ($dx)', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = _UpdateService();
      await openBanner(tester, service);
      final banner = find.byKey(const ValueKey('app-update-banner'));
      await tester.drag(banner, Offset(dx, 0));
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(service.installs, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('no newer release means no reminder', (tester) async {
    final service = _UpdateService()..available = false;
    await openBanner(tester, service);
    expect(service.checks, 1);
    expect(find.byKey(const ValueKey('app-update-banner')), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('manual confirmation opens verified-install flow',
      (tester) async {
    final service = _UpdateService();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () =>
                        showAppUpdateDialog(context, service: service),
                    child: const Text('Проверить'))))));
    await tester.tap(find.text('Проверить'));
    await tester.pumpAndSettle();
    expect(service.installs, 0);
    final primary =
        tester.getRect(find.widgetWithText(FilledButton, 'Обновить'));
    final secondary =
        tester.getRect(find.widgetWithText(OutlinedButton, 'Позже'));
    expect(primary.width, secondary.width);
    expect(primary.top, lessThan(secondary.top));
    await tester.tap(find.text('Обновить'));
    await tester.pumpAndSettle();
    expect(service.installs, 1);
    expect(find.text('Доступна новая версия 0.2.0'), findsNothing);
  });
  testWidgets(
      'narrow dialog has aligned actions and explicitly confirms direct retry',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = _UpdateService()..requireRetry = true;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () =>
                        showAppUpdateDialog(context, service: service),
                    child: const Text('Проверить'))))));
    await tester.tap(find.text('Проверить'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.widgetWithText(FilledButton, 'Обновить')).width,
        tester.getRect(find.widgetWithText(OutlinedButton, 'Позже')).width);
    await tester.tap(find.text('Обновить'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Повторить без VPN?'), findsOneWidget);
    expect(service.retryConfirmed, isNull);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(service.retryConfirmed, isFalse);
    expect(find.text('Не удалось скачать обновление.'), findsOneWidget);
  });
}
