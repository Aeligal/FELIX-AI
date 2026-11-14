// PPO (proximal policy optimisation): step-by-step reinforcement learning.
//
// Unlike the evolution strategy (general_trainer.h), which only sees the score
// of whole runs, PPO learns from every single decision:
//   - the policy is the usual F.E.L.I.X. network (inputs -> 16 tanh -> 16 tanh
//     -> 2 tanh) giving the MEAN action, plus a learned spread (std) per action;
//     while training, actions are sampled around the mean (exploration);
//   - a second network, the critic, learns how much reward to expect from a
//     situation; "advantage" = how much better an action turned out than the
//     critic expected (GAE), so a crash is blamed on the decisions just before it;
//   - the policy is improved by backpropagation with the clipped PPO objective
//     (small, safe steps), the critic by regression on the observed returns.
// The reward is the simulator's own: + progress along the route, +10 goal,
// -5 wall or moving-wall hit (ends the episode), -0.01 per step.
//
// Data separation (same seed ranges as general_trainer.h): training mazes use
// seeds 600 000 000+, the validation exam 1 000 000 000+ (only it picks the
// saved model), the independent test 1 800 000 000+ (only logged). The
// hand-made moving levels are never trained on.
//
// The saved model is a plain felix-mlp file (the mean action), so play, exam,
// test and sweep use it like any other model. The full training state (both
// networks, std, optimiser, counters) is checkpointed so training can resume.
#pragma once
#include <atomic>
#include <string>
#include <array>
#include <map>
#include <vector>

#include "general_trainer.h"
#include "interfaces.h"
#include "mlp.h"

namespace rl {

// A fully connected network with tanh hidden layers and a tanh (policy) or
// linear (critic) output, with backpropagation. Parameter layout = Mlp's.
struct DenseNet {
  std::vector<int> sizes;
  std::vector<float> params;
  bool linearOutput = false;

  void init(const std::vector<int>& layerSizes, bool linearOut, unsigned seed);
  // Forward pass; `acts` (if not null) receives every layer's output for backward().
  std::vector<float> forward(const std::vector<float>& x, std::vector<std::vector<float>>* acts = nullptr) const;
  // Adds d(loss)/d(params) to `grad` given d(loss)/d(output) and the acts of forward().
  void backward(const std::vector<std::vector<float>>& acts, const std::vector<float>& dOut,
                std::vector<float>& grad) const;
};

struct Adam {
  float lr = 3e-4f, b1 = 0.9f, b2 = 0.999f, eps = 1e-8f;
  std::vector<float> m, v;
  long long t = 0;
  void step(std::vector<float>& params, const std::vector<float>& grad);
};

struct PpoConfig {
  int stepsPerEnv = 2048;        // steps collected per simulator per iteration
  int epochs = 6;                // passes over the data per iteration
  int minibatch = 1024;
  float gamma = 0.995f;          // 20 steps per second: looks ~10 s ahead
  float lambda = 0.95f;          // GAE
  float clip = 0.2f;
  float targetKl = 0.015f;       // stop the epochs early if the policy moved more than this
  float policyLr = 1e-4f;
  float valueLr = 1e-3f;
  float entropyCoef = 0.0f;
  float maxGradNorm = 0.5f;
  float initStd = 0.3f;          // starting action spread (exploration)
  float rewardScale = 0.1f;      // rewards are scaled for the critic (returns of ~1 instead of ~10)
  int criticWarmup = 3;          // first iterations: only the critic learns (the start policy is good already)
  std::vector<int> valueHidden = {64, 64};
  int maxIterations = 1000000;
  double maxSeconds = 0;         // 0 = no limit (this session only, also after --resume)
  unsigned seed = 1;
  std::string family = "moving"; // training mazes: "moving" (+ a share of plain ones) or ""
  float staticShare = 0.2f;      // share of training episodes on plain (static) mazes, difficulties 1-5
  std::vector<float> difficultyWeights = {1, 1, 2};  // moving difficulties 1..3
  // Retry until solved (like a video game level): a failed maze is driven again (another start
  // heading) until F.E.L.I.X. reaches the goal, at most this many attempts; 0 = off (mazeRepeats).
  int retryLimit = 0;
  // A timeout ends the episode as a FAILURE with this extra penalty (no bootstrapping), so
  // stalling until the clock runs out is not a cheap way to avoid crashing. 0 = off (a timeout
  // is only a cut-off: the critic estimates what would have followed).
  float timeoutPenalty = 0.0f;
  // Practice of the final approach: this share of training episodes starts at most 1..nearGoalMax
  // cells from the goal (random spot and heading). Exams and tests always use the normal start.
  float nearGoalShare = 0.0f;
  float nearGoalMax = 4.0f;
  // Dodge practice: this share of training episodes in mazes with moving walls starts in the path of a
  // moving wall that arrives within 0.7-2 s (how to get clear is left to the policy).
  float dodgeShare = 0.0f;
  int mazeRepeats = 4;           // episodes per training maze (other start headings); new mazes are slow to generate
  int obsInputs = 0;             // policy inputs (0 = the environment's obs size)
  std::string initModel;         // start from this felix-mlp model (widened if it has fewer inputs)
  std::vector<int> policyHidden = {16, 16};  // policy hidden layers; a smaller --init model is widened to these
  // Left-right mirror-symmetric policy (--symmetric; empty = off), from the simulator's hello: the mirrored
  // observation is mirrorSign[i] * obs[mirrorPerm[i]], the mirrored action flips by mirrorActionSign.
  // mean(obs) = tanh(0.5 * (z(obs) + mirrorActionSign * z(mirror(obs)))) with z = the network before its
  // tanh, so mean(mirror(obs)) = mirror(mean(obs)) exactly: no preferred side.
  std::vector<int> mirrorPerm;
  std::vector<float> mirrorSign, mirrorActionSign;
  int validateEvery = 10;        // iterations between validation exams (and tests)
  ExamConfig validation{40, 0, "moving", "", kValidationSeedBase, 30};  // picks the saved model
  ExamConfig test{0, 0, "moving", "moving", kTestSeedBase, 0};           // only logged; 0 mazes = off
  std::string modelPath = "models/felix_ppo.txt";   // best validated model (plain felix-mlp)
  std::string stateDir = "checkpoints/ppo";         // state_latest.txt, best_state.txt, state_iterNNNNN.txt
  int keepSnapshots = 3;         // older state_iter files are deleted (only those, only in stateDir)
  int snapshotEvery = 5;
  bool resume = false;           // continue from stateDir/state_latest.txt
  std::string logPath = "logs/ppo.csv";
  bool verbose = true;
  double reportSeconds = 120;    // print a readable live report this often (0 = off)
};

// Everything needed to continue training exactly where it stopped.
struct PpoState {
  int iteration = 0;
  long long envSteps = 0;
  double seconds = 0;
  double bestValidation = -1;
  int bestIteration = -1;
  DenseNet policy, value;
  std::vector<float> logStd;
  Adam policyOpt, valueOpt;            // policyOpt covers policy params + logStd
  std::vector<long long> episodesStarted;  // per environment (training maze seeds)
  // Mirror-symmetric policy (see PpoConfig::mirrorPerm); empty = an ordinary policy. When set, `policy`
  // has a linear output (z) and the mean action is tanh(0.5 * (z(x) + actionSign * z(mirror(x)))).
  std::vector<int> mirrorPerm;
  std::vector<float> mirrorSign, mirrorActionSign;
  bool symmetric() const { return !mirrorPerm.empty(); }
  std::vector<float> mirrorObs(const std::vector<float>& x) const;
  // The mean action; `a` / `b` (if not null) receive the activations of the two passes for policyBackward().
  std::vector<float> policyMean(const std::vector<float>& x, std::vector<std::vector<float>>* a = nullptr,
                                std::vector<std::vector<float>>* b = nullptr) const;
  // Adds d(loss)/d(policy params) given d(loss)/d(mean) and the mean / activations of policyMean().
  void policyBackward(const std::vector<std::vector<float>>& a, const std::vector<std::vector<float>>& b,
                      const std::vector<float>& mean, const std::vector<float>& dMean, std::vector<float>& grad) const;
  bool save(const std::string& path, std::string& error) const;  // written atomically (tmp + rename)
  bool load(const std::string& path, std::string& error);
  // The deployable model (mean action), a plain felix-mlp. A symmetric policy becomes ONE network with
  // doubled hidden layers (the two passes side by side), so play/test/the robot need nothing special.
  Mlp policyMlp() const;
};

struct PpoBatchStats {
  int episodes = 0, goals = 0, wallHits = 0, timeouts = 0;
  // Retry mode: mazes solved this iteration, how many at the first attempt, attempts they needed
  // in total, and mazes given up after retryLimit failed attempts.
  int mazesSolved = 0, firstTry = 0, attemptsUsed = 0, gaveUp = 0;
  double sumReturn = 0;
  // Live report (training drives, so with exploration). Controls are counted from what the policy chose
  // (its mean action, before the exploration noise), one count per control that is clearly used (|value| > 0.3):
  // forward, back, turn left, turn right, slide left, slide right, and "still" when none is.
  long long steps = 0;
  long long ctrl[7] = {0, 0, 0, 0, 0, 0, 0};
  double goalSeconds = 0;
  std::map<std::string, std::array<int, 3>> byKind;  // maze kind -> goals / crashes / timeouts
  std::vector<std::string> finished;                 // one line per finished drive (a few per simulator)
  float policyLoss = 0, valueLoss = 0, approxKl = 0, clipFrac = 0;
  int epochsRun = 0;
};

// Validation score: goals / episodes over the moving AND plain validation mazes.
double validationScore(const ExamResult& r);
// Live report: adds one batch's report counters to another.
void addReport(PpoBatchStats& to, const PpoBatchStats& from);

class PpoTrainer {
 public:
  PpoTrainer(std::vector<IEnvironment*> envs, PpoConfig cfg);
  // Trains until maxIterations, maxSeconds or *stop. Returns the final state.
  const PpoState& train(const std::atomic<bool>* stop = nullptr);
  const PpoState& state() const { return st_; }
  const PpoBatchStats& lastBatch() const { return last_; }

  // One PPO update on given data (public for tests).
  struct Sample {
    std::vector<float> obs, action;
    float logp = 0, adv = 0, ret = 0;
  };
  PpoBatchStats update(std::vector<Sample>& data, bool policyToo);

 private:
  void initState();
  std::vector<std::vector<Sample>> collect(PpoBatchStats& stats, const std::atomic<bool>* stop);
  void startEpisode(size_t e);
  std::vector<IEnvironment*> envs_;
  PpoConfig cfg_;
  PpoState st_;
  PpoBatchStats last_;
  struct EnvRun {
    std::vector<float> obs;
    bool active = false;
    float ret = 0;
    unsigned rngState = 1;
    long long mazeIdx = -1;  // retry mode: the maze being attempted
    int attempts = 0;
    bool lastSolved = true;
    std::string kind, start;  // live report: "Moving 2" / "plain Expert", and "dodge" / "near goal" practice starts
    int steps = 0;
  };
  std::vector<EnvRun> runs_;
};

// Gaussian log-probability of `a` around `mean` with log-spread logStd.
float gaussianLogp(const std::vector<float>& a, const std::vector<float>& mean, const std::vector<float>& logStd);

}  // namespace rl
