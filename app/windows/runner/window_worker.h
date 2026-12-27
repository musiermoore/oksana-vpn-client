#pragma once

#include <windows.h>
#include <objbase.h>

#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

// One serial lane. Only the window thread owns callbacks (including Flutter
// result handles). A slow shell extension or consent dialog can outlive the
// window, so the worker retains only its queue and cancellation event.
template <typename Reply>
class WindowWorker {
 public:
  using Work = std::function<Reply(HANDLE)>;
  using Callback = std::function<void(const Reply&)>;

  WindowWorker(HWND window, UINT message)
      : state_(std::make_shared<State>(window, message)) {}
  WindowWorker(const WindowWorker&) = delete;
  WindowWorker& operator=(const WindowWorker&) = delete;

  ~WindowWorker() {
    std::lock_guard<std::mutex> lock(state_->mutex);
    state_->window = nullptr;
    SetEvent(state_->closed);
    state_->jobs.clear();
    state_->ready.notify_one();
  }

  // pending_ is owned by the UI thread through delivery of each reply.
  bool Idle() const { return pending_.empty(); }

  bool Submit(std::string key, Work work, Callback callback) {
    auto existing = pending_.find(key);
    if (existing != pending_.end()) {
      existing->second.push_back(std::move(callback));
      return true;
    }
    if (pending_.size() >= 64 || !state_->closed) return false;
    std::lock_guard<std::mutex> lock(state_->mutex);
    pending_[key].push_back(std::move(callback));
    state_->jobs.push_back({std::move(key), std::move(work)});
    if (!state_->active) {
      try {
        std::thread(Run, state_).detach();
        state_->active = true;
      } catch (const std::system_error&) {
        pending_.erase(state_->jobs.back().first);
        state_->jobs.pop_back();
        return false;
      }
    }
    state_->ready.notify_one();
    return true;
  }

  void Drain() {
    std::deque<std::pair<std::string, Reply>> done;
    {
      std::lock_guard<std::mutex> lock(state_->mutex);
      done.swap(state_->done);
    }
    for (auto& item : done) {
      auto callbacks = pending_.extract(item.first);
      for (auto& callback : callbacks.mapped()) callback(item.second);
    }
  }

 private:
  struct State {
    State(HWND handle, UINT notification) : window(handle), message(notification) {}
    ~State() { if (closed) CloseHandle(closed); }
    HWND window;
    const UINT message;
    HANDLE closed = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    std::mutex mutex;
    std::condition_variable ready;
    bool active = false;
    std::deque<std::pair<std::string, Work>> jobs;
    std::deque<std::pair<std::string, Reply>> done;
  };

  static void Run(std::shared_ptr<State> state) {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    for (;;) {
      std::unique_lock<std::mutex> lock(state->mutex);
      state->ready.wait(lock, [&state] {
        return !state->window || !state->jobs.empty();
      });
      if (!state->window) break;
      auto job = std::move(state->jobs.front());
      state->jobs.pop_front();
      lock.unlock();
      Reply reply;
      try {
        if (SUCCEEDED(com)) reply = job.second(state->closed);
      } catch (...) {
        // A failed shell extension or filesystem lookup must finish its call.
      }
      lock.lock();
      if (!state->window) break;
      state->done.emplace_back(std::move(job.first), std::move(reply));
      while (!PostMessageW(state->window, state->message, 0, 0)) {
        lock.unlock();
        if (WaitForSingleObject(state->closed, 10) != WAIT_TIMEOUT) break;
        lock.lock();
      }
    }
    if (SUCCEEDED(com)) CoUninitialize();
  }

  std::shared_ptr<State> state_;
  std::map<std::string, std::vector<Callback>> pending_;
};
