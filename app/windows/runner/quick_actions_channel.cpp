#include "quick_actions_channel.h"

#include <flutter/standard_method_codec.h>
#include <strsafe.h>
#include <variant>

#include "resource.h"
#include "win32_window.h"

namespace {
constexpr UINT kTrayCallback = WM_APP + 42;
constexpr UINT kOpen = 1;
constexpr UINT kToggle = 2;
constexpr UINT kStatus = 3;
constexpr UINT kQuit = 4;
}  // namespace

QuickActionsChannel::QuickActionsChannel(flutter::FlutterEngine* engine,
                                         HWND window)
    : window_(window),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "oksanavpn/quick_actions",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "ready") {
      ready_ = true;
      ever_ready_ = true;
    } else if (call.method_name() == "unready") {
      ready_ = false;
      can_connect_ = false;
    } else if (call.method_name() == "closeForUpdate") {
      // Never use the hide-to-tray WM_CLOSE path for updater handoff.
      const bool posted = CanCloseForUpdate() &&
                          PostExitRequest(ExitReason::kUpdate);
      result->Success(flutter::EncodableValue(posted));
      return;
    } else if (call.method_name() == "update") {
      const auto* values = call.arguments()
                               ? std::get_if<flutter::EncodableMap>(call.arguments())
                               : nullptr;
      if (!values) {
        result->Error("invalid_state");
        return;
      }
      const auto phase = values->find(flutter::EncodableValue("phase"));
      const auto can_connect = values->find(flutter::EncodableValue("canConnect"));
      const auto can_quit = values->find(flutter::EncodableValue("canQuit"));
      const auto* phase_value = phase == values->end()
                                    ? nullptr
                                    : std::get_if<std::string>(&phase->second);
      const auto* connect_value = can_connect == values->end()
                                      ? nullptr
                                      : std::get_if<bool>(&can_connect->second);
      const auto* quit_value = can_quit == values->end()
                                   ? nullptr
                                   : std::get_if<bool>(&can_quit->second);
      phase_ = phase_value ? *phase_value : "disconnected";
      can_connect_ = connect_value && *connect_value;
      can_quit_ = quit_value && *quit_value;
    } else {
      result->NotImplemented();
      return;
    }
    UpdateIcon();
    result->Success();
  });
  icon_.cbSize = static_cast<DWORD>(sizeof(icon_));
  icon_.hWnd = window_;
  icon_.uID = 1;
  icon_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  icon_.uCallbackMessage = kTrayCallback;
  icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  if (!icon_.hIcon) icon_.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
  AddIcon();
}

QuickActionsChannel::~QuickActionsChannel() {
  channel_->SetMethodCallHandler(nullptr);
  if (icon_added_) Shell_NotifyIconW(NIM_DELETE, &icon_);
}

std::wstring QuickActionsChannel::StatusText() const {
  if (phase_ == "running") return L"Oksana VPN: \u041f\u043e\u0434\u043a\u043b\u044e\u0447\u0451\u043d";
  if (phase_ == "starting") return L"Oksana VPN: \u041f\u043e\u0434\u043a\u043b\u044e\u0447\u0435\u043d\u0438\u0435\u2026";
  if (phase_ == "stopping") return L"Oksana VPN: \u041e\u0442\u043a\u043b\u044e\u0447\u0435\u043d\u0438\u0435\u2026";
  if (phase_ == "error") return L"Oksana VPN: \u041e\u0448\u0438\u0431\u043a\u0430 \u043f\u043e\u0434\u043a\u043b\u044e\u0447\u0435\u043d\u0438\u044f";
  return L"Oksana VPN: \u041e\u0442\u043a\u043b\u044e\u0447\u0451\u043d";
}

std::optional<std::string> QuickActionsChannel::CurrentAction() const {
  if (!ready_ || exit_request_.pending()) return std::nullopt;
  if (phase_ == "running") return "disconnect";
  if (can_connect_ && (phase_ == "disconnected" || phase_ == "error")) {
    return "connect";
  }
  return std::nullopt;
}

void QuickActionsChannel::AddIcon() {
  const auto status = StatusText();
  StringCchCopyW(icon_.szTip, ARRAYSIZE(icon_.szTip), status.c_str());
  icon_added_ = Shell_NotifyIconW(NIM_ADD, &icon_) == TRUE;
}

void QuickActionsChannel::UpdateIcon() {
  if (!icon_added_) return;
  const auto status = StatusText();
  StringCchCopyW(icon_.szTip, ARRAYSIZE(icon_.szTip), status.c_str());
  Shell_NotifyIconW(NIM_MODIFY, &icon_);
}

void QuickActionsChannel::OpenWindow() {
  Win32Window::RestoreAndFocus(window_);
}

bool QuickActionsChannel::CanTrayQuit() const {
  // Before the VPN controller has ever started, the login view has not opened
  // a connection. After that, rely on the controller's confirmed idle state.
  // Keep the last known state if the view is subsequently disposed.
  return !ever_ready_ || (phase_ == "disconnected" && can_quit_);
}

bool QuickActionsChannel::CanCloseForUpdate() const {
  // The explicitly confirmed update flow already has a separate Dart-side
  // runtime gate. Do not alter its contract or auto-disconnect here.
  return ready_ && phase_ == "disconnected";
}

bool QuickActionsChannel::PostExitRequest(ExitReason reason) {
  if (!exit_request_.Reserve(reason)) return false;
  if (PostMessageW(window_, kRunRequestedExit, 0, 0)) return true;
  exit_request_.Reset();
  if (reason == ExitReason::kTray) {
    OpenWindow();
    MessageBoxW(window_, L"Не удалось начать выход. Повторите попытку.",
                L"Oksana VPN", MB_OK | MB_ICONWARNING);
  }
  return false;
}

WindowExit::Action QuickActionsChannel::BeginExit() {
  return exit_request_.Begin(CanTrayQuit(), CanCloseForUpdate());
}

WindowExit::Action QuickActionsChannel::FinishExit(bool absent) {
  return exit_request_.Finish(absent, CanTrayQuit());
}

void QuickActionsChannel::ShowMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  const auto status = StatusText();
  AppendMenuW(menu, MF_STRING | MF_GRAYED, kStatus, status.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  const auto action = CurrentAction();
  AppendMenuW(menu, MF_STRING | (action ? MF_ENABLED : MF_GRAYED), kToggle,
              phase_ == "running" ? L"\u041e\u0442\u043a\u043b\u044e\u0447\u0438\u0442\u044c" : L"\u041f\u043e\u0434\u043a\u043b\u044e\u0447\u0438\u0442\u044c");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kOpen, L"\u041e\u0442\u043a\u0440\u044b\u0442\u044c Oksana VPN");
  const bool can_quit = !exit_request_.pending() && CanTrayQuit();
  AppendMenuW(menu, MF_STRING | (can_quit ? MF_ENABLED : MF_GRAYED), kQuit,
              can_quit ? L"\u0412\u044b\u0445\u043e\u0434"
                       : L"\u0412\u044b\u0445\u043e\u0434 (\u0441\u043d\u0430\u0447\u0430\u043b\u0430 \u043e\u0442\u043a\u043b\u044e\u0447\u0438\u0442\u0435 VPN)");
  POINT position{};
  GetCursorPos(&position);
  SetForegroundWindow(window_);
  const auto command = static_cast<UINT>(TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, position.x, position.y, 0,
      window_, nullptr));
  PostMessageW(window_, WM_NULL, 0, 0);
  DestroyMenu(menu);
  if (command == kOpen) {
    OpenWindow();
  } else if (command == kQuit && CanTrayQuit()) {
    PostExitRequest(ExitReason::kTray);
  } else if (command == kToggle) {
    const auto current = CurrentAction();
    if (current && action == current) {
      channel_->InvokeMethod("action", std::make_unique<flutter::EncodableValue>(*current));
    }
  }
}

std::optional<LRESULT> QuickActionsChannel::HandleMessage(
    UINT message, WPARAM /*wparam*/, LPARAM lparam) {
  if (taskbar_created_ && message == taskbar_created_) {
    AddIcon();  // Explorer restart removes the previous notification icon.
    return 0;
  }
  if (message != kTrayCallback) return std::nullopt;
  switch (lparam) {
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      ShowMenu();
      break;
    case WM_LBUTTONUP:
      OpenWindow();
      break;
  }
  return 0;
}
