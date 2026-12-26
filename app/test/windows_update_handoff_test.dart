import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/windows_update_handoff.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('updater requires positive confirmation that the idle helper exited',
      () async {
    const channel = MethodChannel('oksanavpn/vpn_runtime');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final (reply, accepted) in [
      ({'ok': true, 'state': 'disconnected', 'helperAbsent': true}, true),
      ({'ok': true, 'state': 'disconnected'}, false),
      ({'ok': true, 'state': 'running', 'helperAbsent': true}, false),
      ({'ok': false, 'state': 'disconnected', 'helperAbsent': true}, false),
    ]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'request');
        expect(call.arguments, {'command': 'exit'});
        return reply;
      });
      expect(await releaseIdleWindowsUpdateHelper(), accepted);
    }
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'helper_in_use');
    });
    expect(await releaseIdleWindowsUpdateHelper(), isFalse);
  });

  test('coordinator must positively signal readiness before app closes',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('oksana-ready-test-');
    try {
      final status = File.fromUri(directory.uri.resolve('handoff-status'));
      const timeout = Duration(milliseconds: 30);
      const interval = Duration(milliseconds: 5);
      Future<bool> wait() => waitForWindowsUpdateCoordinator(status,
          timeout: timeout, interval: interval);
      expect(await wait(), isFalse);
      await status.writeAsString('failed');
      expect(await wait(), isFalse);
      await status.writeAsString('readyish');
      expect(await wait(), isFalse);
      await status.writeAsString('ready\r\n');
      expect(await wait(), isTrue);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('Windows updater uses only the native PowerShell module directory', () {
    const root = r'C:\Windows';
    expect(windowsUpdatePowerShell(root),
        r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe');
    expect(
        windowsUpdatePowerShellEnvironment(root, {
          'PsModulePath': r'C:\Program Files\PowerShell\7\Modules',
          'OKSANA_UPDATE_FILE': 'installer.exe',
        }, parent: {
          'PSMODULEPATH': 'inherited',
          'SystemRoot': root
        }),
        {
          'PSMODULEPATH': r'C:\Windows\System32\WindowsPowerShell\v1.0\Modules',
          'SYSTEMROOT': root,
          'OKSANA_UPDATE_FILE': 'installer.exe',
        });
  });

  test('native PowerShell can resolve signature verification from a child',
      () async {
    final root = Platform.environment['SystemRoot']!;
    final result = await Process.run(
        windowsUpdatePowerShell(root),
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r"$ErrorActionPreference = 'Stop'; "
              r'$cmd = Get-Command Get-AuthenticodeSignature; '
              r"if ($cmd.ModuleName -ne 'Microsoft.PowerShell.Security') { exit 1 }; "
              r'Get-AuthenticodeSignature -LiteralPath $env:OKSANA_AUDIT_EXE | Out-Null',
        ],
        includeParentEnvironment: false,
        environment: windowsUpdatePowerShellEnvironment(root, {
          'PSModulePath': r'C:\Program Files\PowerShell\7\Modules',
          'OKSANA_AUDIT_EXE': Platform.resolvedExecutable,
        }));
    expect(result.exitCode, 0, reason: result.stderr.toString());
  }, skip: !Platform.isWindows);

  test('Windows launcher executes coordinator code with case-safe environment',
      () async {
    final root = Platform.environment['SystemRoot']!;
    final directory =
        await Directory.systemTemp.createTemp('oksana-launcher-test-');
    try {
      final status = File.fromUri(directory.uri.resolve('ready'));
      await launchWindowsUpdateCoordinator(
        windowsRoot: root,
        directory: directory,
        environment: {
          'OKSANA_FIXTURE_STATUS': status.path,
          'PsModulePath': 'ignored'
        },
        code:
            r"$ErrorActionPreference = 'Stop'; Set-Content -LiteralPath $env:OKSANA_FIXTURE_STATUS -Value 'ready' -Encoding ASCII",
      );
      expect(
          await waitForWindowsUpdateCoordinator(status,
              timeout: const Duration(seconds: 10)),
          isTrue);
    } finally {
      // Allow the coordinator to close its independent output streams.
      await Future<void>.delayed(const Duration(seconds: 1));
      await directory.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);

  test('only verified registration marks an update as an in-place upgrade', () {
    expect(isWindowsInPlaceUpgrade({'installedInPlace': true}), isTrue);
    expect(isWindowsInPlaceUpgrade({'installedInPlace': false}), isFalse);
    expect(isWindowsInPlaceUpgrade({'installedInPlace': 'true'}), isFalse);
    expect(isWindowsInPlaceUpgrade(null), isFalse);
    expect(isWindowsInPlaceUpgrade({}), isFalse);
  });

  test('upgrade is progress-visible and never forces close or system restart',
      () {
    expect(
        windowsUpgradeInstallerArguments,
        containsAll([
          '/SILENT',
          '/NORESTART',
          '/RESTARTEXITCODE=3010',
          '/NOCLOSEAPPLICATIONS',
          '/NOFORCECLOSEAPPLICATIONS',
          '/NORESTARTAPPLICATIONS'
        ]));
    expect(windowsUpgradeInstallerArguments, isNot(contains('/VERYSILENT')));
    expect(
        windowsUpgradeInstallerArguments, isNot(contains('/SUPPRESSMSGBOXES')));
    expect(windowsUpgradeInstallerArguments,
        isNot(contains('/FORCECLOSEAPPLICATIONS')));
    expect(windowsUpgradeInstallerArguments, isNot(contains('/NOCANCEL')));
  });
}
