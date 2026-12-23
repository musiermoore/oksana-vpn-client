import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'windows_update_handoff.dart';

/// The release origin is part of the build, never configurable by a subscription.
const appUpdateManifestUrl =
    String.fromEnvironment('OKSANA_UPDATE_MANIFEST_URL');
const officialPlatformFeedUrl =
    'https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/manifest.json';
const _officialRepository = 'musiermoore/oksana-vpn-client';
const _windowsSignerSha256 =
    String.fromEnvironment('OKSANA_UPDATE_WINDOWS_SIGNER_SHA256');

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);
  final String message;
}

class AppReleaseVersion implements Comparable<AppReleaseVersion> {
  const AppReleaseVersion(this.major, this.minor, this.patch, this.build);

  factory AppReleaseVersion.parse(String version, int build) {
    final match = RegExp(
            r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$')
        .firstMatch(version);
    if (match == null || build < 1 || build > 2100000000) {
      throw const FormatException('Invalid version');
    }
    return AppReleaseVersion(int.parse(match[1]!), int.parse(match[2]!),
        int.parse(match[3]!), build);
  }

  factory AppReleaseVersion.fromSemanticVersion(String version) {
    final parsed = AppReleaseVersion.parse(version, 1);
    if ([parsed.major, parsed.minor, parsed.patch].any((n) => n > 999)) {
      throw const FormatException('Semantic version component exceeds 999');
    }
    return AppReleaseVersion(parsed.major, parsed.minor, parsed.patch,
        parsed.major * 1000000 + parsed.minor * 1000 + parsed.patch + 1);
  }

  final int major, minor, patch, build;

  @override
  int compareTo(AppReleaseVersion other) {
    for (final (a, b) in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
      (build, other.build)
    ]) {
      if (a != b) return a.compareTo(b);
    }
    return 0;
  }

  String get name => '$major.$minor.$patch';
  @override
  String toString() => '$name+$build';
}

class AppUpdateTarget {
  const AppUpdateTarget(this.platform, this.arch, this.version,
      {this.downloadDirectory});
  final String platform;
  final String arch;
  final AppReleaseVersion version;
  final String? downloadDirectory;
}

class AppUpdateRelease {
  const AppUpdateRelease(
      {required this.target,
      required this.arch,
      required this.version,
      required this.format,
      required this.url,
      required this.size,
      required this.sha256Digest,
      required this.notes});
  final String target, arch, format, sha256Digest, notes;
  final AppReleaseVersion version;
  final Uri url;
  final int size;

  String get extension => switch (format) {
        'apk' => '.apk',
        'installer-exe' => '.exe',
        'dmg' => '.dmg',
        _ => throw const FormatException('Unsupported update format'),
      };
}

bool _safeHttps(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

/// GitHub Releases is the only supported exception to the no-redirect rule.
/// The trusted initial URL must address an actual asset in the configured repo;
/// a redirect may pin `latest` to the same asset at a tag, then transition to
/// GitHub's exact release-asset CDN host. No auth or cookies are sent.
({String repository, String? tag, String asset})? _githubReleaseAsset(Uri uri) {
  if (!_safeHttps(uri) ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.hasQuery) {
    return null;
  }
  final path = uri.pathSegments;
  final segment = RegExp(r'^[A-Za-z0-9._+\-]+$');
  if (path.length != 6 ||
      path[2] != 'releases' ||
      path.any((s) => !segment.hasMatch(s) || s == '.' || s == '..')) {
    return null;
  }
  final repository = '${path[0].toLowerCase()}/${path[1].toLowerCase()}';
  if (path[3] == 'latest' && path[4] == 'download') {
    return (repository: repository, tag: null, asset: path[5]);
  }
  if (path[3] == 'download') {
    return (repository: repository, tag: path[4], asset: path[5]);
  }
  return null;
}

bool _isOfficialPlatformFeed(Uri manifest) =>
    manifest.toString() == officialPlatformFeedUrl;

String? _githubManifestRepository(Uri manifest) =>
    _isOfficialPlatformFeed(manifest)
        ? _officialRepository
        : _githubReleaseAsset(manifest)?.repository;

String _expectedReleaseTag(Uri manifest, String platform, String version) =>
    _isOfficialPlatformFeed(manifest) && platform != 'android'
        ? '$platform-v$version'
        : 'v$version';

bool _trustedAssetUrl(Uri manifest, Uri asset) {
  if (!_safeHttps(asset)) return false;
  final trustedRepository = _githubManifestRepository(manifest);
  if (trustedRepository != null) {
    return _githubReleaseAsset(asset)?.repository == trustedRepository;
  }
  return asset.origin == manifest.origin;
}

bool canFollowAppUpdateRedirect(Uri manifest, Uri current, Uri next) {
  final trustedRepository = _githubManifestRepository(manifest);
  final from = _githubReleaseAsset(current);
  if (trustedRepository == null ||
      from == null ||
      from.repository != trustedRepository ||
      !_safeHttps(next) ||
      next.port != 443) {
    return false;
  }
  final to = _githubReleaseAsset(next);
  if (to != null) {
    return to.repository == from.repository &&
        to.asset == from.asset &&
        from.tag == null &&
        to.tag != null;
  }
  // The actual GitHub asset URLs are expiring signed links on these exact hosts.
  // Disallow a subsequent redirect from the CDN, arbitrary githubusercontent
  // subdomains, other repository URLs, credentialed URLs and nonstandard ports.
  return const {
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com'
      }.contains(next.host) &&
      next.hasQuery &&
      next.pathSegments.isNotEmpty &&
      next.pathSegments.first.startsWith('github-production-release-asset');
}

/// Only release artifacts hosted on the manifest's exact HTTPS origin are trusted.
/// GitHub Releases has a narrowly validated exception for its signed CDN handoff.
AppUpdateRelease? selectAppUpdateRelease(
    String body, Uri manifest, AppUpdateTarget target) {
  if (!_safeHttps(manifest)) {
    throw const FormatException('Invalid release origin');
  }
  // macOS distribution is local/manual; this feed cannot advertise macOS
  // until a reviewed publisher verification policy is implemented.
  if (_isOfficialPlatformFeed(manifest) && target.platform == 'macos') {
    return null;
  }
  final decoded = jsonDecode(body);
  if (decoded is! Map ||
      decoded['schema'] != 1 ||
      decoded['releases'] is! List) {
    throw const FormatException('Invalid release manifest');
  }
  final candidates = <AppUpdateRelease>[];
  for (final row in decoded['releases'] as List) {
    if (row is! Map || row['platform'] != target.platform) continue;
    final arch = row['arch'];
    if (arch != target.arch &&
        !(target.platform == 'android' && arch == 'universal')) {
      continue;
    }
    final format = row['format'];
    final expectedFormat = switch (target.platform) {
      'android' => 'apk',
      'windows' => 'installer-exe',
      'macos' => 'dmg',
      _ => null,
    };
    if (format != expectedFormat ||
        row['version'] is! String ||
        row['build'] is! int ||
        row['url'] is! String ||
        row['size'] is! int ||
        row['sha256'] is! String) {
      throw const FormatException('Invalid release asset');
    }
    final version = AppReleaseVersion.parse(row['version'], row['build']);
    final url = manifest.resolve(row['url']);
    if (_githubManifestRepository(manifest) != null &&
        (_githubReleaseAsset(url)?.tag !=
                _expectedReleaseTag(manifest, target.platform, version.name) ||
            AppReleaseVersion.fromSemanticVersion(version.name).build !=
                version.build)) {
      throw const FormatException(
          'GitHub release asset must be pinned to the full version tag');
    }
    final size = row['size'] as int;
    final hash = (row['sha256'] as String).toLowerCase();
    if (!_trustedAssetUrl(manifest, url) ||
        size < 1 ||
        size > 600 * 1024 * 1024 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('Invalid release asset');
    }
    final notes = row['notes'];
    if (notes != null && (notes is! String || notes.length > 2000)) {
      throw const FormatException('Invalid release notes');
    }
    if (version.compareTo(target.version) <= 0 ||
        (target.platform == 'android' &&
            version.build <= target.version.build)) {
      continue;
    }
    candidates.add(AppUpdateRelease(
        target: target.platform,
        arch: arch as String,
        version: version,
        format: format as String,
        url: url,
        size: size,
        sha256Digest: hash,
        notes: notes as String? ?? ''));
  }
  candidates.sort((a, b) {
    final version = b.version.compareTo(a.version);
    if (version != 0) return version;
    return (a.arch == target.arch ? 0 : 1)
        .compareTo(b.arch == target.arch ? 0 : 1);
  });
  if (candidates.length > 1 &&
      candidates.first.arch == candidates[1].arch &&
      candidates.first.version.compareTo(candidates[1].version) == 0) {
    throw const FormatException('Ambiguous update assets');
  }
  return candidates.firstOrNull;
}

/// Signed Windows PE version-resource identity, bound to the exact full
/// release version. A valid same-signer installer for a different product,
/// architecture or older build must not be executable as this update.
const windowsUpdateProductName = 'Oksana VPN Client Setup';
const windowsUpdateFileDescription = 'Oksana VPN Client x64 Installer';
const windowsUpdateOriginalFilename = 'oksana-vpn-windows-x64-setup.exe';

/// Build-time allowlist only; comma-separated leaf certificate SHA-256 pins
/// support planned rollover. Any malformed pin invalidates the entire list.
Set<String> windowsSignerPins(String configured) {
  final valid = RegExp(r'^[a-fA-F0-9]{64}(,[a-fA-F0-9]{64}){0,3}$');
  if (!valid.hasMatch(configured)) return const {};
  return configured.toLowerCase().split(',').toSet();
}

// Inno Setup pads signed version-resource strings with ordinary spaces.
// Do not remove leading spaces, control characters, or Unicode whitespace.
String? _windowsVersionResource(Object? value) =>
    value is String ? value.replaceFirst(RegExp(r' +$'), '') : null;

bool matchesWindowsUpdateInstaller(Object? metadata, AppUpdateRelease release,
    AppUpdateTarget target, String expectedSigner) {
  if (metadata is! Map ||
      target.platform != 'windows' ||
      target.arch != 'x64' ||
      release.target != 'windows' ||
      release.arch != target.arch ||
      release.format != 'installer-exe' ||
      release.version.compareTo(target.version) <= 0 ||
      windowsSignerPins(expectedSigner).isEmpty) {
    return false;
  }
  final signerDigest = metadata['signerSha256'];
  return signerDigest is String &&
      windowsSignerPins(expectedSigner).contains(signerDigest.toLowerCase()) &&
      _windowsVersionResource(metadata['productName']) ==
          windowsUpdateProductName &&
      _windowsVersionResource(metadata['fileDescription']) ==
          windowsUpdateFileDescription &&
      _windowsVersionResource(metadata['originalFilename']) ==
          windowsUpdateOriginalFilename &&
      _windowsVersionResource(metadata['productVersion']) ==
          release.version.toString();
}

class AppUpdateService {
  AppUpdateService(
      {String manifestUrl = appUpdateManifestUrl,
      HttpClient Function()? clientFactory})
      : _manifest = Uri.tryParse(manifestUrl),
        _clientFactory = clientFactory ?? HttpClient.new;
  static final instance = AppUpdateService();

  /// Installed app supplies a current runtime check (disconnected only).
  /// Rechecked after download immediately before OS installer handoff.
  bool Function()? installAllowed;

  void _requireInstallAllowed() {
    if (installAllowed?.call() == false) {
      throw const AppUpdateException(
          'Отключите VPN перед установкой обновления.');
    }
  }

  static const _platformChannel = MethodChannel('oksanavpn/app_updates');
  final Uri? _manifest;
  final HttpClient Function() _clientFactory;
  bool get configured => _manifest != null && _safeHttps(_manifest);

  HttpClient _client() => _clientFactory()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false;

  Future<HttpClientResponse> _get(HttpClient client, Uri uri) async {
    var current = uri;
    for (var redirects = 0; redirects <= 3; redirects++) {
      final request =
          await client.getUrl(current).timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode == HttpStatus.ok) return response;
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        final next = location == null ? null : current.resolve(location);
        if (next != null &&
            redirects < 3 &&
            canFollowAppUpdateRedirect(_manifest!, current, next)) {
          await response.drain<void>().timeout(const Duration(seconds: 10));
          current = next;
          continue;
        }
      }
      throw const AppUpdateException('Сервер обновлений недоступен.');
    }
    throw const AppUpdateException('Слишком много перенаправлений обновления.');
  }

  Future<AppUpdateTarget?> currentTarget() async {
    if (Platform.isAndroid) {
      final info =
          await _platformChannel.invokeMapMethod<String, Object?>('info');
      if (info == null) return null;
      return AppUpdateTarget(
          'android',
          info['arch'] as String,
          AppReleaseVersion.parse(
              info['version'] as String, info['build'] as int),
          downloadDirectory: info['directory'] as String);
    }
    final platform = switch (Abi.current()) {
      Abi.windowsX64 => ('windows', 'x64'),
      Abi.macosArm64 => ('macos', 'arm64'),
      _ => null,
    };
    if (platform == null) return null;
    final asset = await rootBundle.loadString('pubspec.yaml');
    final version =
        RegExp(r'^version:[ \t]*(\d+\.\d+\.\d+)[ \t]*$', multiLine: true)
            .firstMatch(asset);
    if (version == null) return null;
    return AppUpdateTarget(platform.$1, platform.$2,
        AppReleaseVersion.fromSemanticVersion(version[1]!));
  }

  Future<AppUpdateRelease?> check({AppUpdateTarget? target}) async {
    if (!configured) {
      throw const AppUpdateException(
          'Сервер обновлений не настроен для этой сборки.');
    }
    final destination = target ?? await currentTarget();
    if (destination == null) {
      throw const AppUpdateException(
          'Обновления не поддерживаются на этой платформе.');
    }
    final client = _client();
    try {
      final response = await _get(client, _manifest!);
      if (response.contentLength > 65536) {
        throw const FormatException('Manifest too large');
      }
      final elapsed = Stopwatch()..start();
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        if (bytes.length + chunk.length > 65536 ||
            elapsed.elapsed > const Duration(seconds: 45)) {
          throw const FormatException('Manifest too large or slow');
        }
        bytes.addAll(chunk);
      }
      return selectAppUpdateRelease(utf8.decode(bytes), _manifest, destination);
    } on AppUpdateException {
      rethrow;
    } on FormatException {
      throw const AppUpdateException('Некорректный манифест обновлений.');
    } catch (_) {
      throw const AppUpdateException('Не удалось проверить обновления.');
    } finally {
      client.close(force: true);
    }
  }

  /// Streams the file to private temporary storage, verifies every byte before
  /// handoff. No filename, installer arguments or executable path are supplied
  /// by the manifest.
  Future<File> download(AppUpdateRelease release, AppUpdateTarget target,
      {void Function(double)? onProgress}) async {
    if (!configured ||
        !_trustedAssetUrl(_manifest!, release.url) ||
        release.target != target.platform ||
        release.version.compareTo(target.version) <= 0) {
      throw const AppUpdateException('Недоверенный файл обновления.');
    }
    final expectedFormat = switch (target.platform) {
      'android' => 'apk',
      'windows' => 'installer-exe',
      'macos' => 'dmg',
      _ => null,
    };
    if (release.format != expectedFormat) {
      throw const AppUpdateException('Недоверенный файл обновления.');
    }
    if (release.arch != target.arch &&
            !(target.platform == 'android' && release.arch == 'universal') ||
        release.size < 1 ||
        release.size > 600 * 1024 * 1024 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(release.sha256Digest) ||
        (target.platform == 'android' &&
            release.version.build <= target.version.build)) {
      throw const AppUpdateException('Недоверенный файл обновления.');
    }
    final base = target.downloadDirectory == null
        ? Directory.systemTemp
        : Directory(target.downloadDirectory!);
    await base.create(recursive: true);
    final location = await base.createTemp('oksana-update-');
    final file =
        File.fromUri(location.uri.resolve('OksanaVPN${release.extension}'));
    final client = _client();
    IOSink? sink;
    var completed = false;
    try {
      final response = await _get(client, release.url);
      if (response.contentLength != -1 &&
          response.contentLength != release.size) {
        throw const AppUpdateException('Размер файла обновления не совпадает.');
      }
      sink = file.openWrite();
      var count = 0;
      var pendingWrite = 0;
      final elapsed = Stopwatch()..start();
      await for (final bytes in response.timeout(const Duration(seconds: 30))) {
        count += bytes.length;
        if (count > release.size) {
          throw const AppUpdateException(
              'Размер файла обновления не совпадает.');
        }
        if (elapsed.elapsed > const Duration(minutes: 30)) {
          throw const AppUpdateException(
              'Превышено время загрузки обновления.');
        }
        sink.add(bytes);
        pendingWrite += bytes.length;
        if (pendingWrite >= 4 * 1024 * 1024) {
          await sink.flush();
          pendingWrite = 0;
        }
        onProgress?.call(count / release.size);
      }
      await sink.close();
      sink = null;
      if (count != release.size ||
          (await sha256.bind(file.openRead()).first).toString() !=
              release.sha256Digest) {
        throw const AppUpdateException(
            'Контрольная сумма файла обновления не совпадает.');
      }
      completed = true;
      return file;
    } on AppUpdateException {
      rethrow;
    } catch (_) {
      throw const AppUpdateException('Не удалось скачать обновление.');
    } finally {
      client.close(force: true);
      try {
        await sink?.close();
      } catch (_) {/* best effort */}
      if (!completed) {
        try {
          await location.delete(recursive: true);
        } catch (_) {/* best effort */}
      }
    }
  }

  /// Invoke only on a deliberate user action with the verified download.
  /// Android rechecks package identity/signature/version; Windows requires the
  /// build-pinned Authenticode signer. macOS opens a verified DMG; it never
  /// bypasses Gatekeeper or replaces an application by writing into /Applications.
  Future<void> install(AppUpdateRelease release, AppUpdateTarget target,
      {void Function(double)? onProgress}) async {
    _requireInstallAllowed();
    if (target.platform == 'windows' &&
        windowsSignerPins(_windowsSignerSha256).isEmpty) {
      throw const AppUpdateException(
          'Для этой сборки не настроена подпись установщика Windows.');
    }
    if (target.platform == 'android') {
      try {
        final permitted =
            await _platformChannel.invokeMethod<bool>('prepareInstall');
        if (permitted != true) {
          throw const AppUpdateException(
              'Разрешите установку из этого приложения в настройках Android и повторите.');
        }
      } on AppUpdateException {
        rethrow;
      } catch (_) {
        throw const AppUpdateException(
            'Не удалось проверить разрешение установки Android.');
      }
    }
    final file = await download(release, target, onProgress: onProgress);
    var launched = false;
    try {
      _requireInstallAllowed();
      switch (target.platform) {
        case 'android':
          final result =
              await _platformChannel.invokeMethod<String>('install', {
            'path': file.path,
            'build': release.version.build,
            'version': release.version.name,
            'sha256': release.sha256Digest,
          });
          if (result != 'installer_opened') {
            throw const AppUpdateException(
                'Не удалось открыть установщик Android.');
          }
        case 'windows':
          final windowsRoot = Platform.environment['SystemRoot'];
          if (windowsRoot == null || windowsRoot.isEmpty) {
            throw const AppUpdateException(
                'Не удалось проверить подпись установщика.');
          }
          // Pass the path via environment, not via a PowerShell command string.
          final signature = await Process.run(
              '$windowsRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
              [
                '-NoProfile',
                '-NonInteractive',
                '-Command',
                r'''
$sig = Get-AuthenticodeSignature -LiteralPath $env:OKSANA_UPDATE_FILE
if ($sig.Status -ne 'Valid' -or $null -eq $sig.SignerCertificate) { exit 1 }
$hash = [Security.Cryptography.SHA256]::Create().ComputeHash($sig.SignerCertificate.RawData)
$info = (Get-Item -LiteralPath $env:OKSANA_UPDATE_FILE).VersionInfo
$inPlace = $false
try {
  $entry = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{E57CD1A2-A7D6-4EC3-B74B-12B927D88716}_is1' -ErrorAction Stop
  $registered = $entry.InstallLocation
  if (-not $registered) { $registered = $entry.'Inno Setup: App Path' }
  if ($registered) {
    $registeredExe = [IO.Path]::GetFullPath((Join-Path $registered 'oksana_vpn_desktop.exe'))
    $inPlace = $registeredExe -ieq [IO.Path]::GetFullPath($env:OKSANA_CURRENT_EXE)
  }
} catch { $inPlace = $false }
@{
  signerSha256 = [BitConverter]::ToString($hash).Replace('-', '')
  productName = $info.ProductName
  fileDescription = $info.FileDescription
  originalFilename = $info.OriginalFilename
  productVersion = $info.ProductVersion
  installedInPlace = $inPlace
} | ConvertTo-Json -Compress
'''
              ],
              environment: {
                'OKSANA_UPDATE_FILE': file.path,
                'OKSANA_CURRENT_EXE': Platform.resolvedExecutable
              });
          Object? metadata;
          if (signature.exitCode == 0) {
            try {
              metadata = jsonDecode(signature.stdout.toString());
            } on FormatException {
              metadata = null;
            }
          }
          if (!matchesWindowsUpdateInstaller(
              metadata, release, target, _windowsSignerSha256)) {
            throw const AppUpdateException(
                'Подпись, продукт или версия установщика Windows не прошли проверку.');
          }
          _requireInstallAllowed();
          if (isWindowsInPlaceUpgrade(metadata)) {
            await handoffWindowsUpgrade(
              powershell:
                  '$windowsRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
              installer: file,
              expectedHash: release.sha256Digest,
              signerPins: _windowsSignerSha256,
              expectedVersion: release.version.toString(),
            );
          } else {
            // Portable or unknown registration: use normal initial installation.
            await Process.start(file.path, const [],
                mode: ProcessStartMode.detached);
          }
        case 'macos':
          // Network downloads created by dart:io do not acquire a Finder
          // quarantine automatically. Preserve normal Gatekeeper behavior.
          final timestamp =
              (DateTime.now().millisecondsSinceEpoch ~/ 1000).toRadixString(16);
          final quarantine = await Process.run('/usr/bin/xattr', [
            '-w',
            'com.apple.quarantine',
            '0081;$timestamp;OksanaVPN;',
            file.path
          ]);
          if (quarantine.exitCode != 0) {
            throw const AppUpdateException(
                'Не удалось безопасно подготовить образ macOS.');
          }
          _requireInstallAllowed();
          final result = await Process.run('/usr/bin/open', [file.path]);
          if (result.exitCode != 0) {
            throw const AppUpdateException(
                'Не удалось открыть образ обновления macOS.');
          }
        default:
          throw const AppUpdateException('Установка не поддерживается.');
      }
      launched = true;
    } on AppUpdateException {
      rethrow;
    } on PlatformException catch (error) {
      throw AppUpdateException(switch (error.code) {
        'vpn_active' => 'Отключите VPN перед установкой обновления.',
        'install_permission' =>
          'Разрешите установку из этого приложения в настройках Android и повторите.',
        'signature_mismatch' =>
          'Обновление Android подписано другим ключом. Установка отменена.',
        'version_mismatch' =>
          'Версия или пакет обновления Android не совпадают.',
        _ => 'Не удалось открыть установщик.',
      });
    } catch (_) {
      throw const AppUpdateException('Не удалось открыть установщик.');
    } finally {
      if (!launched) {
        try {
          await file.parent.delete(recursive: true);
        } catch (_) {/* best effort */}
      }
    }
  }
}
