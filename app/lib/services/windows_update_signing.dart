import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

const windowsUpdatePublicKeyAsset =
    'assets/update/windows-ed25519-public-key.txt';
const windowsUpdateSigningDomain = 'OksanaVPN Windows Update v1\n';

/// Detached Ed25519 signature over exact release metadata. The caller supplies
/// the locally validated expected fields, not a public key from the release.
Future<bool> verifyWindowsUpdateDescriptor(String envelope,
    Map<String, Object> expected, String pinnedPublicKey) async {
  try {
    if (envelope.length > 16384) return false;
    final decoded = jsonDecode(envelope);
    if (decoded is! Map ||
        decoded.length != 3 ||
        decoded['schema'] != 1 ||
        decoded['payload'] is! String ||
        decoded['signature'] is! String) {
      return false;
    }
    final key = base64Decode(pinnedPublicKey.trim());
    final payload = base64Decode(decoded['payload'] as String);
    final signature = base64Decode(decoded['signature'] as String);
    if (key.length != 32 || signature.length != 64 || payload.length > 4096) {
      return false;
    }
    final good = await Ed25519().verify(
        [...utf8.encode(windowsUpdateSigningDomain), ...payload],
        signature: Signature(signature,
            publicKey: SimplePublicKey(key, type: KeyPairType.ed25519)));
    if (!good) return false;
    final metadata = jsonDecode(utf8.decode(payload));
    if (metadata is! Map || metadata.length != expected.length) return false;
    return expected.entries.every((e) =>
        (e.value is String
            ? metadata[e.key] is String
            : metadata[e.key] is int) &&
        metadata[e.key] == e.value);
  } catch (_) {
    return false;
  }
}

Future<String> loadWindowsUpdatePublicKey() =>
    rootBundle.loadString(windowsUpdatePublicKeyAsset);

/// Only successful verification can construct this token. The coordinator
/// accepts the exact same authenticated hash and full version, not a flag
/// copied from an untrusted manifest.
class VerifiedWindowsUpdateProof {
  const VerifiedWindowsUpdateProof._(this.sha256Digest, this.fullVersion);
  final String sha256Digest;
  final String fullVersion;

  bool matches(String hash, String version) =>
      sha256Digest == hash && fullVersion == version;
}

Future<VerifiedWindowsUpdateProof?> authorizeWindowsUpdateDescriptor(
    String envelope,
    Map<String, Object> expected,
    String pinnedPublicKey) async {
  if (expected['platform'] != 'windows' ||
      expected['arch'] != 'x64' ||
      expected['mode'] != 'unsigned-manual' ||
      expected['sha256'] is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(expected['sha256'] as String) ||
      expected['version'] is! String ||
      expected['build'] is! int) {
    return null;
  }
  if (!await verifyWindowsUpdateDescriptor(
      envelope, expected, pinnedPublicKey)) {
    return null;
  }
  return VerifiedWindowsUpdateProof._(expected['sha256'] as String,
      "${expected['version']}+${expected['build']}");
}
