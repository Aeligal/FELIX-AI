// IEnvironment over TCP: the world runs somewhere else (Godot on the PC, or
// the mock server) and we talk to it with the line protocol (protocol.h).
// To an agent this looks exactly like any other environment.
//
// Errors (refused, timeout, dropped connection, bad reply) throw
// std::runtime_error with a message that says what to check.
#pragma once
#include <string>

#include "interfaces.h"
#include "level_select.h"
#include "net.h"
#include "protocol.h"

namespace rl {

class RemoteEnvironment : public IEnvironment, public ILevelSelectable, public IMazeSelectable {
 public:
  // Connects and does the hello handshake (which tells us the sizes).
  // obsVersion: 0 = the server's default observation (11 values), 2 = ask for 18 values.
  // guide: "" = keep the server's, "oracle" = route from the full maze, "sensed" = the robot's own map.
  // timeLimit: "" = keep, "fixed" = 600 steps, "route" = scaled to the maze (waiting for moving walls).
  RemoteEnvironment(const std::string& host, int port, int connectTimeoutMs = 5000, int replyTimeoutMs = 120000,
                    int obsVersion = 0, const std::string& guide = "", const std::string& timeLimit = "",
                    const std::string& helloExtra = "");
  ~RemoteEnvironment() override;

  std::vector<float> reset(unsigned seed) override;
  StepResult step(const std::vector<float>& action) override;
  int obsSize() const override { return info_.obsSize; }
  int actionSize() const override { return info_.actionSize; }
  int controlHz() const { return info_.controlHz; }

  // Levels (all 0 / "" with a server that does not report levels).
  int levelCount() const override { return info_.levels; }
  int currentLevel() const override { return level_.level; }
  std::string levelName() const override { return level_.name; }
  void setLevel(int level) override;

  // Generated mazes (mazeDifficulties() == 0 with a server that has no generator).
  int mazeDifficulties(const std::string& family = "") const override {
    return family == "moving" ? info_.movingDifficulties : family.empty() ? info_.difficulties : 0;
  }
  void useMaze(long long mazeSeed, int difficulty, const std::string& family = "") override;
  void startNearGoalNext(double cells) override { nearGoal_ = cells; }
  void startDodgeNext() override { dodge_ = true; }
  int levelCountIn(const std::string& set) const override {
    return set == "moving" ? info_.movingLevels : set.empty() ? info_.levels : 0;
  }
  void setLevelIn(int level, const std::string& set) override;
  int movingWalls() const { return episode_.movingWalls; }
  int obsVersion() const { return info_.obsVersion; }
  const proto::HelloInfo& hello() const { return info_; }
  std::string guide() const { return info_.guide.empty() ? "oracle" : info_.guide; }
  std::string timeLimit() const { return info_.timeLimit.empty() ? "fixed" : info_.timeLimit; }
  std::string goalRule() const { return info_.goalRule.empty() ? "center" : info_.goalRule; }
  // What the policy's route inputs (obs 7-9) come from, per maze type: "GPS" or "own map".
  std::string guideFor(bool moving) const {
    const std::string g = guide();
    if (g == "oracle") return "GPS";
    if (g == "sensed") return "own map";
    const int on = moving ? info_.gpsMoving : info_.gpsPlain;
    return on == 1 ? "GPS" : on == 0 ? "own map" : "unknown";
  }
  double routeLength() const override { return episode_.routeLength; }
  long long currentMazeSeed() const override { return episode_.mazeSeed; }
  int currentDifficulty() const override { return episode_.difficulty; }
  // Selects random mazes in the window (difficulty / seed <= 0: keep the current value).
  proto::LevelInfo selectMaze(int difficulty, long long seed);

  // One hello round trip: measures pure network + server overhead.
  void ping();
  // Politely tells the server we are leaving (also done by the destructor).
  void close();

 private:
  std::string request(const std::string& line);  // send one line, return the reply line
  net::Socket sock_;
  proto::HelloInfo info_;
  proto::LevelInfo level_;    // hand-made level: from hello / set_level, then from reset replies
  proto::LevelInfo episode_;  // everything the last reset reply said
  proto::MazeRequest maze_;   // maze asked for in every reset (difficulty 0 = none)
  std::string where_;
  int replyTimeoutMs_;
  double nearGoal_ = 0;       // one-shot: used by the next reset only
  bool dodge_ = false;        // one-shot: the next reset starts in a moving wall's path
};

}  // namespace rl
