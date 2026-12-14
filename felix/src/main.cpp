// felix_agent: the F.E.L.I.X. command-line program that connects to the game and plays or trains.
//
//   felix_agent --mode random|scripted|play|train|sweep|fingerprint
//            [--host 127.0.0.1] [--port 9090] [--level N] [--model models/felix_levelNN.txt]
//            [--episodes 20] [--seed 1] [--generations 1000] [--log logs/train.csv] [--bench]
#include <atomic>
#include <chrono>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <set>
#include <stdexcept>
#include <string>

#include "agents.h"
#include "cli.h"
#include "episode.h"
#include "es_trainer.h"
#include "general_trainer.h"
#include "ppo.h"
#include "frc.h"
#include <filesystem>
#include "remote_env.h"
#include "sweep.h"

using namespace rl;
using Clock = std::chrono::steady_clock;

namespace {

std::atomic<bool> g_stop{false};

void onCtrlC(int) {
  if (g_stop) std::_Exit(130);  // second Ctrl+C: quit immediately
  g_stop = true;
}

Mlp loadModel(const std::string& path) {
  Mlp m;
  std::string err;
  if (!Mlp::load(path, m, err)) throw std::runtime_error(err);
  return m;
}

// Times many forward passes of a network of this shape.
void benchForward(const Mlp& net) {
  Rng rng(123);
  std::vector<float> obs(static_cast<size_t>(net.inputSize()));
  for (float& v : obs) v = rng.uniform(-1.0f, 1.0f);
  const int n = 20000;
  float sink = 0.0f;
  auto t0 = Clock::now();
  for (int i = 0; i < n; ++i) {
    obs[static_cast<size_t>(i) % obs.size()] += 1e-6f;  // keep the compiler from skipping work
    sink += net.forward(obs)[0];
  }
  double us = std::chrono::duration<double, std::micro>(Clock::now() - t0).count() / n;
  std::printf("bench: forward pass %.2f us (network %zu weights, %d passes; checksum %.3f)\n", us,
              net.params().size(), n, static_cast<double>(sink));
}

// An agent wrapper that measures how long each env.step() round trip takes.
struct TimedEnv : IEnvironment {
  explicit TimedEnv(IEnvironment& e) : env(e) {}
  IEnvironment& env;
  double totalUs = 0.0, maxUs = 0.0;
  long long steps = 0;
  std::vector<float> reset(unsigned s) override { return env.reset(s); }
  StepResult step(const std::vector<float>& a) override {
    auto t0 = Clock::now();
    StepResult r = env.step(a);
    double us = std::chrono::duration<double, std::micro>(Clock::now() - t0).count();
    totalUs += us;
    if (us > maxUs) maxUs = us;
    ++steps;
    return r;
  }
  int obsSize() const override { return env.obsSize(); }
  int actionSize() const override { return env.actionSize(); }
};

// --difficulty: asks for a generated maze before every reset (maze number =
// episode seed, or always --maze-seed).
struct MazePicker : IEnvironment {
  MazePicker(IEnvironment& e, RemoteEnvironment& r, const Options& o) : env(e), remote(r), opt(o) {}
  IEnvironment& env;
  RemoteEnvironment& remote;
  const Options& opt;
  std::vector<float> reset(unsigned s) override {
    if (opt.difficulty > 0)
      remote.useMaze(opt.mazeSeed >= 0 ? opt.mazeSeed : static_cast<long long>(s), opt.difficulty,
                     opt.moving ? "moving" : "");
    return env.reset(s);
  }
  StepResult step(const std::vector<float>& a) override { return env.step(a); }
  int obsSize() const override { return env.obsSize(); }
  int actionSize() const override { return env.actionSize(); }
};

int runEpisodes(const Options& o, RemoteEnvironment& env, IAgent& agent, const Mlp* netForBench) {
  TimedEnv timedEnv(env);
  MazePicker timed(timedEnv, env, o);
  std::set<int> levelsPlayed, mazeDifficulties;
  EpisodeStats stats = runEpisodes(
      timed, agent, o.episodes, o.seed,
      [&](int i, unsigned seed, const EpisodeResult& r) {
        if (r.levelChanged()) {
          // Not the agent's fault: the same seed runs again on the new level.
          static bool noted = false;
          if (!noted)
            std::printf("Note: the level was changed in Godot. The episode that was cut short is not counted;\n"
                        "      the next episodes run on the newly selected level.\n");
          noted = true;
          return;
        }
        std::string levelText;
        if (env.currentDifficulty() > 0) {
          levelText = std::string(env.movingWalls() > 0 ? "  moving maze #" : "  maze #") + std::to_string(env.currentMazeSeed()) + " (difficulty " +
                      std::to_string(env.currentDifficulty()) + ")";
          mazeDifficulties.insert(env.currentDifficulty());
        } else if (env.currentLevel() > 0) {
          levelsPlayed.insert(env.currentLevel() + (env.movingWalls() > 0 ? 1000 : 0));  // 1000+ = moving level
          levelText = std::string(env.movingWalls() > 0 ? "  moving level " : "  level ") + std::to_string(env.currentLevel());
        }
        std::printf("episode %3d  seed %u  %-8s  steps %3d  return %7.2f%s\n", i + 1, seed, r.event.c_str(), r.steps,
                    static_cast<double>(r.totalReward), levelText.c_str());
        std::fflush(stdout);
      },
      &g_stop);
  std::string levelsText;
  for (int lv : levelsPlayed)
    levelsText += (levelsText.empty() ? (lv >= 1000 ? " | moving level " : " | level ") : ", ") + std::to_string(lv % 1000);
  for (int d : mazeDifficulties)
    levelsText += (levelsText.find("maze") == std::string::npos ? " | random mazes, difficulty " : ", ") + std::to_string(d);
  std::printf("\n== %s: %d episodes | success %.0f%% (%d) | wall hits %d | timeouts %d | mean return %.2f | mean steps %.0f%s\n",
              o.mode.c_str(), stats.episodes, 100.0 * stats.successRate(), stats.goals, stats.wallHits,
              stats.timeouts, stats.meanReward(), stats.meanSteps(), levelsText.c_str());
  if (o.bench) {
    if (timedEnv.steps)
      std::printf("bench: step round trip (network + simulation) mean %.0f us, max %.0f us over %lld steps\n",
                  timedEnv.totalUs / timedEnv.steps, timedEnv.maxUs, timedEnv.steps);
    const int pings = 200;
    auto t0 = Clock::now();
    for (int i = 0; i < pings; ++i) env.ping();
    double us = std::chrono::duration<double, std::micro>(Clock::now() - t0).count() / pings;
    std::printf("bench: hello round trip (network only) mean %.0f us; control step budget at %d Hz is %d us\n", us,
                env.controlHz(), env.controlHz() ? 1000000 / env.controlHz() : 0);
    if (netForBench) {
      benchForward(*netForBench);
    } else {
      Mlp probe({env.obsSize(), 16, 16, env.actionSize()});
      probe.initRandom(1);
      benchForward(probe);
    }
  }
  return 0;
}

// Prints the model's outputs for 8 fixed pseudo-random inputs and a hash of
// their exact bits. Same hash on two machines = identical behaviour.
int fingerprint(const Options& o) {
  Mlp net = loadModel(o.model);
  Rng rng(2024);
  std::uint32_t hash = 2166136261u;  // FNV-1a
  for (int k = 0; k < 8; ++k) {
    std::vector<float> obs(static_cast<size_t>(net.inputSize()));
    for (float& v : obs) v = rng.uniform(-1.0f, 1.0f);
    std::vector<float> out = net.forward(obs);
    std::printf("input %d ->", k);
    for (float v : out) {
      std::uint32_t bits;
      std::memcpy(&bits, &v, sizeof bits);
      for (int b = 0; b < 4; ++b) hash = (hash ^ ((bits >> (8 * b)) & 0xFFu)) * 16777619u;
      std::printf(" %.9g", static_cast<double>(v));
    }
    std::printf("\n");
  }
  std::printf("fingerprint %08x  (%s)\n", hash, o.model.c_str());
  return 0;
}

Mlp loadModelFor(const std::string& path, const RemoteEnvironment& env) {
  Mlp net = loadModel(path);
  if (net.inputSize() != env.obsSize() || net.outputSize() != env.actionSize())
    throw std::runtime_error("model " + path + " has " + std::to_string(net.inputSize()) + " inputs / " +
                             std::to_string(net.outputSize()) + " outputs, but the game uses " +
                             std::to_string(env.obsSize()) + " / " + std::to_string(env.actionSize()));
  std::printf("Loaded model %s (%zu weights)\n", path.c_str(), net.params().size());
  return net;
}

int sweep(const Options& o, RemoteEnvironment& env) {
  if (env.levelCount() <= 0)
    throw std::runtime_error("the server does not report levels (Godot from before the level selector?)");
  if (o.level > 0) std::printf("Note: --level is ignored in sweep mode (it runs every level).\n");
  std::unique_ptr<IAgent> agent;
  std::string who = "scripted agent";
  if (!o.model.empty()) {
    agent = std::make_unique<MlpAgent>(loadModelFor(o.model, env));
    who = o.model;
  } else {
    agent = std::make_unique<ScriptedAgent>();
  }
  std::printf("Sweep: %s, %d episodes on each of %d levels (seeds %u..%u)\n", who.c_str(), o.episodes,
              env.levelCount(), o.seed, o.seed + static_cast<unsigned>(o.episodes) - 1);
  std::vector<SweepRow> rows = runSweep(env, env, *agent, o.episodes, o.seed, &g_stop);
  std::printf("\n== sweep: %s ==\n%s", who.c_str(), formatSweepTable(rows).c_str());
  std::string path = o.log.empty() ? "logs/sweep.csv" : o.log, err;
  if (!writeSweepCsv(path, rows, err)) throw std::runtime_error(err);
  std::printf("Wrote %s. Godot stays on level %d.\n", path.c_str(), env.currentLevel());
  return 0;
}

// Extra hello fields from validated options only (--gps-plain, --gps-moving, --goal).
std::string helloExtra(const Options& o) {
  std::string f;
  if (!o.gpsPlain.empty()) f += std::string(",\"gps_plain\":") + (o.gpsPlain == "on" ? "true" : "false");
  if (!o.gpsMoving.empty()) f += std::string(",\"gps_moving\":") + (o.gpsMoving == "on" ? "true" : "false");
  if (o.goal == "center" || o.goal == "touch") f += ",\"goal\":\"" + o.goal + "\"";
  if (o.actions == 3) f += ",\"action_size\":3";
  if (!o.planner.empty()) f += ",\"planner\":\"" + o.planner + "\"";
  return f;
}

// Connects to --servers simulators on consecutive ports (the first one is `first`).
std::vector<std::unique_ptr<RemoteEnvironment>> connectMore(const Options& o) {
  std::vector<std::unique_ptr<RemoteEnvironment>> more;
  for (int i = 1; i < o.servers; ++i)
    more.push_back(std::make_unique<RemoteEnvironment>(o.host, o.port + i, 5000, 120000, o.obs, o.guide, o.timeLimit, helloExtra(o)));
  if (o.servers > 1) std::printf("Connected to %d simulators (ports %d-%d)\n", o.servers, o.port, o.port + o.servers - 1);
  return more;
}

int trainGeneral(const Options& o, RemoteEnvironment& env) {
  std::vector<std::unique_ptr<RemoteEnvironment>> more = connectMore(o);
  std::vector<IEnvironment*> envs = {&env};
  for (auto& e : more) envs.push_back(e.get());
  GeneralConfig cfg;
  cfg.seed = o.seed;
  if (o.generations > 0) cfg.maxGenerations = o.generations;
  cfg.maxSeconds = o.minutes * 60.0;
  cfg.hidden = o.hidden;
  cfg.modelPath = o.model;
  cfg.logPath = o.log.empty() ? "logs/train_general.csv" : o.log;
  if (o.difficulty > 0) cfg.startDifficulty = o.difficulty;
  if (o.moving) cfg.family = "moving";
  cfg.initModel = o.init;
  if (o.target > 0) cfg.targetSuccess = static_cast<float>(o.target);
  if (o.examMazes > 0) cfg.exam.mazesPerDifficulty = o.examMazes;
  if (o.mazesPerGen > 0) cfg.mazesPerGeneration = o.mazesPerGen;
  if (o.sigma > 0) cfg.sigma = static_cast<float>(o.sigma);
  if (o.speedBonus >= 0) cfg.speedBonus = o.speedBonus;
  if (o.promoteAt > 0) cfg.promoteAt = static_cast<float>(o.promoteAt);
  cfg.mixStatic = o.mixStatic;
  cfg.antithetic = o.antithetic;
  if (!o.update.empty()) cfg.update = o.update;
  if (o.lr > 0) cfg.learningRate = static_cast<float>(o.lr);
  if (o.lambda > 0) cfg.lambda = o.lambda;
  cfg.checkpointDir = o.checkpoints;
  if (o.testMazes > 0) {
    cfg.test.mazesPerDifficulty = o.testMazes;
    cfg.test.levelEpisodes = o.testLevels;
    cfg.test.staticMazes = o.moving ? o.testStatic : 0;
    cfg.test.family = cfg.test.levelSet = o.moving ? "moving" : "";
    cfg.test.seedBase = kTestSeedBase;
    cfg.exam.levelEpisodes = 0;  // the hand-made levels belong to the independent test now
  }
  std::printf("Training one model on new random mazes every generation. Model: %s, log: %s\n",
              cfg.modelPath.c_str(), cfg.logPath.c_str());
  GeneralTrainer trainer(envs, cfg);
  Mlp best = trainer.train(&g_stop);
  if (g_stop) std::printf("Stopped by Ctrl+C after %d generations.\n", trainer.generationsRun());
  std::printf("Best exam score: %.1f%% (difficulty reached: %d)\n", 100.0 * std::max(0.0, trainer.bestExamSuccess()),
              trainer.difficulty());
  if (o.bench) benchForward(best);
  return 0;
}

int exam(const Options& o, RemoteEnvironment& env) {
  if (env.mazeDifficulties() <= 0)
    throw std::runtime_error("the simulator has no maze generator (start the new F.E.L.I.X. Simulator)");
  Mlp net = loadModelFor(o.model, env);
  std::vector<std::unique_ptr<RemoteEnvironment>> more = connectMore(o);
  std::vector<IEnvironment*> envs = {&env};
  for (auto& e : more) envs.push_back(e.get());
  ExamConfig cfg;
  if (o.moving) cfg.family = cfg.levelSet = "moving";
  if (o.examMazes > 0) cfg.mazesPerDifficulty = o.examMazes;
  std::printf("Exam: %d new mazes per difficulty + %d episodes on each hand-made level (none used in training)\n",
              cfg.mazesPerDifficulty, cfg.levelEpisodes);
  ExamResult r = runExam(envs, net, cfg);
  std::printf("\n== exam: %s ==\n%s", o.model.c_str(), r.table().c_str());
  return 0;
}

// THE independent test (the same one the trainers log): moving mazes of every
// difficulty (40 each), every moving level (10 each) and 30 plain Expert mazes,
// seeds 1 800 000 000+. --test-round K > 0 uses another fresh set of the same
// size (to check that a difference is not luck).
ExamConfig independentTest(int round) {
  ExamConfig t{40, 10, "moving", "moving", kTestSeedBase, 30};
  t.seedBase += static_cast<long long>(round) * 10000000LL;
  t.episodeSeedOffset = static_cast<unsigned>(round) * 1000u;
  return t;
}

int test(const Options& o, RemoteEnvironment& env) {
  Mlp net = loadModelFor(o.model, env);
  std::vector<std::unique_ptr<RemoteEnvironment>> more = connectMore(o);
  std::vector<IEnvironment*> envs = {&env};
  for (auto& e : more) envs.push_back(e.get());
  ExamResult r = runExam(envs, net, independentTest(o.testRound));
  std::printf("\n== independent test (round %d): %s ==\n%s", o.testRound, o.model.c_str(), r.table().c_str());
  std::printf("RESULT round %d: overall %.1f%% (%d/%d), random moving %.1f%%, moving levels %.1f%%, plain Expert %.1f%%, "
              "wall hits %d, timeouts %d\n",
              o.testRound, 100.0 * r.all.successRate(), r.all.goals, r.all.episodes, 100.0 * r.mazes.successRate(),
              100.0 * r.levels.successRate(), 100.0 * r.staticMazes.successRate(), r.all.wallHits + r.staticMazes.wallHits,
              r.all.timeouts + r.staticMazes.timeouts);
  return 0;
}

int trainPpo(const Options& o, RemoteEnvironment& env) {
  std::vector<std::unique_ptr<RemoteEnvironment>> more = connectMore(o);
  std::vector<IEnvironment*> envs = {&env};
  for (auto& e : more) envs.push_back(e.get());
  PpoConfig cfg;
  cfg.seed = o.seed;
  if (o.generations > 0) cfg.maxIterations = o.generations;
  cfg.maxSeconds = o.minutes * 60.0;
  cfg.initModel = o.init;
  cfg.policyHidden = o.hidden;
  if (o.symmetric) {
    const proto::HelloInfo& h = env.hello();
    if (h.mirrorPerm.empty()) throw std::runtime_error("--symmetric: the simulator does not report its mirror (older simulator?)");
    cfg.mirrorPerm = h.mirrorPerm;
    cfg.mirrorSign = h.mirrorSign;
    cfg.mirrorActionSign = h.mirrorActionSign;
  }
  cfg.modelPath = o.model;
  if (!o.checkpoints.empty()) cfg.stateDir = o.checkpoints;
  cfg.resume = o.resume;
  cfg.logPath = o.log.empty() ? "logs/ppo.csv" : o.log;
  if (o.stepsPerEnv > 0) cfg.stepsPerEnv = o.stepsPerEnv;
  if (o.lr > 0) cfg.policyLr = static_cast<float>(o.lr);
  cfg.retryLimit = o.retry;
  cfg.nearGoalShare = static_cast<float>(o.nearGoal);
  cfg.dodgeShare = static_cast<float>(o.dodge);
  if (o.report >= 0) cfg.reportSeconds = o.report;
  cfg.timeoutPenalty = static_cast<float>(o.timeoutPenalty);
  if (o.staticShare >= 0) cfg.staticShare = static_cast<float>(o.staticShare);
  if (o.testMazes > 0) {
    cfg.test = independentTest(0);
    cfg.test.mazesPerDifficulty = o.testMazes;
    cfg.test.levelEpisodes = o.testLevels;
    cfg.test.staticMazes = o.testStatic;
  }
  std::printf("PPO training. Best validated model: %s, state: %s, log: %s\n", cfg.modelPath.c_str(),
              cfg.stateDir.c_str(), cfg.logPath.c_str());
  PpoTrainer trainer(envs, cfg);
  const PpoState& st = trainer.train(&g_stop);
  if (g_stop) std::printf("Stopped by Ctrl+C (state saved; continue with --resume).\n");
  std::printf("PPO: %d iterations, %lld steps, %.0f s. Best validation %.1f%% at iteration %d -> %s\n", st.iteration,
              st.envSteps, st.seconds, 100.0 * st.bestValidation, st.bestIteration, cfg.modelPath.c_str());
  return 0;
}

int runFrc(const Options& o) {
  FrcConfig cfg;
  cfg.host = o.host;
  cfg.port = o.port;
  cfg.servers = o.servers;
  if (o.hidden != std::vector<int>{16, 16}) {  // default for frc: 32,32
    cfg.hidden = o.hidden;
    cfg.hiddenGiven = true;
  }
  if (o.sigma > 0) cfg.sigma = static_cast<float>(o.sigma);
  cfg.evalEvery = o.evalEvery;
  cfg.maxSeconds = o.minutes * 60.0;
  if (o.generations > 0) cfg.maxGenerations = o.generations;
  cfg.seed = o.seed;
  cfg.initModel = o.init;
  if (!o.model.empty()) {
    cfg.championPath = o.model;
    std::filesystem::path dir = std::filesystem::path(o.model).parent_path();
    cfg.bestPath = (dir / "frc_best.txt").string();
  }
  if (!o.checkpoints.empty()) cfg.stateDir = o.checkpoints;
  if (!o.log.empty()) cfg.logPath = o.log;
  cfg.resume = o.resume;
  cfg.opponentModel = o.opponent;
  cfg.freezeAt = o.freezeAt;
  if (o.stepSize > 0) cfg.stepSize = static_cast<float>(o.stepSize);
  cfg.matchesPerGen = o.matches;
  cfg.pairedUpdate = o.pairedUpdate;
  cfg.evalMatchesPerSide = o.evalMatches;
  if (o.report > 0) cfg.reportSeconds = o.report;
  return trainFrc(cfg, &g_stop);
}

int run(Options o) {
  if (o.mode == "frc") return runFrc(o);
  if (o.model.empty() && o.mode == "ppo") o.model = "models/felix_ppo.txt";
  // Driving / testing without --model: the current presentation model (one model for every maze).
  if (o.model.empty() && (o.mode == "play" || o.mode == "test" || o.mode == "exam"))
    o.model = kCurrentModelPath;
  if (o.mode == "ppo" || o.mode == "train") {
    // Never let training overwrite the presentation models or their protected backup.
    std::string m = o.model;
    if (m.find("baseline_presentation") != std::string::npos || (m.size() >= 16 && m.compare(m.size() - 16, 16, "felix_moving.txt") == 0))
      throw std::invalid_argument("refusing to train into " + m + " (protected baseline); use another --model");
  }
  if (o.model.empty()) o.model = (o.mode == "train" && o.level > 0) ? defaultModelPath(o.level) : kGeneralModelPath;
  if (o.mode == "fingerprint") return fingerprint(o);

  std::printf("Connecting to %s:%d ...\n", o.host.c_str(), o.port);
  // Observation version: --obs, else what the model needs (11 or 18 inputs), else 18 for moving training.
  if (o.actions == 0 && (o.mode == "play" || o.mode == "exam" || o.mode == "sweep" || o.mode == "test")) {
    Mlp probe;  // a model with 3 outputs strafes: ask the simulator for [forward, turn, strafe]
    std::string err;
    if (Mlp::load(o.model, probe, err)) o.actions = probe.outputSize() == 3 ? 3 : 2;
  }
  if (o.actions == 0 && (o.mode == "ppo" || o.mode == "train") && !o.init.empty()) {
    Mlp probe;  // training from --init: keep that model's actions
    std::string err;
    if (Mlp::load(o.init, probe, err)) o.actions = probe.outputSize() == 3 ? 3 : 2;
  }
  if (o.obs == 0) {
    Mlp probe;
    std::string err;
    if ((o.mode == "play" || o.mode == "exam" || o.mode == "sweep" || o.mode == "test") && Mlp::load(o.model, probe, err) &&
        (probe.inputSize() == 11 || probe.inputSize() == 18 || probe.inputSize() == 23 || probe.inputSize() == 58 ||
         probe.inputSize() == 112))
      o.obs = probe.inputSize() == 112 ? 5 : probe.inputSize() == 58 ? 4 : probe.inputSize() == 23 ? 3
            : probe.inputSize() == 18 ? 2 : 1;
    else if (o.mode == "train" && o.moving)
      o.obs = 2;
    else if (o.mode == "ppo") {
      // PPO: what the --init model needs (58 inputs = version 4, 112 = version 5), else the 23 values (version 3).
      Mlp init;
      std::string err;
      bool ok = !o.init.empty() && Mlp::load(o.init, init, err);
      o.obs = ok && init.inputSize() == 112 ? 5 : ok && init.inputSize() == 58 ? 4 : 3;
    }
  }
  RemoteEnvironment env(o.host, o.port, 5000, 120000, o.obs, o.guide, o.timeLimit, helloExtra(o));
  if (o.actions == 3 && env.actionSize() != 3)
    throw std::runtime_error("the simulator does not support strafing (--actions 3); an older simulator?");
  std::printf("Connected: obs size %d, action size %d, %d Hz", env.obsSize(), env.actionSize(), env.controlHz());
  if (env.mazeDifficulties() > 0) std::printf(", maze generator (difficulties 1-%d)", env.mazeDifficulties());
  if (env.mazeDifficulties("moving") > 0)
    std::printf(", moving-wall mazes (1-%d) and %d moving levels", env.mazeDifficulties("moving"), env.levelCountIn("moving"));
  if (env.levelCount() > 0) std::printf(", %d hand-made levels", env.levelCount());
  std::printf("\n");
  std::printf("Route guide: %s (plain mazes: %s, moving walls: %s), time limit: %s, goal: %s\n", env.guide().c_str(),
              env.guideFor(false).c_str(), env.guideFor(true).c_str(), env.timeLimit().c_str(), env.goalRule().c_str());
  if (!o.goal.empty() && env.goalRule() != o.goal)
    throw std::runtime_error("the simulator does not support --goal " + o.goal + " (an older simulator?)");
  if (o.mode == "sweep") return sweep(o, env);
  if (o.mode == "exam") return exam(o, env);
  if (o.mode == "test") return test(o, env);
  if (o.mode == "ppo") return trainPpo(o, env);
  if (o.difficulty > 0 && o.level > 0) throw std::invalid_argument("use --difficulty or --level, not both");
  if (env.obsVersion() == 2) std::printf("Observation: 18 values (version 2: with ray rates)\n");
  if (env.obsVersion() == 3) std::printf("Observation: 23 values (version 3: ray rates + nearest moving wall)\n");
  if (env.obsVersion() == 4) std::printf("Observation: 58 values (version 4: + rear rays + memory of 1 s / 3 s ago)\n");
  if (env.obsVersion() == 5) std::printf("Observation: 112 values (version 5: + sensor history 0.5-2 s + predictive working memory)\n");
  if (o.movingLevel > 0) {
    if (o.difficulty > 0 || o.level > 0) throw std::invalid_argument("use only one of --difficulty, --level, --moving-level");
    env.setLevelIn(o.movingLevel, "moving");
    std::printf("Selected moving level %d: %s\n", o.movingLevel, env.levelName().c_str());
  }
  if (o.difficulty > 0 && o.mode != "train") {
    env.useMaze(0, o.difficulty, o.moving ? "moving" : "");  // checks that the difficulty exists
    std::printf("Random %smazes, difficulty %d, %s\n", o.moving ? "moving " : "", o.difficulty,
                o.mazeSeed >= 0 ? ("always maze #" + std::to_string(o.mazeSeed)).c_str()
                                : "a new maze every episode (maze number = episode seed)");
  }
  applyLevelOption(o, env);
  if (o.level > 0) std::printf("Selected level %d: %s\n", env.currentLevel(), env.levelName().c_str());

  if (o.mode == "train") {
    if (o.level <= 0 && env.mazeDifficulties() > 0) return trainGeneral(o, env);
    // A single level (--level N, or an older simulator without the generator).
    EsConfig cfg;
    cfg.seed = o.seed;
    cfg.maxGenerations = o.generations > 0 ? o.generations : 1000;
    cfg.modelPath = o.model;
    cfg.logPath = o.log.empty() ? "logs/train.csv" : o.log;
    std::printf("Training on level %d only. Model: %s\n", env.currentLevel(), cfg.modelPath.c_str());
    EsTrainer trainer(env, cfg);
    Mlp best = trainer.train(&g_stop);
    if (g_stop) std::printf("Stopped by Ctrl+C after %d generations.\n", trainer.generationsRun());
    if (o.bench) benchForward(best);
    return 0;
  }
  if (o.mode == "random") {
    RandomAgent agent(env.actionSize(), o.seed);
    return runEpisodes(o, env, agent, nullptr);
  }
  if (o.mode == "scripted") {
    ScriptedAgent agent;
    return runEpisodes(o, env, agent, nullptr);
  }
  // play
  if (!std::ifstream(o.model))
    throw std::runtime_error("no model file " + o.model + " yet: train one with --mode train, or pass --model PATH");
  Mlp net = loadModelFor(o.model, env);
  MlpAgent agent(net);
  return runEpisodes(o, env, agent, &net);
}

}  // namespace

int main(int argc, char** argv) {
  std::setvbuf(stdout, nullptr, _IOLBF, 0);  // line by line, also into log files (training progress shows live)
  std::signal(SIGINT, onCtrlC);
  Options o;
  try {
    if (!parseArgs(argc, argv, o)) {
      printUsage();
      return 2;
    }
  } catch (const std::exception& e) {
    std::fprintf(stderr, "error: %s\n\n", e.what());
    printUsage();
    return 2;
  }
  try {
    return run(o);
  } catch (const std::exception& e) {
    std::fprintf(stderr, "error: %s\n", e.what());
    return 1;
  }
}
