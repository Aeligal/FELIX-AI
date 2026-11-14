// PPO without Godot: backpropagation (checked against finite differences),
// the policy is exactly the deployable felix-mlp model, the training state
// saves/loads/resumes, the update moves the policy the right way, old
// snapshots are cleaned up without touching anything else, and PPO actually
// learns the mock corridor from random weights (mock servers, fake mazes).
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include "mock_fixture.h"
#include "ppo.h"
#include "remote_env.h"
#include "rng.h"
#include "test_util.h"

using namespace rl;
namespace fs = std::filesystem;

static void testGradients() {
  for (bool linear : {false, true}) {
    DenseNet net;
    net.init({4, 5, 3, 2}, linear, 3);
    std::vector<float> x = {0.3f, -0.7f, 0.5f, 0.1f}, c = {0.8f, -1.3f};  // loss = sum c_i * out_i
    std::vector<std::vector<float>> acts;
    net.forward(x, &acts);
    std::vector<float> grad;
    net.backward(acts, c, grad);
    int bad = 0;
    for (size_t p = 0; p < net.params.size(); ++p) {
      const float h = 1e-2f, keep = net.params[p];
      net.params[p] = keep + h;
      std::vector<float> a = net.forward(x);
      net.params[p] = keep - h;
      std::vector<float> b = net.forward(x);
      net.params[p] = keep;
      double num = (c[0] * (a[0] - b[0]) + c[1] * (a[1] - b[1])) / (2.0 * h);
      if (std::fabs(num - grad[p]) > 2e-3 + 2e-2 * std::fabs(num)) ++bad;
    }
    CHECK(bad == 0);
  }
}

static void testPolicyIsTheModel() {
  DenseNet pol;
  pol.init({23, 16, 16, 2}, false, 5);
  Mlp m(pol.sizes);
  m.params() = pol.params;
  Rng rng(9);
  bool same = true;
  for (int k = 0; k < 20; ++k) {
    std::vector<float> x(23);
    for (float& v : x) v = rng.uniform(-1, 1);
    same = same && pol.forward(x) == m.forward(x);  // bit-identical
  }
  CHECK(same);
}

static void testStateFile(const fs::path& dir) {
  PpoState s;
  s.policy.init({3, 16, 16, 2}, false, 1);
  s.value.init({3, 8, 1}, true, 2);
  s.logStd = {-1.2f, -0.7f};
  s.iteration = 12;
  s.envSteps = 98765;
  s.bestValidation = 0.625;
  s.bestIteration = 10;
  s.episodesStarted = {4, 7};
  s.policyOpt.step(s.policy.params, std::vector<float>(s.policy.params.size(), 0.1f));
  s.valueOpt.step(s.value.params, std::vector<float>(s.value.params.size(), -0.2f));
  std::string err, path = (dir / "state.txt").string();
  CHECK(s.save(path, err));
  CHECK(!fs::exists(path + ".tmp"));
  PpoState r;
  CHECK(r.load(path, err));
  CHECK(r.iteration == 12 && r.envSteps == 98765 && r.bestIteration == 10 && r.bestValidation == 0.625);
  CHECK(r.policy.params == s.policy.params && r.value.params == s.value.params && r.logStd == s.logStd);
  CHECK(r.policyOpt.m == s.policyOpt.m && r.policyOpt.v == s.policyOpt.v && r.policyOpt.t == 1);
  CHECK(r.valueOpt.m == s.valueOpt.m && r.episodesStarted == s.episodesStarted && r.value.linearOutput);
  // The deployable model round-trips through the normal model file.
  Mlp m = r.policyMlp(), back;
  CHECK(m.save((dir / "m.txt").string(), err) && Mlp::load((dir / "m.txt").string(), back, err));
  CHECK(back.params() == s.policy.params);
  // A damaged file is refused and leaves the state untouched.
  std::ofstream((dir / "bad.txt").string()) << "felix-ppo-state 1\niteration 3\n";
  CHECK(!r.load((dir / "bad.txt").string(), err) && r.iteration == 12);
}

// ---- with mock servers ----

struct Mocks {
  std::vector<std::unique_ptr<MockServer>> servers;
  std::vector<std::unique_ptr<RemoteEnvironment>> conns;
  std::vector<IEnvironment*> envs;
  explicit Mocks(int n) {
    for (int i = 0; i < n; ++i) {
      servers.push_back(std::make_unique<MockServer>(MockMode::Normal, 2, 1));
      servers.back()->levels.difficulties = 3;
      conns.push_back(std::make_unique<RemoteEnvironment>("127.0.0.1", servers.back()->port()));
      envs.push_back(conns.back().get());
    }
  }
};

static PpoConfig mockConfig(const fs::path& dir) {
  PpoConfig c;
  c.family = "";  // the mock has plain fake mazes only
  c.staticShare = 0;
  c.stepsPerEnv = 256;
  c.minibatch = 128;
  c.epochs = 8;
  c.policyLr = 3e-3f;
  c.valueLr = 3e-3f;
  c.targetKl = 0.05f;
  c.criticWarmup = 1;
  c.initStd = 0.5f;
  c.validateEvery = 4;
  c.validation = ExamConfig{10, 0, "", "", kValidationSeedBase, 0};
  c.modelPath = (dir / "best.txt").string();
  c.stateDir = (dir / "state").string();
  c.logPath = (dir / "ppo.csv").string();
  c.keepSnapshots = 2;
  c.snapshotEvery = 2;
  c.verbose = false;
  return c;
}

static void testUpdateDirection(const fs::path& dir) {
  Mocks m(1);
  PpoConfig c = mockConfig(dir / "dir");
  c.criticWarmup = 0;
  // Fake data: higher first action = better. One update must raise the mean of action 0.
  std::vector<float> obs = {0.1f, 0.9f, 1.0f};
  std::vector<PpoTrainer::Sample> data;
  Rng rng(4);
  // The trainer's own state is used by update(); start it via a 0-iteration train.
  c.maxIterations = 0;
  PpoTrainer t0(m.envs, c);
  t0.train();
  float before = t0.state().policy.forward(obs)[0];
  std::vector<float> mean = t0.state().policy.forward(obs);
  for (int k = 0; k < 512; ++k) {
    PpoTrainer::Sample s;
    s.obs = obs;
    s.action = {mean[0] + 0.5f * rng.gaussian(), mean[1] + 0.5f * rng.gaussian()};
    s.logp = gaussianLogp(s.action, mean, t0.state().logStd);
    s.adv = s.action[0] - mean[0];
    s.ret = 0;
    data.push_back(s);
  }
  PpoBatchStats u = t0.update(data, true);
  CHECK(t0.state().policy.forward(obs)[0] > before + 1e-3f);
  CHECK(u.epochsRun >= 1 && u.approxKl >= 0);
}

static void testLearnsAndResumes(const fs::path& dir) {
  Mocks m(2);
  PpoConfig c = mockConfig(dir);
  c.maxIterations = 4;
  fs::create_directories(c.stateDir);
  std::ofstream(c.stateDir + "/keep_me.txt") << "not ours";
  PpoTrainer t(m.envs, c);
  const PpoState& s1 = t.train();
  CHECK(s1.iteration == 4 && fs::exists(c.stateDir + "/state_latest.txt") && fs::exists(c.modelPath));
  // Resume: continues the counters and the log.
  c.maxIterations = 40;
  c.resume = true;
  PpoTrainer t2(m.envs, c);
  PpoState loaded;
  std::string err;
  CHECK(loaded.load(c.stateDir + "/state_latest.txt", err) && loaded.iteration == 4);
  const PpoState& s2 = t2.train();
  CHECK(s2.iteration == 40 && s2.envSteps > loaded.envSteps);
  // Snapshot cleanup: only the newest 2 state_iter files are kept, nothing else is touched.
  int snaps = 0;
  for (const auto& e : fs::directory_iterator(c.stateDir))
    if (e.path().filename().string().rfind("state_iter", 0) == 0) ++snaps;
  CHECK(snaps == 2);
  CHECK(fs::exists(c.stateDir + "/keep_me.txt") && fs::exists(c.stateDir + "/best_state.txt"));
  std::ifstream log(c.logPath);
  int lines = 0;
  for (std::string l; std::getline(log, l);) ++lines;
  CHECK(lines == 1 + 1 + 40);  // header + iteration 0 + 40 iterations (appended across the resume)
  // It learned: from random weights to driving the corridor on held-out mazes.
  std::printf("  mock corridor: best validation %.0f%% at iteration %d; last batch %d/%d goals\n",
              100.0 * s2.bestValidation, s2.bestIteration, t2.lastBatch().goals, t2.lastBatch().episodes);
  CHECK(s2.bestValidation >= 0.9);
  Mlp best;
  CHECK(Mlp::load(c.modelPath, best, err) && best.inputSize() == 3);
  ExamResult r = runExam(m.envs, best, c.validation);
  CHECK(validationScore(r) == s2.bestValidation);  // the saved file is the validated model
}

// Retry until solved: a driver that never moves fails every maze, so each maze is attempted
// exactly retryLimit times before a new one (and logged as given up).
static void testRetryUntilSolved(const fs::path& dir) {
  Mocks m(2);
  PpoConfig c = mockConfig(dir);
  fs::create_directories(dir);
  Mlp still({3, 16, 16, 2});  // all weights 0: mean action 0 (stands still -> timeouts)
  std::string err;
  CHECK(still.save((dir / "still.txt").string(), err));
  c.initModel = (dir / "still.txt").string();
  c.initStd = 0.02f;
  c.retryLimit = 3;
  c.criticWarmup = 100;  // the policy is not changed in this test
  c.maxIterations = 1;
  c.stepsPerEnv = 256;   // 4 whole episodes of 60 steps per simulator (+ one unfinished)
  PpoTrainer t(m.envs, c);
  const PpoState& st = t.train();
  const PpoBatchStats& b = t.lastBatch();
  CHECK(b.episodes == 8 && b.goals == 0 && b.timeouts == 8);
  CHECK(b.mazesSolved == 0 && b.gaveUp == 2);              // maze 1 of each simulator: 3 failed attempts
  CHECK(st.episodesStarted.size() == 2 && st.episodesStarted[0] == 2 && st.episodesStarted[1] == 2);  // then maze 2
}

// Timeout penalty: the same standing-still driver times out every episode; with a penalty of 5
// each episode's return is exactly 5 lower.
static void testTimeoutPenalty(const fs::path& dir) {
  Mocks m(1);
  double mean[2];
  for (int k = 0; k < 2; ++k) {
    PpoConfig c = mockConfig(dir / std::to_string(k));
    fs::create_directories(dir);
    Mlp still({3, 16, 16, 2});
    std::string err;
    CHECK(still.save((dir / "still.txt").string(), err));
    c.initModel = (dir / "still.txt").string();
    c.initStd = 0.02f;
    c.criticWarmup = 100;
    c.maxIterations = 1;
    c.stepsPerEnv = 240;  // exactly 4 episodes of 60 steps
    c.timeoutPenalty = k == 0 ? 0.0f : 5.0f;
    PpoTrainer t(m.envs, c);
    t.train();
    CHECK(t.lastBatch().timeouts == 4);
    mean[k] = t.lastBatch().sumReturn / t.lastBatch().episodes;
  }
  CHECK_NEAR(mean[0] - mean[1], 5.0, 0.05);
}

// Mirror-symmetric policy: the mirrored observation gets the mirrored action, the saved felix-mlp (doubled
// hidden layers) is the training mean, the gradient matches finite differences, and the state file keeps it.
static void testSymmetricPolicy(const fs::path& dir) {
  PpoState st;
  st.policy.init({6, 5, 4, 3}, true, 11);
  // An involution like the simulator's: rays 0 <-> 2, value 3 flips sign, 4 <-> 5 with a sign.
  st.mirrorPerm = {2, 1, 0, 3, 5, 4};
  st.mirrorSign = {1, 1, 1, -1, -1, -1};
  st.mirrorActionSign = {1, -1, -1};
  for (float& w : st.policy.params) w *= 2.0f;  // not near 0, so the outputs are not tiny
  Mlp m = st.policyMlp();
  CHECK(m.layerSizes() == std::vector<int>({6, 10, 8, 3}));
  Rng rng(4);
  double worstModel = 0, worstMirror = 0;
  for (int k = 0; k < 50; ++k) {
    std::vector<float> x(6);
    for (float& v : x) v = rng.uniform(-1, 1);
    std::vector<float> mu = st.policyMean(x), mm = st.policyMean(st.mirrorObs(x)), f = m.forward(x);
    for (size_t j = 0; j < 3; ++j) {
      worstModel = std::max(worstModel, double(std::fabs(f[j] - mu[j])));
      worstMirror = std::max(worstMirror, double(std::fabs(mm[j] - st.mirrorActionSign[j] * mu[j])));
    }
  }
  CHECK(worstModel < 1e-5);
  CHECK(worstMirror < 1e-6);
  // Gradient of sum c_j * mean_j.
  std::vector<float> x = {0.3f, -0.7f, 0.5f, 0.1f, -0.4f, 0.9f}, c = {0.8f, -1.3f, 0.6f};
  std::vector<std::vector<float>> a, b;
  std::vector<float> mu = st.policyMean(x, &a, &b), grad;
  st.policyBackward(a, b, mu, c, grad);
  int bad = 0;
  for (size_t p = 0; p < st.policy.params.size(); ++p) {
    const float h = 1e-2f, keep = st.policy.params[p];
    st.policy.params[p] = keep + h;
    std::vector<float> up = st.policyMean(x);
    st.policy.params[p] = keep - h;
    std::vector<float> dn = st.policyMean(x);
    st.policy.params[p] = keep;
    double num = 0;
    for (size_t j = 0; j < 3; ++j) num += c[j] * (up[j] - dn[j]) / (2.0 * h);
    if (std::fabs(num - grad[p]) > 2e-3 + 2e-2 * std::fabs(num)) ++bad;
  }
  CHECK(bad == 0);
  // Saved and loaded with the mirror.
  st.value.init({6, 4, 1}, true, 2);
  st.logStd.assign(3, -1.0f);
  std::string err;
  fs::create_directories(dir);
  CHECK(st.save((dir / "sym.txt").string(), err));
  PpoState back;
  CHECK(back.load((dir / "sym.txt").string(), err));
  CHECK(back.symmetric() && back.mirrorPerm == st.mirrorPerm && back.policy.linearOutput);
  CHECK(back.policyMean(x) == st.policyMean(x));
}

int main() {
  fs::path dir = fs::temp_directory_path() / "felix_test_ppo";
  fs::remove_all(dir);
  fs::create_directories(dir);
  testGradients();
  testPolicyIsTheModel();
  testSymmetricPolicy(dir / "sym");
  testStateFile(dir);
  testUpdateDirection(dir / "update");
  testLearnsAndResumes(dir / "learn");
  testRetryUntilSolved(dir / "retry");
  testTimeoutPenalty(dir / "timeout");
  fs::remove_all(dir);
  TEST_MAIN_END();
}
