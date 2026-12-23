#ifndef RUNNER_QUICK_ACTIONS_CHANNEL_H_
#define RUNNER_QUICK_ACTIONS_CHANNEL_H_

#include <windows.h>
#include <shellapi.h>
#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <memory>
#include <optional>
#include <string>

// Status tray toggles the currently selected profile through Flutter's own
// connection controller. Closing the application still closes it normally.
class QuickActionsChannel {
 public:
  QuickActionsChannel(flutter::FlutterEngine* engine, HWND window);
  ~QuickActionsChannel();
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                        LPARAM lparam);

 private:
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
  bool can_connect_ = false;
  std::string phase_ = "disconnected";
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_QUICK_ACTIONS_CHANNEL_H_
