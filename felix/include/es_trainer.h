// A (1 + lambda) evolution strategy: a simple learner with no gradients.
//
// Each generation:
//   1. make `lambda` copies of the best network so far, each with a little
//      Gaussian noise (size `sigma`) added to every weight;
//   2. score the parent AND every copy on the same K episodes (same seeds,
//      so the comparison is fair); score = mean episode return;
//   3. the best of them becomes the new parent (if no copy beats the parent,
//      the parent stays: "elitism");
//   4. sigma shrinks a little, and the seeds change for the next generation.
// Every few generations the parent is tested on 20 fixed evaluation episodes;
// training stops when its success rate reaches the target.
//
// Levels: training uses whatever level the environment is on. If the level
// is switched in the Godot UI during training, the episode in progress ends
// with "level_changed"; the trainer then prints a note and restarts the
// current generation, so that all its candidates are compared on the new level.
#pragma once
#include <atomic>
#include <string>
#include <vector>

#include "interfaces.h"
#include "mlp.h"

namespace rl {

struct EsConfig {
  int lambda = 8;                 // noisy copies per generation
  int episodesPerCandidate = 3;   // K
  float sigma = 0.1f;             // starting noise size
  float sigmaDecay = 0.995f;      // sigma *= this every generation
  float sigmaMin = 0.01f;
  int maxGenerations = 1000;
  int saveEvery = 10;             // generations between model saves
  int evalEvery = 5;              // generations between evaluation runs
  int evalEpisodes = 20;
  float targetSuccess = 0.95f;    // stop when the evaluation reaches this
  std::vector<int> hidden = {16, 16};
  unsigned seed = 1;              // network init + noise
  std::string modelPath = "models/felix_level01.txt";  // main.cpp picks felix_levelNN.txt
  std::string logPath = "logs/train.csv";
  bool verbose = true;
};

class EsTrainer {
 public:
  EsTrainer(IEnvironment& env, EsConfig cfg);

  // Trains until the target success rate, maxGenerations, or `stop` (Ctrl+C).
  // Always saves the best model before returning. Returns the best network.
  Mlp train(const std::atomic<bool>* stop = nullptr);

  // Last evaluation success rate (0..1), or -1 if never evaluated.
  double lastEvalSuccess() const { return lastEval_; }
  int generationsRun() const { return generations_; }
  int levelChanges() const { return levelChanges_; }

 private:
  struct Score {
    double fitness = 0.0;
    int goals = 0;
  };
  // Stops early (and sets levelChanged_) if an episode ends with level_changed.
  Score evaluate(const Mlp& net, unsigned firstSeed, int episodes);
  void save(const Mlp& net);
  void noteLevelChange();
  int currentLevel() const;  // 0 if the environment has no levels

  IEnvironment& env_;
  EsConfig cfg_;
  double lastEval_ = -1.0;
  int generations_ = 0;
  long long envSteps_ = 0;
  bool levelChanged_ = false;
  int levelChanges_ = 0;
};

}  // namespace rl
