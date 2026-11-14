// Training ONE model that can drive any maze, plus the exam that measures it.
//
// Same (1 + lambda) evolution strategy as es_trainer.h, but:
//   - every generation uses NEW random mazes (never seen before), so a network
//     only scores well by driving well in general, not by memorizing a maze;
//   - all candidates of a generation drive the SAME mazes (a fair comparison);
//   - easy first: training starts at difficulty 1 and moves up when the model
//     passes a check on held-out mazes of the current difficulty; some mazes
//     of each generation come from easier difficulties so it does not forget;
//   - the score of an episode is the fraction of the route driven (+1 and a
//     speed bonus for reaching the goal), so long and short mazes count the same;
//   - episodes run on several simulators at once (one thread each).
// The EXAM uses mazes the trainer never trains on (separate seed ranges) and
// the hand-made levels (never used in training). The best model by exam score
// is saved.
#pragma once
#include <atomic>
#include <string>
#include <vector>

#include "episode.h"
#include "interfaces.h"
#include "mlp.h"

namespace rl {

// One episode to run: a generated maze (difficulty > 0) or a hand-made level.
struct EpisodeJob {
  int net = 0;              // index into the networks
  long long mazeSeed = 0;   // generated maze ...
  int difficulty = 0;       // ... of this difficulty (0 = use `level`)
  int level = 0;            // hand-made level (when difficulty == 0)
  std::string family;       // maze family: "" or "moving"
  std::string levelSet;     // hand-made level set: "" or "moving"
  unsigned seed = 0;        // episode seed (start heading)
  int env = 0;              // which environment runs it
};

// Runs the jobs on the environments, one thread per environment, and returns
// the results in job order. Every environment must implement IMazeSelectable
// (and ILevelSelectable for level jobs). The result of a job never depends on
// which environment ran it, so training is deterministic.
std::vector<EpisodeResult> runJobs(const std::vector<IEnvironment*>& envs, const std::vector<const Mlp*>& nets,
                                   const std::vector<EpisodeJob>& jobs);

// Score of one episode: progress (0..1) + 1 for the goal + up to `speedBonus` for a fast goal.
double episodeScore(const EpisodeResult& r, int maxSteps = 600, double speedBonus = 0.5);

struct ExamResult {
  std::vector<EpisodeStats> perDifficulty;  // index 0 = difficulty 1
  std::vector<EpisodeStats> perLevel;       // index 0 = hand-made level 1
  EpisodeStats mazes, levels, all;
  EpisodeStats staticMazes;                 // plain mazes (difficulty 5) - not part of `all`
  std::string table() const;                // printable summary
};

struct ExamConfig {
  int mazesPerDifficulty = 20;
  int levelEpisodes = 5;                    // per hand-made level (0 = skip the levels)
  std::string family;                       // "" = static mazes, "moving" = mazes with moving walls
  std::string levelSet;                     // hand-made levels used: "" or "moving"
  long long seedBase = 1000000000LL;        // maze seeds: seedBase + difficulty * 100000 + i
  int staticMazes = 0;                      // extra plain (static) Expert mazes, reported separately
  unsigned episodeSeedOffset = 0;           // start headings: episode seeds offset + 1, offset + 2, ...
};

// Seed ranges (never overlapping): training mazes count up from 1 + (seed - 1) * 50 000 000;
// the promotion checks use 1 500 000 000+; the validation exam 1 000 000 000+;
// the independent test 1 800 000 000+.
constexpr long long kValidationSeedBase = 1000000000LL;
constexpr long long kTestSeedBase = 1800000000LL;

// The held-out exam: mazesPerDifficulty mazes of every difficulty (seeds from
// 1 000 000 000 up, never used in training) + every hand-made level.
ExamResult runExam(const std::vector<IEnvironment*>& envs, const Mlp& net, const ExamConfig& cfg = ExamConfig());

struct GeneralConfig {
  int lambda = 8;                 // noisy copies per generation
  float sigma = 0.1f;
  float sigmaDecay = 0.998f;
  float sigmaMin = 0.02f;
  int mazesPerGeneration = 8;     // all candidates drive these
  int easierMazes = 2;            // ... of which this many are of an easier difficulty
  int maxGenerations = 3000;
  double maxSeconds = 0;          // 0 = no time limit
  std::vector<int> hidden = {16, 16};
  unsigned seed = 1;
  int startDifficulty = 1;
  int checkEvery = 5;             // generations between promotion checks
  int checkMazes = 20;            // held-out mazes of the current difficulty
  float promoteAt = 0.9f;         // success needed to move to the next difficulty
  int examEvery = 25;             // generations between exams (also when reaching the top difficulty)
  ExamConfig exam;
  float targetSuccess = 0.95f;    // stop when the exam reaches this at the top difficulty
  // Independent TEST, run whenever the exam runs: only measured and logged, never
  // used to save, promote or stop (so it stays an honest measure). 0 mazes = off.
  ExamConfig test{0, 0, "", "", kTestSeedBase, 0};
  int mixStatic = 0;              // plain (static) mazes per generation, to keep maze skills
  bool antithetic = false;        // noisy copies in mirrored +/- pairs (less noise in the comparison)
  // How the parent is updated each generation:
  //   "best": the best of parent + copies becomes the parent ((1+lambda) ES);
  //   "nes":  every copy's score counts: parent += lr * sum(rank weight x its noise) / (n sigma^2)
  //           (OpenAI-style evolution strategy; use with antithetic pairs).
  std::string update = "best";
  float learningRate = 0.005f;    // "nes" step size
  std::string checkpointDir;      // save every examined network here as gen_NNNNN.txt ("" = off)
  double speedBonus = 0.5;        // extra score for a fast goal (smaller = more careful driving)
  std::string initModel;          // start from this model instead of random weights ("" = fresh);
                                  // a model with fewer inputs is widened (new inputs start at weight 0)
  std::string family;             // "" = static mazes, "moving" = mazes with moving walls
  std::string modelPath = "models/felix_general.txt";
  std::string logPath = "logs/train_general.csv";
  bool verbose = true;
};

class GeneralTrainer {
 public:
  // All environments must be connected to identical simulators.
  GeneralTrainer(std::vector<IEnvironment*> envs, GeneralConfig cfg);

  // Trains until the exam target, maxGenerations, maxSeconds or *stop.
  // Saves the best model (by exam) to cfg.modelPath and returns it.
  Mlp train(const std::atomic<bool>* stop = nullptr);

  int generationsRun() const { return generations_; }
  int difficulty() const { return difficulty_; }
  double bestExamSuccess() const { return bestExam_; }
  const ExamResult& lastExam() const { return lastExam_; }

 private:
  std::vector<IEnvironment*> envs_;
  GeneralConfig cfg_;
  int generations_ = 0;
  int difficulty_ = 1;
  int maxDifficulty_ = 1;
  double bestExam_ = -1.0;
  ExamResult lastExam_;
  long long envSteps_ = 0;
};

}  // namespace rl
