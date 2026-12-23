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
  @override
  Future<AppUpdateTarget?> currentTarget() async => _target;
  @override
  Future<AppUpdateRelease?> check({AppUpdateTarget? target}) async {
    checks++;
    return _release;
  }

  @override
  Future<void> install(AppUpdateRelease release, AppUpdateTarget target,
      {void Function(double)? onProgress}) async {
    installs++;
    onProgress?.call(1);
  }
}

void main() {
  testWidgets(
      'automatic check offers update but never installs before confirmation',
      (tester) async {
    final service = _UpdateService();
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: nav,
        builder: (_, child) => AppUpdateChecker(
            navigatorKey: nav, service: service, child: child!),
        home: const Scaffold(body: Text('Home'))));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(service.checks, 1);
    expect(service.installs, 0);
    expect(find.text('Доступна новая версия 0.2.0'), findsOneWidget);
    await tester.tap(find.text('Позже'));
    await tester.pumpAndSettle();
    expect(service.installs, 0);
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
    await tester.tap(find.text('Обновить'));
    await tester.pumpAndSettle();
    expect(service.installs, 1);
    expect(find.text('Доступна новая версия 0.2.0'), findsNothing);
  });
}
