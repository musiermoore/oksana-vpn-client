import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'app_http_identity.dart';

import '../models/subscription_metadata.dart';
import 'profile_import_parser.dart';

const freeSubscriptionUrl = 'https://connect.oksana1984.ru/free';

const _subscriptionEndpoint = String.fromEnvironment(
  'SUBSCRIPTION_ENDPOINT',
  defaultValue: 'https://connect.oksana1984.ru/app',
);

class SubscriptionApiException implements Exception {
  const SubscriptionApiException(
    this.message, {
    this.retryable = false,
    this.accessDenied = false,
  });

  final String message;
  final bool retryable;
  final bool accessDenied;

  @override
  String toString() => message;
}

class SubscriptionApi {
  SubscriptionApi({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;

  static final _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static bool isValidUuid(String value) => _uuidPattern.hasMatch(value.trim());

  static Uri mainSubscriptionUri(String input) {
    final uuid = input.trim();
    if (!isValidUuid(uuid)) {
      throw const SubscriptionApiException('Введите корректный UUID подписки.');
    }

    late final Uri endpoint;
    try {
      endpoint = Uri.parse(_subscriptionEndpoint);
    } on FormatException {
      throw const SubscriptionApiException('Адрес API настроен некорректно.');
    }
    if (endpoint.scheme != 'https' ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty) {
      throw const SubscriptionApiException('Адрес API настроен некорректно.');
    }

    return endpoint.replace(
      queryParameters: {...endpoint.queryParameters, 'token': uuid},
    );
  }

  Future<SubscriptionLoadResult> fetchProfiles(String input) =>
      _fetchMainProfiles(mainSubscriptionUri(input));

  /// Explicitly configured owned endpoint only, without redirects or any auth
  /// header propagation to a different host.
  Future<SubscriptionLoadResult> fetchTrustedMainFallback(
      Uri endpoint, String input) {
    if (!isValidUuid(input) ||
        endpoint.scheme != 'https' ||
        endpoint.port != 443 ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        endpoint.userInfo.isNotEmpty ||
        !(endpoint.host == 'oksana1984.ru' ||
            endpoint.host.endsWith('.oksana1984.ru'))) {
      throw const SubscriptionApiException(
          'Некорректный резервный адрес подписки.');
    }
    return _fetchMainProfiles(
        endpoint.replace(queryParameters: {'token': input.trim()}));
  }

  Future<SubscriptionLoadResult> _fetchMainProfiles(Uri uri) async {
    try {
      final request =
          await _client.getUrl(uri).timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers
          .set(HttpHeaders.userAgentHeader, await AppHttpIdentity.userAgent);

      final response =
          await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != HttpStatus.ok) {
        await _discardResponse(response);
        if (_isAccessDenied(response.statusCode)) {
          throw const SubscriptionApiException(
            'Подписка не найдена или доступ к ней ограничен.',
            accessDenied: true,
          );
        }
        throw SubscriptionApiException('Сервис подписок временно недоступен.',
            retryable: _isRetryableStatus(response.statusCode));
      }

      final body = await _readResponse(response);
      final profiles = ProfileImportParser.decodeProfiles(body);
      if (profiles.isEmpty) {
        throw const SubscriptionApiException(
            'Для этой подписки нет доступных серверов.');
      }
      return SubscriptionLoadResult(
        profiles: profiles,
        metadata: SubscriptionMetadata.fromHeaders(response.headers),
      );
    } on SubscriptionApiException {
      rethrow;
    } on SocketException {
      throw const SubscriptionApiException(
          'Не удалось подключиться к сервису подписок.',
          retryable: true);
    } on HttpException {
      throw const SubscriptionApiException(
          'Не удалось получить профили подписки.',
          retryable: true);
    } on TimeoutException {
      throw const SubscriptionApiException(
          'Сервис подписок не ответил вовремя.',
          retryable: true);
    } on FormatException {
      throw const SubscriptionApiException('Сервис вернул некорректный JSON.');
    } catch (_) {
      throw const SubscriptionApiException(
          'Не удалось загрузить подписку. Попробуйте ещё раз.');
    }
  }

  Future<SubscriptionLoadResult> fetchExternalProfiles(String input) async {
    if (ProfileImportParser.isLocalSource(input)) {
      try {
        final profiles = ProfileImportParser.decodeLocalSource(input);
        return SubscriptionLoadResult(
          profiles: profiles,
          metadata: SubscriptionMetadata(
            title: ProfileImportParser.displayLabel(input),
          ),
        );
      } on FormatException {
        throw const SubscriptionApiException(
            'Импортированные профили повреждены.');
      }
    }
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const SubscriptionApiException(
          'Укажите корректную HTTPS-ссылку подписки.');
    }
    try {
      final response = await _getExternalResponse(uri);
      if (response.statusCode != HttpStatus.ok) {
        await _discardResponse(response);
        if (_isAccessDenied(response.statusCode)) {
          throw const SubscriptionApiException(
              'Подписка не найдена или доступ к ней ограничен.',
              accessDenied: true);
        }
        throw SubscriptionApiException(
            'Не удалось загрузить стороннюю подписку.',
            retryable: _isRetryableStatus(response.statusCode));
      }
      final body = await _readResponse(response);
      final profiles = ProfileImportParser.decodeProfiles(body);
      if (profiles.isEmpty) {
        throw const SubscriptionApiException(
            'В подписке не найдены поддерживаемые профили.');
      }
      return SubscriptionLoadResult(
        profiles: profiles,
        metadata: SubscriptionMetadata.fromHeaders(response.headers),
      );
    } on SubscriptionApiException {
      rethrow;
    } on SocketException {
      throw const SubscriptionApiException(
          'Не удалось подключиться к сторонней подписке.',
          retryable: true);
    } on HttpException {
      throw const SubscriptionApiException(
          'Не удалось получить стороннюю подписку.',
          retryable: true);
    } on TimeoutException {
      throw const SubscriptionApiException(
          'Сторонняя подписка не ответила вовремя.',
          retryable: true);
    } on FormatException {
      throw const SubscriptionApiException(
          'Сторонняя подписка имеет некорректный формат.');
    } catch (_) {
      throw const SubscriptionApiException(
          'Не удалось загрузить стороннюю подписку.');
    }
  }

  static bool _isAccessDenied(int status) =>
      const {401, 403, 404, 410}.contains(status);

  static bool _isRetryableStatus(int status) =>
      status == 408 || status == 429 || (status >= 500 && status <= 599);

  Future<HttpClientResponse> _getExternalResponse(Uri uri) async {
    var current = uri;
    for (var hop = 0; hop <= 5; hop++) {
      final request =
          await _client.getUrl(current).timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers
          .set(HttpHeaders.acceptHeader, 'application/json, text/plain, */*');
      request.headers
          .set(HttpHeaders.userAgentHeader, await AppHttpIdentity.userAgent);
      final response =
          await request.close().timeout(const Duration(seconds: 30));
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        return response;
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      await _discardResponse(response);
      if (location == null || hop == 5) break;
      final next = current.resolve(location);
      // Permit CDN redirects but never downgrade to HTTP or send userinfo.
      if (next.scheme != 'https' ||
          next.host.isEmpty ||
          next.userInfo.isNotEmpty) {
        break;
      }
      current = next;
    }
    throw const SubscriptionApiException(
        'Небезопасное или слишком длинное перенаправление подписки.');
  }

  static Future<void> _discardResponse(HttpClientResponse response) async {
    // The status code is already available. A slow or malformed error body
    // must not change a definitive access denial into a retryable timeout.
    try {
      await response.listen((_) {}).cancel();
    } catch (_) {
      // The response body is not needed.
    }
  }

  static Future<String> _readResponse(HttpClientResponse response) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      if (bytes.length + chunk.length > ProfileImportParser.maxInputBytes) {
        throw const SubscriptionApiException(
            'Подписка слишком большая (максимум 2 МБ).');
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  }

  void close() => _client.close(force: true);
}
