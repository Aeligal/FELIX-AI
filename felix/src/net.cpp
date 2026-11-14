// Socket wrapper. Windows (Winsock) and POSIX differ in small ways; all the
// differences are handled by the few helpers at the top of this file.
#include "net.h"

#include <cstring>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
using SockLen = int;
#else
#include <arpa/inet.h>
#include <cerrno>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
using SockLen = socklen_t;
#endif

namespace net {

namespace {

#ifdef _WIN32
using Native = SOCKET;
struct WinsockInit {
  WinsockInit() { WSADATA d; WSAStartup(MAKEWORD(2, 2), &d); }
  ~WinsockInit() { WSACleanup(); }
};
void ensureInit() { static WinsockInit init; }
int lastError() { return WSAGetLastError(); }
bool isRefused(int e) { return e == WSAECONNREFUSED; }
bool isInterrupted(int e) { return e == WSAEINTR; }
void closeNative(Native s) { closesocket(s); }
void setNonBlocking(Native s, bool on) { u_long v = on ? 1 : 0; ioctlsocket(s, FIONBIO, &v); }
bool connectInProgress(int e) { return e == WSAEWOULDBLOCK || e == WSAEINPROGRESS; }
std::string errorText(int e) { return "socket error " + std::to_string(e); }
constexpr int kSendFlags = 0;
#else
using Native = int;
void ensureInit() {}
int lastError() { return errno; }
bool isRefused(int e) { return e == ECONNREFUSED; }
bool isInterrupted(int e) { return e == EINTR; }
void closeNative(Native s) { ::close(s); }
void setNonBlocking(Native s, bool on) {
  int flags = fcntl(s, F_GETFL, 0);
  fcntl(s, F_SETFL, on ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK));
}
bool connectInProgress(int e) { return e == EINPROGRESS; }
std::string errorText(int e) { return std::strerror(e); }
#ifdef MSG_NOSIGNAL
constexpr int kSendFlags = MSG_NOSIGNAL;  // Linux: no SIGPIPE if the peer is gone
#else
constexpr int kSendFlags = 0;
#endif
#endif

Native native(std::intptr_t fd) { return static_cast<Native>(fd); }

void configureSocket(Native s) {
  int one = 1;
  // Send small messages immediately (no Nagle delay): we are request/reply.
  setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&one), sizeof one);
#ifdef SO_NOSIGPIPE
  setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);  // macOS: no SIGPIPE
#endif
}

// Waits until the socket is readable (or writable). Returns 1 ready, 0 timeout, -1 error.
int waitFor(Native s, bool forWrite, int timeoutMs) {
  for (;;) {
    fd_set set, errSet;
    FD_ZERO(&set);
    FD_ZERO(&errSet);
    FD_SET(s, &set);
    FD_SET(s, &errSet);
    timeval tv;
    tv.tv_sec = timeoutMs / 1000;
    tv.tv_usec = (timeoutMs % 1000) * 1000;
    int r = select(static_cast<int>(s) + 1, forWrite ? nullptr : &set, forWrite ? &set : nullptr, &errSet, &tv);
    if (r < 0 && isInterrupted(lastError())) continue;  // Ctrl+C etc.: just retry
    if (r <= 0) return r;
    return 1;
  }
}

}  // namespace

// ------------------------------------------------------------------- Socket

Socket::Socket(std::intptr_t fd) : fd_(fd) {}
Socket::~Socket() { close(); }
Socket::Socket(Socket&& o) noexcept : fd_(o.fd_), buffer_(std::move(o.buffer_)) { o.fd_ = -1; }
Socket& Socket::operator=(Socket&& o) noexcept {
  if (this != &o) {
    close();
    fd_ = o.fd_;
    buffer_ = std::move(o.buffer_);
    o.fd_ = -1;
  }
  return *this;
}

void Socket::close() {
  if (fd_ >= 0) closeNative(native(fd_));
  fd_ = -1;
  buffer_.clear();
}

Socket Socket::connectTo(const std::string& host, int port, int timeoutMs, std::string& error) {
  ensureInit();
  addrinfo hints;
  std::memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* list = nullptr;
  if (getaddrinfo(host.c_str(), std::to_string(port).c_str(), &hints, &list) != 0 || !list) {
    error = "cannot resolve host '" + host + "' (check the name or IP address)";
    return Socket();
  }
  const std::string where = host + ":" + std::to_string(port);
  error = "could not connect to " + where;
  for (addrinfo* a = list; a; a = a->ai_next) {
    Native s = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
    if (static_cast<std::intptr_t>(s) < 0) continue;
    // Non-blocking connect + select = connect with a timeout.
    setNonBlocking(s, true);
    int rc = connect(s, a->ai_addr, static_cast<SockLen>(a->ai_addrlen));
    int e = rc == 0 ? 0 : lastError();
    if (rc != 0 && connectInProgress(e)) {
      int w = waitFor(s, true, timeoutMs);
      if (w == 0) {
        error = "connection to " + where + " timed out after " + std::to_string(timeoutMs) +
                " ms (wrong IP address? firewall blocking the port? PC and Pi on the same network?)";
        closeNative(s);
        continue;
      }
      int soErr = 0;
      SockLen len = sizeof soErr;
      getsockopt(s, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&soErr), &len);
      e = soErr;
    }
    if (e != 0) {
      if (isRefused(e))
        error = "connection refused by " + where +
                " (is Godot running in AI mode - F2 or --ai - with this port? is a firewall rejecting it?)";
      else
        error = "could not connect to " + where + ": " + errorText(e);
      closeNative(s);
      continue;
    }
    setNonBlocking(s, false);
    configureSocket(s);
    freeaddrinfo(list);
    error.clear();
    return Socket(static_cast<std::intptr_t>(s));
  }
  freeaddrinfo(list);
  return Socket();
}

bool Socket::sendAll(const std::string& data, std::string& error) {
  if (!valid()) { error = "not connected"; return false; }
  size_t sent = 0;
  while (sent < data.size()) {
    auto n = send(native(fd_), data.data() + sent, static_cast<int>(data.size() - sent), kSendFlags);
    if (n < 0 && isInterrupted(lastError())) continue;
    if (n <= 0) {
      error = "connection lost while sending (" + errorText(lastError()) + ")";
      close();
      return false;
    }
    sent += static_cast<size_t>(n);
  }
  return true;
}

bool Socket::readLine(std::string& line, int timeoutMs, std::string& error) {
  for (;;) {
    size_t nl = buffer_.find('\n');
    if (nl != std::string::npos) {
      line = buffer_.substr(0, nl);
      if (!line.empty() && line.back() == '\r') line.pop_back();
      buffer_.erase(0, nl + 1);
      return true;
    }
    if (!valid()) { error = "not connected"; return false; }
    int w = waitFor(native(fd_), false, timeoutMs);
    if (w == 0) {
      error = "no reply within " + std::to_string(timeoutMs) + " ms (server stuck or paused?)";
      return false;
    }
    char chunk[4096];
    auto n = w < 0 ? -1 : recv(native(fd_), chunk, static_cast<int>(sizeof chunk), 0);
    if (n < 0 && isInterrupted(lastError())) continue;
    if (n == 0) {
      error = "connection closed by the server";
      close();
      return false;
    }
    if (n < 0) {
      error = "connection lost (" + errorText(lastError()) + ")";
      close();
      return false;
    }
    buffer_.append(chunk, static_cast<size_t>(n));
    if (buffer_.size() > (1u << 20)) {
      error = "reply line longer than 1 MB";
      close();
      return false;
    }
  }
}

// ----------------------------------------------------------------- Listener

Listener::~Listener() { close(); }

void Listener::close() {
  if (fd_ >= 0) closeNative(native(fd_));
  fd_ = -1;
}

bool Listener::listenOn(const std::string& bindAddress, int port, std::string& error) {
  ensureInit();
  close();
  Native s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if (static_cast<std::intptr_t>(s) < 0) { error = "cannot create socket"; return false; }
  int one = 1;
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&one), sizeof one);
  sockaddr_in addr;
  std::memset(&addr, 0, sizeof addr);
  addr.sin_family = AF_INET;
  addr.sin_port = htons(static_cast<unsigned short>(port));
  if (inet_pton(AF_INET, bindAddress.c_str(), &addr.sin_addr) != 1) {
    error = "bad bind address '" + bindAddress + "' (use an IPv4 address such as 0.0.0.0)";
    closeNative(s);
    return false;
  }
  if (bind(s, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0 || listen(s, 4) != 0) {
    error = "cannot listen on " + bindAddress + ":" + std::to_string(port) + " (" + errorText(lastError()) + ")";
    closeNative(s);
    return false;
  }
  SockLen len = sizeof addr;
  getsockname(s, reinterpret_cast<sockaddr*>(&addr), &len);
  port_ = ntohs(addr.sin_port);
  fd_ = static_cast<std::intptr_t>(s);
  return true;
}

Socket Listener::accept(int timeoutMs, std::string& error) {
  if (fd_ < 0) { error = "not listening"; return Socket(); }
  int w = waitFor(native(fd_), false, timeoutMs);
  if (w <= 0) { error = w == 0 ? "no client connected in time" : "accept failed"; return Socket(); }
  Native c = ::accept(native(fd_), nullptr, nullptr);
  if (static_cast<std::intptr_t>(c) < 0) { error = "accept failed"; return Socket(); }
  configureSocket(c);
  return Socket(static_cast<std::intptr_t>(c));
}

}  // namespace net
