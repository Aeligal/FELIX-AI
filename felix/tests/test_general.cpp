// The general model, without Godot: maze fields in the protocol, maze resets
// through RemoteEnvironment, running episodes on several servers in parallel
// (results must not depend on how many), the episode score, the exam, and the
// general trainer (curriculum, exam, saving, log). Uses mock servers with fake
// mazes ("Corridor maze #N": the goal distance depends on seed and difficulty).
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <memory>
#include <cmath>
#include <string>
#include <vector>

#include "general_trainer.h"
#include "mock_fixture.h"
#include "protocol.h"
#include "remote_env.h"
#include "test_util.h"

using namespace rl;

static std::unique_ptr<MockServer> mazeServer() {
  auto s = std::make_unique<MockServer>(MockMode::Normal, 2, 1);  // 2 hand-made levels ...
  s->levels.difficulties = 3;                                      // ... and 3 maze difficulties
  return s;
}

static void testProtocol() {
  CHECK(proto::encodeReset(5) == R"({"cmd":"reset","seed":5})");  // unchanged without a maze
  CHECK(proto::encodeReset(5, {42, 3, ""}) == R"({"cmd":"reset","seed":5,"maze":{"seed":42,"difficulty":3}})");
  CHECK(proto::encodeReset(5, {}, 2.5) == R"({"cmd":"reset","seed":5,"start_near_goal":2.500})");
  CHECK(proto::encodeSetMaze(2, 7) == R"({"cmd":"set_maze","difficulty":2,"seed":7})");
  CHECK(proto::encodeSetMaze(0, -1) == R"({"cmd":"set_maze"})");
  proto::HelloInfo h;
  CHECK(proto::decodeHello(R"({"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20,)"
                           R"("levels":6,"level":0,"difficulties":5,"source":"random","difficulty":2,"maze_seed":9})",
                           h)
            .empty());
  CHECK(h.difficulties == 5 && h.levels == 6 && h.level == 0);
  std::vector<float> obs;
  proto::LevelInfo li;
  CHECK(proto::decodeReset(R"x({"obs":[1],"level":0,"name":"Random maze #42 (Hard)","route_length":47.5,"maze_seed":42,"difficulty":4})x",
                           obs, &li)
            .empty());
  CHECK(li.level == 0 && li.mazeSeed == 42 && li.difficulty == 4 && li.routeLength == 47.5);
  StepResult s;
  CHECK(proto::decodeStep(R"({"obs":[0],"reward":1,"done":false,"truncated":false,"event":"none","progress":0.25})", s)
            .empty() &&
        s.progress == 0.25f);
  CHECK(proto::decodeStep(R"({"obs":[0],"reward":1,"done":false,"truncated":false,"event":"none"})", s).empty() &&
        s.progress == -1.0f);  // older server: no progress
  CHECK(proto::decodeSetMaze(R"x({"ok":true,"difficulty":3,"maze_seed":12,"name":"Random maze #12 (Narrow)"})x", li)
            .empty() &&
        li.difficulty == 3 && li.mazeSeed == 12);
  proto::Request r;
  CHECK(proto::decodeRequest(R"({"cmd":"reset","seed":1,"maze":{"seed":8,"difficulty":2}})", r).empty() &&
        r.maze.seed == 8 && r.maze.difficulty == 2);
  CHECK(!proto::decodeRequest(R"({"cmd":"reset","maze":{"seed":8}})", r).empty());
  CHECK(proto::decodeRequest(R"({"cmd":"set_maze","difficulty":2})", r).empty() && r.maze.difficulty == 2 &&
        r.maze.seed == -1);
}

static void testRemoteMazes() {
  auto server = mazeServer();
  RemoteEnvironment env("127.0.0.1", server->port());
  CHECK(env.mazeDifficulties() == 3);
  env.useMaze(4, 2);
  env.reset(1);
  CHECK(env.currentMazeSeed() == 4 && env.currentDifficulty() == 2);
  CHECK(env.routeLength() > 10.0 && env.routeLength() < 14.0);  // goal 8 + 4 + 1 = 13, start 1.25
  StepResult s = env.step({1.0f, 0.0f});
  CHECK(s.progress > 0.0f && s.progress < 0.1f);
  CHECK(contains(errorOf([&] { env.useMaze(1, 4); }), "does not exist"));
  env.useMaze(0, 0);  // back to the selection (hand-made level 1 on the mock)
  env.reset(1);
  CHECK(env.currentDifficulty() == 0 && env.currentLevel() == 1);

  MockServer old;  // no generator
  RemoteEnvironment oldEnv("127.0.0.1", old.port());
  CHECK(oldEnv.mazeDifficulties() == 0);
  CHECK(contains(errorOf([&] { oldEnv.useMaze(1, 1); }), "no maze generator"));
}

struct ForwardHalf : IAgent {
  std::vector<float> act(const std::vector<float>&, bool) override { return {0.5f, 0.0f}; }
};

static void testScoreAndJobs() {
  EpisodeResult goal;
  goal.event = "goal";
  goal.progress = 1.0f;
  goal.steps = 300;
  CHECK_NEAR(episodeScore(goal), 1.0 + 1.0 + 0.25, 1e-9);
  EpisodeResult crash;
  crash.event = "wall_hit";
  crash.progress = 0.4f;
  CHECK_NEAR(episodeScore(crash), 0.4, 1e-6);
  EpisodeResult old;
  old.totalReward = 7.5f;  // no progress reported: plain return
  CHECK(episodeScore(old) == 7.5);

  // The same jobs on 1 or 3 servers give identical results.
  auto a = mazeServer(), b = mazeServer(), c = mazeServer();
  RemoteEnvironment ea("127.0.0.1", a->port()), eb("127.0.0.1", b->port()), ec("127.0.0.1", c->port());
  Mlp net({3, 4, 2});
  net.initRandom(3);
  std::vector<EpisodeJob> jobs;
  for (int k = 0; k < 9; ++k) {
    EpisodeJob j;
    j.mazeSeed = 100 + k;
    j.difficulty = 1 + k % 3;
    j.seed = static_cast<unsigned>(k);
    j.env = k;
    jobs.push_back(j);
  }
  EpisodeJob lvl;
  lvl.level = 2;
  lvl.env = 1;
  jobs.push_back(lvl);
  std::vector<EpisodeResult> one = runJobs({&ea}, {&net}, jobs);
  std::vector<EpisodeResult> three = runJobs({&ea, &eb, &ec}, {&net}, jobs);
  bool same = one.size() == three.size();
  for (size_t i = 0; same && i < one.size(); ++i)
    same = one[i].event == three[i].event && one[i].steps == three[i].steps &&
           one[i].totalReward == three[i].totalReward && one[i].progress == three[i].progress;
  CHECK(same);
  CHECK(one.size() == 10 && one[9].event != "none");
}

static void testExamAndTrainer() {
  std::vector<std::unique_ptr<MockServer>> servers;
  std::vector<std::unique_ptr<RemoteEnvironment>> remotes;
  std::vector<IEnvironment*> envs;
  for (int i = 0; i < 3; ++i) {
    servers.push_back(mazeServer());
    remotes.push_back(std::make_unique<RemoteEnvironment>("127.0.0.1", servers.back()->port()));
    envs.push_back(remotes.back().get());
  }
  Mlp standStill({3, 2, 2});  // all weights 0: outputs 0, never moves -> every episode times out
  for (float& w : standStill.params()) w = 0.0f;
  ExamConfig ec;
  ec.mazesPerDifficulty = 4;
  ec.levelEpisodes = 2;
  ExamResult ex = runExam(envs, standStill, ec);
  CHECK(ex.perDifficulty.size() == 3 && ex.perLevel.size() == 2);
  CHECK(ex.mazes.episodes == 12 && ex.levels.episodes == 4 && ex.all.episodes == 16);
  CHECK(ex.all.goals == 0 && ex.all.timeouts == 16);
  std::printf("%s", ex.table().c_str());
  CHECK(contains(ex.table(), "difficulty 3") && contains(ex.table(), "hand-made level 2") && contains(ex.table(), "EXAM"));

  GeneralConfig cfg;
  cfg.maxGenerations = 30;
  cfg.mazesPerGeneration = 6;
  cfg.checkEvery = 2;
  cfg.checkMazes = 6;
  cfg.examEvery = 10;
  cfg.exam = ec;
  cfg.hidden = {8};
  cfg.modelPath = "general_model.tmp";
  cfg.logPath = "general_log.tmp";
  cfg.verbose = false;
  GeneralTrainer trainer(envs, cfg);
  Mlp best = trainer.train();
  std::printf("general trainer on fake mazes: %d generations, difficulty %d, best exam %.0f%%\n",
              trainer.generationsRun(), trainer.difficulty(), 100.0 * trainer.bestExamSuccess());
  CHECK(trainer.difficulty() == 3);            // moved up through every difficulty
  CHECK(trainer.bestExamSuccess() >= 0.95);    // and passed the exam
  CHECK(trainer.generationsRun() < 30);        // ... which stopped training early
  Mlp loaded;
  std::string err;
  CHECK(Mlp::load(cfg.modelPath, loaded, err) && loaded.params() == best.params());
  std::ifstream log(cfg.logPath);
  std::string header;
  std::getline(log, header);
  CHECK(header ==
        "generation,difficulty,best_fitness,train_success,check_success,exam_success,exam_mazes,exam_levels,"
        "sigma,env_steps,seconds,test_success,test_mazes,test_levels,test_static");
  log.close();

  // Deterministic: the same training on ONE server gives the same network.
  cfg.maxGenerations = 6;
  GeneralTrainer t3(envs, cfg);
  Mlp m3 = t3.train();
  GeneralTrainer t1({envs[0]}, cfg);
  Mlp m1 = t1.train();
  CHECK(m1.params() == m3.params());
  std::remove(cfg.modelPath.c_str());
  std::remove(cfg.logPath.c_str());

  // The independent test never influences training: same run with and without it = same network.
  cfg.maxGenerations = 12;
  cfg.examEvery = 4;
  cfg.targetSuccess = 2.0f;  // never stop early
  GeneralTrainer noTest(envs, cfg);
  Mlp a = noTest.train();
  GeneralConfig withTest = cfg;
  withTest.test.mazesPerDifficulty = 3;
  withTest.test.levelEpisodes = 2;
  withTest.checkpointDir = "checkpoints_tmp";
  GeneralTrainer tested(envs, withTest);
  Mlp b = tested.train();
  CHECK(a.params() == b.params());
  std::ifstream logT(withTest.logPath);
  std::string row;
  int testRows = 0;
  std::getline(logT, row);
  while (std::getline(logT, row))
    if (row.size() > 3 && row.substr(row.size() - 3) != ",,,") ++testRows;
  CHECK(testRows >= 3);  // test columns filled in at every exam (4, 8, 12, + any after passing the top check)
  Mlp ck;
  std::string err2;
  CHECK(Mlp::load("checkpoints_tmp/gen_00004.txt", ck, err2) && Mlp::load("checkpoints_tmp/gen_00012.txt", ck, err2));
  std::error_code fsErr;
  std::filesystem::remove_all("checkpoints_tmp", fsErr);

  // The OpenAI-style update learns the fake mazes too (every copy's score moves the network).
  GeneralConfig nes = cfg;
  nes.update = "nes";
  nes.antithetic = true;
  nes.lambda = 16;
  nes.sigma = 0.05f;
  nes.learningRate = 0.02f;
  nes.maxGenerations = 60;
  nes.targetSuccess = 0.95f;
  nes.examEvery = 10;
  GeneralTrainer tn(envs, nes);
  tn.train();
  std::printf("nes on fake mazes: %d generations, difficulty %d, best exam %.0f%%\n", tn.generationsRun(),
              tn.difficulty(), 100.0 * tn.bestExamSuccess());
  CHECK(tn.difficulty() == 3 && tn.bestExamSuccess() >= 0.95);

  // Mirrored noise pairs and plain-maze mixing are deterministic too.
  GeneralConfig anti = cfg;
  anti.antithetic = true;
  anti.mixStatic = 2;
  GeneralTrainer t1a(envs, anti), t1b({envs[0]}, anti);
  CHECK(t1a.train().params() == t1b.train().params());
  std::remove(cfg.modelPath.c_str());
  std::remove(cfg.logPath.c_str());
}

static void testMovingWallsProtocol() {
  CHECK(proto::encodeHello() == R"({"cmd":"hello"})");
  CHECK(proto::encodeHello(2) == R"({"cmd":"hello","obs_version":2})");
  CHECK(proto::encodeSetLevel(3, "moving") == R"({"cmd":"set_level","level":3,"set":"moving"})");
  CHECK(proto::encodeReset(1, {7, 2, "moving"}) ==
        R"({"cmd":"reset","seed":1,"maze":{"seed":7,"difficulty":2,"family":"moving"}})");
  proto::HelloInfo h;
  CHECK(proto::decodeHello(R"({"ok":true,"protocol":1,"obs_size":18,"action_size":2,"control_hz":20,"obs_version":2,)"
                           R"("difficulties":5,"moving_difficulties":3,"moving_levels":4})",
                           h)
            .empty());
  CHECK(h.obsSize == 18 && h.obsVersion == 2 && h.movingDifficulties == 3 && h.movingLevels == 4);
  std::vector<float> obs;
  proto::LevelInfo li;
  CHECK(proto::decodeReset(R"({"obs":[0],"level":0,"family":"moving","moving_walls":5,"maze_seed":3,"difficulty":2})",
                           obs, &li)
            .empty());
  CHECK(li.family == "moving" && li.movingWalls == 5 && li.difficulty == 2);
  proto::Request r;
  CHECK(proto::decodeRequest(R"({"cmd":"reset","maze":{"seed":1,"difficulty":2,"family":"moving"}})", r).empty() &&
        r.maze.family == "moving");

  // Widening a model from 11 to 18 inputs keeps its outputs bit-identical.
  Mlp small({11, 16, 16, 2});
  small.initRandom(5);
  Mlp wide = small.withMoreInputs(18);
  CHECK(wide.inputSize() == 18 && wide.params().size() == small.params().size() + 7 * 16);
  std::vector<float> in11(11), in18(18);
  for (int i = 0; i < 18; ++i) {
    float v = 0.1f * static_cast<float>(i) - 0.7f;
    in18[static_cast<size_t>(i)] = v;
    if (i < 11) in11[static_cast<size_t>(i)] = v;
  }
  CHECK(small.forward(in11) == wide.forward(in18));
  CHECK(!errorOf([&] { small.withMoreInputs(5); }).empty());

  // Adding a strafe output: the old outputs stay bit-identical, the new one is exactly 0.
  Mlp three = wide.withMoreOutputs(3);
  CHECK(three.outputSize() == 3 && three.inputSize() == 18 && three.params().size() == wide.params().size() + 16 + 1);
  std::vector<float> a2 = wide.forward(in18), a3 = three.forward(in18);
  CHECK(a3.size() == 3 && a3[0] == a2[0] && a3[1] == a2[1] && a3[2] == 0.0f);
  CHECK(!errorOf([&] { three.withMoreOutputs(2); }).empty());

  // Wider hidden layers (16,16 -> 32,32): the outputs stay the same, the new neurons are live.
  Mlp big = three.withMoreInputs(112).withWiderHidden({32, 32}, 9);
  CHECK(big.layerSizes() == std::vector<int>({112, 32, 32, 3}));
  std::vector<float> in112(112, 0.0f);
  for (size_t i = 0; i < in18.size(); ++i) in112[i] = in18[i];
  for (size_t i = 18; i < 112; ++i) in112[i] = 0.3f;
  std::vector<float> b3 = big.forward(in112);
  CHECK(b3.size() == 3 && std::fabs(b3[0] - a3[0]) < 1e-6f && std::fabs(b3[1] - a3[1]) < 1e-6f && b3[2] == 0.0f);
  CHECK(!errorOf([&] { big.withWiderHidden({16, 16}, 1); }).empty());
}

int main() {
  testMovingWallsProtocol();
  testProtocol();
  testRemoteMazes();
  testScoreAndJobs();
  testExamAndTrainer();
  TEST_MAIN_END();
}
