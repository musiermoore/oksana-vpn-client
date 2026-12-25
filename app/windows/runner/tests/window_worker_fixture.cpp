#include "window_worker.h"
#include "pipe_transfer.h"
#include <iostream>

namespace {
constexpr UINT kReady = WM_APP + 45;
using Lane = WindowWorker<int>;
bool Pump(Lane& worker, const std::vector<int>& replies, size_t count) {
  const auto until = GetTickCount64() + 4000;
  while (replies.size() < count && GetTickCount64() < until) {
    MSG msg{};
    while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      if (msg.message == kReady) worker.Drain();
      else DispatchMessageW(&msg);
    }
    MsgWaitForMultipleObjects(0, nullptr, FALSE, 10, QS_ALLINPUT);
  }
  return replies.size() == count;
}
}  // namespace

int wmain() {
  HWND hwnd = CreateWindowW(L"STATIC", L"", 0, 0, 0, 0, 0,
                            HWND_MESSAGE, nullptr, nullptr, nullptr);
  if (!hwnd) return 1;
  std::vector<int> replies;
  auto receive = [&replies](int value) { replies.push_back(value); };
  for (int delay : {200, 1000, -1, -2}) {
    Lane lane(hwnd, kReady);
    replies.clear();
    const auto name = std::wstring(L"\\\\.\\pipe\\OksanaTest-") +
                      std::to_wstring(GetCurrentProcessId());
    HANDLE server = CreateNamedPipeW(name.c_str(),
        PIPE_ACCESS_OUTBOUND | FILE_FLAG_FIRST_PIPE_INSTANCE,
        PIPE_TYPE_BYTE | PIPE_REJECT_REMOTE_CLIENTS, 1, 16, 16, 0, nullptr);
    if (server == INVALID_HANDLE_VALUE) return 2;
    HANDLE client = CreateFileW(name.c_str(), GENERIC_READ, 0, nullptr,
                                OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
    if (client == INVALID_HANDLE_VALUE) return 3;
    const auto tick = GetTickCount64();
    lane.Submit("start", [client, delay](HANDLE closed) {
      PipeTransfer pipe(client, closed, GetTickCount64() + (delay == -2 ? 80 : 2500));
      BYTE value = 0;
      const bool ok = pipe.Read(&value, 1);
      CloseHandle(client);
      return ok ? static_cast<int>(value) : -1;
    }, receive);
    lane.Submit("stop", [](HANDLE) { return 2; }, receive);
    lane.Submit("status", [](HANDLE) { return 3; }, receive);
    PostMessageW(hwnd, WM_APP, 0, 0);
    MSG marker{};
    if (!PeekMessageW(&marker, hwnd, WM_APP, WM_APP, PM_REMOVE)) return 4;
    const auto elapsed = GetTickCount64() - tick;
    std::cout << "delay_ms=" << delay << " message_ms=" << elapsed << std::endl;
    if (elapsed >= 100) return 5;
    if (delay > 0) {
      Sleep(delay);
      BYTE value = 1;
      DWORD written = 0;
      if (!WriteFile(server, &value, 1, &written, nullptr)) return 6;
    }
    if (delay == -1) CloseHandle(server);
    if (!Pump(lane, replies, 3)) return 7;
    if (delay != -1) CloseHandle(server);
    if (replies != std::vector<int>{delay > 0 ? 1 : -1, 2, 3}) return 8;
  }
  // Icon bursts must not delay a transport command. Identical pending keys
  // share exactly one extraction while every consumer gets its own reply.
  {
    Lane icons(hwnd, kReady);
    Lane commands(hwnd, kReady);
    replies.clear();
    std::vector<int> pictures;
    auto picture = [&pictures](int value) { pictures.push_back(value); };
    HANDLE resume = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!resume) return 14;
    icons.Submit("icon", [resume](HANDLE) {
      return WaitForSingleObject(resume, 4000) == WAIT_OBJECT_0 ? 1 : -1;
    }, picture);
    icons.Submit("icon", [](HANDLE) { return 9; }, picture);
    for (int i = 0; i < 63; ++i) {
      if (!icons.Submit(std::to_string(i), [](HANDLE) { return 3; }, picture)) return 15;
    }
    if (icons.Submit("overflow", [](HANDLE) { return 7; }, picture)) return 16;
    commands.Submit("stop", [](HANDLE) { return 2; }, receive);
    if (!Pump(commands, replies, 1) || replies.front() != 2 || !pictures.empty()) return 17;
    SetEvent(resume);
    if (!Pump(icons, pictures, 65)) return 18;
    CloseHandle(resume);
    if (pictures[0] != 1 || pictures[1] != 1) return 19;
    icons.Drain();
    commands.Drain();
    if (pictures.size() != 65 || replies.size() != 1) return 20;
  }
  replies.clear();
  HANDLE entered = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  HANDLE finished = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  {
    Lane closing(hwnd, kReady);
    closing.Submit("pending", [entered, finished](HANDLE closed) {
      SetEvent(entered);
      WaitForSingleObject(closed, 1500);
      SetEvent(finished);
      return 4;
    }, receive);
    if (WaitForSingleObject(entered, 2000) != WAIT_OBJECT_0) return 11;
    CloseHandle(entered);
  }
  DestroyWindow(hwnd);
  if (WaitForSingleObject(finished, 2000) != WAIT_OBJECT_0) return 9;
  CloseHandle(finished);
  HWND next = CreateWindowW(L"STATIC", L"", 0, 0, 0, 0, 0,
                            HWND_MESSAGE, nullptr, nullptr, nullptr);
  if (!next) return 12;
  Lane reopened(next, kReady);
  reopened.Submit("status", [](HANDLE) { return 5; }, receive);
  if (!Pump(reopened, replies, 1) || replies.back() != 5) return 13;
  DestroyWindow(next);
  return 0;
}
