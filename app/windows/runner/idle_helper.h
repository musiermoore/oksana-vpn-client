#pragma once

#include <windows.h>
#include <tlhelp32.h>
#include <array>
#include <filesystem>
#include <string>
#include <vector>
#include "pipe_transfer.h"

namespace idle_helper {
inline constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\OksanaVpnRuntime-v1";
inline constexpr wchar_t kHelperName[] = L"oksana_vpn_privileged_helper.exe";

// A missing pipe alone is ambiguous: an elevated helper might be serving
// another request. Only report disconnected when process enumeration succeeds
// and confirms there is no companion anywhere in the system.
inline bool ConfirmHelperAbsent(const std::wstring& image = kHelperName) {
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return false;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  if (!Process32FirstW(snapshot, &entry)) { CloseHandle(snapshot); return false; }
  do {
    if (_wcsicmp(entry.szExeFile, image.c_str()) == 0) {
      CloseHandle(snapshot); return false;
    }
  } while (Process32NextW(snapshot, &entry));
  const bool complete = GetLastError() == ERROR_NO_MORE_FILES;
  CloseHandle(snapshot);
  return complete;
}

inline HANDLE ConnectToHelper(int attempts, HANDLE closed, ULONGLONG deadline,
                              const wchar_t* name = kPipeName) {
  for (int attempt = 0; attempt < attempts; ++attempt) {
    if (GetTickCount64() >= deadline || WaitForSingleObject(closed, 0) != WAIT_TIMEOUT) break;
    HANDLE pipe = CreateFileW(name, GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                             OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
    if (pipe != INVALID_HANDLE_VALUE) return pipe;
    const DWORD error = GetLastError();
    if (error != ERROR_PIPE_BUSY && error != ERROR_FILE_NOT_FOUND) break;
    if (error == ERROR_PIPE_BUSY) {
      WaitNamedPipeW(name, 100);
    } else if (attempt + 1 < attempts) {
      // WaitNamedPipe returns immediately while the new service has no pipe.
      if (WaitForSingleObject(closed, 100) != WAIT_TIMEOUT) break;
    }
  }
  return INVALID_HANDLE_VALUE;
}

inline std::vector<BYTE> UserToken(HANDLE process) {
  HANDLE token = nullptr;
  if (!OpenProcessToken(process, TOKEN_QUERY, &token)) return {};
  DWORD bytes = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &bytes);
  std::vector<BYTE> data(bytes);
  if (!bytes || !GetTokenInformation(token, TokenUser, data.data(), bytes, &bytes)) {
    data.clear();
  }
  CloseHandle(token);
  return data;
}

// Inspect the server of this open pipe, not a process selected by basename.
// A different install, token, session or inaccessible server gets no command.
inline bool OwnServer(HANDLE pipe, const std::filesystem::path& expected) {
  ULONG pid = 0;
  DWORD server_session = 0, session = 0;
  if (!GetNamedPipeServerProcessId(pipe, &pid) ||
      !ProcessIdToSessionId(pid, &server_session) ||
      !ProcessIdToSessionId(GetCurrentProcessId(), &session) ||
      session != server_session) return false;
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return false;
  std::array<wchar_t, 32768> path{};
  DWORD size = static_cast<DWORD>(path.size());
  const auto server = UserToken(process);
  const auto user = UserToken(GetCurrentProcess());
  const bool matches = !server.empty() && !user.empty() &&
      EqualSid(reinterpret_cast<const TOKEN_USER*>(server.data())->User.Sid,
               reinterpret_cast<const TOKEN_USER*>(user.data())->User.Sid) &&
      QueryFullProcessImageNameW(process, 0, path.data(), &size) &&
      expected.native() == path.data();
  CloseHandle(process);
  return matches;
}

inline bool Release(const std::filesystem::path& expected, HANDLE closed,
                    ULONGLONG deadline, const wchar_t* name = kPipeName) {
  if (expected.empty() || GetTickCount64() >= deadline ||
      WaitForSingleObject(closed, 0) != WAIT_TIMEOUT) return false;
  const auto image = expected.filename().wstring();
  if (image.empty()) return false;
  if (ConfirmHelperAbsent(image)) return true;
  HANDLE pipe = ConnectToHelper(20, closed, deadline, name);
  if (pipe == INVALID_HANDLE_VALUE) return ConfirmHelperAbsent(image);

  const BYTE operation = 4;
  const DWORD length = 0;
  BYTE reply = 0;
  PipeTransfer transfer(pipe, closed, deadline);
  const bool accepted = OwnServer(pipe, expected) &&
      transfer.Write(&operation, sizeof(operation)) &&
      transfer.Write(&length, sizeof(length)) &&
      transfer.Read(&reply, sizeof(reply)) && reply == 1;
  CloseHandle(pipe);
  if (!accepted) return false;

  const auto until = GetTickCount64() + 10000;
  while (GetTickCount64() < deadline && GetTickCount64() < until &&
         WaitForSingleObject(closed, 0) == WAIT_TIMEOUT) {
    if (ConfirmHelperAbsent(image)) return true;
    if (WaitForSingleObject(closed, 100) != WAIT_TIMEOUT) break;
  }
  return false;
}
}  // namespace idle_helper
