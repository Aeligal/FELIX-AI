// The two interfaces everything else plugs into (from the starter design).
// A world implements IEnvironment; a decision-maker implements IAgent.
// The AI never knows which world it is in: it only sees fixed-size vectors.
#pragma once
#include <string>
#include <vector>

namespace rl {

struct StepResult {
  std::vector<float> obs;      // next observation, fixed length
  float reward = 0.0f;         // training only (real robot: ignore)
  bool done = false;           // task ended (success or failure)
  bool truncated = false;      // ended by the time limit
  std::string event = "none";  // none | wall_hit | goal | timeout | level_changed
  float progress = -1.0f;      // fraction of the route driven (0..1); -1 = not reported
  std::string hit;             // wall_hit: "wall" or "moving_wall" (empty if the simulator does not say)
};

// Everything the AI can ever interact with implements this.
class IEnvironment {
 public:
  virtual ~IEnvironment() = default;
  virtual std::vector<float> reset(unsigned seed) = 0;
  virtual StepResult step(const std::vector<float>& action) = 0;
  virtual int obsSize() const = 0;
  virtual int actionSize() const = 0;
};

// Everything that makes decisions implements this.
class IAgent {
 public:
  virtual ~IAgent() = default;
  virtual std::vector<float> act(const std::vector<float>& obs, bool explore) = 0;
  // Learning hooks from the starter design. The agents in this phase do not
  // learn step by step (the ES trainer changes their weights instead), so the
  // default versions do nothing.
  virtual void record(const std::vector<float>& /*obs*/, const std::vector<float>& /*action*/,
                      const StepResult& /*result*/) {}
  virtual void learn() {}
};

}  // namespace rl
