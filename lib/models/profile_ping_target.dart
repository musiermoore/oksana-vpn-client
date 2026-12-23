import 'dart:io';

const defaultHttpPingTarget =
    'https://connectivitycheck.gstatic.com/generate_204';

/// HTTP probes test a URL through the selected profile, not a local ICMP ping.
/// Accept explicit HTTP(S) or a bare hostname/IP (HTTPS by default). Never
/// include credentials/fragments or pass user input to a shell.
String? normalizeHttpPingTarget(String raw) {
  final input = raw.trim();
  if (input.isEmpty ||
      input.length > 2048 ||
      RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(input)) {
    return null;
  }
  try {
    final parsed = InternetAddress.tryParse(input);
    final uri = parsed != null
        ? Uri(scheme: 'https', host: input, path: '/')
        : Uri.tryParse(input.contains('://') ? input : 'https://$input');
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.port <= 0 ||
        uri.port > 65535) {
      return null;
    }
    final host = uri.host;
    if (InternetAddress.tryParse(host) == null) {
      final domain =
          host.endsWith('.') ? host.substring(0, host.length - 1) : host;
      if (domain.length > 253 ||
          RegExp(r'^\d+(\.\d+)+$').hasMatch(domain) ||
          domain.split('.').any((part) =>
              !RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$')
                  .hasMatch(part))) {
        return null;
      }
    }
    return (uri.path.isEmpty ? uri.replace(path: '/') : uri).toString();
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}
