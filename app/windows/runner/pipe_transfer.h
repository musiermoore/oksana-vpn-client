#pragma once

#include <windows.h>

// One absolute deadline for the whole exchange, including partial reads.
class PipeTransfer {
 public:
  PipeTransfer(HANDLE pipe, HANDLE closed, ULONGLONG deadline)
      : pipe_(pipe), closed_(closed), deadline_(deadline) {}
  ~PipeTransfer() { if (event_) CloseHandle(event_); }

  bool Write(const void* data, DWORD size) {
    return Transfer(const_cast<void*>(data), size, true);
  }
  bool Read(void* data, DWORD size) { return Transfer(data, size, false); }

 private:
  bool Transfer(void* data, DWORD size, bool writing) {
    auto* bytes = static_cast<BYTE*>(data);
    while (size) {
      if (!event_ || GetTickCount64() >= deadline_ ||
          WaitForSingleObject(closed_, 0) != WAIT_TIMEOUT) return false;
      OVERLAPPED operation{};
      operation.hEvent = event_;
      ResetEvent(event_);
      DWORD count = 0;
      const BOOL complete = writing
          ? WriteFile(pipe_, bytes, size, &count, &operation)
          : ReadFile(pipe_, bytes, size, &count, &operation);
      if (!complete) {
        if (GetLastError() != ERROR_IO_PENDING) return false;
        const HANDLE events[] = {closed_, event_};
        const auto now = GetTickCount64();
        const DWORD remaining = now >= deadline_ ? 0 : static_cast<DWORD>(deadline_ - now);
        if (WaitForMultipleObjects(2, events, FALSE, remaining) != WAIT_OBJECT_0 + 1) {
          CancelIoEx(pipe_, &operation);
          // Keep the OVERLAPPED and caller's buffers alive until IO completes.
          GetOverlappedResult(pipe_, &operation, &count, TRUE);
          return false;
        }
        if (!GetOverlappedResult(pipe_, &operation, &count, FALSE)) return false;
      }
      if (!count) return false;
      size -= count;
      bytes += count;
    }
    return true;
  }

  HANDLE pipe_;
  HANDLE closed_;
  ULONGLONG deadline_;
  HANDLE event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
};
