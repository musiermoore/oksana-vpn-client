// Per-user Inno preflight. Never start, elevate or stop a tunnel.
#include "idle_helper.h"

namespace fs = std::filesystem;

namespace {
bool Replaceable(const fs::path& path) {
  // OPEN_EXISTING never truncates. Check mapped images and delete sharing.
  HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE | DELETE, 0, nullptr,
                            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  CloseHandle(file);
  return true;
}

bool CheckInstallation(const fs::path& root, const fs::path& self,
                       const wchar_t* pipe, const wchar_t* image) {
  if (!root.is_absolute() || root == root.root_path() ||
      root.native().rfind(L"\\\\", 0) == 0) return false;
  if (!fs::exists(root)) return true;
  if (!fs::is_directory(root) ||
      (GetFileAttributesW(root.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT)) return false;
  const auto helper = root / image;
  // Check the client, proxy, libraries and data BEFORE requesting idle exit.
  // Never follow links out of the installation or probe Inno's own log.
  for (const auto& entry : fs::recursive_directory_iterator(root)) {
    const auto& file = entry.path();
    if (GetFileAttributesW(file.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT) return false;
    if (entry.is_directory()) continue;
    if (!entry.is_regular_file()) return false;
    if (file == self || file == helper) continue;
    const auto leaf = file.filename().wstring();
    if (file.parent_path() == root && leaf.rfind(L"unins", 0) == 0 &&
        (file.extension() == L".dat" || file.extension() == L".exe")) continue;
    if (!Replaceable(file)) return false;
  }
  if (!fs::exists(helper) || Replaceable(helper)) return true;
  HANDLE closed = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!closed) return false;
  const bool absent = idle_helper::Release(helper, closed, GetTickCount64() + 12000, pipe);
  CloseHandle(closed);
  return absent && Replaceable(helper);
}
}  // namespace

#ifndef OKSANA_MAINTENANCE_FIXTURE
int wmain(int argc, wchar_t** argv) {
  if (argc != 2) return 1;
  try {
    std::array<wchar_t, 32768> self{};
    const auto size = GetModuleFileNameW(nullptr, self.data(), static_cast<DWORD>(self.size()));
    if (!size || size >= self.size()) return 1;
    return CheckInstallation(argv[1], self.data(), idle_helper::kPipeName,
                             idle_helper::kHelperName) ? 0 : 1;
  } catch (...) {
    return 1;  // Inaccessible or ambiguous installation.
  }
}
#endif
