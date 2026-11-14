// A small fully connected neural network ("multi-layer perceptron").
//
//   input (obs) -> [16 tanh] -> [16 tanh] -> output (actions, tanh)
//
// Forward pass only: the ES trainer improves it by trying random changes to
// the weights, so no backpropagation is needed. All weights live in ONE flat
// vector so the trainer can treat the network as a list of numbers.
#pragma once
#include <string>
#include <vector>

namespace rl {

// tanh computed with only + - * / and an exact power-of-two scale, so it gives
// bit-identical results on every machine (std::tanh may differ in the last
// bit between C libraries, e.g. Windows vs Raspberry Pi OS).
float portableTanh(float x);

class Mlp {
 public:
  Mlp() = default;
  // layerSizes = {inputs, hidden1, hidden2, ..., outputs}, e.g. {11, 16, 16, 2}.
  explicit Mlp(const std::vector<int>& layerSizes);

  // Random weights, uniform in +/- 1/sqrt(fan_in); biases start at 0.
  void initRandom(unsigned seed);

  // Runs the network. `input` must have inputSize() values.
  std::vector<float> forward(const std::vector<float>& input) const;

  int inputSize() const { return sizes_.empty() ? 0 : sizes_.front(); }
  int outputSize() const { return sizes_.empty() ? 0 : sizes_.back(); }
  const std::vector<int>& layerSizes() const { return sizes_; }

  // All weights and biases, layer by layer: for each layer first the weights
  // (row-major, one row per output neuron), then the biases.
  std::vector<float>& params() { return params_; }
  const std::vector<float>& params() const { return params_; }

  // Plain-text file: header, layer sizes, then every parameter with 9
  // significant digits (enough to restore each float exactly).
  bool save(const std::string& path, std::string& error) const;
  static bool load(const std::string& path, Mlp& out, std::string& error);

  static size_t paramCountFor(const std::vector<int>& layerSizes);

  // The same network with extra inputs appended (newInputs >= inputSize()).
  // The new inputs get weight 0, so the outputs stay exactly the same: a model
  // trained on 11 observation values can start training on 18.
  Mlp withMoreInputs(int newInputs) const;
  // The same network with extra outputs appended (newOutputs >= outputSize()). The new outputs get
  // weight 0 and bias 0 (tanh(0) = 0), the old ones stay exactly the same: a [forward, turn] model
  // can start training with [forward, turn, strafe] and drives as before until it learns to strafe.
  Mlp withMoreOutputs(int newOutputs) const;
  // The same network with wider hidden layers (each new size >= the old one, same number of layers).
  // New neurons get small random incoming weights and ZERO outgoing weights, so the outputs stay
  // exactly the same while training can start using the new neurons.
  Mlp withWiderHidden(const std::vector<int>& hidden, unsigned seed) const;

 private:
  std::vector<int> sizes_;
  std::vector<float> params_;
};

}  // namespace rl
