// Seeded random numbers that give the SAME sequence on every compiler and
// machine. (std::mt19937 is fully specified by the C++ standard, but
// std::uniform_real_distribution / std::normal_distribution are not, so a
// seed could mean different numbers on Windows and on the Pi.)
#pragma once
#include <cmath>
#include <cstdint>
#include <random>

namespace rl {

class Rng {
 public:
  explicit Rng(std::uint32_t seed = 1) : gen_(seed) {}

  // Uniform in [0, 1), 24 random bits (exactly representable as a float).
  float uniform() { return static_cast<float>(gen_() >> 8) * (1.0f / 16777216.0f); }

  // Uniform in [lo, hi).
  float uniform(float lo, float hi) { return lo + (hi - lo) * uniform(); }

  // Standard normal (mean 0, std 1), Box-Muller transform. Uses std::log and
  // std::cos, which may differ in the last bit between C libraries; that only
  // changes the training noise, never how a saved model behaves.
  float gaussian() {
    double u1 = (static_cast<double>(gen_() >> 5) + 1.0) / 134217729.0;  // (0, 1]
    double u2 = static_cast<double>(gen_() >> 5) / 134217728.0;          // [0, 1)
    return static_cast<float>(std::sqrt(-2.0 * std::log(u1)) * std::cos(6.283185307179586 * u2));
  }

  std::uint32_t next() { return gen_(); }

 private:
  std::mt19937 gen_;
};

}  // namespace rl
