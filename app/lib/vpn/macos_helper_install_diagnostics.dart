import 'dart:convert';

import 'vpn_diagnostic.dart';

const requiredMacosHelperVersion = 4;

/// The manifest is emitted by the native packaging phase, not Dart hot reload.
/// Its hash identifies exactly the bundled, signed helper executable.
class MacosHelperManifest {
  const MacosHelperManifest(this.apiVersion, this.sha256, this.coreVersion);
  final int apiVersion;
  final String sha256;
  final String? coreVersion;

  static MacosHelperManifest? parse(String content) {
    try {
      final value = jsonDecode(content);
      if (value is! Map) return null;
      final version = value['apiVersion'];
      final hash = value['helperSHA256'];
      final core = value['coreVersion'];
      if (version is! int ||
          version <= 0 ||
          version > 1000 ||
          hash is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        return null;
      }
      final safeCore = core is String &&
              RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}([.-][A-Za-z0-9]{1,16}){0,3}$')
                  .hasMatch(core)
          ? core
          : null;
      return MacosHelperManifest(version, hash, safeCore);
    } catch (_) {
      return null;
    }
  }

  bool accepts(String hash) =>
      apiVersion == requiredMacosHelperVersion && sha256 == hash;
}

/// Convert native output into only predefined stages/codes and numbers.
/// Never retain stderr, usernames, resource paths, or shell output.
VpnDiagnostic classifyMacosInstallerFailure(String stderr, int processCode) {
  const stages = {
    'install_privileges': 'install_denied',
    'install_owner': 'install_owner_invalid',
    'install_resources': 'install_resource_missing',
    'install_copy': 'install_copy_failed',
    'install_permissions': 'install_permissions_failed',
    'install_plist': 'install_plist_invalid',
    'install_bootstrap': 'install_launch_failed',
    'install_kickstart': 'install_launch_failed',
  };
  final marker =
      RegExp(r'OKSANA_INSTALL_ERROR:([a-z_]+):(\d{1,3})').firstMatch(stderr);
  final stage = marker?.group(1);
  if (stage != null && stages.containsKey(stage)) {
    return VpnDiagnostic.fromCode(stages[stage],
        stage: stage,
        systemCode: int.tryParse(marker!.group(2)!) ?? processCode);
  }
  final appleCode = int.tryParse(
      RegExp(r'\((-?\d{1,8})\)\s*$').firstMatch(stderr)?.group(1) ?? '');
  final lower = stderr.toLowerCase();
  if (appleCode == -128 ||
      appleCode == -60006 ||
      lower.contains('user canceled') ||
      lower.contains('user cancelled')) {
    return VpnDiagnostic.fromCode('install_cancelled',
        stage: 'install_authorize', systemCode: appleCode ?? processCode);
  }
  if (appleCode == -60005 ||
      appleCode == -1743 ||
      lower.contains('not authorized') ||
      lower.contains('permission denied') ||
      lower.contains('authorization denied')) {
    return VpnDiagnostic.fromCode('install_denied',
        stage: 'install_authorize', systemCode: appleCode ?? processCode);
  }
  return VpnDiagnostic.fromCode('install_script_failed',
      stage: 'install_authorize', systemCode: appleCode ?? processCode);
}
