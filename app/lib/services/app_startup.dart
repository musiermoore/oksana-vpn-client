import 'dart:io';

import 'package:flutter/services.dart';

enum StartupStatus { on, off, moved, blocked, conflict, unavailable }

class AppStartup {
  const AppStartup();

  static const _channel = MethodChannel('oksanavpn/startup');
  bool get isMacOS => Platform.isMacOS;
  bool get supported => Platform.isWindows || isMacOS;

  Future<StartupStatus> read() async => StartupStatus.values
      .byName(await _channel.invokeMethod<String>('get') ?? '');

  Future<void> setEnabled(bool enabled) =>
      _channel.invokeMethod<void>('setEnabled', enabled);
}
