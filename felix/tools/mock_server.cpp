// Stand-alone mock world (1D corridor) speaking the Godot protocol, so the AI
// can be tried without Godot:   mock_server [--port 9090] [--bind 127.0.0.1]
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <string>

#include "mock_env.h"

int main(int argc, char** argv) {
  int port = 9090;
  std::string bind = "127.0.0.1";
  for (int i = 1; i + 1 < argc; i += 2) {
    std::string a = argv[i];
    if (a == "--port") port = std::atoi(argv[i + 1]);
    else if (a == "--bind") bind = argv[i + 1];
  }
  net::Listener listener;
  std::string err;
  if (!listener.listenOn(bind, port, err)) {
    std::fprintf(stderr, "mock_server: %s\n", err.c_str());
    return 1;
  }
  std::printf("mock_server: 1D corridor world listening on %s:%d (Ctrl+C to stop)\n", bind.c_str(), listener.port());
  std::fflush(stdout);
  std::atomic<bool> stop{false};
  rl::runMockServer(listener, stop);
  return 0;
}
