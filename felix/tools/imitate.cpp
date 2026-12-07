// felix_imitate: trains a model to copy recorded teacher actions.
//   felix_imitate --data a.txt [--data b.txt ...] --init models/felix_moving.txt --out models/felix_moving.txt
//                 [--epochs 30] [--lr 0.001] [--obs 18] [--act 2]
//   or, for a new network instead of --init:  --hidden 64,64 [--seed 1]
// The data files come from felix_sim/tests/imitation_data.gd.
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "imitation.h"

int main(int argc, char** argv) {
  std::vector<std::string> files;
  std::string init, out;
  rl::ImitationConfig cfg;
  int obs = 18, act = 2;
  std::vector<int> hidden;
  unsigned seed = 1;
  for (int i = 1; i + 1 < argc; i += 2) {
    std::string a = argv[i], v = argv[i + 1];
    if (a == "--data") files.push_back(v);
    else if (a == "--init") init = v;
    else if (a == "--out") out = v;
    else if (a == "--epochs") cfg.epochs = std::atoi(v.c_str());
    else if (a == "--lr") cfg.learningRate = static_cast<float>(std::atof(v.c_str()));
    else if (a == "--obs") obs = std::atoi(v.c_str());
    else if (a == "--act") act = std::atoi(v.c_str());
    else if (a == "--seed") seed = static_cast<unsigned>(std::atoi(v.c_str()));
    else if (a == "--hidden") {
      size_t start = 0;
      for (;;) {
        size_t c = v.find(',', start);
        hidden.push_back(std::atoi(v.substr(start, c == std::string::npos ? std::string::npos : c - start).c_str()));
        if (c == std::string::npos) break;
        start = c + 1;
      }
    }
    else {
      std::fprintf(stderr, "unknown option %s\n", a.c_str());
      return 2;
    }
  }
  if (files.empty() || (init.empty() == hidden.empty()) || out.empty()) {
    std::fprintf(stderr, "usage: felix_imitate --data FILE [--data FILE...] (--init MODEL | --hidden 64,64) --out MODEL "
                         "[--epochs N] [--lr X]\n");
    return 2;
  }
  std::vector<rl::Demo> data;
  std::string err;
  for (const std::string& f : files)
    if (!rl::loadDemos(f, obs, act, data, err)) {
      std::fprintf(stderr, "error: %s\n", err.c_str());
      return 1;
    }
  rl::Mlp net;
  if (!hidden.empty()) {
    std::vector<int> sizes = {obs};
    sizes.insert(sizes.end(), hidden.begin(), hidden.end());
    sizes.push_back(act);
    net = rl::Mlp(sizes);
    net.initRandom(seed);
  } else if (!rl::Mlp::load(init, net, err)) {
    std::fprintf(stderr, "error: %s\n", err.c_str());
    return 1;
  }
  if (net.inputSize() < obs) net = net.withMoreInputs(obs);
  std::printf("Imitation: %zu steps from %zu file(s), network %d inputs, %zu weights, start error %.5f\n", data.size(),
              files.size(), net.inputSize(), net.params().size(), rl::imitationError(net, data));
  double e = rl::trainImitation(net, data, cfg);
  if (!net.save(out, err)) {
    std::fprintf(stderr, "error: %s\n", err.c_str());
    return 1;
  }
  std::printf("Final error %.5f. Saved %s\n", e, out.c_str());
  return 0;
}
