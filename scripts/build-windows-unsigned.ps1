# Explicit manual-only distribution. Never embeds the update feed or pins.
param([string] $OutputDirectory = 'build/release')
$ErrorActionPreference = 'Stop'
if (-not (Test-Path "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe") -and -not (Get-Command ISCC.exe -ErrorAction SilentlyContinue)) {
  choco install innosetup -y --no-progress
  if ($LASTEXITCODE -ne 0) { throw 'Inno Setup installation failed.' }
}
./scripts/build-windows.ps1 -Architecture x64 -Installer -UpdateManifestUrl '' -UpdateSignerSha256 ''
$setup = (Resolve-Path 'build/release/oksana-vpn-windows-x64-setup.exe').Path
$expected = python scripts/release_version.py full
if ($LASTEXITCODE -ne 0) { throw 'Invalid release version.' }
if ((Get-AuthenticodeSignature -LiteralPath $setup).Status -ne 'NotSigned') { throw 'Unsigned installer unexpectedly signed.' }
$info = (Get-Item -LiteralPath $setup).VersionInfo
Write-Host ('Expected installer version: ' + $expected)
$info | Select-Object ProductName,FileDescription,OriginalFilename,ProductVersion,FileVersion | Format-List | Out-String | Write-Host
if (([string]$info.ProductName).TrimEnd([char]32) -cne 'Oksana VPN Client Setup' -or ([string]$info.FileDescription).TrimEnd([char]32) -cne 'Oksana VPN Client x64 Installer' -or ([string]$info.OriginalFilename).TrimEnd([char]32) -cne 'oksana-vpn-windows-x64-setup.exe' -or ([string]$info.ProductVersion).TrimEnd([char]32) -cne $expected) { throw 'Unsigned installer identity/version mismatch.' }
# Ephemeral CI-only smoke: install files, never run the app/VPN, uninstall.
$smoke = Join-Path $env:RUNNER_TEMP 'oksana-preview-smoke'
$proc = Start-Process -FilePath $setup -ArgumentList @('/SP-', '/VERYSILENT', '/NORESTART', '/NOCLOSEAPPLICATIONS', '/NOICONS', ('/DIR="' + $smoke + '"')) -Wait -PassThru
if ($proc.ExitCode -ne 0) { throw "Installer smoke failed: $($proc.ExitCode)" }
try {
  foreach ($name in @('oksana_vpn_desktop.exe', 'oksana_vpn_privileged_helper.exe', 'xray.exe', 'wintun.dll', 'geoip.dat', 'geosite.dat', 'LICENSE-Oksana-VPN-Client.txt', 'LICENSE-Xray-core.txt', 'LICENSE-Wintun.txt', 'LICENSE-Inno-Setup.txt', 'THIRD_PARTY_NOTICES.md', 'licenses\libXray-MIT.txt')) {
    if (-not (Test-Path -LiteralPath (Join-Path $smoke $name))) { throw "Installed payload missing: $name" }
  }
  $appInfo = (Get-Item -LiteralPath (Join-Path $smoke 'oksana_vpn_desktop.exe')).VersionInfo
  $appInfo | Select-Object ProductName,OriginalFilename,ProductVersion,FileVersion | Format-List | Out-String | Write-Host
  if (([string]$appInfo.ProductVersion).TrimEnd([char]32) -cne $expected) { throw 'Installed app version mismatch.' }
} finally {
  $uninstaller = Join-Path $smoke 'unins000.exe'
  if (Test-Path -LiteralPath $uninstaller) {
    $removed = Start-Process -FilePath $uninstaller -ArgumentList @('/VERYSILENT', '/NORESTART') -Wait -PassThru
    if ($removed.ExitCode -ne 0) { throw 'Installer uninstall smoke failed.' }
  } else { throw 'Smoke uninstall missing.' }
}
New-Item -ItemType Directory -Force $OutputDirectory | Out-Null
Move-Item build/release/oksana-vpn-windows-x64-setup.exe (Join-Path $OutputDirectory 'oksana-vpn-windows-x64-UNSIGNED-bootstrap.exe')
