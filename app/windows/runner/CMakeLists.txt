cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "deep_link_channel.cpp"
  "quick_actions_channel.cpp"
  "startup_channel.cpp"
  "windows_vpn_channel.cpp"
  "windows_app_catalog.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "single_instance.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})
target_compile_options(${BINARY_NAME} PRIVATE /utf-8)

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE
  "advapi32.lib"
  "comdlg32.lib"
  "dwmapi.lib"
  "shell32.lib"
  "winhttp.lib"
  "windowscodecs.lib"
  "ole32.lib"
  "uuid.lib"
)
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# The TUN helper is a small fixed-operation companion. It runs Xray only from
# this app directory and exposes start/stop/status/idle-exit over a local named pipe.
add_executable(oksana_vpn_privileged_helper WIN32
  "../vpn_helper/main.cpp"
)
add_dependencies(${BINARY_NAME} oksana_vpn_privileged_helper)
apply_standard_settings(oksana_vpn_privileged_helper)
target_compile_definitions(oksana_vpn_privileged_helper PRIVATE "NOMINMAX")
target_link_libraries(oksana_vpn_privileged_helper PRIVATE
  "advapi32.lib"
  "crypt32.lib"
  "iphlpapi.lib"
  "user32.lib"
)
set_target_properties(oksana_vpn_privileged_helper PROPERTIES
  OUTPUT_NAME "oksana_vpn_privileged_helper"
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/runner"
)

# Optional isolated catalog test; excluded from application builds/install.
add_executable(oksana_catalog_fixture EXCLUDE_FROM_ALL
  "tests/windows_app_catalog_fixture.cpp"
  "windows_app_catalog.cpp"
)
apply_standard_settings(oksana_catalog_fixture)
target_compile_definitions(oksana_catalog_fixture PRIVATE "NOMINMAX")
target_include_directories(oksana_catalog_fixture PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${FLUTTER_MANAGED_DIR}/ephemeral/cpp_client_wrapper/include"
)
target_link_libraries(oksana_catalog_fixture PRIVATE
  shell32.lib user32.lib ole32.lib windowscodecs.lib uuid.lib
)
set_target_properties(oksana_catalog_fixture PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tests"
)
add_dependencies(oksana_catalog_fixture flutter_assemble)

add_executable(oksana_worker_fixture EXCLUDE_FROM_ALL
  "tests/window_worker_fixture.cpp"
)
apply_standard_settings(oksana_worker_fixture)
target_compile_definitions(oksana_worker_fixture PRIVATE "NOMINMAX")
target_include_directories(oksana_worker_fixture PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(oksana_worker_fixture PRIVATE user32.lib ole32.lib)
set_target_properties(oksana_worker_fixture PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tests"
)

add_executable(oksana_startup_fixture EXCLUDE_FROM_ALL
  "tests/startup_fixture.cpp"
)
apply_standard_settings(oksana_startup_fixture)
target_include_directories(oksana_startup_fixture PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
set_target_properties(oksana_startup_fixture PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tests"
)

# Run from Inno's temporary directory before the app DLLs are installed.
add_executable(oksana_maintenance "maintenance.cpp")
apply_standard_settings(oksana_maintenance)
target_compile_definitions(oksana_maintenance PRIVATE NOMINMAX)
target_link_libraries(oksana_maintenance PRIVATE advapi32.lib)
# This Flutter project enables CMake policies after project() (CMP0091 OLD).
target_compile_options(oksana_maintenance PRIVATE /MT$<$<CONFIG:Debug>:d>)
set_target_properties(oksana_maintenance PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/runner"
)
add_dependencies(${BINARY_NAME} oksana_maintenance)

# Isolated non-elevated fixture for idle exit.
add_executable(oksana_helper_update_fixture EXCLUDE_FROM_ALL
  "tests/windows_helper_update_fixture.cpp"
)
apply_standard_settings(oksana_helper_update_fixture)
target_compile_definitions(oksana_helper_update_fixture PRIVATE "NOMINMAX")
target_link_libraries(oksana_helper_update_fixture PRIVATE
  advapi32.lib crypt32.lib iphlpapi.lib user32.lib
)
set_target_properties(oksana_helper_update_fixture PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tests"
)

add_executable(oksana_tray_exit_fixture EXCLUDE_FROM_ALL
  "tests/tray_exit_fixture.cpp"
)
apply_standard_settings(oksana_tray_exit_fixture)
target_compile_definitions(oksana_tray_exit_fixture PRIVATE NOMINMAX)
target_link_libraries(oksana_tray_exit_fixture PRIVATE advapi32.lib ole32.lib user32.lib)
set_target_properties(oksana_tray_exit_fixture PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tests"
)
