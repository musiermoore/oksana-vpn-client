import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../models/subscription_profile.dart';
import '../models/vpn_routing_settings.dart';
import 'app_http_identity.dart';
import '../vpn/vpn_runtime.dart';

class RoutingGeoDataLoader {
  const RoutingGeoDataLoader._();

  static const _maximumGeoDataBytes = 32 * 1024 * 1024;

  /// Use the provider's assets for the selected profile, not shared state.
  /// An enabled local template supplies only files the provider did not name.
  static Map<String, GeoDataSource> sources(
    SubscriptionProfile profile,
    VpnRoutingSettings settings,
  ) {
    final result = <String, GeoDataSource>{};
    final geodata = profile.configuration['geodata'];
    if (geodata != null && geodata is! Map) throw _invalidAssets;
    final assets = (geodata as Map?)?['assets'] ?? const [];
    if (assets is! List || assets.length > 2) throw _invalidAssets;
    final seen = <String>{};
    for (final asset in assets) {
      if (asset is! Map) throw _invalidAssets;
      final key = switch (asset['file']) {
        'geoip.dat' => 'geoipData',
        'geosite.dat' => 'geositeData',
        _ => null,
      };
      final url = asset['url'];
      final hash = asset['sha256'];
      if (key == null ||
          !seen.add(key) ||
          url is! String ||
          (hash != null &&
              (hash is! String ||
                  !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash)))) {
        throw _invalidAssets;
      }
      result[key] = GeoDataSource(_httpsUri(url),
          sha256Hex: (hash as String?)?.toLowerCase());
    }
    if (settings.enabled) {
      final template = settings.activeTemplate;
      if (template.geoipUrl != null) {
        result.putIfAbsent(
            'geoipData', () => GeoDataSource(_httpsUri(template.geoipUrl!)));
      }
      if (template.geositeUrl != null) {
        result.putIfAbsent('geositeData',
            () => GeoDataSource(_httpsUri(template.geositeUrl!)));
      }
    }
    return result;
  }

  static const _invalidAssets =
      VpnRuntimeException('Некорректный список GeoIP/GeoSite в конфигурации.');

  static Uri _httpsUri(String source) {
    final uri = Uri.tryParse(source);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw const VpnRuntimeException(
        'В конфигурации указана некорректная HTTPS-ссылка на GeoIP/GeoSite.',
      );
    }
    final literal = InternetAddress.tryParse(uri.host);
    if (literal != null && !isPublicAddress(literal)) {
      throw const VpnRuntimeException(
          'Ссылка GeoIP/GeoSite ведёт на непубличный сетевой адрес.');
    }
    return uri;
  }

  static Future<Map<String, List<int>>> download(
    SubscriptionProfile profile,
    VpnRoutingSettings settings, {
    HttpClient? httpClient,
  }) async {
    final urls = sources(profile, settings);
    if (urls.isEmpty) return const {};
    final client = httpClient ?? HttpClient();
    // Resolve and pin a public address for every origin (including redirects).
    // TLS still verifies the original host, never the numerical address.
    client.connectionTimeout = const Duration(seconds: 15);
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = _publicHttpsConnection;
    try {
      final entries = await Future.wait(
        urls.entries.map((entry) async {
          final data = await _download(client, entry.value.uri)
              .timeout(const Duration(seconds: 60));
          final expected = entry.value.sha256Hex;
          if (expected != null && sha256.convert(data).toString() != expected) {
            throw const VpnRuntimeException(
                'Контрольная сумма файла GeoIP/GeoSite не совпадает.');
          }
          return MapEntry(entry.key, data);
        }),
        eagerError: true,
      );
      return Map<String, List<int>>.fromEntries(entries);
    } on VpnRuntimeException {
      rethrow;
    } on TimeoutException {
      throw const VpnRuntimeException(
        'Загрузка баз GeoIP/GeoSite заняла слишком много времени.',
      );
    } catch (_) {
      // Do not leak signed URLs, IP addresses or TLS exception strings.
      throw const VpnRuntimeException(
        'Не удалось загрузить GeoIP/GeoSite. Проверьте интернет-соединение и обновите подписку.',
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<ConnectionTask<Socket>> _publicHttpsConnection(
      Uri uri, String? proxyHost, int? proxyPort) async {
    if (proxyHost != null || proxyPort != null) throw _invalidAssets;
    _httpsUri(uri.toString());
    final addresses = await InternetAddress.lookup(uri.host)
        .timeout(const Duration(seconds: 10));
    if (addresses.isEmpty || addresses.any((ip) => !isPublicAddress(ip))) {
      throw const VpnRuntimeException(
          'Ссылка GeoIP/GeoSite ведёт на непубличный сетевой адрес.');
    }
    // Prefer IPv4 where available, while allowing IPv6-only providers.
    final address = addresses.firstWhere(
        (ip) => ip.type == InternetAddressType.IPv4,
        orElse: () => addresses.first);
    final task = await Socket.startConnect(address, uri.port);
    Socket? raw;
    var cancelled = false;
    final secure = task.socket.then<Socket>((socket) async {
      raw = socket;
      if (cancelled) {
        socket.destroy();
        throw const SocketException('Connection cancelled');
      }
      try {
        return await SecureSocket.secure(socket, host: uri.host)
            .timeout(const Duration(seconds: 15));
      } catch (_) {
        socket.destroy();
        rethrow;
      }
    });
    return ConnectionTask.fromSocket(secure, () {
      cancelled = true;
      task.cancel();
      raw?.destroy();
    });
  }

  static bool isPublicAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
      final a = bytes[0], b = bytes[1], c = bytes[2];
      return a != 0 &&
          a != 10 &&
          a != 127 &&
          a < 224 &&
          !(a == 100 && b >= 64 && b <= 127) &&
          !(a == 169 && b == 254) &&
          !(a == 172 && b >= 16 && b <= 31) &&
          !(a == 192 &&
              (b == 168 ||
                  (b == 0 && (c == 0 || c == 2)) ||
                  (b == 88 && c == 99))) &&
          !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
          !(a == 203 && b == 0 && c == 113);
    }
    // Only global-unicast IPv6; exclude special-purpose blocks, transition
    // addresses and documentation prefixes. IPv4-mapped addresses are denied.
    return address.type == InternetAddressType.IPv6 &&
        bytes.length == 16 &&
        (bytes[0] & 0xe0) == 0x20 &&
        !(bytes[0] == 0x20 &&
            bytes[1] == 0x01 &&
            (bytes[2] < 2 || (bytes[2] == 0x0d && bytes[3] == 0xb8))) &&
        !(bytes[0] == 0x20 && bytes[1] == 0x02) &&
        !(bytes[0] == 0x3f && bytes[1] == 0xff);
  }

  static Future<List<int>> _download(HttpClient client, Uri source) async {
    var uri = source;

    for (var redirect = 0; redirect <= 5; redirect++) {
      final request =
          await client.getUrl(uri).timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
      request.headers
          .set(HttpHeaders.userAgentHeader, await AppHttpIdentity.userAgent);

      final response =
          await request.close().timeout(const Duration(seconds: 30));
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.listen((_) {}).cancel();
        if (location == null || redirect == 5) {
          throw const VpnRuntimeException(
            'Ссылка на базу геоданных перенаправляет слишком много раз.',
          );
        }
        final redirected = uri.resolve(location);
        uri = _httpsUri(redirected.toString());
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        throw VpnRuntimeException(
          'Не удалось загрузить базу геоданных (HTTP ${response.statusCode}).',
        );
      }
      if (response.contentLength > _maximumGeoDataBytes) {
        throw const VpnRuntimeException(
          'Файл геоданных слишком большой (максимум 32 МБ).',
        );
      }

      final data = BytesBuilder(copy: false);
      try {
        await for (final chunk
            in response.timeout(const Duration(seconds: 30))) {
          if (data.length + chunk.length > _maximumGeoDataBytes) {
            throw const VpnRuntimeException(
              'Файл геоданных слишком большой (максимум 32 МБ).',
            );
          }
          data.add(chunk);
        }
      } on SocketException {
        throw const VpnRuntimeException(
          'Не удалось загрузить базу геоданных. Проверьте интернет-соединение.',
        );
      } on TimeoutException {
        throw const VpnRuntimeException(
          'Загрузка базы геоданных заняла слишком много времени.',
        );
      }
      if (data.length == 0) {
        throw const VpnRuntimeException(
          'Ссылка вернула пустой файл геоданных.',
        );
      }
      return data.takeBytes();
    }
    throw const VpnRuntimeException('Не удалось загрузить базу геоданных.');
  }
}

class GeoDataSource {
  const GeoDataSource(this.uri, {this.sha256Hex});
  final Uri uri;
  final String? sha256Hex;
}
