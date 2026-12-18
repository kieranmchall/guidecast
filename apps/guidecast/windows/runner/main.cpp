#include <flutter/dart_project.h>
#include <windows.h>
#include <shlobj.h>

#include <filesystem>
#include <string>
#include <vector>

#include "flutter_window.h"

namespace {
// Refuse a second process even in a different desktop session. The lock is
// outside the binary install tree. Windows releases it on process termination.
std::vector<std::string> OpenProfile(HANDLE* lock) {
  PWSTR local = nullptr;
  const HRESULT status = SHGetKnownFolderPath(FOLDERID_LocalAppData, 0,
                                              nullptr, &local);
  if (FAILED(status)) {
    CoTaskMemFree(local);
    return {"profile-error"};
  }
  const std::filesystem::path root = std::filesystem::path(local) / L"Guidecast";
  CoTaskMemFree(local);
  if (!CreateDirectoryW(root.c_str(), nullptr) &&
      GetLastError() != ERROR_ALREADY_EXISTS) {
    return {"denied"};
  }
  const auto attributes = GetFileAttributesW(root.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & FILE_ATTRIBUTE_REPARSE_POINT) ||
      !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
    return {"denied"};
  }
  *lock = CreateFileW((root / L"instance.lock").c_str(), GENERIC_WRITE, 0,
                      nullptr, OPEN_ALWAYS,
                      FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_OPEN_REPARSE_POINT,
                      nullptr);
  if (*lock == INVALID_HANDLE_VALUE) {
    return {GetLastError() == ERROR_SHARING_VIOLATION ? "busy" : "denied"};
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
