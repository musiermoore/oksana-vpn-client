#include <windows.h>
#include <algorithm>
#include <array>
#include <iostream>
#include <string>
#include <variant>
#include "windows_app_catalog.h"

int wmain() {
  const HRESULT initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(initialized)) return 1;
  const auto entries = ListWindowsApplications();
  bool self_found = false;
  for (const auto& entry : entries) {
    if (!std::holds_alternative<flutter::EncodableMap>(entry)) return 2;
    const auto& map = std::get<flutter::EncodableMap>(entry);
    const auto path = std::get<std::string>(map.at(flutter::EncodableValue("id")));
    const auto name = std::get<std::string>(map.at(flutter::EncodableValue("name")));
    if (path.size() < 7 || path[1] != ':' || path[2] != '/' || name.empty()) return 3;
    if (path.find("oksana_catalog_fixture.exe") != std::string::npos) self_found = true;
  }
  std::array<wchar_t, MAX_PATH> win{};
  if (!GetWindowsDirectoryW(win.data(), static_cast<UINT>(win.size()))) return 4;
  std::wstring path = std::wstring(win.data()) + L"\\System32\\notepad.exe";
  int n = WideCharToMultiByte(CP_UTF8, 0, path.data(), static_cast<int>(path.size()),
      nullptr, 0, nullptr, nullptr);
  std::string utf8(static_cast<size_t>(n), '\0');
  WideCharToMultiByte(CP_UTF8, 0, path.data(), static_cast<int>(path.size()),
      utf8.data(), n, nullptr, nullptr);
  const auto icon = WindowsApplicationIcon(utf8);
  const std::array<uint8_t, 8> png = {137,80,78,71,13,10,26,10};
  const bool valid = icon.size() > png.size() &&
      std::equal(png.begin(), png.end(), icon.begin());
  const bool blocked = WindowsApplicationIcon("\\\\example.invalid\\test.exe").empty() &&
      WindowsApplicationIcon("C:/Windows/System32/notepad.dll").empty();
  CoUninitialize();
  std::cout << "catalog_entries=" << entries.size() << " self_found=" << self_found
            << " valid_png=" << valid << " rejected_nonlocal_nonexe=" << blocked << "\n";
  return !entries.empty() && self_found && valid && blocked ? 0 : 5;
}