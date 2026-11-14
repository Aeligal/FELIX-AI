// Runs the mock server (mock_env.h) on a free port in a background thread.
#pragma once
#include <atomic>
#include <stdexcept>
#include <string>
#include <thread>

#include "mock_env.h"

struct MockServer {
  net::Listener listener;
  std::atomic<bool> stop{false};
  rl::MockLevels levels;  // levels.count = 0: a Part 1 server without levels
  std::thread thread;
  explicit MockServer(rl::MockMode mode = rl::MockMode::Normal, int levelCount = 0, int initialLevel = 1) {
    levels.count = levelCount;
    levels.initial = initialLevel;
    std::string err;
    if (!listener.listenOn("127.0.0.1", 0, err)) throw std::runtime_error(err);
    thread = std::thread([this, mode] { rl::runMockServer(listener, stop, mode, 0, &levels); });
  }
  ~MockServer() {
    stop = true;
    thread.join();
  }
  int port() const { return listener.port(); }
};

// Returns the error message of f(), or "" if it did not throw.
template <class F>
std::string errorOf(F f) {
  try {
    f();
  } catch (const std::exception& e) {
    return e.what();
  }
  return "";
}

inline bool contains(const std::string& s, const std::string& part) { return s.find(part) != std::string::npos; }
