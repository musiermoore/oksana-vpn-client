#include "windows_app_catalog.h"

#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <tlhelp32.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <filesystem>
#include <map>
#include <string>
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;
constexpr size_t kMaxApps = 1024;

std::string Utf8(const std::wstring& text) {
  if (text.empty()) return {};
  const int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
      text.data(), static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  if (count <= 0) return {};
  std::string result(static_cast<size_t>(count), '\0');
  if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), result.data(), count, nullptr, nullptr)) return {};
  return result;
}

std::wstring Wide(const std::string& text) {
  if (text.empty() || text.size() > 131072) return {};
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      text.data(), static_cast<int>(text.size()), nullptr, 0);
  if (count <= 0 || count > 32767) return {};
  std::wstring result(static_cast<size_t>(count), L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), result.data(), count)) return {};
  return result;
}

bool LocalExe(std::wstring& path) {
  std::replace(path.begin(), path.end(), L'/', L'\\');
  if (path.size() < 7 || path.size() > 32767 ||
      path[1] != L':' || path[2] != L'\\' ||
      !((path[0] >= L'A' && path[0] <= L'Z') ||
        (path[0] >= L'a' && path[0] <= L'z')) ||
      _wcsicmp(path.c_str() + path.size() - 4, L".exe") != 0 ||
      path.find_first_of(L"<>\"|?*", 3) != std::wstring::npos ||
      path.find(L':', 2) != std::wstring::npos ||
      path.find(L'\0') != std::wstring::npos) return false;
  const auto drive = GetDriveTypeW(path.substr(0, 3).c_str());
  if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) return false;
  for (const auto& part : std::filesystem::path(path).relative_path()) {
    if (part == L"." || part == L"..") return false;
  }
  return true;
}

struct IgnoreCase {
  bool operator()(const std::wstring& a, const std::wstring& b) const {
    return _wcsicmp(a.c_str(), b.c_str()) < 0;
  }
};
using AppPaths = std::map<std::wstring, std::wstring, IgnoreCase>;

void Add(AppPaths& apps, std::wstring path, std::wstring label, bool running) {
  if (apps.size() >= kMaxApps || !LocalExe(path)) return;
  if (!running) {
    const auto attributes = GetFileAttributesW(path.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES ||
        (attributes & FILE_ATTRIBUTE_DIRECTORY)) return;
    std::array<wchar_t, 32768> full{};
    const DWORD n = GetLongPathNameW(path.c_str(), full.data(),
                                    static_cast<DWORD>(full.size()));
    if (n > 0 && n < full.size()) path.assign(full.data(), n);
  }
  if (label.empty()) label = std::filesystem::path(path).stem().wstring();
  std::replace(path.begin(), path.end(), L'\\', L'/');
  apps.try_emplace(std::move(path), std::move(label));
}

void RunningApplications(AppPaths& apps) {
  DWORD own_session = 0;
  if (!ProcessIdToSessionId(GetCurrentProcessId(), &own_session)) return;
  const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  if (Process32FirstW(snapshot, &entry)) {
    do {
      DWORD session = 0;
      if (!ProcessIdToSessionId(entry.th32ProcessID, &session) ||
          session != own_session) continue;
      const HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,
                                         FALSE, entry.th32ProcessID);
      if (!process) continue;
      std::array<wchar_t, 32768> path{};
      DWORD count = static_cast<DWORD>(path.size());
      const BOOL ok = QueryFullProcessImageNameW(process, 0, path.data(), &count);
      CloseHandle(process);
      if (ok && count > 0) Add(apps, std::wstring(path.data(), count), {}, true);
    } while (apps.size() < kMaxApps && Process32NextW(snapshot, &entry));
  }
  CloseHandle(snapshot);
}

void StartMenuApplications(AppPaths& apps, REFKNOWNFOLDERID folder) {
  PWSTR raw_root = nullptr;
  if (FAILED(SHGetKnownFolderPath(folder, KF_FLAG_DONT_VERIFY, nullptr, &raw_root))) return;
  std::filesystem::path root(raw_root);
  CoTaskMemFree(raw_root);
  const auto root_string = root.wstring();
  if (root_string.size() < 3 || root_string[1] != L':' ||
      GetDriveTypeW(root_string.substr(0, 3).c_str()) != DRIVE_FIXED) return;
  std::error_code error;
  std::filesystem::recursive_directory_iterator it(
      root, std::filesystem::directory_options::skip_permission_denied, error), end;
  size_t scanned = 0;
  while (!error && it != end && ++scanned <= 4000 && apps.size() < kMaxApps) {
    const auto path = it->path();
    const auto attributes = GetFileAttributesW(path.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES ||
        (attributes & FILE_ATTRIBUTE_REPARSE_POINT) || it.depth() >= 5) {
      it.disable_recursion_pending();
    }
    if (attributes != INVALID_FILE_ATTRIBUTES &&
        !(attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) &&
        _wcsicmp(path.extension().c_str(), L".lnk") == 0) {
      ComPtr<IShellLinkW> link;
      ComPtr<IPersistFile> file;
      if (SUCCEEDED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                    IID_PPV_ARGS(link.GetAddressOf()))) &&
          SUCCEEDED(link.As(&file)) &&
          SUCCEEDED(file->Load(path.c_str(), STGM_READ))) {
        // Read the stored target; never resolve/launch a shortcut.
        std::array<wchar_t, 32768> target{};
        if (SUCCEEDED(link->GetPath(target.data(), static_cast<int>(target.size()),
                                    nullptr, SLGP_RAWPATH)) && target[0]) {
          std::array<wchar_t, 32768> expanded{};
          const DWORD n = ExpandEnvironmentStringsW(target.data(), expanded.data(),
                                                      static_cast<DWORD>(expanded.size()));
          if (n > 0 && n <= expanded.size()) Add(apps, expanded.data(), path.stem().wstring(), false);
        }
      }
    }
    it.increment(error);
  }
}

std::vector<uint8_t> PngFromIcon(HICON icon) {
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICBitmap> bitmap;
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> properties;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(factory.GetAddressOf()))) ||
      FAILED(factory->CreateBitmapFromHICON(icon, &bitmap)) ||
      FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(encoder->CreateNewFrame(&frame, &properties)) ||
      FAILED(frame->Initialize(properties.Get()))) return {};
  UINT width = 0, height = 0;
  if (FAILED(bitmap->GetSize(&width, &height)) || width == 0 || height == 0 ||
      width > 256 || height > 256 || FAILED(frame->SetSize(width, height))) return {};
  WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
  if (FAILED(frame->SetPixelFormat(&format)) ||
      FAILED(frame->WriteSource(bitmap.Get(), nullptr)) ||
      FAILED(frame->Commit()) || FAILED(encoder->Commit())) return {};
  STATSTG stat{};
  LARGE_INTEGER start{};
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart == 0 ||
      stat.cbSize.QuadPart > 256 * 1024 ||
      FAILED(stream->Seek(start, STREAM_SEEK_SET, nullptr))) return {};
  std::vector<uint8_t> bytes(static_cast<size_t>(stat.cbSize.QuadPart));
  ULONG received = 0;
  if (FAILED(stream->Read(bytes.data(), static_cast<ULONG>(bytes.size()), &received)) ||
      received != bytes.size()) return {};
  return bytes;
}
}  // namespace

flutter::EncodableList ListWindowsApplications() {
  AppPaths apps;
  RunningApplications(apps);
  StartMenuApplications(apps, FOLDERID_Programs);
  StartMenuApplications(apps, FOLDERID_CommonPrograms);
  flutter::EncodableList result;
  result.reserve(apps.size());
  for (const auto& [path, name] : apps) {
    const auto id = Utf8(path);
    const auto label = Utf8(name);
    if (id.empty() || label.empty()) continue;
    result.emplace_back(flutter::EncodableMap{
        {flutter::EncodableValue("id"), flutter::EncodableValue(id)},
        {flutter::EncodableValue("name"), flutter::EncodableValue(label)}});
  }
  return result;
}

std::vector<uint8_t> WindowsApplicationIcon(const std::string& id) {
  auto path = Wide(id);
  if (!LocalExe(path)) return {};
  const auto attributes = GetFileAttributesW(path.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) return {};
  HICON large_icon = nullptr, small_icon = nullptr;
  ExtractIconExW(path.c_str(), 0, &large_icon, &small_icon, 1);
  const HICON icon = large_icon ? large_icon : small_icon;
  auto bytes = icon ? PngFromIcon(icon) : std::vector<uint8_t>{};
  if (large_icon) DestroyIcon(large_icon);
  if (small_icon && small_icon != large_icon) DestroyIcon(small_icon);
  return bytes;
}
