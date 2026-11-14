// Imitation learning: train a network to copy a teacher's actions.
// Data = pairs (observation, teacher action); the network is trained with
// plain backpropagation + Adam to minimise the squared difference between its
// output and the teacher's action. Deterministic (fixed shuffling seed).
#pragma once
#include <string>
#include <vector>

#include "mlp.h"

namespace rl {

struct Demo {
  std::vector<float> obs;
  std::vector<float> action;
};

// Reads lines "o1 ... oN a1 ... aM" (N = obsSize). Appends to `out`.
bool loadDemos(const std::string& path, int obsSize, int actionSize, std::vector<Demo>& out, std::string& error);

struct ImitationConfig {
  int epochs = 30;
  int batch = 256;
  float learningRate = 1e-3f;
  unsigned seed = 1;
  bool verbose = true;
};

// Trains `net` in place. Returns the final mean squared error per action value.
double trainImitation(Mlp& net, const std::vector<Demo>& data, const ImitationConfig& cfg);

// Mean squared error of `net` on `data`.
double imitationError(const Mlp& net, const std::vector<Demo>& data);

}  // namespace rl
