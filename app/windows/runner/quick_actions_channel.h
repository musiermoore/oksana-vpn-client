#ifndef RUNNER_QUICK_ACTIONS_CHANNEL_H_
#define RUNNER_QUICK_ACTIONS_CHANNEL_H_

#include "window_exit.h"
#include <windows.h>
#include <shellapi.h>
#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <memory>
#include <optional>
#include <string>

inline constexpr UINT kRunRequestedExit = WM_APP + 44;

// Status tray controls the existing Flutter connection controller. A window
// close hides it; explicit exit and updater handoff use a separate path.
class QuickActionsChannel {
 public:
  QuickActionsChannel(flutter::FlutterEngine* engine, HWND window);
  ~QuickActionsChannel();
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                        LPARAM lparam);
  bool HasIcon() const { return icon_added_; }
  WindowExit::Action BeginExit();
  WindowExit::Action FinishExit(bool absent);
  WindowExit& exit_gate() { return exit_request_; }

 private:
  using ExitReason = WindowExit::Reason;

  bool CanTrayQuit() const;
  bool CanCloseForUpdate() const;
  bool PostExitRequest(ExitReason reason);
  void AddIcon();
  void UpdateIcon();
  void ShowMenu();
  void OpenWindow();
  std::wstring StatusText() const;
  std::optional<std::string> CurrentAction() const;
  HWND window_;
  UINT taskbar_created_;
  NOTIFYICONDATAW icon_{};
  bool icon_added_ = false;
  bool ready_ = false;
  bool ever_ready_ = false;
  bool can_connect_ = false;
  bool can_quit_ = false;
  WindowExit exit_request_;
  std::string phase_ = "disconnected";
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_QUICK_ACTIONS_CHANNEL_H_
