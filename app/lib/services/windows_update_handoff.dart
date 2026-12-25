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

const _handoffChannel = MethodChannel('oksanavpn/quick_actions');

/// True only while a deliberate verified handoff is waiting for normal quit.
/// The application must not accept a quick-connect action during this window.
bool windowsUpdateHandoffActive = false;

String _encodedPowerShell(String code) => base64Encode([
      for (final unit in code.codeUnits) ...[unit & 0xff, unit >> 8],
    ]);

/// Detached coordinator never forces a process to exit and never touches VPN
/// helpers. It waits for the current process, verifies the same signed file
/// again, runs Inno's per-user upgrade and restarts only after version checks.
Future<void> handoffWindowsUpgrade({
  required String powershell,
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
  windowsUpdateHandoffActive = true;
  try {
    await Process.start(
      powershell,
      [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-EncodedCommand',
        _encodedPowerShell(_coordinator)
      ],
      mode: ProcessStartMode.detached,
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
        'OKSANA_UPGRADE_ARGS': windowsUpgradeInstallerArguments.join(' '),
      },
    );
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
$app = $env:OKSANA_UPGRADE_APP
$installer = $env:OKSANA_UPGRADE_INSTALLER
$cancel = $env:OKSANA_UPGRADE_CANCEL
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
  $parent = Get-Process -Id ([int]$env:OKSANA_UPGRADE_PID) -ErrorAction SilentlyContinue
  if ($null -ne $parent) {
    if ($parent.Path -ine $app) { throw 'Original process identity changed.' }
    if (-not $parent.WaitForExit(45000)) { throw 'Application did not close in time. No update was installed.' }
  }
  $closed = $true
  if (Test-Path -LiteralPath $cancel) { exit 1 }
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
  $started = $true
  $process = Start-Process -FilePath $installer -ArgumentList $env:OKSANA_UPGRADE_ARGS -PassThru -Wait
  if ($process.ExitCode -eq 3010) {
    Show-UpdateMessage 'The update requires a Windows restart. Restart Windows, then open Oksana VPN.'
    exit 1
  }
  if ($process.ExitCode -ne 0) { throw "Installer exit code: $($process.ExitCode)." }
  Confirm-Registration
  $appInfo = (Get-Item -LiteralPath $app).VersionInfo
  if (([string]$appInfo.ProductName).TrimEnd([char]32) -cne 'Oksana VPN' -or ([string]$appInfo.OriginalFilename).TrimEnd([char]32) -cne 'oksana_vpn_desktop.exe' -or ([string]$appInfo.ProductVersion).TrimEnd([char]32) -cne $expectedVersion) {
    throw 'The installed application version could not be verified.'
  }
  Start-Process -FilePath $app -WorkingDirectory (Split-Path -Parent $app)
  Remove-Item -LiteralPath $installer -Force -ErrorAction SilentlyContinue
} catch {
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
