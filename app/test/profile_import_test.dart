import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/profile_import_parser.dart';
import 'package:oksana_vpn_desktop/services/profile_qr_reader.dart';
import 'package:oksana_vpn_desktop/services/subscription_api.dart';
import 'package:oksana_vpn_desktop/widgets/profile_import_input_actions.dart';
import 'package:zxing2/qrcode.dart';

const vless =
    'vless://00000000-0000-4000-8000-000000000001@example.com:443?security=tls&type=ws&path=%2Ftest&host=example.com#Test%20VPN';
const trojan =
    'trojan://synthetic%40pass@example.org:443?type=tcp&sni=example.org#Trojan';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HTTPS subscription remains an external source', () {
    const url = 'https://example.com/sub?token=test';
    expect(ProfileImportParser.sourceFromInput(url), url);
    expect(() => ProfileImportParser.sourceFromInput('http://example.com'),
        throwsFormatException);
  });

  test(
      'VLESS and Trojan share links produce usable outbounds and local proxies',
      () {
    final profiles = ProfileImportParser.decodeProfiles('$vless\n$trojan');
    expect(profiles, hasLength(2));
    expect(profiles.first.name, 'Test VPN');
    expect(profiles.first.endpoint!.key, 'example.com');
    final first = profiles.first.configuration['outbounds'][0] as Map;
    expect(first['protocol'], 'vless');
    expect(first['streamSettings']['wsSettings']['path'], '/test');
    expect(first['streamSettings']['tlsSettings']['allowInsecure'], false);
    expect(profiles.first.inbounds.map((entry) => entry['protocol']),
        ['socks', 'http']);
    final second = profiles.last.configuration['outbounds'][0] as Map;
    expect(second['protocol'], 'trojan');
    expect(second['settings']['servers'][0]['password'], 'synthetic@pass');
    expect(second['streamSettings']['security'], 'tls');
  });

  test('VMess standard base64 JSON and base64 subscription lists are supported',
      () {
    final vmess = 'vmess://${base64Url.encode(utf8.encode(jsonEncode({
          'v': '2',
          'ps': 'VMess WS',
          'add': 'example.net',
          'port': '443',
          'id': '00000000-0000-4000-8000-000000000002',
          'aid': '0',
          'net': 'ws',
          'type': 'none',
          'tls': 'tls',
          'path': '/hello',
          'host': 'example.net',
          'scy': 'auto',
        })))}';
    final encoded = base64.encode(utf8.encode('$vmess\n$vless'));
    final profiles = ProfileImportParser.decodeProfiles(encoded);
    expect(profiles, hasLength(2));
    final outbound = profiles.first.configuration['outbounds'][0] as Map;
    expect(outbound['protocol'], 'vmess');
    expect(outbound['settings']['vnext'][0]['users'][0]['security'], 'auto');
    expect(outbound['streamSettings']['wsSettings']['path'], '/hello');
  });

  test('offline source roundtrip and API dispatch do not touch HTTP', () async {
    final source = ProfileImportParser.sourceFromInput('$vless\n$trojan');
    expect(ProfileImportParser.isLocalSource(source), true);
    expect(ProfileImportParser.displayLabel(source),
        'Импортированные профили (2)');
    final api = SubscriptionApi(client: _NeverNetworkClient());
    final loaded = await api.fetchExternalProfiles(source);
    expect(loaded.metadata.title, 'Импортированные профили (2)');
    expect(
        loaded.profiles.map((profile) => profile.name), ['Test VPN', 'Trojan']);
  });

  test(
      'full Xray JSON preserves routing, invalid entries fail without raw data',
      () {
    final json = jsonEncode({
      'remarks': 'Xray',
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'freedom'}
      ],
      'routing': {'rules': []},
    });
    final source = ProfileImportParser.sourceFromInput(json);
    expect(
        ProfileImportParser.decodeLocalSource(source)
            .single
            .configuration['routing'],
        {'rules': []});
    expect(
        () => ProfileImportParser.sourceFromInput('trojan://very-secret'),
        throwsA(isA<FormatException>().having((error) => error.toString(),
            'redacted', isNot(contains('very-secret')))));
    expect(ProfileImportParser.decodeProfiles('bogus\n$vless'), hasLength(1));
  });

  testWidgets(
      'explicit paste fills field without connecting or adding automatically',
      (tester) async {
    final controller = TextEditingController();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': vless};
      return null;
    });
    addTearDown(() {
      controller.dispose();
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: ProfileImportInputActions(
        controller: controller,
        enabled: true,
      )),
    ));
    await tester.tap(find.text('Вставить'));
    await tester.pumpAndSettle();
    expect(controller.text, vless);
    expect(find.text('QR-код'), findsOneWidget);
    expect(find.text('Из файла'), findsOneWidget);
  });

  test('subscription requests carry the packaged client version', () async {
    final manifest = await rootBundle.loadString('pubspec.yaml');
    final version = RegExp(r'^version:[ \t]*(\d+\.\d+\.\d+)', multiLine: true)
        .firstMatch(manifest)!
        .group(1)!;
    final client = _FakeHttpClient([
      _FakeResponse(200, const {}, vless),
      _FakeResponse(200, const {}, vless),
      _FakeResponse(200, const {}, vless),
      _FakeResponse(302, {'location': 'https://cdn.example.test/sub'}),
      _FakeResponse(200, const {}, vless),
    ]);
    final api = SubscriptionApi(client: client);
    const uuid = '11111111-2222-3333-4444-555555555555';
    await api.fetchProfiles(uuid);
    await api.fetchTrustedMainFallback(
        Uri.parse('https://connect.oksana1984.ru/backup'), uuid);
    await api.fetchExternalProfiles(freeSubscriptionUrl);
    await api.fetchExternalProfiles('https://example.test/sub');
    expect(client.requests, hasLength(5));
    for (final request in client.requests) {
      expect(request.headers.value(HttpHeaders.userAgentHeader),
          'OksanaVPN-Client/$version');
    }
  });

  test('admin metadata headers are decoded with documented semantics',
      () async {
    final title = 'Тестовая подписка';
    final encodedTitle = base64.encode(utf8.encode(title));
    final client = _FakeHttpClient([
      _FakeResponse(
          200,
          {
            'profile-title': 'base64:$encodedTitle',
            'profile-update-interval': '2',
            'profile-web-page-url': 'https://example.test/site',
            'announce-url': 'https://t.me/example_news',
            'bot-url': 'https://t.me/example_bot',
            'telegram-url': 'https://t.me/ignored_alias',
            'support-url': 'https://example.test/support',
            'subscription-userinfo':
                'upload=100; download=200; total=1000; expire=1900000000',
            'x-subscription-devices-limit': '5',
            'x-subscription-devices-used': '2',
            'x-provider-custom': 'ignored',
          },
          vless),
      _FakeResponse(
          200, {'profile-telegram-url': 'https://t.me/fallback'}, vless),
    ]);
    final api = SubscriptionApi(client: client);
    final result = await api.fetchExternalProfiles('https://example.test/sub');
    final metadata = result.metadata;
    expect(metadata.title, title);
    expect(metadata.refreshInterval, const Duration(hours: 2));
    expect(metadata.webPageUrl, 'https://example.test/site');
    expect(metadata.announceUrl, 'https://t.me/example_news');
    expect(metadata.telegramUrl, 'https://t.me/example_bot');
    expect(metadata.supportUrl, 'https://example.test/support');
    expect(metadata.uploadBytes, 100);
    expect(metadata.downloadBytes, 200);
    expect(metadata.totalBytes, 1000);
    expect(metadata.expiresAt, 1900000000);
    expect(metadata.devicesLimit, 5);
    expect(metadata.devicesUsed, 2);
    final fallback =
        await api.fetchExternalProfiles('https://example.test/sub');
    expect(fallback.metadata.telegramUrl, 'https://t.me/fallback');
  });

  test('HTTP denial and transient errors remain distinct without network',
      () async {
    for (final status in [401, 403, 404, 410, 429, 503]) {
      final client = _FakeHttpClient([_FakeResponse(status)]);
      final api = SubscriptionApi(client: client);
      await expectLater(
          api.fetchExternalProfiles('https://example.test/sub'),
          throwsA(isA<SubscriptionApiException>()
              .having(
                  (error) => error.accessDenied, 'accessDenied', status < 429)
              .having((error) => error.retryable, 'retryable', status >= 429)));
    }
  });

  test('external redirects permit HTTPS CDN but reject HTTP downgrade',
      () async {
    final client = _FakeHttpClient([
      _FakeResponse(302, {'location': 'https://cdn.example.test/sub'}),
      _FakeResponse(200, const {}, vless),
    ]);
    final api = SubscriptionApi(client: client);
    expect(
        (await api.fetchExternalProfiles('https://example.test/sub')).profiles,
        hasLength(1));
    expect(client.requested.map((uri) => uri.host),
        ['example.test', 'cdn.example.test']);
    final insecure = _FakeHttpClient([
      _FakeResponse(302, {'location': 'http://example.test/sub'}),
    ]);
    final insecureApi = SubscriptionApi(client: insecure);
    await expectLater(
        insecureApi.fetchExternalProfiles('https://example.test/sub'),
        throwsA(isA<SubscriptionApiException>()
            .having((error) => error.retryable, 'retryable', false)));
    expect(insecure.requested, hasLength(1));
  });

  test('PNG QR decodes offline with synthetic fixture', () async {
    final png = await _qrPng(vless);
    expect(await ProfileQrReader.read(png), vless);
  });

  test('invalid QR image has safe error', () async {
    expect(ProfileQrReader.read(Uint8List.fromList([0, 1, 2])),
        throwsFormatException);
  });
}

class _NeverNetworkClient implements HttpClient {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw StateError('Offline import attempted network access.');
  }
}

Future<Uint8List> _qrPng(String text) async {
  final qr = Encoder.encode(text, ErrorCorrectionLevel.m);
  final matrix = qr.matrix!;
  const cell = 6;
  const border = 4;
  final width = (matrix.width + 2 * border) * cell;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), width.toDouble()),
      Paint()..color = Colors.white);
  final black = Paint()..color = Colors.black;
  for (var y = 0; y < matrix.height; y++) {
    for (var x = 0; x < matrix.width; x++) {
      if (matrix.get(x, y) == 1) {
        canvas.drawRect(
            Rect.fromLTWH(
                ((x + border) * cell).toDouble(),
                ((y + border) * cell).toDouble(),
                cell.toDouble(),
                cell.toDouble()),
            black);
      }
    }
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, width);
  final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  picture.dispose();
  return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.responses);
  final List<_FakeResponse> responses;
  final List<Uri> requested = [];
  final List<_FakeRequest> requests = [];

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requested.add(url);
    final request = _FakeRequest(responses.removeAt(0));
    requests.add(request);
    return request;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.response);
  final _FakeResponse response;
  @override
  final HttpHeaders headers = _FakeHeaders({});
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHeaders implements HttpHeaders {
  _FakeHeaders(Map<String, String> headers) : _headers = Map.of(headers);
  final Map<String, String> _headers;
  @override
  String? value(String name) => _headers[name];
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _headers[name] = value.toString();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.statusCode,
      [Map<String, String> headers = const {}, String body = ''])
      : headers = _FakeHeaders(headers),
        _body = utf8.encode(body);
  @override
  final int statusCode;
  @override
  final HttpHeaders headers;
  final List<int> _body;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.value(_body).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
