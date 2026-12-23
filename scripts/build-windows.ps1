param(
    [ValidateSet('x64')]
    [string] $Architecture = 'x64',
    [switch] $Installer,
    [string] $UpdateManifestUrl = $env:OKSANA_UPDATE_MANIFEST_URL,
    [string] $UpdateSignerSha256 = $env:OKSANA_UPDATE_WINDOWS_SIGNER_SHA256
)

$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'Windows releases must be built on Windows with the Visual C++ toolchain.'
}

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repositoryRoot
$appRoot = Join-Path $repositoryRoot 'app'

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    if ($env:FLUTTER_ROOT -and (Test-Path (Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'))) {
        $env:PATH = "$(Join-Path $env:FLUTTER_ROOT 'bin');$env:PATH"
    } else {
        throw 'Flutter is not on PATH. Install Flutter and restart PowerShell.'
    }
}

& (Join-Path $repositoryRoot 'scripts\prepare-windows-runtime.ps1')

$bundleDirectory = Join-Path $appRoot "build\windows\$Architecture\runner\Release"
$executablePath = Join-Path $bundleDirectory 'oksana_vpn_desktop.exe'
$releaseDirectory = Join-Path $repositoryRoot 'build\release'
$archivePath = Join-Path $releaseDirectory "oksana-vpn-windows-$Architecture.zip"

Push-Location $appRoot
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) {
        throw 'flutter pub get failed.'
    }

    $buildDefines = @()
    if ($UpdateManifestUrl) {
        $uri = [Uri] $UpdateManifestUrl
        if ($uri.Scheme -ne 'https' -or -not $uri.IsAbsoluteUri -or $uri.UserInfo -or $uri.Fragment) {
            throw 'Update manifest must be an absolute HTTPS URL without user info or fragment.'
        }
        if ($UpdateSignerSha256 -notmatch '^[a-fA-F0-9]{64}(,[a-fA-F0-9]{64}){0,3}$') {
            throw 'Windows update-enabled builds require a pinned SHA-256 Authenticode signer fingerprint.'
        }
        $buildDefines += "--dart-define=OKSANA_UPDATE_MANIFEST_URL=$UpdateManifestUrl"
        $buildDefines += "--dart-define=OKSANA_UPDATE_WINDOWS_SIGNER_SHA256=$UpdateSignerSha256"
    }
    $versionLine = Get-Content pubspec.yaml | Where-Object { $_ -match '^version:[ \t]*(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})[ \t]*$' } | Select-Object -First 1
    if ($versionLine -notmatch '^version:[ \t]*(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})[ \t]*$') { throw 'Invalid plain pubspec semantic version.' }
    $appVersion = "$($Matches[1]).$($Matches[2]).$($Matches[3])"
    $buildNumber = [int]$Matches[1] * 1000000 + [int]$Matches[2] * 1000 + [int]$Matches[3] + 1
    $fullVersion = "$appVersion+$buildNumber"
    flutter build windows --release "--build-name=$appVersion" "--build-number=$buildNumber" @buildDefines
    if ($LASTEXITCODE -ne 0) {
        throw 'Flutter Windows release build failed.'
    }
} finally { Pop-Location }

if (-not (Test-Path $executablePath)) {
    throw "Build succeeded but the expected executable was not found: $executablePath"
}

# Make original client and third-party notices directly accessible after installation,
# in addition to the copies embedded in the Flutter assets.
Copy-Item -LiteralPath (Join-Path $repositoryRoot 'LICENSE') -Destination (Join-Path $bundleDirectory 'LICENSE-Oksana-VPN-Client.txt') -Force
Copy-Item -LiteralPath (Join-Path $appRoot 'THIRD_PARTY_NOTICES.md') -Destination $bundleDirectory -Force
Copy-Item -LiteralPath (Join-Path $appRoot 'licenses') -Destination $bundleDirectory -Recurse -Force

New-Item -ItemType Directory -Path $releaseDirectory -Force | Out-Null
if (Test-Path $archivePath) {
    Remove-Item $archivePath -Force
}
Compress-Archive -Path (Join-Path $bundleDirectory '*') -DestinationPath $archivePath

Write-Host "Windows release bundle created: $archivePath"

if ($Installer) {
    # Chocolatey adds an ISCC.exe shim to PATH. Resolve the real compiler
    # and its sibling license together, never package the shim's directory.
    $isccCandidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
        (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source
    )
    $iscc = $isccCandidates | Where-Object {
        $_ -and (Test-Path -LiteralPath $_) -and
            (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $_) 'license.txt'))
    } | Select-Object -First 1
    if (-not $iscc) {
        throw 'Inno Setup 6 (real ISCC.exe and sibling license.txt) is required. Install it from the official publisher.'
    }
    $innoLicense = Join-Path (Split-Path -Parent $iscc) 'license.txt'
    Copy-Item -LiteralPath $innoLicense -Destination (Join-Path $bundleDirectory 'LICENSE-Inno-Setup.txt') -Force
    & $iscc "/DBundleDir=$bundleDirectory" "/DOutputDir=$releaseDirectory" "/DAppVersion=$appVersion" "/DFullVersion=$fullVersion" (Join-Path $PSScriptRoot 'windows-installer.iss')
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup build failed.' }
    $installerPath = Join-Path $releaseDirectory 'oksana-vpn-windows-x64-setup.exe'
    if (-not (Test-Path $installerPath)) { throw 'Installer is missing.' }
    Write-Host "Windows setup created (sign before distributing): $installerPath"
}
