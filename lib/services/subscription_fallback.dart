import 'dart:convert';

import '../models/subscription_metadata.dart';
import 'secure_app_state_store.dart';
import 'subscription_api.dart';
import 'subscription_store.dart';

class SubscriptionFallbackStore {
  const SubscriptionFallbackStore();
  static const _key = 'subscription_fallback_urls';

  static String? validate(String raw, {String? primaryUrl}) {
    final input = raw.trim();
    if (input.isEmpty ||
        input.length > 8192 ||
        input.contains(RegExp(r'[\s\x00-\x1f\x7f]'))) return null;
    try {
      final uri = Uri.tryParse(input);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          uri.port < 1 ||
          uri.port > 65535 ||
          SubscriptionStore.isManagedFree(input) ||
          uri == Uri.tryParse(primaryUrl ?? '')) return null;
      return uri.toString();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, String>> read() async {
    try {
      final decoded = jsonDecode(await SecureAppStateStore.read(_key) ?? '{}');
      if (decoded is! Map) return {};
      return {
        for (final item in decoded.entries)
          if (item.key is String &&
              item.value is String &&
              Uri.tryParse(item.key as String)?.scheme == 'https' &&
              !SubscriptionStore.isManagedFree(item.key as String) &&
              validate(item.value as String, primaryUrl: item.key as String) !=
                  null)
            item.key as String:
                validate(item.value as String, primaryUrl: item.key as String)!
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> save(Map<String, String> values) =>
      SecureAppStateStore.write(_key, jsonEncode(values));
}

class SubscriptionFallbackResult {
  const SubscriptionFallbackResult(this.result, {required this.usedFallback});
  final SubscriptionLoadResult result;
  final bool usedFallback;
}

class SubscriptionFallbackLoader {
  const SubscriptionFallbackLoader(this.api);
  final SubscriptionApi api;
  static const _freeFallback =
      String.fromEnvironment('FREE_SUBSCRIPTION_FALLBACK');
  static const _mainFallback =
      String.fromEnvironment('MAIN_SUBSCRIPTION_FALLBACK');

  // Managed subscriptions may only use an explicitly configured Oksana host.
  static Uri? trustedManagedEndpoint(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.hasQuery ||
        uri.port != 443 ||
        !(uri.host == 'oksana1984.ru' || uri.host.endsWith('.oksana1984.ru')))
      return null;
    return uri;
  }

  Future<SubscriptionFallbackResult> external(
      String primary, String? fallback) async {
    try {
      return SubscriptionFallbackResult(
          await api.fetchExternalProfiles(primary),
          usedFallback: false);
    } on SubscriptionApiException catch (error) {
      if (!error.retryable) rethrow;
      final alternate = SubscriptionStore.isManagedFree(primary)
          ? trustedManagedEndpoint(_freeFallback)?.toString()
          : SubscriptionFallbackStore.validate(fallback ?? '',
              primaryUrl: primary);
      if (alternate == null || alternate == primary) rethrow;
      try {
        return SubscriptionFallbackResult(
            await api.fetchExternalProfiles(alternate),
            usedFallback: true);
      } on SubscriptionApiException {
        // A bad alternate is not evidence that the primary access was revoked.
        throw error;
      }
    }
  }

  Future<SubscriptionFallbackResult> main(String uuid) async {
    try {
      return SubscriptionFallbackResult(await api.fetchProfiles(uuid),
          usedFallback: false);
    } on SubscriptionApiException catch (error) {
      if (!error.retryable) rethrow;
      final alternate = trustedManagedEndpoint(_mainFallback);
      if (alternate == null || !SubscriptionApi.isValidUuid(uuid)) rethrow;
      final target = alternate.replace(queryParameters: {'token': uuid.trim()});
      if (target == SubscriptionApi.mainSubscriptionUri(uuid)) rethrow;
      try {
        return SubscriptionFallbackResult(
            await api.fetchTrustedMainFallback(alternate, uuid),
            usedFallback: true);
      } on SubscriptionApiException {
        throw error;
      }
    }
  }
}
