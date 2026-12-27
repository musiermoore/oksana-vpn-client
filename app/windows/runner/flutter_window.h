#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/method_channel.h>
#include <flutter/flutter_view_controller.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "deep_link_channel.h"
#include "quick_actions_channel.h"
#include "windows_vpn_channel.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project,
                         std::vector<std::string> command_line_arguments,
                         bool protocol_registered);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;
  std::vector<std::string> command_line_arguments_;
  bool protocol_registered_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<WindowsDeepLinkChannel> deep_link_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      startup_channel_;
  std::unique_ptr<QuickActionsChannel> quick_actions_channel_;
  std::unique_ptr<WindowsVpnChannel> windows_vpn_channel_;
  std::optional<bool> tray_reply_;
  void ApplyExit(HWND hwnd, WindowExit::Action action);
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
