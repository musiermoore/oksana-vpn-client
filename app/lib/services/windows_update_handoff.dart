import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'windows_update_signing.dart';

/// The verified installer only becomes an in-place upgrade if the current
/// executable exactly matches this user's registered Inno installation.
/// Portable or unknown registrations keep the normal interactive installer.
bool isWindowsInPlaceUpgrade(Object? metadata) =>
    metadata is Map && metadata['installedInPlace'] == true;

const windowsUpgradeInstallerArguments = <String>[
  '/SP-', // The user explicitly clicked Update in the app.
  '/SILENT', // Show native installation progress; keep errors/consent visible.
  '/NORESTART',
  '/RESTARTEXITCODE=3010',
  '/NOCLOSEAPPLICATIONS',
  '/NOFORCECLOSEAPPLICATIONS',
  '/NORESTARTAPPLICATIONS',
];

/// Windows PowerShell 5.1 must not inherit PowerShell 7 or user-installed
/// module paths. In particular, Get-AuthenticodeSignature can otherwise
/// resolve to an incompatible Microsoft.PowerShell.Security module.
String windowsUpdatePowerShell(String windowsRoot) =>
    '$windowsRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';

// Windows environment names are case-insensitive. Merge explicitly, and use
// includeParentEnvironment: false on every child; otherwise Dart can restore
// a second PSMODULEPATH with different casing and Start-Process will throw.
Map<String, String> windowsUpdatePowerShellEnvironment(
        String windowsRoot, Map<String, String> values,
        {Map<String, String>? parent}) =>
    {
      for (final entry in (parent ?? Platform.environment).entries)
        entry.key.toUpperCase(): entry.value,
      for (final entry in values.entries) entry.key.toUpperCase(): entry.value,
      'PSMODULEPATH':
          '$windowsRoot\\System32\\WindowsPowerShell\\v1.0\\Modules',
    };

const _handoffChannel = MethodChannel('oksanavpn/quick_actions');

/// Separate from ordinary VPN disconnect: release the idle elevated helper
/// before replacing its executable. Older helpers fail closed.
Future<bool> releaseIdleWindowsUpdateHelper({
  MethodChannel channel = const MethodChannel('oksanavpn/vpn_runtime'),
}) async {
  try {
    final reply = await channel.invokeMapMethod<String, Object?>(
        'request', {'command': 'exit'}).timeout(const Duration(seconds: 45));
    return reply?['ok'] == true &&
        reply?['state'] == 'disconnected' &&
        reply?['helperAbsent'] == true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  } on TimeoutException {
    return false;
  }
}

Future<bool> waitForWindowsUpdateCoordinator(File status,
    {Duration timeout = const Duration(seconds: 30),
    Duration interval = const Duration(milliseconds: 100)}) async {
  final elapsed = Stopwatch()..start();
  do {
    try {
      final value = (await status.readAsString()).trim();
      if (value == 'ready') return true;
      if (value == 'failed') return false;
    } on FileSystemException {
      // The detached process has not created its status file yet.
    }
    await Future<void>.delayed(interval);
  } while (elapsed.elapsed < timeout);
  return false;
}

/// True only while a deliberate verified handoff is waiting for normal quit.
/// The application must not accept a quick-connect action during this window.
bool windowsUpdateHandoffActive = false;

String _encodedPowerShell(String code) => base64Encode([
      for (final unit in code.codeUnits) ...[unit & 0xff, unit >> 8],
    ]);

/// Start the coordinator via a normal PowerShell launcher. A Windows
/// PowerShell process created using Dart's detached modes can have a PID but
/// fail before executing any script. Start-Process gives it independent
/// standard streams, so the coordinator survives the Flutter process exit.
Future<void> launchWindowsUpdateCoordinator({
  required String windowsRoot,
  required String code,
  required Directory directory,
  required Map<String, String> environment,
}) async {
  final launcher = await Process.start(
    windowsUpdatePowerShell(windowsRoot),
    [
      '-NoProfile',
      '-NonInteractive',
      '-EncodedCommand',
      _encodedPowerShell(_coordinatorLauncher)
    ],
    includeParentEnvironment: false,
    environment: windowsUpdatePowerShellEnvironment(windowsRoot, {
      ...environment,
      'OKSANA_UPGRADE_POWERSHELL': windowsUpdatePowerShell(windowsRoot),
      'OKSANA_UPGRADE_CODE': _encodedPowerShell(code),
      'OKSANA_UPGRADE_STDOUT':
          File.fromUri(directory.uri.resolve('handoff-stdout.log')).path,
      'OKSANA_UPGRADE_STDERR':
          File.fromUri(directory.uri.resolve('handoff-stderr.log')).path,
    }),
  );
  // Do not await the streams' EOF: Windows can keep an inherited pipe handle
  // open in the coordinator until after the original application exits.
  unawaited(launcher.stdout.drain<void>().catchError((Object _) {}));
  unawaited(launcher.stderr.drain<void>().catchError((Object _) {}));
  unawaited(
      launcher.stdin.close().then<void>((_) {}).catchError((Object _) {}));
  final exitCode = await launcher.exitCode.timeout(const Duration(seconds: 15));
  if (exitCode != 0) {
    throw StateError('Windows update coordinator launch failed');
  }
}

const _coordinatorLauncher = r"""
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Start-Process -FilePath $env:OKSANA_UPGRADE_POWERSHELL `
  -ArgumentList @('-NoProfile', '-NonInteractive', '-EncodedCommand', $env:OKSANA_UPGRADE_CODE) `
  -WindowStyle Hidden -RedirectStandardOutput $env:OKSANA_UPGRADE_STDOUT `
  -RedirectStandardError $env:OKSANA_UPGRADE_STDERR -PassThru | Out-Null
""";

/// Detached coordinator never forces a process to exit and never touches VPN
/// helpers. It waits for the current process, verifies the same signed file
/// again, runs Inno's per-user upgrade and restarts only after version checks.
Future<void> handoffWindowsUpgrade({
  required String windowsRoot,
  required File installer,
  required String expectedHash,
  required String signerPins,
  required String expectedVersion,
  VerifiedWindowsUpdateProof? publisherProof,
}) async {
  final publisherSignatureVerified = publisherProof != null;
  if (publisherProof != null &&
      !publisherProof.matches(expectedHash, expectedVersion)) {
    throw StateError('Update proof does not match installer');
  }
  if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedHash) ||
      (!publisherSignatureVerified &&
          !RegExp(r'^[a-fA-F0-9]{64}(,[a-fA-F0-9]{64}){0,3}$')
              .hasMatch(signerPins))) {
    throw StateError('Invalid update trust proof');
  }
  if (windowsUpdateHandoffActive) throw StateError('Update already running');
  final cancel = File.fromUri(installer.parent.uri.resolve('handoff-cancel'));
  final status = File.fromUri(installer.parent.uri.resolve('handoff-status'));
  windowsUpdateHandoffActive = true;
  try {
    await launchWindowsUpdateCoordinator(
      windowsRoot: windowsRoot,
      code: _coordinator,
      directory: installer.parent,
      environment: {
        'OKSANA_UPGRADE_PID': '$pid',
        'OKSANA_UPGRADE_APP': Platform.resolvedExecutable,
        'OKSANA_UPGRADE_INSTALLER': installer.path,
        'OKSANA_UPGRADE_HASH': expectedHash,
        'OKSANA_UPGRADE_PINS': signerPins,
        'OKSANA_UPGRADE_TRUST':
            publisherSignatureVerified ? 'ed25519' : 'authenticode',
        'OKSANA_UPGRADE_VERSION': expectedVersion,
        'OKSANA_UPGRADE_CANCEL': cancel.path,
        'OKSANA_UPGRADE_STATUS': status.path,
        'OKSANA_UPGRADE_ARGS': windowsUpgradeInstallerArguments.join(' '),
      },
    );
    if (!await waitForWindowsUpdateCoordinator(status)) {
      throw StateError('Windows update coordinator was not ready');
    }
    final closing = await _handoffChannel.invokeMethod<bool>('closeForUpdate');
    if (closing != true) throw StateError('App did not accept close request');
    // If Windows cancels the normal WM_CLOSE, the app may remain alive.
    // Cancel the coordinator before unlocking quick actions; it never installs
    // until the original process has actually exited.
    Timer(const Duration(seconds: 60), () async {
      try {
        await cancel.writeAsString('cancel', flush: true);
      } catch (_) {}
      windowsUpdateHandoffActive = false;
      try {
        await _handoffChannel.invokeMethod<void>('ready');
      } catch (_) {}
    });
  } catch (_) {
    // Coordinator may already exist; prevent it from installing if quit failed.
    try {
      await cancel.writeAsString('cancel', flush: true);
    } catch (_) {/* wait timeout remains */}
    windowsUpdateHandoffActive = false;
    rethrow;
  }
}

/// Fixed script: untrusted manifest strings never become PowerShell code.
const _coordinator = r'''
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$app = $env:OKSANA_UPGRADE_APP
$installer = $env:OKSANA_UPGRADE_INSTALLER
$cancel = $env:OKSANA_UPGRADE_CANCEL
$status = $env:OKSANA_UPGRADE_STATUS
$resultPath = Join-Path (Split-Path -Parent $status) 'handoff-result'
$stage = 'preflight'
$ready = $false
$expectedVersion = $env:OKSANA_UPGRADE_VERSION
$oldHash = $null
$started = $false
$verified = $false
$closed = $false
function Show-UpdateMessage([string] $message) {
  Add-Type -AssemblyName System.Windows.Forms
  [void][System.Windows.Forms.MessageBox]::Show($message, 'Oksana VPN Update')
}
function Find-Process([string] $name) {
  @(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -ieq $name })
}
function Confirm-Registration {
  $entry = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{E57CD1A2-A7D6-4EC3-B74B-12B927D88716}_is1'
  $registered = $entry.InstallLocation
  if (-not $registered) { $registered = $entry.'Inno Setup: App Path' }
  if (-not $registered) { throw 'Installed location missing.' }
  $registeredExe = [IO.Path]::GetFullPath((Join-Path $registered 'oksana_vpn_desktop.exe'))
  if ($registeredExe -ine [IO.Path]::GetFullPath($app)) { throw 'Installed location changed.' }
}
try {
  Confirm-Registration
  $oldHash = (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash
  $parent = Get-Process -Id ([int]$env:OKSANA_UPGRADE_PID) -ErrorAction Stop
  if ($parent.Path -ine $app) { throw 'Original process identity changed.' }
  # Keep the real process handle open; Get-Process alone loses ExitCode after exit.
  $null = $parent.Handle
  # Check that the detached process is functional before asking the UI to quit.
  if (@(Find-Process 'oksana_vpn_privileged_helper').Count -gt 0) { throw 'VPN helper is still running.' }
  foreach ($proxy in @(Find-Process 'xray')) {
    if (-not $proxy.Path -or (Split-Path -Parent $proxy.Path) -ieq (Split-Path -Parent $app)) { throw 'VPN process is running or its state cannot be verified.' }
  }
  if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ine $env:OKSANA_UPGRADE_HASH) { throw 'Update checksum changed.' }
  Get-Command Get-AuthenticodeSignature -ErrorAction Stop | Out-Null
  if (Test-Path -LiteralPath $cancel) { exit 1 }
  Set-Content -LiteralPath $status -Value 'ready' -Encoding ASCII
  $ready = $true
  $stage = 'wait-for-exit'
  if (-not $parent.WaitForExit(45000)) { throw 'Application did not close in time. No update was installed.' }
  $closed = $true
  if ($parent.ExitCode -ne 0) { throw 'Application did not close normally. No update was installed.' }
  if (Test-Path -LiteralPath $cancel) { exit 1 }
  $stage = 'process-check'
  # Refuse to replace an executable while a second instance may still be using it.
  if (@(Find-Process 'oksana_vpn_desktop').Count -gt 0) {
    throw 'Another Oksana VPN instance is running. Close it and retry.'
  }
  # An elevated helper may take a moment to finish its normal disconnected
  # shutdown. Never stop it. An existing or unobservable helper is a blocker.
  for ($i = 0; $i -lt 10; $i++) {
    if (@(Find-Process 'oksana_vpn_privileged_helper').Count -eq 0) { break }
    Start-Sleep -Seconds 1
  }
  if (@(Find-Process 'oksana_vpn_privileged_helper').Count -gt 0) { throw 'VPN helper is still running. No files were replaced.' }
  foreach ($proxy in @(Find-Process 'xray')) {
    if (-not $proxy.Path -or (Split-Path -Parent $proxy.Path) -ieq (Split-Path -Parent $app)) { throw 'VPN process is running or its state cannot be verified.' }
  }
  $stage = 'verify-package'
  Confirm-Registration
  if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ine $env:OKSANA_UPGRADE_HASH) { throw 'Update checksum changed.' }
  $sig = Get-AuthenticodeSignature -LiteralPath $installer
  # The Flutter process already verified Ed25519 over the exact SHA-256 passed
  # to this fixed coordinator; the digest was rechecked above. This branch is
  # distinct from Authenticode and never accepts an invalid OS signature.
  if ($env:OKSANA_UPGRADE_TRUST -eq 'ed25519') {
    if ($sig.Status -ne 'NotSigned') { throw 'Unexpected Windows signature status.' }
  } elseif ($env:OKSANA_UPGRADE_TRUST -eq 'authenticode') {
    if ($sig.Status -ne 'Valid' -or $null -eq $sig.SignerCertificate) { throw 'Update signature invalid.' }
    $pin = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($sig.SignerCertificate.RawData)).Replace('-', '')
    if (($env:OKSANA_UPGRADE_PINS -split ',') -notcontains $pin) { throw 'Unexpected update signer.' }
  } else { throw 'Unknown update trust mode.' }
  $info = (Get-Item -LiteralPath $installer).VersionInfo
  if (([string]$info.ProductName).TrimEnd([char]32) -cne 'Oksana VPN Client Setup' -or ([string]$info.FileDescription).TrimEnd([char]32) -cne 'Oksana VPN Client x64 Installer' -or ([string]$info.OriginalFilename).TrimEnd([char]32) -cne 'oksana-vpn-windows-x64-setup.exe' -or ([string]$info.ProductVersion).TrimEnd([char]32) -cne $expectedVersion) { throw 'Installer identity/version changed.' }
  $verified = $true
  if (Test-Path -LiteralPath $cancel) { exit 1 }
  $stage = 'installer-start'
  $started = $true
  $process = Start-Process -FilePath $installer -ArgumentList $env:OKSANA_UPGRADE_ARGS -PassThru -Wait
  $stage = 'installer-exit'
  if ($process.ExitCode -eq 3010) {
    Set-Content -LiteralPath $resultPath -Value 'restart-required-3010' -Encoding ASCII
    Show-UpdateMessage 'The update requires a Windows restart. Restart Windows, then open Oksana VPN.'
    exit 1
  }
  if ($process.ExitCode -ne 0) {
    $stage = 'installer-exit-' + $process.ExitCode
    throw "Installer exit code: $($process.ExitCode)." }
  $stage = 'verify-installed'
  Confirm-Registration
  $appInfo = (Get-Item -LiteralPath $app).VersionInfo
  if (([string]$appInfo.ProductName).TrimEnd([char]32) -cne 'Oksana VPN' -or ([string]$appInfo.OriginalFilename).TrimEnd([char]32) -cne 'oksana_vpn_desktop.exe' -or ([string]$appInfo.ProductVersion).TrimEnd([char]32) -cne $expectedVersion) {
    throw 'The installed application version could not be verified.'
  }
  $stage = 'restart'
  Start-Process -FilePath $app -WorkingDirectory (Split-Path -Parent $app)
  Set-Content -LiteralPath $resultPath -Value 'complete' -Encoding ASCII
  Remove-Item -LiteralPath $installer -Force -ErrorAction SilentlyContinue
} catch {
  try { Set-Content -LiteralPath $resultPath -Value ($stage + '-failed') -Encoding ASCII } catch {}
  if (-not $ready) {
    # Flutter is still open; report preflight failure through its own dialog.
    try { Set-Content -LiteralPath $status -Value 'failed' -Encoding ASCII } catch {}
    exit 1
  }
  # If we did not start the installer, the original app is still intact; reopen
  # only after the parent exited and the old executable hash remains unchanged.
  if ($closed -and -not $started -and $oldHash -and (Test-Path -LiteralPath $app) -and
      ((Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash -eq $oldHash) -and
      (@(Find-Process 'oksana_vpn_desktop').Count -eq 0)) {
    Start-Process -FilePath $app -WorkingDirectory (Split-Path -Parent $app)
  }
  if ($verified) {
    Show-UpdateMessage ('Update not confirmed. ' + $_.Exception.Message + ' Open Oksana VPN from Start and retry the update; if needed, obtain a signed installer from the official release.')
  } else {
    Show-UpdateMessage ('Update not installed. ' + $_.Exception.Message + ' Open Oksana VPN from Start and check for updates again. Do not run this downloaded file manually.')
  }
  exit 1
}
''';
