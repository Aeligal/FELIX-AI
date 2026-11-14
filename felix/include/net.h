// Tiny TCP wrapper: the ONLY file that knows about Winsock vs POSIX sockets.
// Lines are '\n'-terminated. Every blocking call has a timeout.
#pragma once
#include <cstdint>
#include <string>

namespace net {

// A connected TCP socket. Move-only; closes itself when destroyed.
class Socket {
 public:
  Socket() = default;
  explicit Socket(std::intptr_t fd);
  ~Socket();
  Socket(Socket&& o) noexcept;
  Socket& operator=(Socket&& o) noexcept;
  Socket(const Socket&) = delete;
  Socket& operator=(const Socket&) = delete;

  // Connects to host:port. On failure returns an invalid socket and sets
  // `error` to a message that says what to check.
  static Socket connectTo(const std::string& host, int port, int timeoutMs, std::string& error);

  bool valid() const { return fd_ >= 0; }
  void close();

  // Sends all bytes. Returns false (and sets error) if the connection broke.
  bool sendAll(const std::string& data, std::string& error);
  // Sends text + "\n".
  bool sendLine(const std::string& text, std::string& error) { return sendAll(text + "\n", error); }
  // Reads one line (without "\n"). Returns false on timeout, closed
  // connection or error, with a message in `error`.
  bool readLine(std::string& line, int timeoutMs, std::string& error);

 private:
  std::intptr_t fd_ = -1;
  std::string buffer_;  // bytes received but not yet returned as a line
};

// A listening socket (used by the mock server and the tests).
class Listener {
 public:
  Listener() = default;
  ~Listener();
  Listener(const Listener&) = delete;
  Listener& operator=(const Listener&) = delete;

  // port 0 = let the OS choose a free port (see port()).
  bool listenOn(const std::string& bindAddress, int port, std::string& error);
  int port() const { return port_; }
  // Waits for one client. Returns an invalid socket on timeout or error.
  Socket accept(int timeoutMs, std::string& error);
  void close();

 private:
  std::intptr_t fd_ = -1;
  int port_ = 0;
};

}  // namespace net
