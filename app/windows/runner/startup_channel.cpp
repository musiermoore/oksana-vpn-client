#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "startup_registration.h"

namespace {
constexpr wchar_t kRun[] = LR"(Software\Microsoft\Windows\CurrentVersion\Run)";
constexpr wchar_t kApproval[] =
    LR"(Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run)";
constexpr wchar_t kOwner[] = LR"(Software\Oksana VPN\Startup)";
constexpr wchar_t kName[] = L"Oksana VPN";

bool Missing(LSTATUS status) {
  return status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND;
}

std::wstring ReadString(const wchar_t* key) {
  wchar_t data[262] = {};
  DWORD bytes = sizeof(data);
  const auto status = RegGetValueW(HKEY_CURRENT_USER, key, kName, RRF_RT_REG_SZ,
                                   nullptr, data, &bytes);
  if (Missing(status)) return {};
  if (status != ERROR_SUCCESS || bytes < 2 * sizeof(wchar_t) ||
      bytes != (wcslen(data) + 1) * sizeof(wchar_t)) {
    throw std::runtime_error("invalid entry");
  }
  return data;
}

void WriteString(const wchar_t* key, const std::wstring& value) {
  const auto status = value.empty()
      ? RegDeleteKeyValueW(HKEY_CURRENT_USER, key, kName)
      : RegSetKeyValueW(HKEY_CURRENT_USER, key, kName, REG_SZ, value.c_str(),
                        static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
  if (status != ERROR_SUCCESS && !(value.empty() && Missing(status))) {
    throw std::runtime_error("registry write failed");
  }
}

class UserStartup final : public startup::Store {
 public:
  std::wstring Command() override { return ReadString(kRun); }
  std::wstring Owner() override { return ReadString(kOwner); }
  void SetCommand(const std::wstring& command) override { WriteString(kRun, command); }
  void SetOwner(const std::wstring& command) override { WriteString(kOwner, command); }

  // Explorer owns this optional value. Fail closed for unknown formats.
  bool Approved() override {
    BYTE data[32] = {};
    DWORD bytes = sizeof(data);
    const auto status = RegGetValueW(HKEY_CURRENT_USER, kApproval, kName,
                                     RRF_RT_REG_BINARY, nullptr, data, &bytes);
    if (Missing(status)) return true;
    if (status != ERROR_SUCCESS || bytes < sizeof(DWORD)) {
      throw std::runtime_error("startup approval unavailable");
    }
    return (data[0] == 2 || data[0] == 6) &&
           data[1] == 0 && data[2] == 0 && data[3] == 0;
  }
};

std::string StatusName(startup::Status status) {
  switch (status) {
    case startup::Status::on: return "on";
    case startup::Status::off: return "off";
    case startup::Status::moved: return "moved";
    case startup::Status::blocked: return "blocked";
    case startup::Status::conflict: return "conflict";
  }
  throw std::runtime_error("unknown state");
}
}  // namespace

using Value = flutter::EncodableValue;
using Channel = flutter::MethodChannel<Value>;

std::unique_ptr<Channel> CreateStartupChannel(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_unique<Channel>(
      messenger, "oksanavpn/startup", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const flutter::MethodCall<Value>& call,
                                   std::unique_ptr<flutter::MethodResult<Value>> result) {
    try {
      wchar_t path[261] = {};
      const auto length = GetModuleFileNameW(nullptr, path, 261);
      if (!length || length >= 261) throw std::runtime_error("path unavailable");
      const auto expected = startup::CommandFor(path);
      UserStartup registry;
      if (call.method_name() == "get") {
        result->Success(Value(StatusName(startup::Read(registry, expected))));
      } else if (call.method_name() == "setEnabled") {
        const auto enabled = call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
        if (!enabled) {
          result->Error("argument", "Expected a boolean");
          return;
        }
        startup::Set(registry, expected, *enabled);
        result->Success();
      } else {
        result->NotImplemented();
      }
    } catch (const std::exception&) {
      result->Error("startup", "Windows startup registration unavailable");
    }
  });
  return channel;
}
