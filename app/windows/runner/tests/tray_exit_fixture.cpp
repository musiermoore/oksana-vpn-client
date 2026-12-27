// Temporary copies of this executable act as client and pipe peer. Never
// open the product endpoint, load a profile or request administrator rights.
#define OKSANA_MAINTENANCE_FIXTURE
#include "../maintenance.cpp"
#include "../window_exit.h"
#include "../window_worker.h"
#include <iostream>

namespace {
int Peer(const wchar_t* name, const std::wstring& mode) {
  HANDLE pipe = CreateNamedPipeW(name, PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE,
      PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_NOWAIT | PIPE_REJECT_REMOTE_CLIENTS,
      1, 64, 64, 0, nullptr);
  if (pipe == INVALID_HANDLE_VALUE) return 1;
  const auto deadline = GetTickCount64() + 5000;
  // In nonblocking mode the first successful call only enters listening
  // state. ERROR_PIPE_CONNECTED is the actual peer handshake.
  for (;;) {
    if (GetTickCount64() >= deadline) return 2;
    if (ConnectNamedPipe(pipe, nullptr)) continue;
    const auto error = GetLastError();
    if (error == ERROR_PIPE_CONNECTED) break;
    if (error == ERROR_NO_DATA && mode == L"foreign") return 0;
    if (error != ERROR_PIPE_LISTENING) return 2;
    Sleep(10);
  }
  DWORD flags = PIPE_READMODE_BYTE | PIPE_WAIT;
  if (!SetNamedPipeHandleState(pipe, &flags, nullptr, nullptr)) return 3;
  BYTE data[5]{};
  DWORD count = 0, total = 0;
  while (total < sizeof(data) &&
         ReadFile(pipe, data + total, sizeof(data) - total, &count, nullptr) && count) {
    total += count;
  }
  if (mode == L"foreign") return total == 0 ? 0 : 3;
  if (total != 5 || data[0] != 4 || data[1] || data[2] || data[3] || data[4]) return 4;
  if (mode == L"timeout") Sleep(1200);
  BYTE result = mode == L"reject" ? 0 : 1;
  WriteFile(pipe, &result, 1, &count, nullptr);
  CloseHandle(pipe);
  if (mode == L"linger") Sleep(1200);
  Sleep(250);  // An acknowledgement precedes actual process exit.
  return 0;
}

HANDLE Launch(const fs::path& exe, const std::wstring& name, const wchar_t* mode) {
  auto args = L"\"" + exe.wstring() + L"\" \"" + name + L"\" " + mode;
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION info{};
  if (!CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, nullptr, &startup, &info)) return nullptr;
  CloseHandle(info.hThread);
  return info.hProcess;
}

bool Finished(HANDLE process) {
  DWORD code = 1;
  const bool ok = WaitForSingleObject(process, 5000) == WAIT_OBJECT_0 &&
                  GetExitCodeProcess(process, &code) && code == 0;
  CloseHandle(process);
  return ok;
}

bool Tray(const fs::path& helper, const std::wstring& name) {
  using Reason = WindowExit::Reason;
  using Action = WindowExit::Action;
  WindowExit gate;
  if (!gate.BeginConnect() || gate.Reserve(Reason::kTray)) return false;
  gate.EndConnect();
  if (!gate.Reserve(Reason::kUpdate) || gate.Begin(false, true) != Action::kClose ||
      gate.pending()) return false;
  if (!gate.Reserve(Reason::kTray) || gate.Begin(false, true) != Action::kRetry ||
      !gate.Reserve(Reason::kTray) || gate.Begin(true, false) != Action::kRelease ||
      gate.Finish(false, true) != Action::kRetry || gate.pending()) return false;
  if (!gate.Reserve(Reason::kTray) || gate.Begin(true, false) != Action::kRelease ||
      gate.Finish(true, false) != Action::kRetry) return false;

  HWND window = CreateWindowW(L"STATIC", L"", 0, 0, 0, 0, 0,
                              HWND_MESSAGE, nullptr, nullptr, nullptr);
  if (!window || !gate.Reserve(Reason::kTray) || gate.Reserve(Reason::kTray) ||
      gate.Reserve(Reason::kUpdate) || gate.Begin(true, false) != Action::kRelease ||
      gate.Begin(true, false) != Action::kIgnore || gate.BeginConnect()) return false;
  constexpr UINT reply = WM_APP + 45, finish = WM_APP + 47;
  auto lane = std::make_unique<WindowWorker<bool>>(window, reply);
  HANDLE child = Launch(helper, name, L"idle");
  if (!child) return false;
  bool absent = false;
  if (!lane->Submit("exit", [helper, name](HANDLE closed) {
        return idle_helper::Release(helper, closed, GetTickCount64() + 4000, name.c_str());
      }, [&](bool value) { absent = value; })) return false;

  const auto deadline = GetTickCount64() + 5000;
  while (GetTickCount64() < deadline) {
    MSG msg{};
    if (!PeekMessageW(&msg, window, 0, 0, PM_REMOVE)) {
      MsgWaitForMultipleObjects(0, nullptr, FALSE, 10, QS_ALLINPUT);
      continue;
    }
    if (!IsWindow(window) || !gate.pending() || gate.BeginConnect()) return false;
    if (msg.message == reply) {
      lane->Drain();
      if (!absent || WaitForSingleObject(child, 0) != WAIT_OBJECT_0) return false;
      if (!PostMessageW(window, finish, 0, 0)) return false;
    } else if (msg.message == finish) {
      if (!lane->Idle() || gate.Finish(absent, true) != Action::kClose) return false;
      lane.reset();
      return DestroyWindow(window) && Finished(child) && Replaceable(helper);
    }
  }
  return false;
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc == 3) return Peer(argv[1], argv[2]);
  if (argc != 1) return 1;
  const auto id = std::to_wstring(GetCurrentProcessId()) + L"-" +
                  std::to_wstring(GetTickCount64());
  const auto root = fs::temp_directory_path() / (L"OksanaFixture-" + id);
  const auto image = L"test-helper-" + id + L".exe";
  const auto name = L"\\\\.\\pipe\\OksanaFixture-" + id;
  const auto helper = root / image;
  if (!fs::create_directory(root)) return 2;
  fs::copy_file(argv[0], helper);
  HANDLE closed = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!closed || !idle_helper::Release(helper, closed, GetTickCount64() + 1000,
                                        name.c_str())) return 3;
  if (!Tray(helper, name)) {
    std::cerr << "Deferred tray completion failed\n";
    return 4;
  }
  for (const auto* mode : {L"reject", L"timeout", L"foreign", L"linger"}) {
    HANDLE child = Launch(helper, name, mode);
    if (!child) return 5;
    const auto target = std::wstring(mode) == L"foreign" ? root / L"other" / image : helper;
    const bool released = idle_helper::Release(
        target, closed, GetTickCount64() + 650, name.c_str());
    if (!Finished(child) || released) {
      std::wcerr << L"Unexpected result for " << mode << L"\n";
      return 6;
    }
  }
  // An occupied pipe and an inaccessible server must never imply absence.
  HANDLE server = CreateNamedPipeW(name.c_str(), PIPE_ACCESS_DUPLEX,
      PIPE_TYPE_BYTE | PIPE_REJECT_REMOTE_CLIENTS, 1, 16, 16, 0, nullptr);
  HANDLE busy = CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                            nullptr, OPEN_EXISTING, 0, nullptr);
  const auto current = fs::absolute(argv[0]);
  if (busy == INVALID_HANDLE_VALUE ||
      idle_helper::Release(current, closed, GetTickCount64() + 200, name.c_str())) return 8;
  CloseHandle(busy);
  CloseHandle(server);

  // A mapped client image must block maintenance even without an explicit lock.
  const auto client = root / L"oksana_vpn_desktop.exe";
  fs::copy_file(argv[0], client);
  HANDLE running = Launch(client, name, L"foreign");
  if (!running || CheckInstallation(root, current, name.c_str(), image.c_str())) return 12;
  HANDLE peer = idle_helper::ConnectToHelper(20, closed, GetTickCount64() + 3000,
                                             name.c_str());
  if (peer == INVALID_HANDLE_VALUE) return 13;
  CloseHandle(peer);
  CloseHandle(closed);
  if (!Finished(running)) return 14;
  HANDLE lock = CreateFileW(client.c_str(), GENERIC_READ, 0, nullptr, OPEN_EXISTING, 0, nullptr);
  HANDLE child = Launch(helper, name, L"idle");
  if (!child || lock == INVALID_HANDLE_VALUE ||
      CheckInstallation(root, current, name.c_str(), image.c_str())) return 9;
  CloseHandle(lock);
  if (!CheckInstallation(root, current, name.c_str(), image.c_str()) || !Finished(child)) return 10;
  fs::rename(helper, root / L"previous.exe");
  fs::copy_file(argv[0], helper);
  if (!CheckInstallation(root, current, name.c_str(), image.c_str())) return 11;
  fs::remove(helper);
  fs::remove(client);
  fs::remove(root / L"previous.exe");
  fs::remove(root);
  std::cout << "Tray, IPC and temporary installation checks passed\n";
  return 0;
}
