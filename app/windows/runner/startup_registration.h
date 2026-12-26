#pragma once

#include <stdexcept>
#include <string>

namespace startup {
enum class Status { off, on, blocked, moved, conflict };

struct Store {
  virtual ~Store() = default;
  virtual std::wstring Command() = 0;
  virtual std::wstring Owner() = 0;
  virtual bool Approved() = 0;
  virtual void SetCommand(const std::wstring& command) = 0;
  virtual void SetOwner(const std::wstring& command) = 0;
};

inline std::wstring CommandFor(const std::wstring& executable) {
  const auto command = L"\"" + executable + L"\"";
  if (executable.empty() || command.size() > 260 ||
      executable.find_first_of(L"\"%") != std::wstring::npos) {
    throw std::runtime_error("unsupported path");
  }
  return command;
}

inline Status Read(Store& store, const std::wstring& expected) {
  const auto current = store.Command();
  if (current.empty()) return store.Approved() ? Status::off : Status::blocked;
  if (current != store.Owner()) return Status::conflict;
  if (!store.Approved()) return Status::blocked;
  return current == expected ? Status::on : Status::moved;
}

inline void Set(Store& store, const std::wstring& expected, bool enable) {
  const auto state = Read(store, expected);
  if (state == Status::conflict || state == Status::blocked) {
    throw std::runtime_error("registration unavailable");
  }
  if (enable && state != Status::on) {
    const auto previous = store.Owner();
    store.SetOwner(expected);
    try {
      store.SetCommand(expected);
    } catch (...) {
      store.SetOwner(previous);
      throw;
    }
  } else if (!enable && state == Status::on) {
    store.SetCommand(L"");
    store.SetOwner(L"");
  }
}
}  // namespace startup
