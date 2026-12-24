import 'dart:async';

import 'package:flutter/services.dart';

import '../vpn/vpn_runtime.dart';

enum SystemQuickAction { connect, disconnect }

typedef SystemQuickActionHandler = Future<void> Function(SystemQuickAction);

/// The platform exposes controls and permits explicit desktop quit only after
/// the VPN screen reports a safe state. No secrets or profiles travel here.
class SystemQuickActions {
  SystemQuickActions({
    MethodChannel channel = const MethodChannel('oksanavpn/quick_actions'),
  }) : _channel = channel;

  static SystemQuickActions? _owner;
  final MethodChannel _channel;
  SystemQuickActionHandler? _handler;
  VpnRuntimePhase? _phase;
  bool? _canConnect;
  bool? _canQuit;
  bool _handling = false;

  Future<void> start({required SystemQuickActionHandler onAction}) async {
    _owner = this;
    _handler = onAction;
    _phase = null;
    _canConnect = null;
    _canQuit = null;
    _channel.setMethodCallHandler(_handle);
    await _invoke('ready');
  }

  Future<void> update({
    required VpnRuntimePhase phase,
    required bool canConnect,
    bool canQuit = false,
  }) async {
    final desktopQuitAllowed = phase == VpnRuntimePhase.disconnected && canQuit;
    if (!identical(_owner, this) ||
        (_phase == phase &&
            _canConnect == canConnect &&
            _canQuit == desktopQuitAllowed)) {
      return;
    }
    _phase = phase;
    _canConnect = canConnect;
    _canQuit = desktopQuitAllowed;
    await _invoke('update', <String, Object>{
      'phase': phase.name,
      'canConnect': canConnect,
      'canQuit': desktopQuitAllowed,
    });
  }

  Future<void> _handle(MethodCall call) async {
    if (!identical(_owner, this) || call.method != 'action' || _handling) {
      return;
    }
    final action = switch (call.arguments) {
      'connect' => SystemQuickAction.connect,
      'disconnect' => SystemQuickAction.disconnect,
      _ => null,
    };
    final handler = _handler;
    if (handler == null || action == null) return;
    if (action == SystemQuickAction.connect &&
        (_canConnect != true ||
            ![VpnRuntimePhase.disconnected, VpnRuntimePhase.error]
                .contains(_phase))) {
      return;
    }
    if (action == SystemQuickAction.disconnect &&
        _phase != VpnRuntimePhase.running) {
      return;
    }
    _handling = true;
    try {
      await handler(action);
    } finally {
      _handling = false;
    }
  }

  Future<void> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // System controls aren't available on all Flutter test/host platforms.
    } on PlatformException {
      // Native controls are auxiliary; they must never break VPN operation.
    }
  }

  void dispose() {
    _handler = null;
    if (!identical(_owner, this)) return;
    _owner = null;
    _channel.setMethodCallHandler(null);
    unawaited(_invoke('unready'));
  }
}
