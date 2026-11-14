#include "imitation.h"

#include <cmath>
#include <cstdio>
#include <fstream>
#include <sstream>

#include "rng.h"

namespace rl {

bool loadDemos(const std::string& path, int obsSize, int actionSize, std::vector<Demo>& out, std::string& error) {
  std::ifstream f(path);
  if (!f) {
    error = "cannot open '" + path + "'";
    return false;
  }
  std::string line;
  int lineNo = 0;
  while (std::getline(f, line)) {
    ++lineNo;
    if (line.empty()) continue;
    std::istringstream in(line);
    Demo d;
    d.obs.resize(static_cast<size_t>(obsSize));
    d.action.resize(static_cast<size_t>(actionSize));
    for (float& v : d.obs) in >> v;
    for (float& v : d.action) in >> v;
    if (!in) {
      error = path + " line " + std::to_string(lineNo) + ": expected " + std::to_string(obsSize + actionSize) + " numbers";
      return false;
    }
    out.push_back(std::move(d));
  }
  return true;
}

double imitationError(const Mlp& net, const std::vector<Demo>& data) {
  double sum = 0.0;
  size_t n = 0;
  for (const Demo& d : data) {
    std::vector<float> y = net.forward(d.obs);
    for (size_t k = 0; k < y.size(); ++k) {
      double e = double(y[k]) - d.action[k];
      sum += e * e;
      ++n;
    }
  }
  return n ? sum / n : 0.0;
}

double trainImitation(Mlp& net, const std::vector<Demo>& data, const ImitationConfig& cfg) {
  const std::vector<int>& sizes = net.layerSizes();
  const size_t L = sizes.size() - 1;
  std::vector<float>& p = net.params();
  std::vector<double> grad(p.size()), m(p.size(), 0.0), v(p.size(), 0.0);
  // Offsets of each layer's weights in params.
  std::vector<size_t> off(L + 1, 0);
  for (size_t l = 0; l < L; ++l) off[l + 1] = off[l] + size_t(sizes[l]) * sizes[l + 1] + sizes[l + 1];
  std::vector<size_t> order(data.size());
  for (size_t i = 0; i < order.size(); ++i) order[i] = i;
  Rng rng(cfg.seed);
  const double b1 = 0.9, b2 = 0.999, eps = 1e-8;
  long long t = 0;
  std::vector<std::vector<double>> act(L + 1), delta(L + 1);
  for (int epoch = 1; epoch <= cfg.epochs; ++epoch) {
    for (size_t i = order.size(); i > 1; --i) std::swap(order[i - 1], order[rng.next() % i]);  // shuffle
    for (size_t start = 0; start < order.size(); start += size_t(cfg.batch)) {
      size_t end = std::min(order.size(), start + size_t(cfg.batch));
      std::fill(grad.begin(), grad.end(), 0.0);
      for (size_t s = start; s < end; ++s) {
        const Demo& d = data[order[s]];
        // Forward pass, keeping every layer's output.
        act[0].assign(d.obs.begin(), d.obs.end());
        for (size_t l = 0; l < L; ++l) {
          int in = sizes[l], outN = sizes[l + 1];
          const float* w = p.data() + off[l];
          const float* b = w + size_t(in) * outN;
          act[l + 1].assign(size_t(outN), 0.0);
          for (int j = 0; j < outN; ++j) {
            double sum = b[j];
            for (int i = 0; i < in; ++i) sum += double(w[j * in + i]) * act[l][size_t(i)];
            act[l + 1][size_t(j)] = std::tanh(sum);
          }
        }
        // Backward pass (loss = sum of squared errors).
        delta[L].resize(size_t(sizes[L]));
        for (int k = 0; k < sizes[L]; ++k) {
          double y = act[L][size_t(k)];
          delta[L][size_t(k)] = 2.0 * (y - d.action[size_t(k)]) * (1.0 - y * y);
        }
        for (size_t l = L; l-- > 0;) {
          int in = sizes[l], outN = sizes[l + 1];
          const float* w = p.data() + off[l];
          double* gw = grad.data() + off[l];
          double* gb = gw + size_t(in) * outN;
          for (int j = 0; j < outN; ++j) {
            double dj = delta[l + 1][size_t(j)];
            gb[j] += dj;
            for (int i = 0; i < in; ++i) gw[j * in + i] += dj * act[l][size_t(i)];
          }
          if (l > 0) {
            delta[l].assign(size_t(in), 0.0);
            for (int i = 0; i < in; ++i) {
              double sum = 0.0;
              for (int j = 0; j < outN; ++j) sum += double(w[j * in + i]) * delta[l + 1][size_t(j)];
              double a = act[l][size_t(i)];
              delta[l][size_t(i)] = sum * (1.0 - a * a);
            }
          }
        }
      }
      // Adam step.
      ++t;
      const double scale = 1.0 / double(end - start);
      const double c1 = 1.0 - std::pow(b1, double(t)), c2 = 1.0 - std::pow(b2, double(t));
      for (size_t k = 0; k < p.size(); ++k) {
        double g = grad[k] * scale;
        m[k] = b1 * m[k] + (1 - b1) * g;
        v[k] = b2 * v[k] + (1 - b2) * g * g;
        p[k] = static_cast<float>(p[k] - cfg.learningRate * (m[k] / c1) / (std::sqrt(v[k] / c2) + eps));
      }
    }
    if (cfg.verbose && (epoch == 1 || epoch % 5 == 0 || epoch == cfg.epochs)) {
      std::printf("epoch %3d  error %.5f\n", epoch, imitationError(net, data));
      std::fflush(stdout);
    }
  }
  return imitationError(net, data);
}

}  // namespace rl
