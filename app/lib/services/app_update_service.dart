import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'windows_update_handoff.dart';
import 'windows_update_signing.dart';

/// The release origin is part of the build, never configurable by a subscription.
const appUpdateManifestUrl =
    String.fromEnvironment('OKSANA_UPDATE_MANIFEST_URL');
const officialPlatformFeedUrl =
    'https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/platforms.json';
const _officialRepository = 'musiermoore/oksana-vpn-client';
const officialManualDownloadCatalogUrl =
    'https://api.github.com/repos/musiermoore/oksana-vpn-client/releases/latest';
const _windowsSignerSha256 =
    String.fromEnvironment('OKSANA_UPDATE_WINDOWS_SIGNER_SHA256');

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);
  final String message;
}

/// Transport-only failures can be retried once after explicit user consent.
/// Invalid metadata, hashes, redirects, signatures and TLS errors are not retries.
class AppUpdateDownloadException extends AppUpdateException {
  const AppUpdateDownloadException(super.message);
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
      required this.notes,
      this.manualMode,
      this.windowsUpdateEnvelope});
  final String target, arch, format, sha256Digest, notes;
  final AppReleaseVersion version;
  final Uri url;
  final int size;
  final String? manualMode;
  final String? windowsUpdateEnvelope;
  bool get fromDesktopCatalog => manualMode != null;
  bool get publisherSigned =>
      fromDesktopCatalog && windowsUpdateEnvelope != null;
  bool get manualOnly => fromDesktopCatalog && !publisherSigned;

  AppUpdateRelease withWindowsUpdateEnvelope(String envelope) =>
      AppUpdateRelease(
          target: target,
          arch: arch,
          version: version,
          format: format,
          url: url,
          size: size,
          sha256Digest: sha256Digest,
          notes: notes,
          manualMode: manualMode,
          windowsUpdateEnvelope: envelope);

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
/// redirects go only from an immutable platform release asset to GitHub's
/// exact release-asset CDN host. No auth or cookies are sent.
({String repository, String tag, String asset})? _githubReleaseAsset(Uri uri) {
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
  if (path[3] == 'download' &&
      RegExp(r'^(android|windows|macos)-v(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$')
          .hasMatch(path[4])) {
    return (repository: repository, tag: path[4], asset: path[5]);
  }
  return null;
}

bool _isOfficialPlatformFeed(Uri manifest) =>
    manifest.toString() == officialPlatformFeedUrl;

String? _githubManifestRepository(Uri manifest) =>
    (_isOfficialPlatformFeed(manifest) ||
            manifest.toString() == officialManualDownloadCatalogUrl)
        ? _officialRepository
        : null;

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
                '${target.platform}-v${version.name}' ||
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

/// The public catalog is only a manual-download directory, not a trusted
/// executable update feed. The exact repository, platform tag and filename
/// are bound locally; absence of publisher trust never permits auto-launch.
bool matchesOfficialManualRelease(
    AppUpdateRelease release, AppUpdateTarget target) {
  if (!release.fromDesktopCatalog ||
      release.target != target.platform ||
      release.arch != target.arch ||
      release.version.compareTo(target.version) <= 0 ||
      release.size < 1 ||
      release.size > 600 * 1024 * 1024 ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(release.sha256Digest)) {
    return false;
  }
  final name = switch ((
    release.target,
    release.arch,
    release.format,
    release.manualMode
  )) {
    ('windows', 'x64', 'installer-exe', 'unsigned-manual') =>
      'oksana-vpn-windows-x64-UNSIGNED-bootstrap.exe',
    ('windows', 'x64', 'installer-exe', 'signed') =>
      'oksana-vpn-windows-x64-setup.exe',
    ('macos', 'arm64', 'dmg', 'macos-manual') => 'oksana-vpn-macos-arm64.dmg',
    _ => null,
  };
  if (name == null) return false;
  try {
    if (AppReleaseVersion.fromSemanticVersion(release.version.name).build !=
        release.version.build) {
      return false;
    }
  } on FormatException {
    return false;
  }
  return release.url.toString() ==
      'https://github.com/$_officialRepository/releases/download/${release.target}-v${release.version.name}/$name';
}

AppUpdateRelease? selectManualDesktopRelease(
    String body, AppUpdateTarget target) {
  if (target.platform != 'windows' && target.platform != 'macos') return null;
  final decoded = jsonDecode(body);
  if (decoded is! Map ||
      decoded['tag_name'] is! String ||
      !RegExp(r'^v(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$')
          .hasMatch(decoded['tag_name'] as String) ||
      decoded['draft'] != false ||
      decoded['prerelease'] != false ||
      decoded['body'] is! String) {
    throw const FormatException('Invalid public download catalog');
  }
  final matches =
      RegExp(r'<!-- oksana-download-catalog-v2\r?\n(.*?)\r?\n-->', dotAll: true)
          .allMatches(decoded['body'] as String)
          .toList();
  if (matches.length != 1) {
    throw const FormatException('Missing or ambiguous public catalog');
  }
  final entries = jsonDecode(matches.single[1]!);
  if (entries is! List || entries.isEmpty || entries.length > 3) {
    throw const FormatException('Invalid public catalog');
  }
  final platforms = <String>{};
  AppReleaseVersion? newest;
  for (final entry in entries) {
    if (entry is! Map ||
        !const {'android', 'windows', 'macos'}.contains(entry['platform']) ||
        !platforms.add(entry['platform'] as String) ||
        entry['version'] is! String) {
      throw const FormatException('Invalid public catalog platform');
    }
    final version =
        AppReleaseVersion.fromSemanticVersion(entry['version'] as String);
    if (entry['tag'] != '${entry['platform']}-v${version.name}') {
      throw const FormatException('Invalid public catalog tag');
    }
    if (newest == null || version.compareTo(newest) > 0) newest = version;
  }
  if (decoded['tag_name'] != 'v${newest!.name}') {
    throw const FormatException('Public catalog does not match latest version');
  }
  final rows = entries
      .where((r) => r is Map && r['platform'] == target.platform)
      .toList();
  if (rows.isEmpty) return null;
  if (rows.length != 1) throw const FormatException('Ambiguous platform');
  final row = rows.single as Map;
  if (row['version'] is! String ||
      row['sha256'] is! String ||
      row['url'] is! String ||
      row['size'] is! int ||
      row['mode'] is! String ||
      row['tag'] is! String ||
      row['name'] is! String) {
    throw const FormatException('Invalid manual download metadata');
  }
  final version =
      AppReleaseVersion.fromSemanticVersion(row['version'] as String);
  if (version.compareTo(target.version) <= 0) return null;
  final url = Uri.parse(row['url'] as String);
  final release = AppUpdateRelease(
      target: target.platform,
      arch: target.arch,
      version: version,
      format: target.platform == 'windows' ? 'installer-exe' : 'dmg',
      url: url,
      size: row['size'] as int,
      sha256Digest: row['sha256'] as String,
      notes: '',
      manualMode: row['mode'] as String);
  if (!matchesOfficialManualRelease(release, target) ||
      row['tag'] != '${target.platform}-v${version.name}' ||
      row['name'] != url.pathSegments.last) {
    throw const FormatException('Untrusted manual download');
  }
  return release;
}

Map<String, Object> windowsUpdateSignedFields(AppUpdateRelease release) => {
      'schema': 1,
      'platform': release.target,
      'arch': release.arch,
      'mode': release.manualMode!,
      'version': release.version.name,
      'build': release.version.build,
      'name': release.url.pathSegments.last,
      'url': release.url.toString(),
      'size': release.size,
      'sha256': release.sha256Digest,
    };

Future<bool> matchesWindowsPublisherDescriptor(
    AppUpdateRelease release, AppUpdateTarget target, String publicKey) async {
  if (!release.publisherSigned ||
      release.target != 'windows' ||
      release.manualMode != 'unsigned-manual' ||
      !matchesOfficialManualRelease(release, target)) {
    return false;
  }
  return verifyWindowsUpdateDescriptor(release.windowsUpdateEnvelope!,
      windowsUpdateSignedFields(release), publicKey);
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
      _matchesWindowsIdentity(metadata, release);
}

bool _matchesWindowsIdentity(Map metadata, AppUpdateRelease release) =>
    _windowsVersionResource(metadata['productName']) ==
        windowsUpdateProductName &&
    _windowsVersionResource(metadata['fileDescription']) ==
        windowsUpdateFileDescription &&
    _windowsVersionResource(metadata['originalFilename']) ==
        windowsUpdateOriginalFilename &&
    _windowsVersionResource(metadata['productVersion']) ==
        release.version.toString();

bool matchesWindowsPublisherInstaller(
        Object? metadata, AppUpdateRelease release, AppUpdateTarget target) =>
    metadata is Map &&
    metadata['signatureStatus'] == 'NotSigned' &&
    release.publisherSigned &&
    release.manualMode == 'unsigned-manual' &&
    target.platform == 'windows' &&
    target.arch == 'x64' &&
    matchesOfficialManualRelease(release, target) &&
    _matchesWindowsIdentity(metadata, release);

class AppUpdateService {
  AppUpdateService(
      {String manifestUrl = appUpdateManifestUrl,
      this.manualDesktopCatalog = false,
      HttpClient Function()? clientFactory,
      Future<String> Function()? windowsUpdatePublicKeyLoader})
      : _windowsUpdatePublicKeyLoader =
            windowsUpdatePublicKeyLoader ?? loadWindowsUpdatePublicKey,
        _manifest = Uri.tryParse(manifestUrl),
        _clientFactory = clientFactory ?? HttpClient.new;
  static final instance = AppUpdateService(
      manualDesktopCatalog: appUpdateManifestUrl.isEmpty ||
          appUpdateManifestUrl == officialPlatformFeedUrl);
  final bool manualDesktopCatalog;
  final Future<String> Function() _windowsUpdatePublicKeyLoader;

  bool Function()? downloadAllowed;
  bool Function()? vpnConnected;
  Future<void> Function()? disconnectForUpdate;
  Future<void> Function(bool active)? onUpdateActivityChanged;
  String Function()? networkRoute;
  bool _updateInProgress = false;
  bool get updateInProgress => _updateInProgress;
  bool get connectedForUpdate => vpnConnected?.call() == true;

  void _requireDownloadAllowed() {
    if (downloadAllowed == null) {
      _requireInstallAllowed();
    } else if (downloadAllowed!.call() == false) {
      throw const AppUpdateException(
          'Дождитесь завершения операции VPN и повторите.');
    }
  }

  Future<void> _disconnectBeforeHandoff() async {
    if (installAllowed?.call() != false) return;
    _requireDownloadAllowed();
    if (connectedForUpdate && disconnectForUpdate != null) {
      await disconnectForUpdate!.call();
    }
    _requireInstallAllowed();
  }

  bool _sparkleInstallation = false;
  Future<void> Function(bool active)? _sparkleActivityChanged;

  bool get canUseSparkleRoute {
    try {
      return Platform.isMacOS &&
          downloadAllowed?.call() == true &&
          networkRoute?.call() == 'DIRECT';
    } catch (_) {
      return false;
    }
  }

  String get sparkleConnectionState {
    if (installAllowed?.call() == true) return 'disconnected';
    if (downloadAllowed?.call() == true && connectedForUpdate) return 'running';
    return 'unknown';
  }

  Future<bool> beginSparkleInstallation() async {
    if (_sparkleInstallation) return true;
    if (_updateInProgress || downloadAllowed?.call() != true) return false;
    _sparkleInstallation = true;
    _updateInProgress = true;
    _sparkleActivityChanged = onUpdateActivityChanged;
    try {
      await _sparkleActivityChanged?.call(true);
      return true;
    } catch (_) {
      await finishSparkleInstallation();
      return false;
    }
  }

  Future<bool> prepareSparkleHandoff() async {
    if (!await beginSparkleInstallation()) return false;
    try {
      await _disconnectBeforeHandoff();
      if (installAllowed?.call() == true) return true;
    } catch (_) {
      // Unknown/failed disconnect must never permit Sparkle to quit/install.
    }
    await finishSparkleInstallation();
    return false;
  }

  Future<void> finishSparkleInstallation() async {
    if (!_sparkleInstallation) return;
    _sparkleInstallation = false;
    _updateInProgress = false;
    final callback = _sparkleActivityChanged;
    _sparkleActivityChanged = null;
    await callback?.call(false);
  }

  bool _manualTarget(AppUpdateTarget target) =>
      manualDesktopCatalog &&
      (target.platform == 'macos' ||
          (target.platform == 'windows' &&
              windowsSignerPins(_windowsSignerSha256).isEmpty));

  bool _trustedRelease(AppUpdateRelease release, AppUpdateTarget target) =>
      release.fromDesktopCatalog
          ? _manualTarget(target) &&
              matchesOfficialManualRelease(release, target)
          : _manifestConfigured && _trustedAssetUrl(_manifest!, release.url);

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
  bool get _manifestConfigured => _manifest != null && _safeHttps(_manifest);
  bool get configured =>
      _manifestConfigured ||
      (manualDesktopCatalog && (Platform.isWindows || Platform.isMacOS));

  HttpClient _client() {
    final route = networkRoute?.call();
    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;
    if (route != null) client.findProxy = (_) => route;
    return client;
  }

  Future<HttpClientResponse> _get(HttpClient client, Uri uri,
      {Uri? authority, bool acceptMissing = false}) async {
    var current = uri;
    for (var redirects = 0; redirects <= 3; redirects++) {
      final request =
          await client.getUrl(current).timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode == HttpStatus.ok ||
          (acceptMissing && response.statusCode == HttpStatus.notFound)) {
        return response;
      }
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        final next = location == null ? null : current.resolve(location);
        if (next != null &&
            redirects < 3 &&
            canFollowAppUpdateRedirect(
                authority ?? _manifest!, current, next)) {
          await response.drain<void>().timeout(const Duration(seconds: 10));
          current = next;
          continue;
        }
      }
      if ({403, 408, 429, 451}.contains(response.statusCode) ||
          response.statusCode >= 500) {
        throw const AppUpdateDownloadException('Сервер обновлений недоступен.');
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
    final destination = target ?? await currentTarget();
    if (destination == null) {
      throw const AppUpdateException(
          'Обновления не поддерживаются на этой платформе.');
    }
    final manual = _manualTarget(destination);
    if (!manual && !_manifestConfigured) {
      throw const AppUpdateException(
          'Сервер обновлений не настроен для этой сборки.');
    }
    final origin =
        manual ? Uri.parse(officialManualDownloadCatalogUrl) : _manifest!;
    final limit = manual ? 256 * 1024 : 65536;
    final client = _client();
    try {
      final response = await _get(client, origin, authority: origin);
      if (response.contentLength > limit) {
        throw const FormatException('Manifest too large');
      }
      final elapsed = Stopwatch()..start();
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        if (bytes.length + chunk.length > limit ||
            elapsed.elapsed > const Duration(seconds: 45)) {
          throw const FormatException('Manifest too large or slow');
        }
        bytes.addAll(chunk);
      }
      if (!manual) {
        return selectAppUpdateRelease(utf8.decode(bytes), origin, destination);
      }
      final release =
          selectManualDesktopRelease(utf8.decode(bytes), destination);
      if (release == null ||
          release.target != 'windows' ||
          release.manualMode != 'unsigned-manual') {
        return release;
      }
      // Existing releases without this optional descriptor remain manual-only.
      // Invalid signatures are errors, not a fallback to executable updates.
      final descriptorUri = release.url.resolve('windows-update.json');
      final descriptor = await _get(client, descriptorUri,
          authority: origin, acceptMissing: true);
      if (descriptor.statusCode == HttpStatus.notFound) {
        await descriptor.drain<void>().timeout(const Duration(seconds: 10));
        return release;
      }
      if (descriptor.contentLength > 16384) {
        throw const FormatException('Update descriptor too large');
      }
      final descriptorBytes = <int>[];
      final descriptorTimer = Stopwatch()..start();
      await for (final chunk
          in descriptor.timeout(const Duration(seconds: 15))) {
        if (descriptorBytes.length + chunk.length > 16384 ||
            descriptorTimer.elapsed > const Duration(seconds: 45)) {
          throw const FormatException('Update descriptor too large or slow');
        }
        descriptorBytes.addAll(chunk);
      }
      final signedRelease =
          release.withWindowsUpdateEnvelope(utf8.decode(descriptorBytes));
      if (!await matchesWindowsPublisherDescriptor(
          signedRelease, destination, await _windowsUpdatePublicKeyLoader())) {
        throw const AppUpdateException(
            'Подпись обновления Windows не прошла проверку.');
      }
      return signedRelease;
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
    if (!_trustedRelease(release, target) ||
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
    final filename = release.fromDesktopCatalog
        ? release.url.pathSegments.last
        : 'OksanaVPN${release.extension}';
    final file = File.fromUri(location.uri.resolve(filename));
    HttpClient? client;
    IOSink? sink;
    var completed = false;
    try {
      client = _client();
      final response = await _get(client, release.url,
          authority: release.fromDesktopCatalog
              ? Uri.parse(officialManualDownloadCatalogUrl)
              : _manifest);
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
    } on SocketException {
      throw const AppUpdateDownloadException('Не удалось скачать обновление.');
    } on TimeoutException {
      throw const AppUpdateDownloadException(
          'Истекло время ожидания загрузки.');
    } on HttpException {
      throw const AppUpdateDownloadException(
          'Соединение при загрузке прервано.');
    } catch (_) {
      throw const AppUpdateException('Не удалось скачать обновление.');
    } finally {
      client?.close(force: true);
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

  Future<void> _verifyManualFile(File file, AppUpdateRelease release) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != release.size ||
        (await sha256.bind(file.openRead()).first).toString() !=
            release.sha256Digest) {
      throw const AppUpdateException(
          'Контрольная сумма файла обновления не совпадает.');
    }
  }

  /// Invoke only on a deliberate user action with the verified download.
  /// Android rechecks package identity/signature/version; Windows requires the
  /// build-pinned Authenticode signer. macOS opens a verified DMG; it never
  /// bypasses Gatekeeper or replaces an application by writing into /Applications.
  Future<void> install(AppUpdateRelease release, AppUpdateTarget target,
      {void Function(double)? onProgress,
      Future<bool> Function()? confirmRetryWithoutVpn}) async {
    if (_updateInProgress) {
      throw const AppUpdateException('Обновление уже выполняется.');
    }
    _requireDownloadAllowed();
    _updateInProgress = true;
    final activityChanged = onUpdateActivityChanged;
    try {
      await activityChanged?.call(true);
      _requireDownloadAllowed();
      await _installConfirmed(
          release, target, onProgress, confirmRetryWithoutVpn);
    } finally {
      _updateInProgress = false;
      await activityChanged?.call(false);
    }
  }

  Future<void> _installConfirmed(
      AppUpdateRelease release,
      AppUpdateTarget target,
      void Function(double)? onProgress,
      Future<bool> Function()? confirmRetryWithoutVpn) async {
    final publisherProof = release.publisherSigned &&
            release.target == 'windows' &&
            release.manualMode == 'unsigned-manual' &&
            matchesOfficialManualRelease(release, target)
        ? await authorizeWindowsUpdateDescriptor(
            release.windowsUpdateEnvelope!,
            windowsUpdateSignedFields(release),
            await _windowsUpdatePublicKeyLoader())
        : null;
    final publisherVerified = publisherProof != null;
    if (release.publisherSigned && !publisherVerified) {
      throw const AppUpdateException(
          'Подпись обновления Windows не прошла проверку.');
    }
    if (target.platform == 'windows' &&
        !release.manualOnly &&
        !publisherVerified &&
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
    File file;
    try {
      file = await download(release, target, onProgress: onProgress);
    } on AppUpdateDownloadException {
      if (!connectedForUpdate ||
          confirmRetryWithoutVpn == null ||
          !await confirmRetryWithoutVpn()) {
        rethrow;
      }
      await _disconnectBeforeHandoff();
      onProgress?.call(0);
      file = await download(release, target, onProgress: onProgress);
    }
    var launched = false;
    try {
      switch (target.platform) {
        case 'android':
          await _disconnectBeforeHandoff();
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
          if (release.fromDesktopCatalog) {
            // Preserve normal Windows reputation checks for network downloads.
            // A catalog entry alone never permits execution. Files written by dart:io
            // need Mark-of-the-Web before being shown to the user in Explorer.
            await File('${file.path}:Zone.Identifier')
                .writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n', flush: true);
          }
          if (release.manualOnly) {
            await _disconnectBeforeHandoff();
            await _verifyManualFile(file, release);
            _requireInstallAllowed();
            await Process.start(
                '$windowsRoot\\explorer.exe', ['/select,${file.path}'],
                mode: ProcessStartMode.detached);
            break;
          }
          // Pass the path via environment, not via a PowerShell command string.
          final signature = await Process.run(
              windowsUpdatePowerShell(windowsRoot),
              [
                '-NoProfile',
                '-NonInteractive',
                '-Command',
                r'''
$sig = Get-AuthenticodeSignature -LiteralPath $env:OKSANA_UPDATE_FILE
if ($env:OKSANA_UPDATE_TRUST -eq 'ed25519') {
  if ($sig.Status -ne 'NotSigned') { exit 1 }
  $signerHash = ''
} else {
  if ($sig.Status -ne 'Valid' -or $null -eq $sig.SignerCertificate) { exit 1 }
  $hash = [Security.Cryptography.SHA256]::Create().ComputeHash($sig.SignerCertificate.RawData)
  $signerHash = [BitConverter]::ToString($hash).Replace('-', '')
}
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
  signerSha256 = $signerHash
  signatureStatus = [string]$sig.Status
  productName = $info.ProductName
  fileDescription = $info.FileDescription
  originalFilename = $info.OriginalFilename
  productVersion = $info.ProductVersion
  installedInPlace = $inPlace
} | ConvertTo-Json -Compress
'''
              ],
              includeParentEnvironment: false,
              environment: windowsUpdatePowerShellEnvironment(windowsRoot, {
                'OKSANA_UPDATE_FILE': file.path,
                'OKSANA_UPDATE_TRUST':
                    publisherVerified ? 'ed25519' : 'authenticode',
                'OKSANA_CURRENT_EXE': Platform.resolvedExecutable
              }));
          Object? metadata;
          if (signature.exitCode == 0) {
            try {
              metadata = jsonDecode(signature.stdout.toString());
            } on FormatException {
              metadata = null;
            }
          }
          final validInstaller = publisherVerified
              ? matchesWindowsPublisherInstaller(metadata, release, target)
              : matchesWindowsUpdateInstaller(
                  metadata, release, target, _windowsSignerSha256);
          if (!validInstaller) {
            throw const AppUpdateException(
                'Подпись, продукт или версия установщика Windows не прошли проверку.');
          }
          await _disconnectBeforeHandoff();
          if (publisherVerified) {
            await _verifyManualFile(file, release);
            _requireInstallAllowed();
          }
          if (isWindowsInPlaceUpgrade(metadata)) {
            // A stopped TUN may still have an elevated idle helper holding
            // the installed executable open. Do not close the UI until the
            // helper has explicitly exited and its absence is confirmed.
            _requireInstallAllowed();
            if (!await releaseIdleWindowsUpdateHelper()) {
              throw const AppUpdateException(
                  'Не удалось завершить службу VPN для обновления. '
                  'Перезагрузите Windows и повторите обновление до подключения VPN.');
            }
            _requireInstallAllowed();
            await handoffWindowsUpgrade(
              windowsRoot: windowsRoot,
              installer: file,
              expectedHash: release.sha256Digest,
              signerPins: _windowsSignerSha256,
              publisherProof: publisherProof,
              expectedVersion: release.version.toString(),
            );
          } else {
            // Portable or unknown registration: use normal initial installation.
            if (publisherVerified) {
              final opened = await Process.run(
                  windowsUpdatePowerShell(windowsRoot),
                  [
                    '-NoProfile',
                    '-NonInteractive',
                    '-Command',
                    r"$ErrorActionPreference = 'Stop'; Start-Process -FilePath $env:OKSANA_UPDATE_FILE"
                  ],
                  includeParentEnvironment: false,
                  environment: windowsUpdatePowerShellEnvironment(
                      windowsRoot, {'OKSANA_UPDATE_FILE': file.path}));
              if (opened.exitCode != 0) {
                throw const AppUpdateException(
                    'Не удалось открыть установщик Windows.');
              }
            } else {
              await Process.start(file.path, const [],
                  mode: ProcessStartMode.detached);
            }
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
          await _disconnectBeforeHandoff();
          if (release.manualOnly) await _verifyManualFile(file, release);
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
