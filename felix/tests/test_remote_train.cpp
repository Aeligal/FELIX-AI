// End-to-end without Godot: a mock server (1D corridor) in a background
// thread, RemoteEnvironment talking to it over real TCP, error handling,
// and a short ES training run that must solve the corridor.
#include <atomic>
#include <fstream>
#include <stdexcept>
#include <string>
#include <thread>

#include "agents.h"
#include "episode.h"
#include "es_trainer.h"
#include "mock_env.h"
#include "mock_fixture.h"
#include "remote_env.h"
#include "test_util.h"

using namespace rl;

// Always drives forward.
struct ForwardAgent : IAgent {
  std::vector<float> act(const std::vector<float>&, bool) override { return {1.0f, 0.0f}; }
};

static void testRemoteEnvironment() {
  MockServer server;
  RemoteEnvironment env("127.0.0.1", server.port());
  CHECK(env.obsSize() == 3);  // read from hello, not assumed to be 11
  CHECK(env.actionSize() == 2);
  std::vector<float> obs = env.reset(0);
  CHECK(obs.size() == 3);

  ForwardAgent fwd;
  EpisodeResult r = runEpisode(env, fwd, 5);
  CHECK(r.event == "goal" && r.success());
  CHECK(r.totalReward > 10.0f);

  // Step after done -> server error, and the connection stays usable.
  std::string e = errorOf([&] { env.step({1.0f, 0.0f}); });
  CHECK(contains(e, "no active episode"));
  CHECK(env.reset(1).size() == 3);
  e = errorOf([&] { env.step({1.0f}); });  // wrong action size is caught locally
  CHECK(contains(e, "expected 2"));
  env.ping();
  env.close();

  // A second client after the first one left is served too.
  RemoteEnvironment again("127.0.0.1", server.port());
  CHECK(again.reset(2).size() == 3);
}

static void testErrors() {
  // Connection refused: grab a free port, then close it so nobody listens.
  int deadPort = 0;
  {
    net::Listener l;
    std::string err;
    CHECK(l.listenOn("127.0.0.1", 0, err));
    deadPort = l.port();
  }
  // 6 s: Windows retries a refused connection for about 2 s before it reports it (2 s timed out there).
  std::string e = errorOf([&] { RemoteEnvironment env("127.0.0.1", deadPort, 6000); });
  std::printf("refused -> %s\n", e.c_str());
  CHECK(contains(e, "refused"));

  e = errorOf([&] { RemoteEnvironment env("no-such-host.invalid", 9090, 2000); });
  std::printf("bad host -> %s\n", e.c_str());
  CHECK(contains(e, "resolve"));

  {  // Server hangs up right after the handshake.
    MockServer server(MockMode::DropAfterHello);
    RemoteEnvironment env("127.0.0.1", server.port());
    e = errorOf([&] { env.reset(0); });
    std::printf("dropped -> %s\n", e.c_str());
    CHECK(contains(e, "closed") || contains(e, "lost"));
  }
  {  // Server answers with garbage.
    MockServer server(MockMode::GarbageAfterHello);
    RemoteEnvironment env("127.0.0.1", server.port());
    e = errorOf([&] { env.reset(0); });
    std::printf("garbage -> %s\n", e.c_str());
    CHECK(contains(e, "bad reply"));
  }
  {  // Server accepts the connection but never answers.
    net::Listener silent;
    std::string err;
    CHECK(silent.listenOn("127.0.0.1", 0, err));
    e = errorOf([&] { RemoteEnvironment env("127.0.0.1", silent.port(), 2000, 300); });
    std::printf("silent -> %s\n", e.c_str());
    CHECK(contains(e, "no reply"));
  }
}

static void testTrainerOnCorridor() {
  MockServer server;
  RemoteEnvironment env("127.0.0.1", server.port());

  // Before training: a random agent rarely reaches the end of the corridor.
  RandomAgent random(env.actionSize(), 1);
  EpisodeStats before;
  for (unsigned s = 0; s < 10; ++s) before.add(runEpisode(env, random, s));

  EsConfig cfg;
  cfg.maxGenerations = 5;
  cfg.targetSuccess = 2.0f;  // unreachable: always run all 5 generations
  cfg.evalEvery = 5;
  cfg.saveEvery = 5;
  cfg.modelPath = "corridor_model.tmp";
  cfg.logPath = "corridor_log.tmp";
  cfg.verbose = false;
  EsTrainer trainer(env, cfg);
  Mlp best = trainer.train();
  std::printf("corridor: random success %.0f%%, trained success %.0f%% after %d generations\n",
              100 * before.successRate(), 100 * trainer.lastEvalSuccess(), trainer.generationsRun());
  CHECK(trainer.generationsRun() == 5);
  CHECK(trainer.lastEvalSuccess() >= 0.95);
  CHECK(trainer.lastEvalSuccess() > before.successRate());

  // The saved model loads and behaves exactly like the returned one.
  Mlp loaded;
  std::string err;
  CHECK(Mlp::load(cfg.modelPath, loaded, err));
  CHECK(loaded.params() == best.params());

  // The CSV log has a header plus one row per generation.
  std::ifstream log(cfg.logPath);
  std::string line;
  int rows = 0;
  std::getline(log, line);
  CHECK(contains(line, "generation,best_fitness,success_rate"));
  CHECK(line.size() > 6 && line.substr(line.size() - 6) == ",level");  // level is the last column
  while (std::getline(log, line)) ++rows;
  CHECK(rows == trainer.generationsRun());
  log.close();
  std::remove(cfg.modelPath.c_str());
  std::remove(cfg.logPath.c_str());
}

int main() {
  testRemoteEnvironment();
  testErrors();
  testTrainerOnCorridor();
  TEST_MAIN_END();
}
