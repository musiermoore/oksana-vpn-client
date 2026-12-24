import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../vpn/vpn_runtime.dart';

/// Read version metadata only. Never start, stop, or configure the VPN.
class XrayCoreVersionService {
  const XrayCoreVersionService({
    this.androidChannel = const MethodChannel('oksanavpn/android_vpn'),
  });

  final MethodChannel androidChannel;
  static const _proxyOverride = String.fromEnvironment('XRAY_EXECUTABLE');
  static const _timeout = Duration(seconds: 5);
  static final _versionPattern =
      RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}([.-][A-Za-z0-9]{1,16}){0,3}$');

  static String? sanitize(String? value) {
    if (value == null || value.length > 80) return null;
    final version = value.trim();
    return _versionPattern.hasMatch(version) ? version : null;
  }

  /// The CLI's first line is `Xray <version> (...)`.
  /// Do not display raw subprocess output or stderr.
  static String? parseCliOutput(String output) {
    final firstLine = output.split('\n').first.trim();
    final match = RegExp(r'^Xray\s+(\S+)(?:\s|$)').firstMatch(firstLine);
    return sanitize(match?.group(1));
  }

  Future<String?> readAndroidVersion() async {
    try {
      final result = await androidChannel
          .invokeMethod<String>('xrayVersion')
          .timeout(_timeout);
      return sanitize(result);
    } catch (_) {
      return null;
    }
  }

  /// The LaunchDaemon runs this installed binary, not the bundle resource.
  /// If not yet installed, the actual TUN core's version is unavailable.
  Future<String?> readMacosTunVersion([File? installedCore]) async {
    final core =
        installedCore ?? File('/Library/Application Support/OksanaVPN/xray');
    try {
      if (await FileSystemEntity.type(core.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await FileSystemEntity.type(core.parent.path, followLinks: false) !=
              FileSystemEntityType.directory) {
        return null;
      }
    } catch (_) {
      return null;
    }
    return readExecutableVersion(core);
  }

  Future<String?> read(VpnMode mode) async {
    if (Platform.isAndroid) return readAndroidVersion();
    if (!Platform.isWindows && !Platform.isMacOS) return null;
    if (Platform.isMacOS && mode == VpnMode.tun) {
      return readMacosTunVersion();
    }

    final executable = File(Platform.resolvedExecutable);
    // Match the native/Proxy runtime's core selection; a proxy-only developer
    // override must not be reported for the native TUN helper.
    File core;
    if (mode == VpnMode.proxy && _proxyOverride.isNotEmpty) {
      core = File(_proxyOverride);
    } else if (Platform.isWindows) {
      core = File('${executable.parent.path}/xray.exe');
    } else {
      core = File('${executable.parent.parent.path}/Resources/xray');
      if (mode == VpnMode.proxy && !await core.exists()) {
        core = File('/opt/homebrew/bin/xray');
      }
    }
    return readExecutableVersion(core);
  }

  Future<String?> readExecutableVersion(File executable) async {
    Process? process;
    try {
      if (!await executable.exists()) return null;
      process = await Process.start(
        executable.absolute.path,
        const ['version'],
        runInShell: false,
      );
      // Drain both streams, retain just enough of stdout for the first line.
      final stdout = process.stdout.fold<List<int>>(<int>[], (bytes, chunk) {
        final remaining = 4096 - bytes.length;
        if (remaining > 0) bytes.addAll(chunk.take(remaining));
        return bytes;
      });
      final result = await Future.wait<Object?>([
        process.exitCode,
        stdout,
        process.stderr.drain<void>(),
      ]).timeout(_timeout);
      if (result[0] != 0) return null;
      return parseCliOutput(
          utf8.decode(result[1] as List<int>, allowMalformed: true));
    } catch (_) {
      // Only this short-lived metadata child can be killed, never the active
      // Xray process or helper.
      process?.kill();
      return null;
    }
  }
}
