#include "flutter_window.h"

#include <optional>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "single_instance.h"

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateStartupChannel(flutter::BinaryMessenger* messenger);

FlutterWindow::FlutterWindow(
    const flutter::DartProject& project,
    std::vector<std::string> command_line_arguments,
    bool protocol_registered)
    : project_(project),
      command_line_arguments_(std::move(command_line_arguments)),
      protocol_registered_(protocol_registered) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  deep_link_channel_ = std::make_unique<WindowsDeepLinkChannel>(
      flutter_controller_->engine(), command_line_arguments_,
      protocol_registered_);
  windows_vpn_channel_ =
      std::make_unique<WindowsVpnChannel>(flutter_controller_->engine(), GetHandle());
  quick_actions_channel_ = std::make_unique<QuickActionsChannel>(
      flutter_controller_->engine(), GetHandle());
  startup_channel_ = CreateStartupChannel(flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  startup_channel_.reset();
  quick_actions_channel_.reset();
  deep_link_channel_.reset();
  windows_vpn_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  switch (message) {
    case kVpnReply:
    case kCatalogReply:
      if (windows_vpn_channel_) windows_vpn_channel_->Drain(message);
      return 0;
    case kActivateExistingWindow:
      RestoreAndFocus(hwnd);
      return 0;
    case WM_COPYDATA: {
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (!deep_link_channel_ || !data ||
          data->dwData != kActivationLinkMessage || !data->lpData ||
          data->cbData > kMaxOksanaAuthDeepLinkBytes) {
        return FALSE;
      }
      const std::string_view link(static_cast<const char*>(data->lpData),
                                  data->cbData);
      if (!IsOksanaAuthDeepLink(link)) return FALSE;
      deep_link_channel_->EnqueueAuthDeepLink(link);
      RestoreAndFocus(hwnd);
      return TRUE;
    }
    case WM_CLOSE:
      SaveWindowSize(hwnd);
      if (quick_actions_channel_ && quick_actions_channel_->HasIcon()) {
        ShowWindow(hwnd, SW_HIDE);
      } else {
        // If Explorer cannot host the icon, keep a way to restore the window.
        ShowWindow(hwnd, SW_MINIMIZE);
      }
      return 0;
    case kRunRequestedExit:
      if (quick_actions_channel_ &&
          quick_actions_channel_->ConsumeExitRequest()) {
        SaveWindowSize(hwnd);
        DestroyWindow(hwnd);
      }
      return 0;
    case WM_EXITSIZEMOVE:
      SaveWindowSize(hwnd);
      break;
    case WM_ENDSESSION:
      if (wparam) SaveWindowSize(hwnd);
      break;
  }
  if (quick_actions_channel_) {
    if (const auto result = quick_actions_channel_->HandleMessage(message, wparam, lparam)) {
      return *result;
    }
  }
  if (message == WM_SETTINGCHANGE && windows_vpn_channel_) {
    windows_vpn_channel_->NotifySystemThemeChanged();
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
