// Levels, without Godot: protocol fields and commands, set_level errors,
// --level handling, level_changed handling (episodes, play-style loops, the
// trainer, the sweep) and the sweep output format. Uses the mock server with
// fake levels ("Corridor N": the goal is further away on higher levels).
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "agents.h"
#include "cli.h"
#include "episode.h"
#include "es_trainer.h"
#include "mock_env.h"
#include "mock_fixture.h"
#include "protocol.h"
#include "remote_env.h"
#include "sweep.h"
#include "test_util.h"

using namespace rl;

struct ForwardAgent : IAgent {
  std::vector<float> act(const std::vector<float>&, bool) override { return {1.0f, 0.0f}; }
};

static std::vector<std::string> readLines(const std::string& path) {
  std::ifstream f(path);
  std::vector<std::string> lines;
  for (std::string l; std::getline(f, l);) lines.push_back(l);
  return lines;
}

// ---------------------------------------------------------------- protocol

static void testProtocolFields() {
  proto::HelloInfo h;
  CHECK(proto::decodeHello(
            R"({"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20,"levels":6,"level":3})", h)
            .empty());
  CHECK(h.levels == 6 && h.level == 3 && h.obsSize == 11);
  proto::HelloInfo old;
  CHECK(proto::decodeHello(R"({"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20})", old).empty());
  CHECK(old.levels == 0 && old.level == 0);  // a Part 1 server: no levels, still fine
  CHECK(contains(proto::decodeHello(
                     R"({"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20,"levels":"six"})", h),
                 "levels"));
  // Unknown fields anywhere are ignored (future additions must not break this client).
  CHECK(proto::decodeHello(R"({"ok":true,"protocol":1,"obs_size":3,"action_size":2,"control_hz":20,)"
                           R"("levels":2,"level":1,"theme":"dark","future":{"x":[1,2,{"y":null}]}})",
                           h)
            .empty());
  CHECK(h.obsSize == 3 && h.levels == 2);

  std::vector<float> obs;
  proto::LevelInfo li;
  CHECK(proto::decodeReset(R"({"obs":[0.5,1],"level":4,"name":"Dead Ends","extra":true})", obs, &li).empty());
  CHECK(obs.size() == 2 && li.level == 4 && li.name == "Dead Ends");
  proto::LevelInfo none;
  CHECK(proto::decodeReset(R"({"obs":[0.5]})", obs, &none).empty() && none.level == 0 && none.name.empty());
  CHECK(proto::decodeReset(R"({"obs":[0.5],"level":2})", obs).empty());  // level info not wanted: fine
  CHECK(contains(proto::decodeReset(R"({"obs":[0.5],"level":"two"})", obs, &li), "level"));

  StepResult s;
  CHECK(proto::decodeStep(R"({"obs":[0],"reward":0,"done":false,"truncated":true,"event":"level_changed","why":"ui"})",
                          s)
            .empty());
  CHECK(s.truncated && !s.done && s.event == kLevelChangedEvent);

  CHECK(proto::encodeSetLevel(3) == R"({"cmd":"set_level","level":3})");
  CHECK(proto::decodeSetLevel(R"({"ok":true,"level":3,"name":"Narrow Switchbacks"})", li).empty());
  CHECK(li.level == 3 && li.name == "Narrow Switchbacks");
  CHECK(contains(proto::decodeSetLevel(R"x({"error":"level 9 does not exist (there are 6 levels: 1 to 6)"})x", li),
                 "does not exist"));
  CHECK(contains(proto::decodeSetLevel(R"({"level":3})", li), "ok"));

  // Server side (mock): requests and replies.
  proto::Request r;
  CHECK(proto::decodeRequest(R"({"cmd":"set_level","level":5})", r).empty() && r.cmd == "set_level" && r.level == 5);
  CHECK(contains(proto::decodeRequest(R"({"cmd":"set_level"})", r), "level"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"set_level","level":2.5})", r), "whole"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"set_level","level":"3"})", r), "level"));
  CHECK(contains(proto::decodeRequest(R"({"cmd":"set_level","level":1e300})", r), "whole"));
  CHECK(proto::encodeHelloReply({1, 3, 2, 20, 0, 0}).find("levels") == std::string::npos);  // old-style hello
  CHECK(proto::decodeHello(proto::encodeHelloReply({1, 3, 2, 20, 6, 2}), h).empty() && h.levels == 6 && h.level == 2);
  proto::LevelInfo two;
  two.level = 2;
  two.name = "Two, \"quoted\"";
  CHECK(proto::decodeReset(proto::encodeResetReply({0.25f}, two), obs, &li).empty());
  CHECK(li.level == 2 && li.name == "Two, \"quoted\"");
  CHECK(proto::encodeResetReply({0.25f}) == R"({"obs":[0.25]})");
}

// ------------------------------------------------------- RemoteEnvironment

static void testRemoteLevels() {
  MockServer server(MockMode::Normal, 3, 2);
  RemoteEnvironment env("127.0.0.1", server.port());
  CHECK(env.levelCount() == 3 && env.currentLevel() == 2);
  env.reset(0);
  CHECK(env.currentLevel() == 2 && env.levelName() == "Corridor 2");

  // set_level errors.
  std::string e = errorOf([&] { env.setLevel(3); });  // an episode is running
  std::printf("set_level mid-episode -> %s\n", e.c_str());
  CHECK(contains(e, "episode is running"));
  ForwardAgent fwd;
  runEpisode(env, fwd, 1);  // (the reset inside starts a new one, which then ends)
  e = errorOf([&] { env.setLevel(4); });
  std::printf("set_level 4 of 3 -> %s\n", e.c_str());
  CHECK(contains(e, "does not exist"));
  CHECK(contains(errorOf([&] { env.setLevel(0); }), "does not exist"));
  CHECK(env.currentLevel() == 2);  // refused requests change nothing

  // set_level takes effect on the next reset; the reply carries the level.
  env.setLevel(3);
  CHECK(env.currentLevel() == 3 && env.levelName() == "Corridor 3");
  env.reset(0);
  CHECK(env.currentLevel() == 3);
  EpisodeResult r = runEpisode(env, fwd, 0);
  CHECK(r.success() && r.steps == 26);  // level 3: goal at x = 14, start at x = 1, 0.5 per step
  env.close();

  // The selection stays on the server for the next client (like Godot).
  RemoteEnvironment again("127.0.0.1", server.port());
  CHECK(again.currentLevel() == 3);
}

static void testOldServer() {
  MockServer server;  // no levels
  RemoteEnvironment env("127.0.0.1", server.port());
  CHECK(env.levelCount() == 0 && env.currentLevel() == 0);
  env.reset(0);
  CHECK(env.currentLevel() == 0);
  std::string e = errorOf([&] { env.setLevel(2); });
  std::printf("set_level on an old server -> %s\n", e.c_str());
  CHECK(contains(e, "does not report levels"));
}

// --------------------------------------------------------------- --level

static void testLevelOption() {
  const char* argv1[] = {"felix_agent", "--mode", "play", "--level", "3"};
  Options o;
  CHECK(parseArgs(5, const_cast<char**>(argv1), o) && o.level == 3 && o.model.empty());
  Options none;
  const char* argv2[] = {"felix_agent", "--mode", "train"};
  CHECK(parseArgs(3, const_cast<char**>(argv2), none) && none.level == 0);
  for (const char* bad : {"0", "-2", "x", "3x"}) {
    const char* argv3[] = {"felix_agent", "--mode", "play", "--level", bad};
    Options b;
    CHECK(!errorOf([&] { parseArgs(5, const_cast<char**>(argv3), b); }).empty());
  }
  const char* argv4[] = {"felix_agent", "--mode", "sweep"};
  Options sw;
  CHECK(parseArgs(3, const_cast<char**>(argv4), sw) && sw.mode == "sweep");
  CHECK(defaultModelPath(3) == "models/felix_level03.txt" && defaultModelPath(0) == "models/felix_level01.txt");

  MockServer server(MockMode::Normal, 4, 2);
  {
    RemoteEnvironment env("127.0.0.1", server.port());
    applyLevelOption(none, env);  // no --level: nothing is sent, Godot's choice (2) is used
    env.reset(0);
    CHECK(env.currentLevel() == 2);
  }
  {
    RemoteEnvironment env("127.0.0.1", server.port());
    Options four = o;
    four.level = 4;
    applyLevelOption(four, env);
    env.reset(0);
    CHECK(env.currentLevel() == 4 && env.levelName() == "Corridor 4");
  }
  {
    RemoteEnvironment env("127.0.0.1", server.port());
    Options nine = o;
    nine.level = 9;
    CHECK(contains(errorOf([&] { applyLevelOption(nine, env); }), "does not exist"));
  }
}

// ---------------------------------------------------------- level_changed

static void testLevelChangedOverTcp() {
  MockServer server(MockMode::Normal, 3, 1);
  RemoteEnvironment env("127.0.0.1", server.port());
  env.reset(0);
  env.step({0.2f, 0.0f});
  server.levels.uiSelect = 3;  // the user picks level 3 in the UI mid-episode
  StepResult s = env.step({1.0f, 0.0f});
  CHECK(s.event == "level_changed" && s.truncated && !s.done && s.reward == 0.0f && s.obs.size() == 3);
  CHECK(contains(errorOf([&] { env.step({1.0f, 0.0f}); }), "no active episode"));
  env.reset(5);
  CHECK(env.currentLevel() == 3);  // the next reset is on the new level

  // runEpisode reports it; EpisodeStats does not count it as an episode.
  struct ChangeOnce : IAgent {
    MockServer* srv;
    int calls = 0;
    std::vector<float> act(const std::vector<float>&, bool) override {
      if (++calls == 3) srv->levels.uiSelect = 2;
      return {0.3f, 0.0f};
    }
  } agent;
  agent.srv = &server;
  EpisodeResult r = runEpisode(env, agent, 1);
  CHECK(r.levelChanged() && !r.success());
  EpisodeStats st;
  st.add(r);
  CHECK(st.episodes == 0 && st.levelChanges == 1 && st.wallHits == 0 && st.timeouts == 0);
  ForwardAgent fwd;
  st.add(runEpisode(env, fwd, 1));
  CHECK(st.episodes == 1 && st.goals == 1 && env.currentLevel() == 2);
}

// In-process world with levels that switches level by itself after a number
// of steps, exactly like a user clicking the selector during training.
struct ChangingLevelsEnv : IEnvironment, ILevelSelectable {
  CorridorEnv corridor;
  int levels = 3, selected = 1, loaded = 1;
  long long steps = 0, changeAtStep = -1;
  int changeTo = 2;
  bool interrupted = false;
  std::vector<float> reset(unsigned seed) override {
    loaded = selected;
    corridor.setLevel(loaded);
    interrupted = false;
    return corridor.reset(seed);
  }
  StepResult step(const std::vector<float>& a) override {
    if (++steps == changeAtStep) {
      selected = changeTo;
      interrupted = true;
    }
    if (interrupted) {
      interrupted = false;
      corridor.endEpisode();
      StepResult r;
      r.obs = corridor.observe();
      r.truncated = true;
      r.event = kLevelChangedEvent;
      return r;
    }
    return corridor.step(a);
  }
  int obsSize() const override { return corridor.obsSize(); }
  int actionSize() const override { return corridor.actionSize(); }
  int levelCount() const override { return levels; }
  int currentLevel() const override { return loaded; }
  std::string levelName() const override { return "Corridor " + std::to_string(loaded); }
  void setLevel(int level) override { selected = level; }
};

static std::string column(const std::string& csvLine, int index) {
  std::istringstream in(csvLine);
  std::string field;
  for (int i = 0; i <= index && std::getline(in, field, ','); ++i) {
  }
  return field;
}

static void testTrainerLevelChange() {
  EsConfig cfg;
  cfg.maxGenerations = 6;
  cfg.targetSuccess = 2.0f;  // never stop early
  cfg.evalEvery = 2;
  cfg.saveEvery = 100;
  cfg.modelPath = "levels_model.tmp";
  cfg.logPath = "levels_log.tmp";
  cfg.verbose = false;

  // Reference run without a level change (also: the trainer is deterministic).
  ChangingLevelsEnv ref, ref2;
  EsTrainer tr(ref, cfg), tr2(ref2, cfg);
  Mlp refNet = tr.train();
  std::vector<std::string> refLog = readLines(cfg.logPath);
  CHECK(tr2.train().params() == refNet.params());
  CHECK(tr.levelChanges() == 0 && refLog.size() == 7);
  if (refLog.size() != 7) return;

  // Same run, but the user switches to level 2 a few steps into generation 3.
  ChangingLevelsEnv env;
  env.changeAtStep = std::stoll(column(refLog[2], 5)) + 10;  // env_steps after generation 2, + 10
  cfg.verbose = true;  // shows the note in the test output
  EsTrainer trainer(env, cfg);
  trainer.train();
  CHECK(trainer.generationsRun() == 6);
  CHECK(trainer.levelChanges() == 1);
  std::vector<std::string> log = readLines(cfg.logPath);
  CHECK(log.size() == 7);
  CHECK(!log.empty() && log[0] == "generation,best_fitness,success_rate,eval_success_rate,sigma,env_steps,seconds,level");
  if (log.size() == 7) {
    CHECK(column(log[1], 7) == "1" && column(log[2], 7) == "1");
    for (int g = 3; g <= 6; ++g) CHECK(column(log[static_cast<size_t>(g)], 7) == "2");  // last column = level
    CHECK(column(log[2], 1) == column(refLog[2], 1));  // generations before the change are unaffected
  }
  std::remove(cfg.modelPath.c_str());
  std::remove(cfg.logPath.c_str());
}

// play / scripted / random: a cut-short episode is not counted and is run again on the new level.
static void testPlayLoopLevelChange() {
  ChangingLevelsEnv env;
  env.changeAtStep = 30;  // during the 2nd episode (forward agent: 18 steps per episode on level 1)
  env.changeTo = 3;
  ForwardAgent fwd;
  std::vector<std::string> seen;
  EpisodeStats st = runEpisodes(env, fwd, 4, 7, [&](int i, unsigned seed, const EpisodeResult& r) {
    seen.push_back(std::to_string(i) + ":" + std::to_string(seed) + ":" + r.event + ":L" +
                   std::to_string(env.currentLevel()));
  });
  for (const std::string& s : seen) std::printf("  %s\n", s.c_str());
  CHECK(st.episodes == 4 && st.goals == 4 && st.levelChanges == 1);
  CHECK(seen.size() == 5);
  if (seen.size() == 5) {
    CHECK(seen[0] == "0:7:goal:L1");
    CHECK(seen[1] == "1:8:level_changed:L1");
    CHECK(seen[2] == "1:8:goal:L3");  // same seed again, now on level 3
    CHECK(seen[4] == "3:10:goal:L3");
  }
}

// ------------------------------------------------------------------ sweep

static void testSweep() {
  MockServer server(MockMode::Normal, 3, 2);
  RemoteEnvironment env("127.0.0.1", server.port());
  ForwardAgent fwd;
  std::vector<SweepRow> rows = runSweep(env, env, fwd, 4, 10, nullptr, nullptr);
  CHECK(rows.size() == 3);
  for (size_t i = 0; i < rows.size(); ++i) {
    CHECK(rows[i].level == static_cast<int>(i) + 1 && rows[i].name == "Corridor " + std::to_string(i + 1));
    CHECK(rows[i].stats.episodes == 4 && rows[i].stats.goals == 4);
  }
  CHECK(rows[2].stats.meanSteps() > rows[0].stats.meanSteps());  // higher level = longer corridor
  CHECK(env.currentLevel() == 3);  // left on the last level, nothing restored

  std::string table = formatSweepTable(rows);
  std::printf("%s", table.c_str());
  std::istringstream in(table);
  std::vector<std::string> lines;
  for (std::string l; std::getline(in, l);) lines.push_back(l);
  CHECK(lines.size() == 4);
  CHECK(contains(lines[0], "level") && contains(lines[0], "name") && contains(lines[0], "success %") &&
        contains(lines[0], "wall hits") && contains(lines[0], "mean return") && contains(lines[0], "mean steps"));
  CHECK(lines.size() == 4 && contains(lines[1], "Corridor 1") && contains(lines[1], "100"));

  std::string err;
  CHECK(writeSweepCsv("sweep.tmp", rows, err));
  std::vector<std::string> csv = readLines("sweep.tmp");
  CHECK(csv.size() == 4);
  CHECK(!csv.empty() && csv[0] == "level,name,episodes,success_rate,goals,wall_hits,timeouts,mean_return,mean_steps");
  CHECK(csv.size() == 4 && csv[1].rfind("1,Corridor 1,4,1.000,4,0,0,", 0) == 0);
  std::remove("sweep.tmp");
  SweepRow tricky;
  tricky.level = 1;
  tricky.name = "A, \"B\"";
  CHECK(writeSweepCsv("sweep.tmp", {tricky}, err) && readLines("sweep.tmp")[1].rfind("1,\"A, \"\"B\"\"\",", 0) == 0);
  std::remove("sweep.tmp");

  // A level change in the UI during the sweep: that episode is repeated on the sweep's level.
  ChangingLevelsEnv changing;
  changing.changeAtStep = 50;
  changing.changeTo = 3;
  std::vector<SweepRow> r2 = runSweep(changing, changing, fwd, 3, 1, nullptr, nullptr);
  CHECK(r2.size() == 3 && r2[0].stats.episodes == 3 && r2[0].stats.goals == 3);
  int changes = 0;
  for (const SweepRow& r : r2) changes += r.stats.levelChanges;
  CHECK(changes == 1);

  // Old server: no levels -> the sweep has nothing to do (felix_agent reports an error).
  MockServer old;
  RemoteEnvironment oldEnv("127.0.0.1", old.port());
  CHECK(runSweep(oldEnv, oldEnv, fwd, 2, 1, nullptr, nullptr).empty());
}

int main() {
  testProtocolFields();
  testRemoteLevels();
  testOldServer();
  testLevelOption();
  testLevelChangedOverTcp();
  testTrainerLevelChange();
  testPlayLoopLevelChange();
  testSweep();
  TEST_MAIN_END();
}
