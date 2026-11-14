#include "mlp.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <stdexcept>

#include "rng.h"

namespace rl {

namespace {
const char* kFileMagic = "felix-mlp";
const char* kLegacyFileMagic = "robot-ai-mlp";  // files saved before the F.E.L.I.X. rename
const int kFileVersion = 1;

// exp(y) for y <= 0 using a fixed polynomial. Every operation is a basic
// IEEE operation, so all machines compute the same bits.
double portableExp(double y) {
  const double kLn2 = 0.6931471805599453;
  double k = std::floor(y / kLn2 + 0.5);  // y = k*ln2 + r, |r| <= ln2/2
  double r = y - k * kLn2;
  // Taylor series of exp(r) up to r^12 (error far below float precision).
  double p = 1.0 / 479001600.0;  // 1/12!
  const double inv[] = {1.0 / 39916800.0, 1.0 / 3628800.0, 1.0 / 362880.0, 1.0 / 40320.0,
                        1.0 / 5040.0,     1.0 / 720.0,     1.0 / 120.0,    1.0 / 24.0,
                        1.0 / 6.0,        1.0 / 2.0,       1.0,            1.0};
  for (double c : inv) p = p * r + c;
  return std::ldexp(p, static_cast<int>(k));  // multiply by 2^k (exact)
}
}  // namespace

float portableTanh(float x) {
  if (x != x) return x;  // NaN stays NaN
  double a = std::fabs(static_cast<double>(x));
  if (a > 10.0) return x > 0 ? 1.0f : -1.0f;  // tanh(10) rounds to 1 in float
  double e = portableExp(-2.0 * a);            // tanh(a) = (1 - e) / (1 + e)
  double t = (1.0 - e) / (1.0 + e);
  return static_cast<float>(x < 0 ? -t : t);
}

size_t Mlp::paramCountFor(const std::vector<int>& s) {
  size_t n = 0;
  for (size_t l = 0; l + 1 < s.size(); ++l)
    n += static_cast<size_t>(s[l]) * static_cast<size_t>(s[l + 1]) + static_cast<size_t>(s[l + 1]);
  return n;
}

Mlp::Mlp(const std::vector<int>& layerSizes) : sizes_(layerSizes) {
  if (sizes_.size() < 2) throw std::invalid_argument("an MLP needs at least an input and an output layer");
  for (int s : sizes_)
    if (s <= 0) throw std::invalid_argument("layer sizes must be positive");
  params_.assign(paramCountFor(sizes_), 0.0f);
}

void Mlp::initRandom(unsigned seed) {
  Rng rng(seed);
  size_t p = 0;
  for (size_t l = 0; l + 1 < sizes_.size(); ++l) {
    int in = sizes_[l], out = sizes_[l + 1];
    float limit = 1.0f / std::sqrt(static_cast<float>(in));
    for (int i = 0; i < in * out; ++i) params_[p++] = rng.uniform(-limit, limit);
    for (int j = 0; j < out; ++j) params_[p++] = 0.0f;
  }
}

Mlp Mlp::withMoreInputs(int newInputs) const {
  if (newInputs < inputSize()) throw std::invalid_argument("withMoreInputs cannot remove inputs");
  std::vector<int> sizes = sizes_;
  sizes[0] = newInputs;
  Mlp out(sizes);
  const int in = inputSize(), hidden = sizes_[1];
  size_t o = 0;
  for (int j = 0; j < hidden; ++j)  // first layer: each row gets zeros for the new inputs
    for (int i = 0; i < newInputs; ++i)
      out.params_[o++] = i < in ? params_[static_cast<size_t>(j * in + i)] : 0.0f;
  // Everything after the first layer's weights is unchanged.
  std::copy(params_.begin() + in * hidden, params_.end(), out.params_.begin() + static_cast<long>(o));
  return out;
}

Mlp Mlp::withMoreOutputs(int newOutputs) const {
  if (newOutputs < outputSize()) throw std::invalid_argument("withMoreOutputs cannot remove outputs");
  std::vector<int> sizes = sizes_;
  sizes.back() = newOutputs;
  Mlp out(sizes);
  const int in = sizes_[sizes_.size() - 2], oldOut = outputSize();
  const size_t lastStart = params_.size() - static_cast<size_t>(in * oldOut + oldOut);
  // Everything before the last layer is unchanged.
  std::copy(params_.begin(), params_.begin() + static_cast<long>(lastStart), out.params_.begin());
  size_t o = lastStart;
  for (int j = 0; j < newOutputs; ++j)  // last layer weights: one row per output, new rows are zeros
    for (int i = 0; i < in; ++i)
      out.params_[o++] = j < oldOut ? params_[lastStart + static_cast<size_t>(j * in + i)] : 0.0f;
  for (int j = 0; j < newOutputs; ++j)  // biases
    out.params_[o++] = j < oldOut ? params_[lastStart + static_cast<size_t>(in * oldOut + j)] : 0.0f;
  return out;
}

Mlp Mlp::withWiderHidden(const std::vector<int>& hidden, unsigned seed) const {
  if (hidden.size() + 2 != sizes_.size()) throw std::invalid_argument("withWiderHidden needs the same number of hidden layers");
  std::vector<int> sizes = sizes_;
  for (size_t l = 0; l < hidden.size(); ++l) {
    if (hidden[l] < sizes_[l + 1]) throw std::invalid_argument("withWiderHidden cannot shrink a layer");
    sizes[l + 1] = hidden[l];
  }
  Mlp out(sizes);
  Rng rng(seed);
  size_t po = 0, pn = 0;
  for (size_t l = 0; l + 1 < sizes.size(); ++l) {
    const int oldIn = sizes_[l], oldOut = sizes_[l + 1], in = sizes[l], outN = sizes[l + 1];
    const float limit = 0.5f / std::sqrt(static_cast<float>(in));
    for (int j = 0; j < outN; ++j)
      for (int i = 0; i < in; ++i) {
        float w;
        if (j >= oldOut) w = rng.uniform(-limit, limit);                                  // into a new neuron
        else if (i >= oldIn) w = 0.0f;                                                   // from a new neuron
        else w = params_[po + static_cast<size_t>(j * oldIn + i)];
        out.params_[pn++] = w;
      }
    po += static_cast<size_t>(oldIn * oldOut);
    for (int j = 0; j < outN; ++j) out.params_[pn++] = j < oldOut ? params_[po + static_cast<size_t>(j)] : 0.0f;
    po += static_cast<size_t>(oldOut);
  }
  return out;
}

std::vector<float> Mlp::forward(const std::vector<float>& input) const {
  if (static_cast<int>(input.size()) != inputSize())
    throw std::invalid_argument("MLP expected " + std::to_string(inputSize()) + " inputs, got " +
                                std::to_string(input.size()));
  std::vector<float> x = input, y;
  const float* w = params_.data();
  for (size_t l = 0; l + 1 < sizes_.size(); ++l) {
    int in = sizes_[l], out = sizes_[l + 1];
    const float* b = w + in * out;
    y.assign(static_cast<size_t>(out), 0.0f);
    for (int j = 0; j < out; ++j) {
      // Sum in a fixed order (same result everywhere), then the activation.
      float sum = b[j];
      for (int i = 0; i < in; ++i) sum += w[j * in + i] * x[static_cast<size_t>(i)];
      y[static_cast<size_t>(j)] = portableTanh(sum);
    }
    w = b + out;
    x.swap(y);
  }
  return x;
}

bool Mlp::save(const std::string& path, std::string& error) const {
  std::ofstream f(path);
  if (!f) {
    error = "cannot write model file '" + path + "'";
    return false;
  }
  f << kFileMagic << " " << kFileVersion << "\n";
  f << "layers " << sizes_.size() << "\n";
  for (size_t i = 0; i < sizes_.size(); ++i) f << sizes_[i] << (i + 1 < sizes_.size() ? " " : "\n");
  f << "activation tanh\n";
  f << "params " << params_.size() << "\n";
  char buf[32];
  for (size_t i = 0; i < params_.size(); ++i) {
    std::snprintf(buf, sizeof buf, "%.9g", static_cast<double>(params_[i]));
    f << buf << ((i % 8 == 7 || i + 1 == params_.size()) ? "\n" : " ");
  }
  if (!f) {
    error = "error while writing '" + path + "'";
    return false;
  }
  return true;
}

bool Mlp::load(const std::string& path, Mlp& out, std::string& error) {
  std::ifstream f(path);
  if (!f) {
    error = "cannot open model file '" + path + "'";
    return false;
  }
  std::string magic, word;
  int version = 0;
  size_t layers = 0;
  if (!(f >> magic >> version) || (magic != kFileMagic && magic != kLegacyFileMagic)) {
    error = "'" + path + "' is not a F.E.L.I.X. model file";
    return false;
  }
  if (version != kFileVersion) {
    error = "model file version " + std::to_string(version) + " is not supported (expected " +
            std::to_string(kFileVersion) + ")";
    return false;
  }
  if (!(f >> word >> layers) || word != "layers" || layers < 2 || layers > 64) {
    error = "bad 'layers' line in '" + path + "'";
    return false;
  }
  std::vector<int> sizes(layers);
  for (int& s : sizes)
    if (!(f >> s) || s <= 0 || s > 100000) {
      error = "bad layer sizes in '" + path + "'";
      return false;
    }
  std::string activation;
  size_t count = 0;
  if (!(f >> word >> activation) || word != "activation" || activation != "tanh") {
    error = "unsupported activation in '" + path + "' (only tanh)";
    return false;
  }
  if (!(f >> word >> count) || word != "params" || count != paramCountFor(sizes)) {
    error = "parameter count in '" + path + "' does not match the layer sizes";
    return false;
  }
  Mlp m(sizes);
  for (size_t i = 0; i < count; ++i) {
    std::string token;
    char* end = nullptr;
    if (!(f >> token)) {
      error = "model file '" + path + "' ends early (" + std::to_string(i) + " of " + std::to_string(count) + ")";
      return false;
    }
    m.params_[i] = std::strtof(token.c_str(), &end);  // exact for 9-digit values
    if (end == token.c_str() || *end != '\0') {
      error = "bad number '" + token + "' in '" + path + "'";
      return false;
    }
  }
  out = std::move(m);
  return true;
}

}  // namespace rl
