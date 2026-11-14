#include "remote_env.h"

#include <stdexcept>

namespace rl {

RemoteEnvironment::RemoteEnvironment(const std::string& host, int port, int connectTimeoutMs, int replyTimeoutMs,
                                     int obsVersion, const std::string& guide, const std::string& timeLimit,
                                     const std::string& helloExtra)
    : where_(host + ":" + std::to_string(port)), replyTimeoutMs_(replyTimeoutMs) {
  std::string err;
  sock_ = net::Socket::connectTo(host, port, connectTimeoutMs, err);
  if (!sock_.valid()) throw std::runtime_error(err);
  err = proto::decodeHello(request(proto::encodeHello(obsVersion, guide, timeLimit, helloExtra)), info_);
  if (!err.empty()) throw std::runtime_error("handshake with " + where_ + " failed: " + err);
  if (obsVersion > 1 && info_.obsVersion != obsVersion)
    throw std::runtime_error("the simulator at " + where_ + " does not support observation version " +
                             std::to_string(obsVersion) + " (an older simulator?)");
  if (!guide.empty() && this->guide() != guide)
    throw std::runtime_error("the simulator at " + where_ + " does not support guide \"" + guide + "\" (an older simulator?)");
  if (!timeLimit.empty() && this->timeLimit() != timeLimit)
    throw std::runtime_error("the simulator at " + where_ + " does not support time limit \"" + timeLimit + "\"");
  level_.level = info_.level;
}

RemoteEnvironment::~RemoteEnvironment() { close(); }

void RemoteEnvironment::close() {
  if (!sock_.valid()) return;
  std::string err, reply;
  if (sock_.sendLine(proto::encodeClose(), err)) sock_.readLine(reply, 1000, err);  // reply is optional
  sock_.close();
}

std::string RemoteEnvironment::request(const std::string& line) {
  std::string err, reply;
  if (!sock_.valid()) throw std::runtime_error("not connected to " + where_);
  if (!sock_.sendLine(line, err)) throw std::runtime_error(where_ + ": " + err);
  if (!sock_.readLine(reply, replyTimeoutMs_, err)) throw std::runtime_error(where_ + ": " + err);
  return reply;
}

std::vector<float> RemoteEnvironment::reset(unsigned seed) {
  std::vector<float> obs;
  proto::LevelInfo lv;
  std::string err = proto::decodeReset(request(proto::encodeReset(seed, maze_, nearGoal_, dodge_)), obs, &lv);
  nearGoal_ = 0;
  dodge_ = false;
  if (err.empty() && static_cast<int>(obs.size()) != info_.obsSize)
    err = "reset reply has " + std::to_string(obs.size()) + " observations, hello said " +
          std::to_string(info_.obsSize);
  if (!err.empty()) throw std::runtime_error(err);
  if (lv.level > 0) level_ = lv;  // an older server does not say which level it used
  episode_ = lv;
  return obs;
}

void RemoteEnvironment::useMaze(long long mazeSeed, int difficulty, const std::string& family) {
  const int n = mazeDifficulties(family);
  if (difficulty > 0 && n <= 0)
    throw std::runtime_error("the server at " + where_ + " has no maze generator" +
                             (family.empty() ? "" : " for '" + family + "' mazes") + " (an older simulator?)");
  if (difficulty > n)
    throw std::runtime_error("difficulty " + std::to_string(difficulty) + " does not exist (the server has 1 to " +
                             std::to_string(n) + ")");
  maze_.seed = mazeSeed;
  maze_.difficulty = difficulty;
  maze_.family = family;
}

void RemoteEnvironment::setLevelIn(int level, const std::string& set) {
  if (set.empty()) return setLevel(level);
  if (levelCountIn(set) <= 0)
    throw std::runtime_error("the server at " + where_ + " has no '" + set + "' levels (an older simulator?)");
  proto::LevelInfo lv;
  std::string err = proto::decodeSetLevel(request(proto::encodeSetLevel(level, set)), lv);
  if (!err.empty()) throw std::runtime_error("set_level " + std::to_string(level) + " (" + set + "): " + err);
  level_ = lv;
}

proto::LevelInfo RemoteEnvironment::selectMaze(int difficulty, long long seed) {
  if (info_.difficulties <= 0)
    throw std::runtime_error("the server at " + where_ + " has no maze generator (an older simulator?)");
  proto::LevelInfo lv;
  std::string err = proto::decodeSetMaze(request(proto::encodeSetMaze(difficulty, seed)), lv);
  if (!err.empty()) throw std::runtime_error("set_maze: " + err);
  return lv;
}

void RemoteEnvironment::setLevel(int level) {
  if (info_.levels <= 0)
    throw std::runtime_error("the server at " + where_ +
                             " does not report levels (Godot from before the level selector?)");
  proto::LevelInfo lv;
  std::string err = proto::decodeSetLevel(request(proto::encodeSetLevel(level)), lv);
  if (!err.empty()) throw std::runtime_error("set_level " + std::to_string(level) + ": " + err);
  level_ = lv;
}

StepResult RemoteEnvironment::step(const std::vector<float>& action) {
  if (static_cast<int>(action.size()) != info_.actionSize)
    throw std::invalid_argument("action has " + std::to_string(action.size()) + " values, expected " +
                                std::to_string(info_.actionSize));
  StepResult r;
  std::string err = proto::decodeStep(request(proto::encodeStep(action)), r);
  if (err.empty() && static_cast<int>(r.obs.size()) != info_.obsSize)
    err = "step reply has " + std::to_string(r.obs.size()) + " observations, hello said " +
          std::to_string(info_.obsSize);
  if (!err.empty()) throw std::runtime_error(err);
  return r;
}

void RemoteEnvironment::ping() {
  proto::HelloInfo again;
  std::string err = proto::decodeHello(request(proto::encodeHello()), again);
  if (!err.empty()) throw std::runtime_error(err);
}

}  // namespace rl
