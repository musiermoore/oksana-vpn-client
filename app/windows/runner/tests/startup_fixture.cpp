#include "startup_registration.h"

struct Fake final : startup::Store {
  std::wstring command, owner;
  bool approved = true;
  bool denied = false;
  int writes = 0;
  std::wstring Command() override { return command; }
  std::wstring Owner() override { return owner; }
  bool Approved() override { return approved; }
  void SetOwner(const std::wstring& value) override { owner = value; }
  void SetCommand(const std::wstring& value) override {
    if (denied) throw std::runtime_error("access denied");
    command = value;
    ++writes;
  }
};

int main() {
  using namespace startup;
  Fake store;
  const auto exe = CommandFor(L"C:\\Test \u041c\u0438\u0440\\Oksana VPN.exe");
  if (Read(store, exe) != Status::off || store.writes != 0) return 1;
  store.denied = true;
  try {
    Set(store, exe, true);
    return 2;
  } catch (const std::runtime_error&) {}
  if (!store.command.empty() || !store.owner.empty()) return 3;
  store.denied = false;
  Set(store, exe, true);
  Set(store, exe, true);
  if (store.writes != 1 || store.command != L"\"C:\\Test \u041c\u0438\u0440\\Oksana VPN.exe\"") return 4;
  store.approved = false;
  if (Read(store, exe) != Status::blocked) return 5;
  try {
    Set(store, exe, true);
    return 6;
  } catch (const std::runtime_error&) {}
  store.approved = true;
  const auto moved = CommandFor(L"D:\\Portable\\Oksana VPN.exe");
  if (Read(store, moved) != Status::moved || store.writes != 1) return 7;
  Set(store, moved, true);
  if (Read(store, moved) != Status::on || store.command != moved) return 8;
  Set(store, moved, false);
  if (!store.command.empty() || !store.owner.empty()) return 9;
  store.command = L"another entry";
  try {
    Set(store, moved, false);
    return 10;
  } catch (const std::runtime_error&) {}
  return store.command == L"another entry" ? 0 : 11;
}
