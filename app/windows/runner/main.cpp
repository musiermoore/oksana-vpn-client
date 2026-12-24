#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "single_instance.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto command_line_arguments = GetCommandLineArguments();
  SingleInstance single_instance;
  switch (single_instance.AcquireOrActivate(command_line_arguments)) {
    case SingleInstance::Result::kForwarded:
      return EXIT_SUCCESS;
    case SingleInstance::Result::kUnavailable:
      return EXIT_FAILURE;
    case SingleInstance::Result::kPrimary:
      break;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Only the primary instance starts the engine or changes protocol ownership.
  const HRESULT com_result = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(command_line_arguments);

  const bool protocol_registered = RegisterOksanaVpnProtocol();
  FlutterWindow window(project, std::move(command_line_arguments),
                       protocol_registered);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Oksana VPN", origin, size)) {
    window.Destroy();
    if (SUCCEEDED(com_result)) ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  BOOL received = FALSE;
  while ((received = ::GetMessage(&msg, nullptr, 0, 0)) > 0) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  window.Destroy();
  if (SUCCEEDED(com_result)) ::CoUninitialize();
  return received == -1 ? EXIT_FAILURE : EXIT_SUCCESS;
}
