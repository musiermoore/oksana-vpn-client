// Isolated named-pipe fixture. No production pipe, elevated process, Xray,
// VPN configuration, network adapter or installation is accessed.
#define wWinMain OksanaUnusedHelperEntry
#include "../../vpn_helper/main.cpp"
#undef wWinMain

#include <iostream>
#include <thread>

namespace {
bool Exercise(BYTE command, DWORD length, HANDLE xray,
              BYTE expected_reply, DWORD expected_result) {
  const auto name = std::wstring(L"\\\\.\\pipe\\OksanaUpdateFixture-") +
                    std::to_wstring(GetCurrentProcessId()) + L"-" +
                    std::to_wstring(GetTickCount64());
  HANDLE pipe = CreateNamedPipeW(name.c_str(), PIPE_ACCESS_DUPLEX,
      PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
      1, 64, 64, 0, nullptr);
  if (pipe == INVALID_HANDLE_VALUE) return false;
  BYTE reply = 255;
  bool client_ok = false;
  std::thread client([&] {
    HANDLE peer = CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
        nullptr, OPEN_EXISTING, 0, nullptr);
    if (peer == INVALID_HANDLE_VALUE) return;
    client_ok = WriteExact(peer, &command, sizeof(command)) &&
        WriteExact(peer, &length, sizeof(length)) &&
        ReadExact(peer, &reply, sizeof(reply));
    CloseHandle(peer);
  });
  const bool connected = ConnectNamedPipe(pipe, nullptr) ||
      GetLastError() == ERROR_PIPE_CONNECTED;
  g_xray = xray;
  const DWORD result = connected ? HandleRequest(pipe) : 0;
  FlushFileBuffers(pipe);
  DisconnectNamedPipe(pipe);
  CloseHandle(pipe);
  client.join();
  const bool handle_unchanged = g_xray == xray;
  g_xray = nullptr;
  return client_ok && reply == expected_reply && result == expected_result &&
      handle_unchanged;
}
}  // namespace

int main() {
  // A non-signaled handle simulates a live or not-yet-exited Xray process.
  HANDLE live = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!live) return 1;
  const bool active_rejected = Exercise(4, 0, live, 0, 1);
  const bool still_live = WaitForSingleObject(live, 0) == WAIT_TIMEOUT;
  CloseHandle(live);
  if (!active_rejected || !still_live) return 2;
  if (!Exercise(4, 1, nullptr, 0, 1)) return 3;
  // Ordinary stop must leave this same server available for reconnect.
  if (!Exercise(2, 0, nullptr, 1, 1)) return 6;
  if (!Exercise(3, 0, nullptr, 1, 1)) return 4;
  if (!Exercise(4, 0, nullptr, 1, 2)) return 5;
  std::cout << "Idle helper exit fixture passed; running/malformed requests rejected\n";
  return 0;
}
