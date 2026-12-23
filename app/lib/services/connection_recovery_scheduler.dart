import 'dart:async';

/// A cancellable in-memory backoff. It never restores intent across launches
/// and resets only on a successful connection or new explicit connection.
class ConnectionRecoveryScheduler {
  ConnectionRecoveryScheduler(
      {this.delays = const [
        Duration(seconds: 2),
        Duration(seconds: 5),
        Duration(seconds: 10),
        Duration(seconds: 20),
        Duration(seconds: 40),
        Duration(minutes: 1),
      ]});
  final List<Duration> delays;
  Timer? _timer;
  int _attempts = 0;
  bool _enabled = false;
  bool get pending => _timer?.isActive ?? false;
  int get attempts => _attempts;
  bool get exhausted => _attempts >= delays.length;

  void arm() {
    cancel();
    _enabled = true;
    _attempts = 0;
  }

  void disarm() {
    cancel();
    _enabled = false;
    _attempts = 0;
  }

  void success() {
    cancel();
    _attempts = 0;
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  bool schedule(Future<void> Function() attempt, {bool immediate = false}) {
    if (!_enabled || pending || exhausted) return false;
    final delay = immediate ? Duration.zero : delays[_attempts];
    _timer = Timer(delay, () {
      _timer = null;
      if (!_enabled) return;
      _attempts++;
      unawaited(attempt());
    });
    return true;
  }
}
