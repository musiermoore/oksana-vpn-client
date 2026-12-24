#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

#include <string>
#include <vector>

inline constexpr UINT kActivateExistingWindow = WM_APP + 43;
inline constexpr ULONG_PTR kActivationLinkMessage = 0x4F4B5341;

// Holds the application lock for this Windows user and interactive session.
class SingleInstance {
 public:
  enum class Result { kPrimary, kForwarded, kUnavailable };

  SingleInstance() = default;
  ~SingleInstance();
  SingleInstance(const SingleInstance&) = delete;
  SingleInstance& operator=(const SingleInstance&) = delete;

  Result AcquireOrActivate(const std::vector<std::string>& arguments);

 private:
  HANDLE mutex_ = nullptr;
  bool owns_mutex_ = false;
};

#endif  // RUNNER_SINGLE_INSTANCE_H_
