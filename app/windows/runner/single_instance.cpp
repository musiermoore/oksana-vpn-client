#include "single_instance.h"

#include <sddl.h>

#include <algorithm>
#include <array>

#include "deep_link_channel.h"
#include "win32_window.h"

namespace {

std::wstring UserSid(HANDLE process) {
  HANDLE token = nullptr;
  if (!OpenProcessToken(process, TOKEN_QUERY, &token)) return {};
  DWORD bytes = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &bytes);
  std::vector<BYTE> buffer(bytes);
  const bool read = bytes != 0 &&
                    GetTokenInformation(token, TokenUser, buffer.data(), bytes,
                                        &bytes) != FALSE;
  CloseHandle(token);
  if (!read) return {};
  const auto* user = reinterpret_cast<const TOKEN_USER*>(buffer.data());
  LPWSTR sid = nullptr;
  if (!ConvertSidToStringSidW(user->User.Sid, &sid)) return {};
  std::wstring result(sid);
  LocalFree(sid);
  return result;
}

bool SameExecutable(HANDLE process) {
  std::array<wchar_t, 32768> running{};
  std::array<wchar_t, 32768> this_executable{};
  DWORD size = static_cast<DWORD>(running.size());
  const DWORD this_size = GetModuleFileNameW(
      nullptr, this_executable.data(),
      static_cast<DWORD>(this_executable.size()));
  return this_size != 0 && this_size < this_executable.size() &&
         QueryFullProcessImageNameW(process, 0, running.data(), &size) &&
         CompareStringOrdinal(running.data(), static_cast<int>(size),
                              this_executable.data(),
                              static_cast<int>(this_size), TRUE) == CSTR_EQUAL;
}

bool ActivateExisting(const std::wstring& sid, const std::string* link) {
  HWND window = nullptr;
  while ((window = FindWindowExW(nullptr, window, Win32Window::kWindowClassName,
                                nullptr)) != nullptr) {
    DWORD pid = 0;
    GetWindowThreadProcessId(window, &pid);
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) continue;
    const bool same_user = UserSid(process) == sid;
    // Do not hand an authentication callback to a different executable. A
    // different installed copy can still bring the running window forward.
    const bool forward_link = same_user && link && SameExecutable(process);
    CloseHandle(process);
    if (!same_user) continue;

    AllowSetForegroundWindow(pid);
    if (forward_link) {
      COPYDATASTRUCT data{};
      data.dwData = kActivationLinkMessage;
      data.cbData = static_cast<DWORD>(link->size());
      data.lpData = const_cast<char*>(link->data());
      DWORD_PTR accepted = 0;
      // WM_COPYDATA is synchronous, with a bound so a hung window cannot hang
      // launch. Only the bounded auth argument crosses the process boundary.
      if (SendMessageTimeoutW(window, WM_COPYDATA, 0,
                              reinterpret_cast<LPARAM>(&data),
                              SMTO_ABORTIFHUNG | SMTO_BLOCK | SMTO_ERRORONEXIT,
                              1500, &accepted) && accepted != 0) {
        return true;
      }
    }
    return PostMessageW(window, kActivateExistingWindow, 0, 0) != FALSE;
  }
  return false;
}

}  // namespace

SingleInstance::~SingleInstance() {
  if (owns_mutex_) ReleaseMutex(mutex_);
  if (mutex_) CloseHandle(mutex_);
}

SingleInstance::Result SingleInstance::AcquireOrActivate(
    const std::vector<std::string>& arguments) {
  const auto sid = UserSid(GetCurrentProcess());
  if (sid.empty()) return Result::kUnavailable;
  const auto name = L"Local\\OksanaVpn.Desktop.Instance." + sid;
  mutex_ = CreateMutexExW(nullptr, name.c_str(), 0,
                          SYNCHRONIZE | MUTEX_MODIFY_STATE);
  if (!mutex_) return Result::kUnavailable;

  const auto link = std::find_if(
      arguments.begin(), arguments.end(),
      [](const std::string& value) { return IsOksanaAuthDeepLink(value); });
  const ULONGLONG deadline = GetTickCount64() + 5000;
  do {
    // When the previous process exits or crashes, ownership is available.
    const DWORD wait = WaitForSingleObject(mutex_, 0);
    if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) {
      owns_mutex_ = true;
      return Result::kPrimary;
    }
    if (wait != WAIT_TIMEOUT) return Result::kUnavailable;
    if (ActivateExisting(sid, link != arguments.end() ? &*link : nullptr)) {
      return Result::kForwarded;
    }
    // A concurrent first launch may not have created its window yet.
    Sleep(50);
  } while (GetTickCount64() < deadline);
  return Result::kUnavailable;
}
