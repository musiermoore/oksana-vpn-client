import 'dart:convert';

import 'secure_app_state_store.dart';
import 'subscription_api.dart';

class SubscriptionStore {
  const SubscriptionStore();

  static const _externalSubscriptionsKey = 'external_subscriptions';
  static const _favoriteProfilesKey = 'favorite_subscription_profiles';

  /// Free is a built-in source, not a removable user import.
  static bool isManagedFree(String value) {
    final uri = Uri.tryParse(value.trim());
    final free = Uri.parse(freeSubscriptionUrl);
    return uri != null &&
        uri.scheme == free.scheme &&
        uri.host == free.host &&
        uri.port == free.port &&
        uri.userInfo.isEmpty &&
        (uri.path == free.path || uri.path == '${free.path}/') &&
        !uri.hasQuery &&
        !uri.hasFragment;
  }

  static List<String> withManagedFree(Iterable<String> urls) => [
        ...urls
            .map((url) => url.trim())
            .where((url) => url.isNotEmpty && !isManagedFree(url))
            .toSet(),
        freeSubscriptionUrl,
      ];

  Future<List<String>> readExternalSubscriptions() async {
    final value = await SecureAppStateStore.read(_externalSubscriptionsKey);
    if (value == null || value.isEmpty) return withManagedFree(const []);
    try {
      final decoded = jsonDecode(value);
      if (decoded is! List) return withManagedFree(const []);
      return withManagedFree(decoded.whereType<String>());
    } on FormatException {
      return withManagedFree(const []);
    }
  }

  Future<void> saveExternalSubscriptions(List<String> urls) =>
      SecureAppStateStore.write(
        _externalSubscriptionsKey,
        jsonEncode(withManagedFree(urls)),
      );

  Future<Map<String, Set<String>>> readFavoriteProfiles() async {
    final value = await SecureAppStateStore.read(_favoriteProfilesKey);
    if (value == null || value.isEmpty) return const {};
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is List)
            entry.key as String:
                (entry.value as List).whereType<String>().toSet(),
      };
    } on FormatException {
      return const {};
    }
  }

  Future<void> saveFavoriteProfiles(Map<String, Set<String>> favorites) =>
      SecureAppStateStore.write(
        _favoriteProfilesKey,
        jsonEncode({
          for (final entry in favorites.entries)
            if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
        }),
      );
}
