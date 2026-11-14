// The three decision-makers of this phase. All implement IAgent.
#pragma once
#include <utility>

#include "interfaces.h"
#include "mlp.h"
#include "rng.h"

namespace rl {

// Uniformly random actions in [-1, 1]. The "how bad is doing nothing smart" baseline.
class RandomAgent : public IAgent {
 public:
  RandomAgent(int actionSize, unsigned seed) : size_(actionSize), rng_(seed) {}
  std::vector<float> act(const std::vector<float>& obs, bool explore) override;

 private:
  int size_;
  Rng rng_;
};

// Hand-written controller for the maze observation layout (see README):
// steer toward the waypoint bearing (obs 7-8), drive forward when roughly
// aligned, slow down when the front ray (obs 3) is short. Same logic as
// felix_sim/scripts/scripted_policy.gd.
class ScriptedAgent : public IAgent {
 public:
  std::vector<float> act(const std::vector<float>& obs, bool explore) override;
};

// Uses a neural network: action = network(obs), clamped to [-1, 1].
class MlpAgent : public IAgent {
 public:
  explicit MlpAgent(Mlp net) : net_(std::move(net)) {}
  std::vector<float> act(const std::vector<float>& obs, bool explore) override;
  Mlp& net() { return net_; }

 private:
  Mlp net_;
};

}  // namespace rl
