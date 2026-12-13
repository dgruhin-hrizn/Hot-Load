#pragma once

#include <algorithm>
#include <charconv>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <optional>
#include <string>
#include <string_view>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

// A nonblocking submission gate for Splash. All engine timers use milliseconds.
// Opt in at engine launch with GPU_COORDINATOR_SPLASH=1. Never block completion handling.
class GPUCoordinatorGate {
  std::string root_;
  int fd_ = -1;
  double refresh_ = 0;
  int budget_ = 100;
  double started_ = 0;
  double completed_ = 0;
  double cost_ = 0;
  std::optional<double> wake_;
  std::optional<double> waitStart_;
  std::chrono::steady_clock::time_point nextReport_{};

  static double wall() {
    return std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
  }

  void reportWait(double milliseconds) {
    const auto now = std::chrono::steady_clock::now();
    if (!(milliseconds > 0 && milliseconds <= 100) || now < nextReport_) return;
    nextReport_ = now + std::chrono::milliseconds(500);
    const auto path = root_ + "/pause-gpu-omlx";
    auto temp = path + ".XXXXXX";
    const int fd = mkstemp(temp.data());
    if (fd < 0) return;
    char data[96];
    const int n = std::snprintf(data, sizeof data, "%.6f %.6f\n", wall(), milliseconds);
    const bool ok = n > 0 && size_t(n) < sizeof data && write(fd, data, n) == n;
    close(fd);
    if (!ok || rename(temp.c_str(), path.c_str()) != 0) unlink(temp.c_str());
  }

  int readBudget() const {
    char buf[16384];
    const int fd = open((root_ + "/state.json").c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return 100;
    struct stat st {};
    const bool ok = !fstat(fd, &st) && S_ISREG(st.st_mode);
    const auto n = ok ? read(fd, buf, sizeof(buf)) : -1;
    close(fd);
    if (n <= 0 || size_t(n) >= sizeof(buf) || n != st.st_size) return 100;
    buf[n] = 0;
    // The v1 writer emits compact, sorted JSON. Unknown encodings fail open.
    const std::string_view state(buf, n);
    constexpr std::string_view tail = ",\"version\":1}";
    constexpr std::string_view field = ",\"timestamp\":";
    const auto stamp = state.rfind(field);
    if (!state.starts_with('{') || !state.ends_with(tail) || stamp == state.npos) return 100;
    const char *number = buf + stamp + field.size();
    char *endStamp = nullptr;
    const double age = wall() - std::strtod(number, &endStamp);
    if (!(age >= 0 && age <= 2) || *endStamp != ',') return 100;
    auto start = state.find("\"targets\":{");
    if (start == state.npos || state.find('}', start) >= stamp) return 100;
    const auto dict = state.substr(start, state.find('}', start) - start);
    auto key = dict.find("\"omlx\":");
    if (key == dict.npos) return 100;
    auto text = dict.substr(key + 7);
    int value = 100;
    auto end = text.data() + text.size();
    auto parsed = std::from_chars(text.data(), end, value);
    if (parsed.ec != std::errc{} || (parsed.ptr != end && *parsed.ptr != ',')) return 100;
    return value > 0 && value <= 100 ? value : 100;
  }
public:
  GPUCoordinatorGate() {
    auto flag = getenv("GPU_COORDINATOR_SPLASH");
    auto home = getenv("HOME");
    if (flag && std::string_view(flag) == "1" && home)
      root_ = std::string(home) + "/Library/Application Support/GPU Coordinator";
  }
  GPUCoordinatorGate(const GPUCoordinatorGate &) = delete;
  GPUCoordinatorGate &operator=(const GPUCoordinatorGate &) = delete;
  ~GPUCoordinatorGate() { idle(); }
  void idle() {
    if (fd_ >= 0) close(fd_);
    fd_ = -1;
    cost_ = refresh_ = 0;
    budget_ = 100;
    wake_.reset();
    waitStart_.reset();
  }
  void submitted(double now) { started_ = now; }
  void completed(double now) {
    completed_ = now;
    cost_ = std::max(0.0, now - started_);
  }
  std::optional<double> wake() const { return wake_; }
  bool defer(double now, bool busy) {
    const auto previousWake = wake_;
    wake_.reset();
    if (root_.empty()) return false;
    if (!busy) { idle(); return false; }
    if (fd_ < 0) {
      fd_ = open((root_ + "/client-omlx.lock").c_str(),
                 O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
      if (fd_ < 0 || flock(fd_, LOCK_SH | LOCK_NB)) { idle(); return false; }
    }
    if (now >= refresh_) {
      budget_ = readBudget();
      refresh_ = now + 50;
    }
    const double delay = std::min(100.0, cost_ * (100 - budget_) / budget_);
    if (now >= completed_ + delay) {
      // Only count a completed deferral, excluding late event-loop wakeups.
      if (waitStart_ && previousWake && budget_ < 100)
        reportWait(std::min(now, *previousWake) - *waitStart_);
      waitStart_.reset();
      return false;
    }
    if (!waitStart_) waitStart_ = now;
    wake_ = std::min(completed_ + delay, refresh_);
    return true;
  }
};
