#ifndef RUNNER_WINDOWS_APP_CATALOG_H_
#define RUNNER_WINDOWS_APP_CATALOG_H_

#include <flutter/encodable_value.h>
#include <cstdint>
#include <string>
#include <vector>

flutter::EncodableList ListWindowsApplications();
std::vector<uint8_t> WindowsApplicationIcon(const std::string& id);

#endif  // RUNNER_WINDOWS_APP_CATALOG_H_
