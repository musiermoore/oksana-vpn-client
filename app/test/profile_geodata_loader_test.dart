import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/models/subscription_profile.dart';
import 'package:oksana_vpn_desktop/models/vpn_routing_settings.dart';
import 'package:oksana_vpn_desktop/services/routing_geo_data_loader.dart';
import 'package:oksana_vpn_desktop/vpn/android_vpn_runtime.dart';
import 'package:oksana_vpn_desktop/vpn/vpn_runtime.dart';

const _site = 'https://geo.example.com/site.dat?signature=synthetic%2Fvalue';
const _ip = 'https://geo.example.com/ip.dat';
const _off = VpnRoutingSettings();
const _on =
    VpnRoutingSettings(enabled: true, activeTemplateId: 'local', templates: [
  RoutingTemplate(
      id: 'local',
      name: 'Local',
      geoipUrl: 'https://local.example.com/ip.dat',
      geositeUrl: 'https://local.example.com/site.dat'),
]);

SubscriptionProfile profile(List<Object?> assets) =>
    SubscriptionProfile(index: 1, configuration: {
      'remarks': 'Synthetic',
      'inbounds': [
        {
          'tag': 'socks',
          'protocol': 'socks',
          'listen': '127.0.0.1',
          'port': 10808
        }
      ],
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'socks'},
        {'tag': 'direct', 'protocol': 'freedom'}
      ],
      'routing': {
        'rules': [
          {
            'type': 'field',
            'domain': ['geosite:synthetic'],
            'outboundTag': 'proxy'
          }
        ]
      },
      'geodata': {'cron': '0 4 * * *', 'assets': assets},
    });
Map<String, String> asset(String file, String url, [String? hash]) =>
    {'file': file, 'url': url, if (hash != null) 'sha256': hash};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'selected profile works without global routing and retains exact signed URL',
      () {
    final p = profile([asset('geoip.dat', _ip), asset('geosite.dat', _site)]);
    expect(
        RoutingGeoDataLoader.sources(p, _off)
            .map((k, v) => MapEntry(k, v.uri.toString())),
        {'geoipData': _ip, 'geositeData': _site});
    final runtime = p.toRuntimeConfiguration();
    expect(runtime, isNot(contains('geodata')));
    expect(runtime['routing'], p.configuration['routing']);
    expect(p.configuration['geodata'], isNotNull);
  });

  test(
      'provider overrides only its own file, local template fills missing, no cross-profile state',
      () {
    final a = profile([asset('geosite.dat', _site)]);
    final b =
        profile([asset('geosite.dat', 'https://other.example.com/site.dat')]);
    expect(RoutingGeoDataLoader.sources(a, _on)['geositeData']!.uri.toString(),
        _site);
    expect(RoutingGeoDataLoader.sources(a, _on)['geoipData']!.uri.toString(),
        'https://local.example.com/ip.dat');
    expect(RoutingGeoDataLoader.sources(b, _off)['geositeData']!.uri.host,
        'other.example.com');
    expect(RoutingGeoDataLoader.sources(profile([]), _off), isEmpty);
    expect(RoutingGeoDataLoader.sources(profile([]), _on).length, 2);
  });

  test('reject malformed, duplicate, unsafe and unsupported asset entries', () {
    for (final assets in <List<Object?>>[
      [asset('../config.json', _site)],
      [asset('geoip.dat', 'http://example.com/a')],
      [asset('geoip.dat', 'https://user:pass@example.com/a')],
      [asset('geoip.dat', 'https://127.0.0.1/a')],
      [asset('geoip.dat', 'https://[::1]/a')],
      [asset('geoip.dat', _ip, 'wrong')],
      [asset('geoip.dat', _ip), asset('geoip.dat', _site)],
      ['bad'],
    ]) {
      expect(() => RoutingGeoDataLoader.sources(profile(assets), _off),
          throwsA(isA<VpnRuntimeException>()));
    }
    for (final address in [
      '10.0.0.1',
      '127.0.0.1',
      '100.64.0.1',
      '169.254.169.254',
      '192.168.1.1',
      '172.16.0.1',
      '224.0.0.1',
      '::1',
      '::ffff:192.168.1.1',
      'fc00::1',
      'fe80::1'
    ]) {
      expect(RoutingGeoDataLoader.isPublicAddress(InternetAddress(address)),
          isFalse,
          reason: address);
    }
    expect(RoutingGeoDataLoader.isPublicAddress(InternetAddress('1.1.1.1')),
        isTrue);
    expect(
        RoutingGeoDataLoader.isPublicAddress(
            InternetAddress('2606:4700:4700::1111')),
        isTrue);
  });

  test(
      'downloads both DAT files, follows TLS redirect and validates optional digest',
      () async {
    final siteBytes = [10, 4, 8, 1];
    final ipBytes = [10, 2, 8, 3];
    final http = _Client({
      _site: _Response(302, [], location: 'https://cdn.example.com/site.dat'),
      'https://cdn.example.com/site.dat': _Response(200, siteBytes),
      _ip: _Response(200, ipBytes),
    });
    final loaded = await RoutingGeoDataLoader.download(
        profile([
          asset('geosite.dat', _site, sha256.convert(siteBytes).toString()),
          asset('geoip.dat', _ip)
        ]),
        _off,
        httpClient: http);
    expect(loaded, {'geoipData': ipBytes, 'geositeData': siteBytes});
    expect(http.requested,
        unorderedEquals([_site, _ip, 'https://cdn.example.com/site.dat']));
    expect(http.closed, isTrue);
  });

  test(
      'declared file failure never falls back to local template or bundled data',
      () async {
    for (final response in [
      _Response(403, []),
      _Response(200, []),
      _Response(200, [1]),
      _Response(302, [], location: 'https://127.0.0.1/a')
    ]) {
      final http = _Client({
        _site: response,
        'https://local.example.com/ip.dat': _Response(200, [1, 2])
      });
      await expectLater(
          RoutingGeoDataLoader.download(
              profile([
                asset('geosite.dat', _site, sha256.convert([2]).toString())
              ]),
              _on,
              httpClient: http),
          throwsA(isA<VpnRuntimeException>()));
      expect(http.requested,
          isNot(contains('https://local.example.com/site.dat')));
      expect(http.closed, isTrue);
    }
  });

  test(
      'Android normal connection and quick preparation pass selected DAT to native',
      () async {
    const commands = MethodChannel('oksanavpn/android_vpn');
    const events = EventChannel('oksanavpn/android_vpn_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    final detached = Completer<void>();
    messenger.setMockMethodCallHandler(commands, (call) async {
      calls.add(call);
      if (call.method == 'start') return {'state': 'running'};
      return null;
    });
    messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
            onListen: (_, sink) => sink.success({'state': 'disconnected'}),
            onCancel: (_) => detached.complete()));
    final runtime = AndroidVpnRuntime();
    addTearDown(() async {
      runtime.dispose();
      await detached.future;
      messenger.setMockMethodCallHandler(commands, null);
      messenger.setMockStreamHandler(events, null);
    });
    await runtime.changes.first;
    final p = profile([asset('geoip.dat', _ip), asset('geosite.dat', _site)]);
    await HttpOverrides.runZoned(() async {
      await runtime.prepareQuickConnect(p, VpnMode.tun);
      await runtime.connect(p, VpnMode.tun);
    },
        createHttpClient: (_) => _Client({
              _ip: _Response(200, [1, 2]),
              _site: _Response(200, [3, 4])
            }));
    for (final method in ['prepareQuickConnect', 'start']) {
      final call = calls.singleWhere((c) => c.method == method);
      expect(call.arguments['geoipData'], [1, 2]);
      expect(call.arguments['geositeData'], [3, 4]);
      final cfg = jsonDecode(call.arguments['config'] as String) as Map;
      expect(cfg, isNot(contains('geodata')));
    }
  });
}

class _Client extends Fake implements HttpClient {
  _Client(this.responses);
  final Map<String, _Response> responses;
  final requested = <String>[];
  bool closed = false;
  @override
  Duration? connectionTimeout;
  @override
  set findProxy(String Function(Uri)? f) {}
  @override
  set connectionFactory(
      Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? f) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requested.add(url.toString());
    return _Request(responses[url.toString()] ?? _Response(404, []));
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final _Response response;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => response;
}

class _Headers extends Fake implements HttpHeaders {
  _Headers([this.location]);
  final String? location;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? location : null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, this.bytes, {String? location})
      : headers = _Headers(location);
  @override
  final int statusCode;
  final List<int> bytes;
  @override
  final HttpHeaders headers;
  @override
  bool get isRedirect => statusCode >= 300 && statusCode < 400;
  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.value(bytes).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
