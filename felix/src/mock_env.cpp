#include "mock_env.h"

#include <algorithm>

#include "level_select.h"
#include "protocol.h"

namespace rl {

namespace {
const int kMaxSteps = 60;
std::string levelName(int n) { return "Corridor " + std::to_string(n); }
}  // namespace

std::vector<float> CorridorEnv::observe() const {
  return {x_ / goalX_, (goalX_ - x_) / goalX_, 1.0f};
}

void CorridorEnv::setLevel(int level) { goalX_ = 10.0f + 2.0f * static_cast<float>(level - 1); }
void CorridorEnv::setMaze(long long seed, int difficulty) {
  goalX_ = 8.0f + 2.0f * static_cast<float>(difficulty) + static_cast<float>(seed % 3);
}

std::vector<float> CorridorEnv::reset(unsigned seed) {
  x_ = 1.0f + 0.25f * static_cast<float>(seed % 4);  // the seed changes the start a little
  start_ = x_;
  steps_ = 0;
  active_ = true;
  return observe();
}

StepResult CorridorEnv::step(const std::vector<float>& action) {
  float a = action.empty() ? 0.0f : std::max(-1.0f, std::min(1.0f, action[0]));
  float before = x_;
  x_ += 0.5f * a;
  ++steps_;
  StepResult r;
  r.reward = (x_ - before) - 0.01f;  // progress minus a small time cost
  if (x_ >= goalX_) {
    r.reward += 10.0f;
    r.done = true;
    r.event = "goal";
  } else if (x_ < 0.0f) {
    r.reward -= 5.0f;
    r.done = true;
    r.event = "wall_hit";
  } else if (steps_ >= kMaxSteps) {
    r.truncated = true;
    r.event = "timeout";
  }
  if (r.done || r.truncated) active_ = false;
  r.progress = r.event == "goal" ? 1.0f : std::max(0.0f, std::min(1.0f, (x_ - start_) / (goalX_ - start_)));
  r.obs = observe();
  return r;
}

void runMockServer(net::Listener& listener, const std::atomic<bool>& stop, MockMode mode, int maxClients,
                   MockLevels* levels) {
  const int levelCount = levels ? levels->count : 0;
  int selected = levels ? levels->initial : 0;  // what the next reset uses
  int loaded = selected;                         // what the corridor is set to
  bool interrupted = false;
  CorridorEnv env;
  if (loaded > 0) env.setLevel(loaded);
  int served = 0;
  while (!stop && (maxClients == 0 || served < maxClients)) {
    std::string err;
    net::Socket client = listener.accept(100, err);
    if (!client.valid()) continue;  // timeout: check `stop` again
    ++served;
    env.endEpisode();
    std::string line;
    while (!stop && client.valid()) {
      if (!client.readLine(line, 100, err)) {
        if (!client.valid()) break;  // client went away
        continue;                    // just a timeout
      }
      // A level picked "in the UI" since the last request.
      if (levels) {
        int ui = levels->uiSelect.exchange(0);
        if (ui >= 1 && ui <= levelCount && ui != selected) {
          selected = ui;
          if (env.active()) interrupted = true;
        }
      }
      proto::Request req;
      std::string reply;
      std::string bad = proto::decodeRequest(line, req);
      bool closeAfter = false;
      if (!bad.empty()) {
        reply = proto::encodeError(bad);
      } else if (req.cmd == "hello") {
        reply = proto::encodeHelloReply({proto::kProtocolVersion, env.obsSize(), env.actionSize(), 20, levelCount, selected,
                                         levels ? levels->difficulties : 0});
        if (mode == MockMode::DropAfterHello) closeAfter = true;
      } else if (mode == MockMode::GarbageAfterHello) {
        reply = "this is not json";
      } else if (req.cmd == "reset") {
        proto::LevelInfo info;
        const int mazeDifficulties = levels ? levels->difficulties : 0;
        if (req.maze.difficulty > 0 && mazeDifficulties > 0) {
          if (req.maze.difficulty > mazeDifficulties) {
            client.sendLine(proto::encodeError("difficulty does not exist"), err);
            continue;
          }
          env.setMaze(req.maze.seed, req.maze.difficulty);
          loaded = -1;  // a maze, not a level: the next plain reset sets the level again
          interrupted = false;
          std::vector<float> obs = env.reset(req.seed);
          info.name = "Corridor maze #" + std::to_string(req.maze.seed);
          info.routeLength = env.routeLength();
          info.mazeSeed = req.maze.seed;
          info.difficulty = req.maze.difficulty;
          client.sendLine(proto::encodeResetReply(obs, info), err);
          continue;
        }
        if (levelCount > 0) {
          if (loaded != selected) env.setLevel(selected);
          loaded = selected;
          interrupted = false;
          info.level = loaded;
          info.name = levelName(loaded);
        }
        reply = proto::encodeResetReply(env.reset(req.seed), info);
      } else if (req.cmd == "step") {
        if (!env.active()) {
          reply = proto::encodeError("no active episode: send reset first");
        } else if (static_cast<int>(req.action.size()) != env.actionSize()) {
          reply = proto::encodeError("\"action\" must be an array of " + std::to_string(env.actionSize()) + " numbers");
        } else if (interrupted) {
          interrupted = false;
          env.endEpisode();
          StepResult r;
          r.obs = env.observe();
          r.truncated = true;
          r.event = kLevelChangedEvent;
          reply = proto::encodeStepReply(r);
        } else {
          reply = proto::encodeStepReply(env.step(req.action));
        }
      } else if (req.cmd == "set_level") {
        if (levelCount == 0)
          reply = proto::encodeError("unknown cmd 'set_level'");  // what a Part 1 server says
        else if (env.active())
          reply = proto::encodeError("an episode is running: send set_level between episodes");
        else if (req.level < 1 || req.level > levelCount)
          reply = proto::encodeError("level " + std::to_string(req.level) + " does not exist (there are " +
                                     std::to_string(levelCount) + " levels)");
        else {
          selected = req.level;
          {
            proto::LevelInfo li;
            li.level = selected;
            li.name = levelName(selected);
            reply = proto::encodeSetLevelReply(li);
          }
        }
      } else {  // close
        reply = proto::encodeOk();
        closeAfter = true;
      }
      client.sendLine(reply, err);
      if (closeAfter) client.close();
    }
  }
}

}  // namespace rl
