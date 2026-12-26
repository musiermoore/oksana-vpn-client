#include "windows_vpn_channel.h"
#include "windows_app_catalog.h"
#include "pipe_transfer.h"

#include <windows.h>
#include <shellapi.h>
#include <tlhelp32.h>
#include <flutter/standard_method_codec.h>

#include <array>
#include <cstdint>
#include <filesystem>
#include <string>
#include <variant>
#include <vector>

namespace {
constexpr char kChannelName[] = "oksanavpn/vpn_runtime";
constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\OksanaVpnRuntime-v1";
constexpr size_t kMaxConfigSize = 8 * 1024 * 1024;
constexpr size_t kMaxGeoDataSize = 32 * 1024 * 1024;
constexpr size_t kMaxPayloadSize = kMaxConfigSize + 2 * kMaxGeoDataSize + 12;
constexpr wchar_t kPreferredBrightnessKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr wchar_t kPreferredBrightnessValue[] = L"AppsUseLightTheme";

std::string ReadSystemBrightness() {
  DWORD light_mode = 1;
  DWORD value_size = sizeof(light_mode);
  const LSTATUS status = RegGetValueW(
      HKEY_CURRENT_USER, kPreferredBrightnessKey, kPreferredBrightnessValue,
      RRF_RT_REG_DWORD, nullptr, &light_mode, &value_size);
  return status == ERROR_SUCCESS && light_mode == 0 ? "dark" : "light";
}

std::wstring ExecutableDirectory() {
  std::array<wchar_t, 32768> path{};
  const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                          static_cast<DWORD>(path.size()));
  if (length == 0 || length >= path.size()) return {};
  return std::filesystem::path(path.data()).parent_path().wstring();
}

bool EnsureHelperStarted(std::string* error) {
  const auto directory = ExecutableDirectory();
  const auto helper = directory + L"\\oksana_vpn_privileged_helper.exe";
  if (GetFileAttributesW(helper.c_str()) == INVALID_FILE_ATTRIBUTES) {
    *error = "missing_runtime";
    return false;
  }
  SHELLEXECUTEINFOW info{};
  info.cbSize = sizeof(info);
  info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
  info.lpVerb = L"runas";
  info.lpFile = helper.c_str();
  info.lpParameters = L"--serve";
  info.nShow = SW_HIDE;
  if (!ShellExecuteExW(&info)) {
    *error = GetLastError() == ERROR_CANCELLED ? "cancelled" : "start_failed";
    return false;
  }
  if (info.hProcess) CloseHandle(info.hProcess);
  return true;
}

// A missing pipe alone is ambiguous: an elevated helper might be serving
// another request. Only report disconnected when process enumeration succeeds
// and confirms there is no companion anywhere in the system.
bool ConfirmHelperAbsent() {
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return false;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  if (!Process32FirstW(snapshot, &entry)) { CloseHandle(snapshot); return false; }
  do {
    if (_wcsicmp(entry.szExeFile, L"oksana_vpn_privileged_helper.exe") == 0) {
      CloseHandle(snapshot); return false;
    }
  } while (Process32NextW(snapshot, &entry));
  const bool complete = GetLastError() == ERROR_NO_MORE_FILES;
  CloseHandle(snapshot);
  return complete;
}

HANDLE ConnectToHelper(int attempts, HANDLE closed, ULONGLONG deadline) {
  for (int attempt = 0; attempt < attempts; ++attempt) {
    if (GetTickCount64() >= deadline || WaitForSingleObject(closed, 0) != WAIT_TIMEOUT) break;
    HANDLE pipe = CreateFileW(kPipeName, GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                             OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
    if (pipe != INVALID_HANDLE_VALUE) return pipe;
    const DWORD error = GetLastError();
    if (error != ERROR_PIPE_BUSY && error != ERROR_FILE_NOT_FOUND) break;
    if (error == ERROR_PIPE_BUSY) {
      WaitNamedPipeW(kPipeName, 100);
    } else if (attempt + 1 < attempts) {
      // WaitNamedPipe returns immediately while the new service has no pipe.
      if (WaitForSingleObject(closed, 100) != WAIT_TIMEOUT) break;
    }
  }
  return INVALID_HANDLE_VALUE;
}

const flutter::EncodableValue* Find(const flutter::EncodableMap& map,
                                    const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

template <typename T>
bool ReadField(const flutter::EncodableMap& map, const char* key,
               const T** value, size_t limit, bool optional = false) {
  const auto* item = Find(map, key);
  if (!item) return optional;
  const auto* data = std::get_if<T>(item);
  if (!data || data->size() > limit) return false;
  *value = data;
  return true;
}

}  // namespace

WindowsVpnChannel::WindowsVpnChannel(flutter::FlutterEngine* engine, HWND window)
    : transport_(window, kVpnReply), catalog_(window, kCatalogReply) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), kChannelName,
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleMethodCall(call, std::move(result));
      });
}

WindowsVpnChannel::~WindowsVpnChannel() {
  if (channel_) {
    channel_->SetMethodCallHandler(
        flutter::MethodCallHandler<flutter::EncodableValue>());
  }
}

void WindowsVpnChannel::Drain(UINT message) {
  if (message == kVpnReply) transport_.Drain();
  if (message == kCatalogReply) catalog_.Drain();
}

void WindowsVpnChannel::NotifySystemThemeChanged() {
  if (channel_) {
    channel_->InvokeMethod(
        "systemThemeChanged",
        std::make_unique<flutter::EncodableValue>(ReadSystemBrightness()));
  }
}

void WindowsVpnChannel::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "getSystemBrightness") {
    result->Success(flutter::EncodableValue(ReadSystemBrightness()));
    return;
  }
  auto submit = [&result](WindowWorker<Reply>& lane, std::string key,
                          WindowWorker<Reply>::Work work) {
    std::shared_ptr<Result> receiver(std::move(result));
    if (!lane.Submit(std::move(key), std::move(work), [receiver](const Reply& reply) {
          if (reply.error.empty()) receiver->Success(reply.value);
          else receiver->Error(reply.error, reply.message);
        })) {
      receiver->Error("busy", "Windows operation queue is full.");
    }
  };
  if (call.method_name() == "listWindowsApplications") {
    submit(catalog_, "list", [](HANDLE) {
      Reply reply;
      reply.Success(flutter::EncodableValue(ListWindowsApplications()));
      return reply;
    });
    return;
  }
  if (call.method_name() == "windowsApplicationIcon") {
    if (!call.arguments() || !std::holds_alternative<std::string>(*call.arguments())) {
      result->Error("invalid_path", "Expected an executable path.");
      return;
    }
    const auto& path = std::get<std::string>(*call.arguments());
    if (path.size() > 32767 * 4) {
      result->Error("invalid_path", "Executable path is too long.");
      return;
    }
    submit(catalog_, "icon:" + path, [path](HANDLE) {
      auto bytes = WindowsApplicationIcon(path);
      Reply reply;
      if (bytes.empty()) reply.Success(flutter::EncodableValue());
      else reply.Success(flutter::EncodableValue(std::move(bytes)));
      return reply;
    });
    return;
  }
  if (call.method_name() != "request" || !call.arguments() ||
      !std::holds_alternative<flutter::EncodableMap>(*call.arguments())) {
    result->NotImplemented();
    return;
  }
  // The codec owns the method arguments only during this callback. Copy the
  // request once and share it with the serial lane. Parse it off the UI thread.
  auto arguments = std::make_shared<flutter::EncodableMap>(
      std::get<flutter::EncodableMap>(*call.arguments()));
  const auto deadline = GetTickCount64() + 40000;
  submit(transport_, std::to_string(++next_request_), [arguments, deadline](HANDLE closed) {
    Reply reply;
    Request(*arguments, &reply, closed, deadline);
    return reply;
  });
}

void WindowsVpnChannel::Request(const flutter::EncodableMap& arguments,
                                Reply* result, HANDLE closed, ULONGLONG deadline) {
  if (GetTickCount64() >= deadline || WaitForSingleObject(closed, 0) != WAIT_TIMEOUT) {
    result->Error("timeout", "VPN request expired before dispatch.");
    return;
  }
  const std::string* action = nullptr;
  if (!ReadField(arguments, "command", &action, 6)) {
    result->Error("invalid_command", "Unsupported VPN operation.");
    return;
  }
  const auto& command = *action;
  if (command != "start" && command != "stop" && command != "status" && command != "exit") {
    result->Error("invalid_command", "Unsupported VPN operation.");
    return;
  }

  const std::string empty;
  const std::vector<uint8_t> no_data;
  const auto* config = &empty;
  const auto* geoip = &no_data;
  const auto* geosite = &no_data;
  if (command == "start") {
    if (!ReadField(arguments, "configuration", &config, kMaxConfigSize) || config->empty()) {
      result->Error("invalid_configuration", "Invalid VPN configuration.");
      return;
    }
    if (!ReadField(arguments, "geoipData", &geoip, kMaxGeoDataSize, true) ||
        !ReadField(arguments, "geositeData", &geosite, kMaxGeoDataSize, true)) {
      result->Error("invalid_configuration", "Geodata is too large.");
      return;
    }
  }

  // Only an explicit updater request retires an idle companion. Never
  // start/elevate another helper in this path.
  HANDLE pipe = ConnectToHelper(command == "exit" ? 20 : 1, closed, deadline);
  if (pipe == INVALID_HANDLE_VALUE && command == "start") {
    // Reuse a live companion without repeating UAC. Only a missing helper
    // starts a new elevated process; status never resurrects it.
    std::string error;
    if (WaitForSingleObject(closed, 0) != WAIT_TIMEOUT || GetTickCount64() >= deadline) {
      result->Error("timeout", "VPN request expired.");
      return;
    }
    if (!EnsureHelperStarted(&error)) {
      result->Error(error.c_str(), error == "cancelled"
          ? "Administrator consent was cancelled."
          : "The Windows VPN component is unavailable.");
      return;
    }
    pipe = ConnectToHelper(100, closed, deadline);
  }
  if (pipe == INVALID_HANDLE_VALUE) {
    if ((command == "status" || command == "exit") && ConfirmHelperAbsent()) {
      flutter::EncodableMap response;
      response[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
      response[flutter::EncodableValue("state")] = flutter::EncodableValue("disconnected");
      if (command == "exit") {
        response[flutter::EncodableValue("helperAbsent")] = flutter::EncodableValue(true);
      }
      result->Success(flutter::EncodableValue(response));
      return;
    }
    result->Error("start_failed", "The Windows VPN service did not respond.");
    return;
  }
  DWORD pipe_mode = PIPE_READMODE_BYTE;
  SetNamedPipeHandleState(pipe, &pipe_mode, nullptr, nullptr);
  const BYTE operation = command == "start" ? 1 : command == "stop" ? 2 : command == "status" ? 3 : 4;
  const uint32_t config_length = static_cast<uint32_t>(config->size());
  const uint32_t geoip_length = static_cast<uint32_t>(geoip->size());
  const uint32_t geosite_length = static_cast<uint32_t>(geosite->size());
  const uint32_t payload_length = command == "start"
      ? static_cast<uint32_t>(sizeof(config_length) + sizeof(geoip_length) +
          sizeof(geosite_length) + config->size() + geoip->size() + geosite->size())
      : 0;
  if (payload_length > kMaxPayloadSize) {
    CloseHandle(pipe);
    result->Error("invalid_configuration", "VPN request is too large.");
    return;
  }
  BYTE response = 0;
  PipeTransfer transfer(pipe, closed, deadline);
  bool ok = transfer.Write(&operation, sizeof(operation)) &&
            transfer.Write(&payload_length, sizeof(payload_length)) &&
            (payload_length == 0 ||
             (transfer.Write(&config_length, sizeof(config_length)) &&
              transfer.Write(&geoip_length, sizeof(geoip_length)) &&
              transfer.Write(&geosite_length, sizeof(geosite_length)) &&
              transfer.Write(config->data(), config_length) &&
              (geoip_length == 0 || transfer.Write(geoip->data(), geoip_length)) &&
              (geosite_length == 0 || transfer.Write(geosite->data(), geosite_length)))) &&
            transfer.Read(&response, sizeof(response));
  CloseHandle(pipe);
  if (!ok) {
    result->Error("transport_unknown", "Could not confirm Windows VPN state.");
    return;
  }

  if (command == "exit") {
    // Older helpers reject operation 4. A reply is not proof of process
    // termination: wait for confirmed absence without killing any process.
    if (response != 1) {
      result->Error("helper_in_use", "Idle VPN helper did not accept update shutdown.");
      return;
    }
    const auto exit_deadline = GetTickCount64() + 10000;
    while (!ConfirmHelperAbsent()) {
      if (GetTickCount64() >= deadline || GetTickCount64() >= exit_deadline ||
          WaitForSingleObject(closed, 100) != WAIT_TIMEOUT) {
        result->Error("helper_in_use", "VPN helper has not exited.");
        return;
      }
    }
  }

  flutter::EncodableMap response_map;
  response_map[flutter::EncodableValue("ok")] = flutter::EncodableValue(response != 0);
  if (command == "exit") {
    response_map[flutter::EncodableValue("helperAbsent")] = flutter::EncodableValue(true);
  }
  response_map[flutter::EncodableValue("state")] =
      flutter::EncodableValue(response == 2 ? "running" : "disconnected");
  if (response == 0) {
    response_map[flutter::EncodableValue("error")] =
        flutter::EncodableValue("The VPN component could not complete the operation.");
  }
  result->Success(flutter::EncodableValue(response_map));
}
