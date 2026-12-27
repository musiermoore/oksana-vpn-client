#ifndef RUNNER_WINDOWS_VPN_CHANNEL_H_
#define RUNNER_WINDOWS_VPN_CHANNEL_H_

#include <flutter/encodable_value.h>
#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>

#include <functional>
#include <memory>
#include "window_worker.h"
#include "window_exit.h"

inline constexpr UINT kVpnReply = WM_APP + 45;
inline constexpr UINT kCatalogReply = WM_APP + 46;

class WindowsVpnChannel {
 public:
  explicit WindowsVpnChannel(flutter::FlutterEngine* engine, HWND window,
                             WindowExit& exit_gate);
  bool ReleaseForTray(std::function<void(bool)> done);
  void Drain(UINT message);
  ~WindowsVpnChannel();
  void NotifySystemThemeChanged();
  WindowsVpnChannel(const WindowsVpnChannel&) = delete;
  WindowsVpnChannel& operator=(const WindowsVpnChannel&) = delete;

 private:
  struct Reply {
    flutter::EncodableValue value;
    std::string error = "worker_failed";
    std::string message = "Windows operation failed.";

    void Success(flutter::EncodableValue data) {
      value = std::move(data);
      error.clear();
    }
    void Error(const std::string& code, const std::string& detail) {
      error = code;
      message = detail;
    }
  };
  using Result = flutter::MethodResult<flutter::EncodableValue>;
  WindowExit& exit_gate_;
  WindowWorker<Reply> transport_;
  WindowWorker<Reply> catalog_;
  unsigned long long next_request_ = 0;
  static void Request(const flutter::EncodableMap& arguments, Reply* result,
                      HANDLE closed, ULONGLONG deadline);
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_WINDOWS_VPN_CHANNEL_H_
