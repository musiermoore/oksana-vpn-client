import 'dart:convert';

import '../models/subscription_profile.dart';

/// Converts user-selected text to an HTTPS subscription or an offline source.
/// Offline sources are persisted only by the existing secure subscription store.
class ProfileImportParser {
  const ProfileImportParser._();

  static const _prefix = 'local-profile:v1:';
  static const maxInputBytes = 2 * 1024 * 1024;
  static const _invalid = FormatException(
    'Не найдены поддерживаемые профили. Используйте HTTPS, Xray JSON, '
    'VLESS, VMess или Trojan.',
  );

  static bool isLocalSource(String source) => source.startsWith(_prefix);

  static String sourceFromInput(String input) {
    final text = _bounded(input);
    if (text.isEmpty) throw _invalid;
    final url = Uri.tryParse(text);
    if (!text.contains(RegExp(r'\s')) &&
        url != null &&
        (url.scheme == 'https' || url.scheme == 'http')) {
      if (url.scheme != 'https' ||
          url.host.isEmpty ||
          url.userInfo.isNotEmpty) {
        throw const FormatException('Укажите корректную HTTPS-ссылку.');
      }
      return text;
    }
    final profiles = decodeProfiles(text);
    if (profiles.isEmpty) throw _invalid;
    final stored = utf8.encode(jsonEncode(
      profiles.map((profile) => profile.configuration).toList(),
    ));
    if (stored.length > maxInputBytes) {
      throw const FormatException(
          'Импортированные профили слишком большие (максимум 2 МБ).');
    }
    return '$_prefix${base64Url.encode(stored)}';
  }

  static List<SubscriptionProfile> decodeLocalSource(String source) {
    if (!isLocalSource(source) || source.length > maxInputBytes * 3) {
      throw _invalid;
    }
    try {
      final profiles = decodeProfiles(utf8.decode(
        base64Url.decode(base64Url.normalize(source.substring(_prefix.length))),
      ));
      if (profiles.isEmpty) throw _invalid;
      return profiles;
    } catch (_) {
      throw _invalid;
    }
  }

  static String displayLabel(String source) {
    // Never echo a stored source containing access credentials.
    if (!isLocalSource(source)) return 'Сторонняя подписка';
    try {
      final profiles = decodeLocalSource(source);
      return profiles.length == 1
          ? profiles.first.name
          : 'Импортированные профили (${profiles.length})';
    } catch (_) {
      return 'Импортированные профили';
    }
  }

  static List<SubscriptionProfile> decodeProfiles(String body) {
    var text = _bounded(body);
    if (text.isEmpty) return const [];
    var decoded = _decodeJson(text);
    if (decoded == null && !text.contains('://')) {
      try {
        text = _bounded(utf8.decode(base64.decode(base64.normalize(
          text.replaceAll(RegExp(r'\s+'), ''),
        ))));
        decoded = _decodeJson(text);
      } on FormatException {
        // Plain URI lists are also valid.
      }
    }
    if (decoded is Map && decoded['outbounds'] is List) decoded = [decoded];
    if (decoded is List) {
      final profiles = <SubscriptionProfile>[];
      for (final item in decoded) {
        if (item is! Map ||
            item['outbounds'] is! List ||
            (item['outbounds'] as List).isEmpty) {
          continue;
        }
        profiles.add(SubscriptionProfile(
          configuration: Map<String, dynamic>.from(item),
          index: profiles.length + 1,
        ));
      }
      return profiles;
    }
    final profiles = <SubscriptionProfile>[];
    for (final line in text.split(RegExp(r'[\r\n]+'))) {
      try {
        final config = _fromShareLink(line.trim(), profiles.length + 1);
        if (config != null) {
          profiles.add(SubscriptionProfile(
              configuration: config, index: profiles.length + 1));
        }
      } catch (_) {
        // Malformed or unsupported entries must never expose credentials in
        // errors, and must not hide valid entries in a multi-profile list.
      }
    }
    return profiles;
  }

  static String _bounded(String input) {
    if (input.length > maxInputBytes ||
        utf8.encode(input).length > maxInputBytes) {
      throw const FormatException(
          'Содержимое слишком большое (максимум 2 МБ).');
    }
    return input.trim().replaceFirst(RegExp(r'^\uFEFF'), '').trim();
  }

  static Object? _decodeJson(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  static Map<String, dynamic>? _fromShareLink(String text, int index) {
    final separator = text.indexOf('://');
    if (separator <= 0) return null;
    final protocol = text.substring(0, separator).toLowerCase();
    if (protocol == 'vmess' && !text.contains('@')) {
      final value = _decodeJson(utf8.decode(base64.decode(base64.normalize(
        text.substring(separator + 3),
      ))));
      if (value is! Map) return null;
      final host = _field(value['add']);
      final port = int.tryParse(_field(value['port']));
      final id = _field(value['id']);
      if (!_validAddress(host, port) || id.isEmpty) return null;
      final aid = int.tryParse(_field(value['aid'], '0'));
      if (aid != 0) return null; // Legacy non-AEAD VMess is not supported.
      final tls = _field(value['tls']);
      final stream = _stream(host, {
        'type': _field(value['net'], 'tcp'),
        'security': tls.isEmpty ? 'none' : tls,
        'headerType': _field(value['type']),
        'host': _field(value['host']),
        'path': _field(value['path']),
        'serviceName': _field(value['path']),
        'sni': _field(value['sni']),
        'fp': _field(value['fp']),
        'alpn': _field(value['alpn']),
      });
      return _configuration(
        _label(_field(value['ps']), index),
        'vmess',
        _userSettings(host, port!, {
          'id': id,
          'alterId': 0,
          'security': _field(value['scy'], 'auto'),
        }),
        stream,
      );
    }
    if (!{'vless', 'trojan', 'vmess'}.contains(protocol)) return null;
    final uri = Uri.tryParse(text);
    if (uri == null) return null;
    final host = uri.host;
    final port = uri.hasPort ? uri.port : 443;
    final credential = Uri.decodeComponent(uri.userInfo);
    if (!_validAddress(host, port) || credential.isEmpty) return null;
    final query = Map<String, String>.of(uri.queryParameters);
    if (protocol == 'trojan') {
      query.putIfAbsent('security', () => 'tls');
    }
    final stream = _stream(host, query);
    final settings = switch (protocol) {
      'trojan' => {
          'servers': [
            {'address': host, 'port': port, 'password': credential}
          ],
        },
      'vmess' => _userSettings(host, port, {
          'id': credential,
          'alterId': 0,
          'security': query['encryption'] ?? 'auto',
        }),
      _ => _userSettings(host, port, {
          'id': credential,
          'encryption': query['encryption'] ?? 'none',
          if ((query['flow'] ?? '').isNotEmpty) 'flow': query['flow'],
        }),
    };
    return _configuration(
      _label(Uri.decodeComponent(uri.fragment), index),
      protocol,
      settings,
      stream,
    );
  }

  static String _field(Object? value, [String fallback = '']) {
    return switch (value) {
      String v when v.isNotEmpty => v,
      num v => v.toString(),
      _ => fallback,
    };
  }

  static String _label(String text, int index) {
    // Labels are displayed but never use a URI or secret as a fallback.
    return text.trim().isEmpty ? 'Сервер $index' : text.trim();
  }

  static bool _validAddress(String host, int? port) =>
      host.isNotEmpty &&
      !host.contains(RegExp(r'[\s/@]')) &&
      port != null &&
      port > 0 &&
      port <= 65535;

  static Map<String, dynamic> _userSettings(
          String host, int port, Map<String, dynamic> user) =>
      {
        'vnext': [
          {
            'address': host,
            'port': port,
            'users': [user],
          }
        ]
      };

  static Map<String, dynamic> _stream(String host, Map<String, String> query) {
    String value(String key, [String fallback = '']) {
      final raw = query[key];
      return raw == null || raw.isEmpty ? fallback : raw;
    }

    var network = value('type', 'tcp').toLowerCase();
    if (network == 'raw') network = 'tcp';
    if (network == 'splithttp') network = 'xhttp';
    final security = value('security', 'none').toLowerCase();
    if (!{'tcp', 'ws', 'grpc', 'httpupgrade', 'xhttp'}.contains(network) ||
        !{'none', 'tls', 'reality'}.contains(security)) {
      throw _invalid;
    }
    final stream = <String, dynamic>{'network': network, 'security': security};
    final transportHost = value('host', host);
    final serverName = value('sni', transportHost);
    if (security == 'tls') {
      stream['tlsSettings'] = {
        'serverName': serverName,
        'allowInsecure': false,
        if (value('alpn').isNotEmpty) 'alpn': value('alpn').split(','),
        if (value('fp').isNotEmpty) 'fingerprint': value('fp'),
      };
    } else if (security == 'reality') {
      if (value('pbk').isEmpty || !{'tcp', 'grpc', 'xhttp'}.contains(network)) {
        throw _invalid;
      }
      stream['realitySettings'] = {
        'serverName': serverName,
        'publicKey': value('pbk'),
        'shortId': value('sid'),
        'fingerprint': value('fp', 'chrome'),
        'spiderX': value('spx', '/'),
      };
    }
    if (network == 'ws') {
      stream['wsSettings'] = {
        'path': value('path', '/'),
        'host': transportHost,
      };
    } else if (network == 'grpc') {
      stream['grpcSettings'] = {
        'serviceName': value('serviceName'),
        if (value('mode') == 'multi') 'multiMode': true,
        if (value('authority').isNotEmpty) 'authority': value('authority'),
      };
    } else if (network == 'httpupgrade') {
      stream['httpupgradeSettings'] = {
        'path': value('path', '/'),
        'host': transportHost,
      };
    } else if (network == 'xhttp') {
      stream['xhttpSettings'] = {
        'path': value('path', '/'),
        'host': transportHost,
        if (value('mode').isNotEmpty) 'mode': value('mode'),
      };
    } else if (value('headerType') == 'http') {
      stream['tcpSettings'] = {
        'header': {
          'type': 'http',
          'request': {
            'path': value('path', '/').split(','),
            'headers': {'Host': transportHost.split(',')},
          },
        },
      };
    } else if (!{'', 'none'}.contains(value('headerType'))) {
      throw _invalid;
    }
    return stream;
  }

  static Map<String, dynamic> _configuration(
    String name,
    String protocol,
    Map<String, dynamic> settings,
    Map<String, dynamic> stream,
  ) =>
      {
        'remarks': name,
        // Generated links must also work in Android's proxy-only mode.
        'inbounds': [
          {
            'tag': 'socks-in',
            'protocol': 'socks',
            'listen': '127.0.0.1',
            'port': 10808,
            'settings': {'udp': true},
          },
          {
            'tag': 'http-in',
            'protocol': 'http',
            'listen': '127.0.0.1',
            'port': 10809,
          },
        ],
        'outbounds': [
          {
            'tag': 'proxy',
            'protocol': protocol,
            'settings': settings,
            'streamSettings': stream,
          },
        ],
      };
}
