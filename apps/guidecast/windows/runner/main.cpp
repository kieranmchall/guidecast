#include <flutter/dart_project.h>
#include <windows.h>
#include <shlobj.h>

#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

#include "flutter_window.h"

namespace {
// Never forward an HRESULT, Win32 message, or the failed path to Dart.
constexpr const char* ProfileCause(DWORD error) {
  switch (error) {
    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND:
    case ERROR_INVALID_DRIVE:
      return "missing";
    case ERROR_INVALID_NAME:
    case ERROR_BAD_PATHNAME:
    case ERROR_DIRECTORY:
    case ERROR_INVALID_PARAMETER:
    case ERROR_FILENAME_EXCED_RANGE:
      return "invalid";
    case ERROR_SHARING_VIOLATION:
    case ERROR_LOCK_VIOLATION:
      return "busy";
    case ERROR_ACCESS_DENIED:
    case ERROR_PRIVILEGE_NOT_HELD:
      return "denied";
    case ERROR_HANDLE_DISK_FULL:
    case ERROR_DISK_FULL:
      return "full";
    case ERROR_READ_FAULT:
    case ERROR_WRITE_FAULT:
    case ERROR_IO_DEVICE:
    case ERROR_NOT_READY:
    case ERROR_WRITE_PROTECT:
    case ERROR_CRC:
    case ERROR_DISK_CORRUPT:
    case ERROR_FILE_CORRUPT:
      return "io";
    default:
      return "unknown";
  }
}

constexpr const char* FolderCause(HRESULT status) {
  return HRESULT_FACILITY(status) == FACILITY_WIN32
             ? ProfileCause(static_cast<DWORD>(HRESULT_CODE(status)))
             : "unknown";
}

static_assert(std::string_view(FolderCause(E_ACCESSDENIED)) == "denied");
static_assert(std::string_view(FolderCause(E_FAIL)) == "unknown");
static_assert(std::string_view(ProfileCause(ERROR_PATH_NOT_FOUND)) == "missing");
static_assert(std::string_view(ProfileCause(ERROR_INVALID_NAME)) == "invalid");
static_assert(std::string_view(ProfileCause(ERROR_SHARING_VIOLATION)) == "busy");
static_assert(std::string_view(ProfileCause(ERROR_DISK_FULL)) == "full");
static_assert(std::string_view(ProfileCause(ERROR_IO_DEVICE)) == "io");
static_assert(std::string_view(ProfileCause(ERROR_GEN_FAILURE)) == "unknown");

// Flutter's release manifest names the two bundled DLLs by basename. Load
// them from beside this executable before Flutter starts any Dart isolates.
// Keep our references until process exit, including across isolate shutdown.
std::filesystem::path ModulePath(HMODULE module) {
  std::vector<wchar_t> buffer(32768);
  const auto capacity = static_cast<DWORD>(buffer.size());
  const DWORD count = GetModuleFileNameW(module, buffer.data(), capacity);
  if (!count || count >= capacity) return {};
  return std::filesystem::path(buffer.data());
}

const char* LoadLocalAsset(const std::filesystem::path& root,
                           const wchar_t* name) {
  if (!root.is_absolute()) return "invalid";
  const auto path = root / name;
  const DWORD attributes = GetFileAttributesW(path.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES) return ProfileCause(GetLastError());
  if (attributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) {
    return "invalid";
  }
  const HMODULE module = LoadLibraryExW(
      path.c_str(), nullptr,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!module) {
    const DWORD error = GetLastError();
    if (error == ERROR_BAD_EXE_FORMAT) return "invalid";
    if (error == ERROR_MOD_NOT_FOUND) return "missing";
    return ProfileCause(error);
  }
  if (GetModuleHandleW(name) != module ||
      CompareStringOrdinal(path.c_str(), -1, ModulePath(module).c_str(), -1,
                           TRUE) != CSTR_EQUAL) {
    return "invalid";
  }
  return nullptr;
}

// Refuse a second process even in a different desktop session. The lock is
// outside the binary install tree. Windows releases it on process termination.
std::vector<std::string> OpenProfile(HANDLE* lock) {
  const auto root_dir = ModulePath(nullptr).parent_path();
  if (const auto cause = LoadLocalAsset(root_dir, L"guidecast_credentials.dll")) {
    return {"failure", "vault", cause};
  }
  if (const auto cause = LoadLocalAsset(root_dir, L"sqlite3.dll")) {
    return {"failure", "database", cause};
  }

  PWSTR local = nullptr;
  const HRESULT status = SHGetKnownFolderPath(FOLDERID_LocalAppData, 0,
                                              nullptr, &local);
  if (FAILED(status)) {
    CoTaskMemFree(local);
    return {"failure", "profile", FolderCause(status)};
  }
  if (!local || !*local) {
    CoTaskMemFree(local);
    return {"failure", "profile", "missing"};
  }
  const std::filesystem::path root = std::filesystem::path(local) / L"Guidecast";
  CoTaskMemFree(local);
  if (!root.is_absolute()) return {"failure", "profile", "invalid"};
  if (!CreateDirectoryW(root.c_str(), nullptr)) {
    const DWORD error = GetLastError();
    if (error != ERROR_ALREADY_EXISTS) {
      return {"failure", "directory", ProfileCause(error)};
    }
  }
  const auto attributes = GetFileAttributesW(root.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES) {
    const DWORD error = GetLastError();
    return {"failure", "inspect", ProfileCause(error)};
  }
  if ((attributes & FILE_ATTRIBUTE_REPARSE_POINT) ||
      !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
    return {"failure", "inspect", "invalid"};
  }
  const auto lock_path = root / L"instance.lock";
  *lock = CreateFileW(lock_path.c_str(), GENERIC_WRITE, 0,
                      nullptr, OPEN_ALWAYS,
                      FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_OPEN_REPARSE_POINT,
                      nullptr);
  if (*lock == INVALID_HANDLE_VALUE) {
    const DWORD error = GetLastError();
    return {"failure", "lock", ProfileCause(error)};
  }
  return {"profile", root.u8string()};
}
}  // namespace

int APIENTRY wWinMain(HINSTANCE, HINSTANCE, wchar_t*, int) {
  // Never load a media dependency from the working directory or PATH.
  if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR |
                               LOAD_LIBRARY_SEARCH_SYSTEM32)) {
    return EXIT_FAILURE;
  }
  if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {
    return EXIT_FAILURE;
  }

  HANDLE lock = INVALID_HANDLE_VALUE;
  int result = EXIT_FAILURE;
  {
    flutter::DartProject project(L"data");
    project.set_dart_entrypoint_arguments(OpenProfile(&lock));
    FlutterWindow window(project);
    if (window.Create(L"Guidecast", {10, 10}, {1280, 720})) {
      window.SetQuitOnClose(true);
      MSG message;
      while (GetMessage(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessage(&message);
      }
      result = EXIT_SUCCESS;
    }
  }
  if (lock != INVALID_HANDLE_VALUE) CloseHandle(lock);
  CoUninitialize();
  return result;
}
