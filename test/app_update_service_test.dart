import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/app_update_service.dart';

const _target =
    AppUpdateTarget('android', 'arm64-v8a', AppReleaseVersion(0, 1, 0, 7));
final _origin =
    Uri.parse('https://updates.example.test/releases/manifest.json');
final _data = utf8.encode('fixture APK, never installed');

Map<String, Object> _asset(
        {String arch = 'arm64-v8a',
        String version = '0.2.0',
        int build = 8,
        String url = 'app.apk',
        String platform = 'android',
        String format = 'apk',
        int? size,
        String? hash}) =>
    {
      'platform': platform,
      'arch': arch,
      'version': version,
      'build': build,
      'url': url,
      'format': format,
      'size': size ?? _data.length,
      'sha256': hash ?? sha256.convert(_data).toString(),
    };
String _manifest(List<Map<String, Object>> assets) =>
    jsonEncode({'schema': 1, 'releases': assets});

void main() {
  test(
      'semantic build mapping is monotonic, bounded, and legacy upgrade increases',
      () {
    expect(AppReleaseVersion.fromSemanticVersion('0.2.0').build, 2001);
    expect(
        AppReleaseVersion.fromSemanticVersion('0.2.0').build, greaterThan(1));
    expect(AppReleaseVersion.fromSemanticVersion('1.0.0').build,
        greaterThan(AppReleaseVersion.fromSemanticVersion('0.999.999').build));
    expect(
        AppReleaseVersion.fromSemanticVersion('999.999.999').build, 1000000000);
    expect(() => AppReleaseVersion.fromSemanticVersion('0.1000.0'),
        throwsFormatException);
    expect(() => AppReleaseVersion.fromSemanticVersion('0.02.0'),
        throwsFormatException);
  });

  test(
      'selects latest supported platform and ABI, exact ABI outranks universal',
      () {
    final release = selectAppUpdateRelease(
        _manifest([
          _asset(arch: 'x86_64', version: '2.0.0', build: 20),
          _asset(
              platform: 'windows',
              arch: 'x64',
              format: 'installer-exe',
              version: '2.0.0'),
          _asset(arch: 'universal'),
          _asset(),
          _asset(version: '0.1.1'),
        ]),
        _origin,
        _target)!;
    expect(release.arch, 'arm64-v8a');
    expect(release.version.toString(), '0.2.0+8');
    expect(release.url.toString(),
        'https://updates.example.test/releases/app.apk');
  });

  test('manual-only Windows release is safely omitted from the update feed',
      () {
    const windows =
        AppUpdateTarget('windows', 'x64', AppReleaseVersion(0, 2, 0, 2001));
    const macos =
        AppUpdateTarget('macos', 'arm64', AppReleaseVersion(0, 2, 0, 2001));
    final manifest = _manifest([
      _asset(arch: 'universal', version: '0.2.1', build: 2002),
      _asset(
          platform: 'macos',
          arch: 'arm64',
          format: 'dmg',
          version: '0.2.1',
          build: 2002,
          url: 'app.dmg'),
    ]);
    expect(selectAppUpdateRelease(manifest, _origin, windows), isNull);
    expect(
        selectAppUpdateRelease(manifest, _origin, _target)?.version.toString(),
        '0.2.1+2002');
    expect(selectAppUpdateRelease(manifest, _origin, macos)?.version.toString(),
        '0.2.1+2002');
    final androidOnly = _manifest([
      _asset(arch: 'universal', version: '0.2.1', build: 2002),
    ]);
    expect(selectAppUpdateRelease(androidOnly, _origin, windows), isNull);
    expect(selectAppUpdateRelease(androidOnly, _origin, macos), isNull);
    expect(
        selectAppUpdateRelease(androidOnly, _origin, _target)
            ?.version
            .toString(),
        '0.2.1+2002');
    expect(AppUpdateService(manifestUrl: '').configured, isFalse);
  });

  test('no downgrade or same release, Android build must increase', () {
    expect(
        selectAppUpdateRelease(
            _manifest([
              _asset(version: '0.1.0', build: 7),
              _asset(version: '0.0.9', build: 20),
              _asset(version: '0.9.9', build: 6),
            ]),
            _origin,
            _target),
        isNull);
    expect(
        selectAppUpdateRelease(_manifest([_asset(version: '0.1.0', build: 8)]),
                _origin, _target)
            ?.version
            .build,
        8);
  });

  test('rejects malformed, cross-origin and non-HTTPS assets', () {
    for (final row in [
      _asset(url: 'http://updates.example.test/file.apk'),
      _asset(url: 'https://updates.example.test.attacker.test/file.apk'),
      _asset(url: '//other.example.test/file.apk'),
      _asset(url: 'https://someone@updates.example.test/file.apk'),
      _asset(url: 'app.apk#ignored'),
      _asset(url: 'https://updates.example.test:8443/app.apk'),
      _asset(hash: 'bad'),
      _asset(size: 0),
      _asset(size: 999999999),
      _asset(format: 'installer-exe'),
      _asset(version: 'latest'),
    ]) {
      expect(() => selectAppUpdateRelease(_manifest([row]), _origin, _target),
          throwsFormatException);
    }
  });

  test(
      'GitHub release asset must use exact repository and immutable version tag',
      () {
    final github = Uri.parse(
        'https://github.com/musiermoore/oksana-vpn-client/releases/latest/download/manifest.json');
    const base = 'https://github.com/musiermoore/oksana-vpn-client/releases';
    final good = _asset(url: '$base/download/v0.2.0/app.apk', build: 2001);
    expect(
        selectAppUpdateRelease(_manifest([good]), github, _target)
            ?.version
            .build,
        2001);
    for (final url in [
      '$base/latest/download/app.apk',
      '$base/download/v0.2.1/app.apk',
      'https://github.com/other/oksana-vpn-client/releases/download/v0.2.0/app.apk',
      'https://github.com/musiermoore/other/releases/download/v0.2.0/app.apk',
      '$base/download/v0.2.0/app.apk?foo=bar',
      'https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/blob?sig=x',
    ]) {
      expect(
          () => selectAppUpdateRelease(
              _manifest([_asset(url: url, build: 2001)]), github, _target),
          throwsFormatException);
    }
  });

  test('official platform feed pins each platform to its independent version',
      () {
    final feed = Uri.parse(officialPlatformFeedUrl);
    const base = 'https://github.com/musiermoore/oksana-vpn-client/releases';
    const windows =
        AppUpdateTarget('windows', 'x64', AppReleaseVersion(0, 2, 1, 2002));
    final android = _asset(
        arch: 'universal',
        version: '0.2.2',
        build: 2003,
        url: '$base/download/v0.2.2/oksana-vpn-android.apk');
    final win = _asset(
        platform: 'windows',
        arch: 'x64',
        format: 'installer-exe',
        version: '0.2.3',
        build: 2004,
        url: '$base/download/windows-v0.2.3/oksana-vpn-windows-x64-setup.exe');
    final manifest = _manifest([android, win]);
    expect(selectAppUpdateRelease(manifest, feed, _target)?.version.toString(),
        '0.2.2+2003');
    expect(selectAppUpdateRelease(manifest, feed, windows)?.version.toString(),
        '0.2.3+2004');
    for (final url in [
      '$base/download/v0.2.3/oksana-vpn-windows-x64-setup.exe',
      '$base/download/windows-v0.2.2/oksana-vpn-windows-x64-setup.exe',
      '$base/latest/download/oksana-vpn-windows-x64-setup.exe',
      'https://github.com/other/repo/releases/download/windows-v0.2.3/installer.exe',
      'https://raw.githubusercontent.com/musiermoore/oksana-vpn-client/update-feed/app.exe',
    ]) {
      expect(
          () => selectAppUpdateRelease(
              _manifest([
                {...win, 'url': url}
              ]),
              feed,
              windows),
          throwsFormatException);
    }
    final wrongFeed =
        Uri.parse(officialPlatformFeedUrl.replaceFirst('update-feed', 'main'));
    expect(() => selectAppUpdateRelease(manifest, wrongFeed, windows),
        throwsFormatException);
    final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/blob?sig=x');
    expect(
        canFollowAppUpdateRedirect(feed, Uri.parse(win['url']! as String), cdn),
        isTrue);
    expect(canFollowAppUpdateRedirect(feed, feed, cdn), isFalse);
    const macos =
        AppUpdateTarget('macos', 'arm64', AppReleaseVersion(0, 2, 1, 2002));
    final manualMac = _asset(
        platform: 'macos',
        arch: 'arm64',
        format: 'dmg',
        version: '0.2.3',
        build: 2004,
        url: '$base/download/macos-v0.2.3/oksana-vpn-macos-arm64.dmg');
    expect(selectAppUpdateRelease(_manifest([manualMac]), feed, macos), isNull);
    expect(
        canFollowAppUpdateRedirect(
            wrongFeed, Uri.parse(win['url']! as String), cdn),
        isFalse);
  });

  test(
      'GitHub redirects permit only same asset pinning and exact HTTPS release CDN',
      () {
    const base = 'https://github.com/musiermoore/oksana-vpn-client/releases';
    final latest = Uri.parse('$base/latest/download/manifest.json');
    final tag = Uri.parse('$base/download/v0.2.0/manifest.json');
    final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/blob?sig=example');
    expect(canFollowAppUpdateRedirect(latest, latest, tag), isTrue);
    expect(canFollowAppUpdateRedirect(latest, tag, cdn), isTrue);
    expect(canFollowAppUpdateRedirect(latest, latest, cdn), isTrue);
    expect(canFollowAppUpdateRedirect(latest, cdn, cdn), isFalse);
    expect(canFollowAppUpdateRedirect(_origin, _origin, cdn), isFalse);
    for (final invalid in [
      '$base/download/v0.2.0/app.apk',
      'https://github.com/other/repo/releases/download/v0.2.0/manifest.json',
      'https://github.com/musiermoore/oksana-vpn-client/issues',
      'https://release-assets.githubusercontent.com.attacker.test/github-production-release-asset-2e65be/blob?sig=example',
      'https://raw.githubusercontent.com/github-production-release-asset-2e65be/blob?sig=example',
      'http://release-assets.githubusercontent.com/github-production-release-asset-2e65be/blob?sig=example',
      'https://release-assets.githubusercontent.com:8443/github-production-release-asset-2e65be/blob?sig=example',
      'https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/blob',
      'https://release-assets.githubusercontent.com/not-release?sig=example',
    ]) {
      expect(canFollowAppUpdateRedirect(latest, latest, Uri.parse(invalid)),
          isFalse);
    }
    expect(canFollowAppUpdateRedirect(latest, tag, latest), isFalse);
  });

  test('checks GitHub manifest through narrowly validated redirect chain',
      () async {
    const base = 'https://github.com/musiermoore/oksana-vpn-client/releases';
    final latest = Uri.parse('$base/latest/download/manifest.json');
    final tag = Uri.parse('$base/download/v0.2.0/manifest.json');
    final cdn = Uri.parse(
        'https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/blob?sig=example');
    final client = _Client.chain([
      _Response([], statusCode: HttpStatus.found, redirect: tag.toString()),
      _Response([], statusCode: HttpStatus.found, redirect: cdn.toString()),
      _Response(utf8.encode(_manifest(
          [_asset(url: '$base/download/v0.2.0/app.apk', build: 2001)]))),
    ]);
    final service = AppUpdateService(
        manifestUrl: latest.toString(), clientFactory: () => client);
    expect((await service.check(target: _target))?.version.build, 2001);
    expect(client.urls, [latest, tag, cdn]);
    expect(
        client.requests.every((request) => !request.followRedirects), isTrue);
  });

  test('fails closed on ambiguous same-architecture release', () {
    expect(
        () => selectAppUpdateRelease(
            _manifest([_asset(), _asset(url: 'other.apk')]), _origin, _target),
        throwsFormatException);
  });

  test('Windows signer metadata binds the full version and product identity',
      () {
    const windows =
        AppUpdateTarget('windows', 'x64', AppReleaseVersion(1, 0, 0, 7));
    final release = selectAppUpdateRelease(
        _manifest([
          _asset(
              platform: 'windows',
              arch: 'x64',
              format: 'installer-exe',
              version: '1.0.1',
              build: 8),
        ]),
        _origin,
        windows)!;
    final pin = List.filled(64, 'a').join();
    final metadata = <String, Object>{
      'signerSha256': pin.toUpperCase(),
      'productName': windowsUpdateProductName,
      'fileDescription': windowsUpdateFileDescription,
      'originalFilename': windowsUpdateOriginalFilename,
      'productVersion': '1.0.1+8',
    };
    expect(
        matchesWindowsUpdateInstaller(metadata, release, windows, pin), isTrue);
    final padded = <String, Object>{
      ...metadata,
      for (final field in [
        'productName',
        'fileDescription',
        'originalFilename',
        'productVersion'
      ])
        field: '${metadata[field]}   ',
    };
    expect(
        matchesWindowsUpdateInstaller(padded, release, windows, pin), isTrue);
    for (final modification in <Map<String, Object>>[
      {'productName': ' Oksana VPN Client Setup'},
      {'productVersion': '1.0.1+8\t'},
      {'productVersion': '1.0.1+8\u00a0'},
      {'signerSha256': List.filled(64, 'b').join()},
      {'productName': 'Unrelated same-publisher installer'},
      {'fileDescription': 'Oksana VPN Client ARM Installer'},
      {'originalFilename': 'other.exe'},
      {'productVersion': '1.0.0+7'},
      {'productVersion': '1.0.1+7'},
      {'productVersion': '1.0.1'},
      {'productVersion': '1.0.1+9'},
    ]) {
      expect(
          matchesWindowsUpdateInstaller(
              {...metadata, ...modification}, release, windows, pin),
          isFalse);
    }
    expect(
        matchesWindowsUpdateInstaller(
            metadata,
            release,
            const AppUpdateTarget(
                'windows', 'x64', AppReleaseVersion(1, 0, 1, 8)),
            pin),
        isFalse);
    expect(
        matchesWindowsUpdateInstaller(metadata, release, windows, ''), isFalse);
    expect(matchesWindowsUpdateInstaller(null, release, windows, pin), isFalse);
  });

  test('Windows release signer pins support only explicit planned rollover',
      () {
    final oldPin = List.filled(64, 'a').join();
    final newPin = List.filled(64, 'b').join();
    expect(windowsSignerPins('$oldPin,$newPin'), {oldPin, newPin});
    expect(windowsSignerPins('$oldPin,invalid'), isEmpty);
    expect(windowsSignerPins('$oldPin,'), isEmpty);
    expect(windowsSignerPins(''), isEmpty);
  });

  test('VPN install guard blocks before network and native permission requests',
      () async {
    final service = AppUpdateService(
        manifestUrl: _origin.toString(),
        clientFactory: () => throw StateError('unexpected network request'));
    service.installAllowed = () => false;
    final release =
        selectAppUpdateRelease(_manifest([_asset()]), _origin, _target)!;
    await expectLater(
        service.install(release, _target),
        throwsA(isA<AppUpdateException>().having(
            (error) => error.message, 'message', contains('Отключите VPN'))));
  });

  test('Windows and macOS accept only their own installable format', () {
    const windows =
        AppUpdateTarget('windows', 'x64', AppReleaseVersion(1, 0, 0, 1));
    const macos =
        AppUpdateTarget('macos', 'arm64', AppReleaseVersion(1, 0, 0, 1));
    final body = _manifest([
      _asset(
          platform: 'windows',
          arch: 'x64',
          format: 'installer-exe',
          version: '1.0.1'),
      _asset(platform: 'macos', arch: 'arm64', format: 'dmg', version: '1.0.1'),
    ]);
    expect(selectAppUpdateRelease(body, _origin, windows)!.extension, '.exe');
    expect(selectAppUpdateRelease(body, _origin, macos)!.extension, '.dmg');
    expect(
        () => selectAppUpdateRelease(
            _manifest([
              _asset(
                  platform: 'windows',
                  arch: 'x64',
                  format: 'zip',
                  version: '1.0.1'),
            ]),
            _origin,
            windows),
        throwsFormatException);
  });

  test(
      'checks with redirects disabled; rejects redirects and leaves no app changes',
      () async {
    final response = _Response(utf8.encode(_manifest([_asset()])));
    final fake = _Client(response);
    final service = AppUpdateService(
        manifestUrl: _origin.toString(), clientFactory: () => fake);
    expect((await service.check(target: _target))?.version.build, 8);
    expect(fake.request.followRedirects, isFalse);
    expect(fake.closed, isTrue);
    final redirect = _Client(_Response(const [], statusCode: HttpStatus.found));
    final redirectService = AppUpdateService(
        manifestUrl: _origin.toString(), clientFactory: () => redirect);
    await expectLater(redirectService.check(target: _target),
        throwsA(isA<AppUpdateException>()));
    expect(redirect.closed, isTrue);
  });

  test(
      'download verifies bytes, reports progress and rejects size or hash mismatches',
      () async {
    final dir = await Directory.systemTemp.createTemp('app-update-test-');
    addTearDown(() => dir.delete(recursive: true));
    final target = AppUpdateTarget(
        _target.platform, _target.arch, _target.version,
        downloadDirectory: dir.path);
    final release =
        selectAppUpdateRelease(_manifest([_asset()]), _origin, target)!;
    final progress = <double>[];
    final good = AppUpdateService(
        manifestUrl: _origin.toString(),
        clientFactory: () => _Client(_Response(_data)));
    final downloaded =
        await good.download(release, target, onProgress: progress.add);
    expect(await downloaded.readAsBytes(), _data);
    expect(progress.last, 1);
    await downloaded.parent.delete(recursive: true);

    final corrupted = AppUpdateService(
        manifestUrl: _origin.toString(),
        clientFactory: () =>
            _Client(_Response(List<int>.filled(_data.length, 0))));
    await expectLater(corrupted.download(release, target),
        throwsA(isA<AppUpdateException>()));
    expect(await dir.list().toList(), isEmpty);

    final oversized = AppUpdateService(
        manifestUrl: _origin.toString(),
        clientFactory: () =>
            _Client(_Response([..._data, 0], contentLength: -1)));
    await expectLater(oversized.download(release, target),
        throwsA(isA<AppUpdateException>()));
    expect(await dir.list().toList(), isEmpty);
  });
}

class _Client extends Fake implements HttpClient {
  _Client(HttpClientResponse response) : this.chain([response]);
  _Client.chain(List<HttpClientResponse> responses)
      : requests = responses.map(_Request.new).toList();
  final List<_Request> requests;
  final List<Uri> urls = [];
  _Request get request => requests.first;
  bool closed = false;
  @override
  Duration? connectionTimeout;
  @override
  bool autoUncompress = true;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final index = urls.length;
    urls.add(url);
    return requests[index];
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final HttpClientResponse response;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => response;
}

class _Headers extends Fake implements HttpHeaders {
  _Headers([this.redirect]);
  final String? redirect;
  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? redirect : null;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.data,
      {this.statusCode = HttpStatus.ok, int? contentLength, String? redirect})
      : contentLength = contentLength ?? data.length,
        headers = _Headers(redirect);
  @override
  final HttpHeaders headers;
  final List<int> data;
  @override
  final int statusCode, contentLength;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream.value(data).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
