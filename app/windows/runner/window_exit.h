#pragma once

// Owned by the window thread. Keep the reservation through the posted
// completion, including the interval after the worker callback returns.
class WindowExit {
 public:
  enum class Reason { kNone, kTray, kUpdate };
  enum class Action { kIgnore, kRelease, kClose, kRetry };

  bool pending() const { return reason_ != Reason::kNone; }
  // Dart proxy creation can span multiple awaits outside the serial TUN lane.
  bool BeginConnect() {
    if (pending() || connecting_) return false;
    connecting_ = true;
    return true;
  }
  void EndConnect() { connecting_ = false; }
  bool Reserve(Reason reason) {
    if (pending() || connecting_ || reason == Reason::kNone) return false;
    reason_ = reason;
    return true;
  }
  Action Begin(bool tray_allowed, bool update_allowed) {
    if (!pending() || waiting_) return Action::kIgnore;
    if (reason_ == Reason::kUpdate) {
      Reset();
      return update_allowed ? Action::kClose : Action::kIgnore;
    }
    if (!tray_allowed) {
      Reset();
      return Action::kRetry;
    }
    waiting_ = true;
    return Action::kRelease;
  }
  Action Finish(bool absent, bool tray_allowed) {
    if (!waiting_) return Action::kIgnore;
    Reset();
    return absent && tray_allowed ? Action::kClose : Action::kRetry;
  }
  void Reset() {
    reason_ = Reason::kNone;
    waiting_ = false;
  }

 private:
  Reason reason_ = Reason::kNone;
  bool waiting_ = false;
  bool connecting_ = false;
};
