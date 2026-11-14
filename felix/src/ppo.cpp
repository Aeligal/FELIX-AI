#include "ppo.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <exception>
#include <filesystem>
#include <fstream>
#include <numeric>
#include <stdexcept>
#include <thread>

#include "level_select.h"
#include "rng.h"

namespace rl {

namespace {
const long long kPpoSeedBase = 600000000LL;      // training mazes (below every exam range)
const long long kPpoSeedsPerRun = 20000000LL;    // per --seed
const long long kPpoSeedsPerEnv = 1000000LL;     // per simulator
const float kLog2Pi = 1.8378770664093453f;

IMazeSelectable& mazes(IEnvironment* env) {
  auto* m = dynamic_cast<IMazeSelectable*>(env);
  if (!m) throw std::runtime_error("this environment cannot generate mazes");
  return *m;
}

void makeDir(const std::string& path) {
  if (path.empty()) return;
  std::error_code ec;
  std::filesystem::create_directories(path, ec);
}

void makeParentDir(const std::string& path) {
  std::filesystem::path p(path);
  if (p.has_parent_path()) makeDir(p.parent_path().string());
}

std::uint32_t mix(std::uint64_t x) {
  x ^= x >> 33;
  x *= 0xff51afd7ed558ccdULL;
  x ^= x >> 33;
  x *= 0xc4ceb9fe1a85ec53ULL;
  x ^= x >> 33;
  return static_cast<std::uint32_t>(x);
}

void clipNorm(std::vector<float>& g, float maxNorm) {
  double s = 0;
  for (float v : g) s += double(v) * v;
  double n = std::sqrt(s);
  if (n > maxNorm && n > 0) {
    float k = static_cast<float>(maxNorm / n);
    for (float& v : g) v *= k;
  }
}

void writeVec(std::ofstream& f, const char* name, const std::vector<float>& v) {
  f << name << ' ' << v.size();
  for (float x : v) f << ' ' << x;
  f << '\n';
}

void writeInts(std::ofstream& f, const char* name, const std::vector<int>& v) {
  f << name << ' ' << v.size();
  for (int x : v) f << ' ' << x;
  f << '\n';
}

template <class T>
bool readVec(std::ifstream& f, const char* name, std::vector<T>& v) {
  std::string key;
  size_t n = 0;
  if (!(f >> key >> n) || key != name || n > 100000000) return false;
  v.assign(n, T());
  for (size_t i = 0; i < n; ++i)
    if (!(f >> v[i])) return false;
  return true;
}

template <class T>
bool readScalar(std::ifstream& f, const char* name, T& v) {
  std::string key;
  return (f >> key >> v) && key == name;
}
}  // namespace

// ---------------------------------------------------------------- DenseNet

void DenseNet::init(const std::vector<int>& layerSizes, bool linearOut, unsigned seed) {
  Mlp m(layerSizes);
  m.initRandom(seed);
  sizes = layerSizes;
  params = m.params();
  linearOutput = linearOut;
}

std::vector<float> DenseNet::forward(const std::vector<float>& input, std::vector<std::vector<float>>* acts) const {
  if (sizes.empty() || static_cast<int>(input.size()) != sizes.front())
    throw std::invalid_argument("DenseNet: wrong input size");
  std::vector<float> x = input, y;
  if (acts) {
    acts->clear();
    acts->push_back(x);
  }
  const float* w = params.data();
  for (size_t l = 0; l + 1 < sizes.size(); ++l) {
    int in = sizes[l], out = sizes[l + 1];
    const float* b = w + in * out;
    const bool last = l + 2 == sizes.size();
    y.assign(static_cast<size_t>(out), 0.0f);
    for (int j = 0; j < out; ++j) {
      float sum = b[j];  // same order as Mlp::forward, so the policy gives identical outputs
      for (int i = 0; i < in; ++i) sum += w[j * in + i] * x[static_cast<size_t>(i)];
      y[static_cast<size_t>(j)] = (last && linearOutput) ? sum : portableTanh(sum);
    }
    w = b + out;
    x.swap(y);
    if (acts) acts->push_back(x);
  }
  return x;
}

void DenseNet::backward(const std::vector<std::vector<float>>& acts, const std::vector<float>& dOut,
                        std::vector<float>& grad) const {
  if (grad.size() != params.size()) grad.assign(params.size(), 0.0f);
  // Offsets of each layer's weights.
  std::vector<size_t> off(sizes.size(), 0);
  for (size_t l = 0; l + 1 < sizes.size(); ++l)
    off[l + 1] = off[l] + static_cast<size_t>(sizes[l]) * sizes[l + 1] + sizes[l + 1];
  std::vector<float> d = dOut, dPrev;
  for (size_t l = sizes.size() - 1; l-- > 0;) {
    int in = sizes[l], out = sizes[l + 1];
    const bool last = l + 2 == sizes.size();
    const std::vector<float>& y = acts[l + 1];
    const std::vector<float>& x = acts[l];
    // Through the activation: tanh' = 1 - y^2.
    if (!(last && linearOutput))
      for (int j = 0; j < out; ++j) d[static_cast<size_t>(j)] *= 1.0f - y[static_cast<size_t>(j)] * y[static_cast<size_t>(j)];
    const float* w = params.data() + off[l];
    float* gw = grad.data() + off[l];
    float* gb = gw + in * out;
    dPrev.assign(static_cast<size_t>(in), 0.0f);
    for (int j = 0; j < out; ++j) {
      float dj = d[static_cast<size_t>(j)];
      gb[j] += dj;
      for (int i = 0; i < in; ++i) {
        gw[j * in + i] += dj * x[static_cast<size_t>(i)];
        dPrev[static_cast<size_t>(i)] += dj * w[j * in + i];
      }
    }
    d.swap(dPrev);
  }
}

void Adam::step(std::vector<float>& p, const std::vector<float>& g) {
  if (m.size() != p.size()) {
    m.assign(p.size(), 0.0f);
    v.assign(p.size(), 0.0f);
  }
  ++t;
  const double c1 = 1.0 - std::pow(double(b1), double(t)), c2 = 1.0 - std::pow(double(b2), double(t));
  for (size_t i = 0; i < p.size(); ++i) {
    m[i] = b1 * m[i] + (1 - b1) * g[i];
    v[i] = b2 * v[i] + (1 - b2) * g[i] * g[i];
    p[i] -= static_cast<float>(lr * (m[i] / c1) / (std::sqrt(v[i] / c2) + eps));
  }
}

float gaussianLogp(const std::vector<float>& a, const std::vector<float>& mean, const std::vector<float>& logStd) {
  float lp = 0;
  for (size_t i = 0; i < a.size(); ++i) {
    float z = (a[i] - mean[i]) / std::exp(logStd[i]);
    lp += -0.5f * z * z - logStd[i] - 0.5f * kLog2Pi;
  }
  return lp;
}

double validationScore(const ExamResult& r) {
  int eps = r.all.episodes + r.staticMazes.episodes;
  return eps ? double(r.all.goals + r.staticMazes.goals) / eps : 0.0;
}

// ---------------------------------------------------------------- state file

std::vector<float> PpoState::mirrorObs(const std::vector<float>& x) const {
  std::vector<float> m(x.size());
  for (size_t i = 0; i < x.size(); ++i) m[i] = mirrorSign[i] * x[static_cast<size_t>(mirrorPerm[i])];
  return m;
}

std::vector<float> PpoState::policyMean(const std::vector<float>& x, std::vector<std::vector<float>>* a,
                                        std::vector<std::vector<float>>* b) const {
  if (!symmetric()) return policy.forward(x, a);
  std::vector<float> z = policy.forward(x, a), zm = policy.forward(mirrorObs(x), b);
  for (size_t j = 0; j < z.size(); ++j) z[j] = portableTanh(0.5f * (z[j] + mirrorActionSign[j] * zm[j]));
  return z;
}

void PpoState::policyBackward(const std::vector<std::vector<float>>& a, const std::vector<std::vector<float>>& b,
                              const std::vector<float>& mean, const std::vector<float>& dMean,
                              std::vector<float>& grad) const {
  if (!symmetric()) {
    policy.backward(a, dMean, grad);
    return;
  }
  std::vector<float> dz(dMean.size()), dzm(dMean.size());
  for (size_t j = 0; j < dMean.size(); ++j) {
    dz[j] = 0.5f * dMean[j] * (1.0f - mean[j] * mean[j]);
    dzm[j] = mirrorActionSign[j] * dz[j];
  }
  policy.backward(a, dz, grad);
  policy.backward(b, dzm, grad);
}

Mlp PpoState::policyMlp() const {
  if (!symmetric()) {
    Mlp m(policy.sizes);
    m.params() = policy.params;
    return m;
  }
  // Two copies side by side: the first layer's second copy reads the mirrored inputs (its weight on input
  // k collects every i with mirrorPerm[i] = k, times mirrorSign[i]); hidden layers are block-diagonal; the
  // output adds 0.5 * z + 0.5 * actionSign * z_mirror before the tanh.
  const std::vector<int>& s = policy.sizes;
  std::vector<int> big = s;
  for (size_t l = 1; l + 1 < big.size(); ++l) big[l] *= 2;
  Mlp m(big);
  std::vector<float>& P = m.params();
  std::fill(P.begin(), P.end(), 0.0f);
  size_t src = 0, dst = 0;
  for (size_t l = 0; l + 1 < s.size(); ++l) {
    const int in = s[l], out = s[l + 1], bigIn = big[l], bigOut = big[l + 1];
    const float* W = policy.params.data() + src;
    const float* Bv = W + static_cast<size_t>(in) * out;
    float* BW = P.data() + dst;
    float* BB = BW + static_cast<size_t>(bigIn) * bigOut;
    const bool first = l == 0, last = l + 2 == s.size();
    for (int j = 0; j < out; ++j)
      for (int i = 0; i < in; ++i) {
        const float w = W[j * in + i];
        if (last) {
          BW[j * bigIn + i] = 0.5f * w;
          BW[j * bigIn + in + i] = 0.5f * mirrorActionSign[static_cast<size_t>(j)] * w;
        } else if (first) {
          BW[j * bigIn + i] = w;
          BW[(out + j) * bigIn + mirrorPerm[static_cast<size_t>(i)]] += mirrorSign[static_cast<size_t>(i)] * w;
        } else {
          BW[j * bigIn + i] = w;
          BW[(out + j) * bigIn + in + i] = w;
        }
      }
    for (int j = 0; j < out; ++j) {
      if (last) {
        BB[j] = 0.5f * Bv[j] * (1.0f + mirrorActionSign[static_cast<size_t>(j)]);
      } else {
        BB[j] = Bv[j];
        BB[out + j] = Bv[j];
      }
    }
    src += static_cast<size_t>(in) * out + out;
    dst += static_cast<size_t>(bigIn) * bigOut + bigOut;
  }
  return m;
}

bool PpoState::save(const std::string& path, std::string& error) const {
  makeParentDir(path);
  const std::string tmp = path + ".tmp";
  {
    std::ofstream f(tmp);
    if (!f) {
      error = "cannot write " + tmp;
      return false;
    }
    f.precision(9);
    f << "felix-ppo-state 1\n";
    f << "iteration " << iteration << "\nenv_steps " << envSteps << "\nseconds " << seconds << "\n";
    f << "best_validation " << bestValidation << "\nbest_iteration " << bestIteration << "\n";
    writeInts(f, "policy_sizes", policy.sizes);
    writeVec(f, "policy_params", policy.params);
    writeVec(f, "log_std", logStd);
    writeInts(f, "value_sizes", value.sizes);
    writeVec(f, "value_params", value.params);
    f << "policy_adam_t " << policyOpt.t << '\n';
    writeVec(f, "policy_adam_m", policyOpt.m);
    writeVec(f, "policy_adam_v", policyOpt.v);
    f << "value_adam_t " << valueOpt.t << '\n';
    writeVec(f, "value_adam_m", valueOpt.m);
    writeVec(f, "value_adam_v", valueOpt.v);
    f << "episodes " << episodesStarted.size();
    for (long long n : episodesStarted) f << ' ' << n;
    f << '\n';
    if (symmetric()) {
      f << "mirror 1\n";
      writeInts(f, "mirror_perm", mirrorPerm);
      writeVec(f, "mirror_sign", mirrorSign);
      writeVec(f, "mirror_action_sign", mirrorActionSign);
    }
    f << "end\n";
    if (!f) {
      error = "error writing " + tmp;
      return false;
    }
  }
  std::error_code ec;
  std::filesystem::rename(tmp, path, ec);  // atomic: a crash never leaves a half-written state
  if (ec) {
    error = "cannot rename " + tmp + " to " + path + ": " + ec.message();
    return false;
  }
  return true;
}

bool PpoState::load(const std::string& path, std::string& error) {
  std::ifstream f(path);
  if (!f) {
    error = "cannot read PPO state " + path;
    return false;
  }
  std::string magic, end;
  int version = 0;
  PpoState s;
  bool ok = (f >> magic >> version) && magic == "felix-ppo-state" && version == 1 &&
            readScalar(f, "iteration", s.iteration) && readScalar(f, "env_steps", s.envSteps) &&
            readScalar(f, "seconds", s.seconds) && readScalar(f, "best_validation", s.bestValidation) &&
            readScalar(f, "best_iteration", s.bestIteration) && readVec(f, "policy_sizes", s.policy.sizes) &&
            readVec(f, "policy_params", s.policy.params) && readVec(f, "log_std", s.logStd) &&
            readVec(f, "value_sizes", s.value.sizes) && readVec(f, "value_params", s.value.params) &&
            readScalar(f, "policy_adam_t", s.policyOpt.t) && readVec(f, "policy_adam_m", s.policyOpt.m) &&
            readVec(f, "policy_adam_v", s.policyOpt.v) && readScalar(f, "value_adam_t", s.valueOpt.t) &&
            readVec(f, "value_adam_m", s.valueOpt.m) && readVec(f, "value_adam_v", s.valueOpt.v) &&
            readVec(f, "episodes", s.episodesStarted) && (f >> end);
  if (ok && end == "mirror") {
    int mv = 0;
    ok = (f >> mv) && readVec(f, "mirror_perm", s.mirrorPerm) && readVec(f, "mirror_sign", s.mirrorSign) &&
         readVec(f, "mirror_action_sign", s.mirrorActionSign) && (f >> end);
    s.policy.linearOutput = true;
  }
  ok = ok && end == "end";
  if (ok)
    ok = s.policy.sizes.size() >= 2 && s.policy.params.size() == Mlp::paramCountFor(s.policy.sizes) &&
         s.value.sizes.size() >= 2 && s.value.params.size() == Mlp::paramCountFor(s.value.sizes) &&
         static_cast<int>(s.logStd.size()) == s.policy.sizes.back();
  if (!ok) {
    error = "PPO state " + path + " is damaged or not a PPO state file";
    return false;
  }
  s.value.linearOutput = true;
  s.policyOpt.lr = policyOpt.lr;
  s.valueOpt.lr = valueOpt.lr;
  *this = std::move(s);
  return true;
}

// ---------------------------------------------------------------- trainer

PpoTrainer::PpoTrainer(std::vector<IEnvironment*> envs, PpoConfig cfg) : envs_(std::move(envs)), cfg_(std::move(cfg)) {
  if (envs_.empty()) throw std::invalid_argument("PpoTrainer needs at least one environment");
  if (!cfg_.family.empty() && mazes(envs_[0]).mazeDifficulties(cfg_.family) <= 0)
    throw std::runtime_error("the simulator has no '" + cfg_.family + "' mazes");
  if (mazes(envs_[0]).mazeDifficulties("") <= 0) throw std::runtime_error("the simulator has no maze generator");
  runs_.resize(envs_.size());
}

void PpoTrainer::initState() {
  const int nIn = cfg_.obsInputs > 0 ? cfg_.obsInputs : envs_[0]->obsSize();
  const int nOut = envs_[0]->actionSize();
  st_ = PpoState();
  std::vector<int> ps = {nIn};
  ps.insert(ps.end(), cfg_.policyHidden.begin(), cfg_.policyHidden.end());
  ps.push_back(nOut);
  st_.policy.init(ps, false, cfg_.seed);
  if (!cfg_.initModel.empty()) {
    Mlp m;
    std::string err;
    if (!Mlp::load(cfg_.initModel, m, err)) throw std::runtime_error(err);
    if (m.inputSize() < nIn) m = m.withMoreInputs(nIn);
    if (m.outputSize() < nOut) m = m.withMoreOutputs(nOut);  // e.g. add strafe to a [forward, turn] model
    std::vector<int> wide(m.layerSizes().begin() + 1, m.layerSizes().end() - 1);
    bool widen = wide.size() == cfg_.policyHidden.size();
    for (size_t l = 0; widen && l < wide.size(); ++l) {
      if (cfg_.policyHidden[l] > wide[l]) wide[l] = cfg_.policyHidden[l];
    }
    if (widen && wide != std::vector<int>(m.layerSizes().begin() + 1, m.layerSizes().end() - 1))
      m = m.withWiderHidden(wide, cfg_.seed + 3);  // e.g. 16,16 -> 32,32 for the 112-value observation
    if (m.inputSize() != nIn || m.outputSize() != nOut)
      throw std::runtime_error(cfg_.initModel + " does not fit " + std::to_string(nIn) + " inputs / " +
                               std::to_string(nOut) + " outputs");
    st_.policy.sizes = m.layerSizes();
    st_.policy.params = m.params();
  }
  if (!cfg_.mirrorPerm.empty()) {
    if (static_cast<int>(cfg_.mirrorPerm.size()) != nIn || static_cast<int>(cfg_.mirrorActionSign.size()) != nOut)
      throw std::runtime_error("the mirror does not fit " + std::to_string(nIn) + " inputs / " + std::to_string(nOut) + " outputs");
    // Same weights, the tanh moves outside the two passes: an --init model starts as its own mirror average.
    st_.policy.linearOutput = true;
    st_.mirrorPerm = cfg_.mirrorPerm;
    st_.mirrorSign = cfg_.mirrorSign;
    st_.mirrorActionSign = cfg_.mirrorActionSign;
  }
  std::vector<int> vs = {nIn};
  vs.insert(vs.end(), cfg_.valueHidden.begin(), cfg_.valueHidden.end());
  vs.push_back(1);
  st_.value.init(vs, true, cfg_.seed + 7);
  // Small last layer for the critic: it starts by predicting ~0.
  size_t lastW = st_.value.params.size() - static_cast<size_t>(vs[vs.size() - 2]) - 1;
  for (size_t i = lastW; i < st_.value.params.size(); ++i) st_.value.params[i] *= 0.1f;
  st_.logStd.assign(static_cast<size_t>(nOut), std::log(cfg_.initStd));
  st_.episodesStarted.assign(envs_.size(), 0);
}

void PpoTrainer::startEpisode(size_t e) {
  EnvRun& run = runs_[e];
  long long n, mazeIdx;
  if (cfg_.retryLimit > 0) {
    // Retry until solved: a new maze only after reaching the goal (or retryLimit failed attempts).
    if (run.mazeIdx < 0 || run.lastSolved || run.attempts >= cfg_.retryLimit) {
      run.mazeIdx = st_.episodesStarted[e]++;
      run.attempts = 0;
    }
    ++run.attempts;
    mazeIdx = run.mazeIdx;
    n = mazeIdx * 64 + run.attempts;  // another start heading at every attempt
  } else {
    n = st_.episodesStarted[e]++;
    mazeIdx = n / std::max(1, cfg_.mazeRepeats);
  }
  long long mazeSeed = kPpoSeedBase + (static_cast<long long>(cfg_.seed) - 1) * kPpoSeedsPerRun +
                       static_cast<long long>(e) * kPpoSeedsPerEnv + mazeIdx;
  Rng pick(mix(static_cast<std::uint64_t>(mazeSeed)));
  std::string family = cfg_.family;
  int difficulty = 1;
  if (family.empty() || pick.uniform() < cfg_.staticShare) {
    family = "";
    difficulty = 1 + static_cast<int>(pick.uniform() * float(mazes(envs_[e]).mazeDifficulties("")));
  } else {
    int maxD = mazes(envs_[e]).mazeDifficulties(family);
    float total = 0;
    for (int d = 0; d < maxD && d < static_cast<int>(cfg_.difficultyWeights.size()); ++d)
      total += cfg_.difficultyWeights[static_cast<size_t>(d)];
    float u = pick.uniform() * total;
    for (difficulty = 1; difficulty < maxD && difficulty <= static_cast<int>(cfg_.difficultyWeights.size()); ++difficulty) {
      u -= cfg_.difficultyWeights[static_cast<size_t>(difficulty - 1)];
      if (u < 0) break;
    }
  }
  mazes(envs_[e]).useMaze(mazeSeed, difficulty, family);
  static const char* kPlain[] = {"", "Easy", "Medium", "Narrow", "Hard", "Expert"};
  run.kind = family == "moving" ? "Moving " + std::to_string(difficulty)
                                : std::string("plain ") + (difficulty >= 1 && difficulty <= 5 ? kPlain[difficulty] : "?");
  run.start.clear();
  run.steps = 0;
  if (cfg_.nearGoalShare > 0 && pick.uniform() < cfg_.nearGoalShare) {
    mazes(envs_[e]).startNearGoalNext(1.0 + pick.uniform() * (cfg_.nearGoalMax - 1.0));
    run.start = "near goal";
  } else if (cfg_.dodgeShare > 0 && family == "moving" && pick.uniform() < cfg_.dodgeShare) {
    mazes(envs_[e]).startDodgeNext();
    run.start = "dodge";
  }
  run.obs = envs_[e]->reset(static_cast<unsigned>(n % 100000) + 1);
  run.active = true;
  run.ret = 0;
  run.rngState = mix(static_cast<std::uint64_t>(mazeSeed) * 3 + static_cast<std::uint64_t>(n));
}

// Live report: adds one batch's report counters to another.
void addReport(PpoBatchStats& to, const PpoBatchStats& from) {
  to.steps += from.steps;
  for (int i = 0; i < 7; ++i) to.ctrl[i] += from.ctrl[i];
  to.goalSeconds += from.goalSeconds;
  for (const auto& [k, v] : from.byKind)
    for (size_t i = 0; i < 3; ++i) to.byKind[k][i] += v[i];
  to.finished.insert(to.finished.end(), from.finished.begin(), from.finished.end());
}

namespace {
// The readable live report printed every few minutes during training.
void printReport(const PpoBatchStats& r, int fromIter, int toIter, double minutes, double bestVal, int bestIter) {
  int g = 0, c = 0, t = 0;
  for (const auto& [k, v] : r.byKind) { g += v[0]; c += v[1]; t += v[2]; }
  const int n = std::max(1, g + c + t);
  const double s = static_cast<double>(std::max(1LL, r.steps));
  std::printf("\n================ LIVE REPORT  (iterations %d-%d, last %.1f min, %d training drives) ================\n",
              fromIter, toIter, minutes, g + c + t);
  std::printf("  Results:   %d goal (%.0f%%)   %d crash (%.0f%%)   %d timeout (%.0f%%)   average time to goal %.1f s\n",
              g, 100.0 * g / n, c, 100.0 * c / n, t, 100.0 * t / n, g ? r.goalSeconds / g : 0.0);
  std::printf("  By maze:  ");
  int col = 0;
  for (const auto& [k, v] : r.byKind) {
    const int m = v[0] + v[1] + v[2];
    if (col > 0 && col % 3 == 0) std::printf("\n           ");
    std::printf("  %s %d/%d goal (%.0f%%)", k.c_str(), v[0], m, m ? 100.0 * v[0] / m : 0.0);
    ++col;
  }
  std::printf("\n  Controls (share of decisions):  forward %.0f%%  back %.0f%%  turn L %.0f%%  turn R %.0f%%  "
              "slide L (A) %.0f%%  slide R (D) %.0f%%  nothing %.0f%%\n",
              100 * r.ctrl[0] / s, 100 * r.ctrl[1] / s, 100 * r.ctrl[2] / s, 100 * r.ctrl[3] / s, 100 * r.ctrl[4] / s,
              100 * r.ctrl[5] / s, 100 * r.ctrl[6] / s);
  std::printf("  Some recent drives:\n");
  const size_t first = r.finished.size() > 8 ? r.finished.size() - 8 : 0;
  for (size_t i = first; i < r.finished.size(); ++i) std::printf("    %s\n", r.finished[i].c_str());
  std::printf("  Best validation so far: %.1f%% (iteration %d). Training drives use exploration noise and practice starts,\n"
              "  so they look worse than the real tests.\n", 100.0 * bestVal, bestIter);
  std::printf("=====================================================================================================\n\n");
  std::fflush(stdout);
}
}  // namespace

std::vector<std::vector<PpoTrainer::Sample>> PpoTrainer::collect(PpoBatchStats& stats, const std::atomic<bool>* stop) {
  const size_t E = envs_.size();
  std::vector<std::vector<Sample>> out(E);
  std::vector<PpoBatchStats> per(E);
  std::vector<std::exception_ptr> errors(E);
  const float gamma = cfg_.gamma, lam = cfg_.lambda;
  auto work = [&](size_t e) {
    try {
      EnvRun& run = runs_[e];
      Rng noise(run.rngState ^ mix(static_cast<std::uint64_t>(st_.iteration) * 977 + e));
      const int T = cfg_.stepsPerEnv;
      std::vector<Sample> tr;
      tr.reserve(static_cast<size_t>(T));
      std::vector<float> values, rewards, nextTruncV;
      std::vector<char> done, trunc;
      for (int t = 0; t < T; ++t) {
        if (stop && *stop) break;
        if (!run.active) startEpisode(e);
        Sample s;
        s.obs = run.obs;
        std::vector<float> mean = st_.policyMean(s.obs);
        {  // live report: which controls the policy chose (its mean action, before the exploration noise)
          PpoBatchStats& ps = per[e];
          const float f = mean[0], tu = mean.size() > 1 ? mean[1] : 0.0f, sl = mean.size() > 2 ? mean[2] : 0.0f;
          bool any = false;
          if (f > 0.3f) { ++ps.ctrl[0]; any = true; } else if (f < -0.3f) { ++ps.ctrl[1]; any = true; }
          if (tu < -0.3f) { ++ps.ctrl[2]; any = true; } else if (tu > 0.3f) { ++ps.ctrl[3]; any = true; }
          if (sl < -0.3f) { ++ps.ctrl[4]; any = true; } else if (sl > 0.3f) { ++ps.ctrl[5]; any = true; }
          if (!any) ++ps.ctrl[6];
          ++ps.steps;
          ++run.steps;
        }
        s.action.resize(mean.size());
        for (size_t i = 0; i < mean.size(); ++i) s.action[i] = mean[i] + std::exp(st_.logStd[i]) * noise.gaussian();
        s.logp = gaussianLogp(s.action, mean, st_.logStd);
        values.push_back(st_.value.forward(s.obs)[0]);
        std::vector<float> sent = s.action;
        for (float& v : sent) v = std::max(-1.0f, std::min(1.0f, v));
        StepResult r = envs_[e]->step(sent);
        const bool timeoutFail = cfg_.timeoutPenalty > 0 && !r.done && r.truncated && r.event == "timeout";
        const float reward = r.reward - (timeoutFail ? cfg_.timeoutPenalty : 0.0f);
        rewards.push_back(reward * cfg_.rewardScale);
        run.ret += reward;
        done.push_back(r.done || timeoutFail ? 1 : 0);
        trunc.push_back(!r.done && r.truncated && !timeoutFail ? 1 : 0);
        nextTruncV.push_back(trunc.back() ? st_.value.forward(r.obs)[0] : 0.0f);
        run.obs = r.obs;
        if (r.done || r.truncated) {
          run.active = false;
          PpoBatchStats& ps = per[e];
          ++ps.episodes;
          ps.sumReturn += run.ret;
          if (r.event == "goal") ++ps.goals;
          else if (r.event == "wall_hit") ++ps.wallHits;
          else if (r.event == "timeout") ++ps.timeouts;
          {  // live report
            const double secs = run.steps / 20.0;  // 20 control steps per simulated second
            const int slot = r.event == "goal" ? 0 : r.event == "wall_hit" ? 1 : 2;
            ++ps.byKind[run.kind][static_cast<size_t>(slot)];
            if (slot == 0) ps.goalSeconds += secs;
            if (ps.finished.size() < 2) {
              const char* what = slot == 0 ? "[GOAL]   " : slot == 1 ? (r.hit == "moving_wall" ? "[CRASH]  moving wall" : "[CRASH]  wall") : "[TIMEOUT]";
              char line[160];
              std::snprintf(line, sizeof line, "%-12s %-20s %6.1f s%s", run.kind.c_str(), what, secs,
                            run.start.empty() ? "" : ("   (" + run.start + " start)").c_str());
              ps.finished.push_back(line);
            }
          }
          run.lastSolved = r.event == "goal";
          if (cfg_.retryLimit > 0) {
            if (run.lastSolved) {
              ++ps.mazesSolved;
              ps.attemptsUsed += run.attempts;
              if (run.attempts == 1) ++ps.firstTry;
            } else if (run.attempts >= cfg_.retryLimit) {
              ++ps.gaveUp;
            }
          }
        }
        tr.push_back(std::move(s));
      }
      // Generalised advantage estimation, backwards in time.
      float lastV = run.active ? st_.value.forward(run.obs)[0] : 0.0f;  // unfinished episode: bootstrap
      float nextAdv = 0, nextV = lastV;
      for (size_t t = tr.size(); t-- > 0;) {
        if (done[t]) {
          nextV = 0;
          nextAdv = 0;
        } else if (trunc[t]) {
          nextV = nextTruncV[t];
          nextAdv = 0;
        }
        float delta = rewards[t] + gamma * nextV - values[t];
        float adv = delta + gamma * lam * nextAdv;
        tr[t].adv = adv;
        tr[t].ret = adv + values[t];
        nextAdv = adv;
        nextV = values[t];
      }
      out[e] = std::move(tr);
    } catch (...) {
      errors[e] = std::current_exception();
    }
  };
  std::vector<std::thread> threads;
  for (size_t e = 0; e < E; ++e) threads.emplace_back(work, e);
  for (std::thread& t : threads) t.join();
  for (const std::exception_ptr& err : errors)
    if (err) std::rethrow_exception(err);
  for (const PpoBatchStats& p : per) {
    stats.episodes += p.episodes;
    stats.goals += p.goals;
    stats.wallHits += p.wallHits;
    stats.timeouts += p.timeouts;
    stats.sumReturn += p.sumReturn;
    stats.mazesSolved += p.mazesSolved;
    stats.firstTry += p.firstTry;
    stats.attemptsUsed += p.attemptsUsed;
    stats.gaveUp += p.gaveUp;
    addReport(stats, p);
  }
  return out;
}

PpoBatchStats PpoTrainer::update(std::vector<Sample>& data, bool policyToo) {
  PpoBatchStats s;
  if (data.empty()) return s;
  // Normalised advantages (per batch).
  double mean = 0, sq = 0;
  for (const Sample& d : data) mean += d.adv;
  mean /= data.size();
  for (const Sample& d : data) sq += (d.adv - mean) * (d.adv - mean);
  float sd = static_cast<float>(std::sqrt(sq / data.size())) + 1e-8f;
  std::vector<float> advN(data.size());
  for (size_t i = 0; i < data.size(); ++i) advN[i] = static_cast<float>((data[i].adv - mean) / sd);

  st_.policyOpt.lr = cfg_.policyLr;
  st_.valueOpt.lr = cfg_.valueLr;
  const size_t nPol = st_.policy.params.size(), nAct = st_.logStd.size();
  std::vector<size_t> idx(data.size());
  std::iota(idx.begin(), idx.end(), 0);
  Rng shuffle(mix(static_cast<std::uint64_t>(st_.iteration) * 31 + cfg_.seed));
  std::vector<std::vector<float>> acts, actsMirror;
  for (int ep = 0; ep < cfg_.epochs; ++ep) {
    for (size_t i = idx.size(); i > 1; --i) std::swap(idx[i - 1], idx[shuffle.next() % i]);
    double klSum = 0, clipped = 0, pl = 0, vl = 0;
    for (size_t b0 = 0; b0 < idx.size(); b0 += static_cast<size_t>(cfg_.minibatch)) {
      size_t b1 = std::min(idx.size(), b0 + static_cast<size_t>(cfg_.minibatch));
      float B = static_cast<float>(b1 - b0);
      std::vector<float> gPol(nPol + nAct, 0.0f), gPolNet(nPol, 0.0f), gVal(st_.value.params.size(), 0.0f);
      std::vector<float> stdv(nAct);
      for (size_t i = 0; i < nAct; ++i) stdv[i] = std::exp(st_.logStd[i]);
      for (size_t k = b0; k < b1; ++k) {
        const Sample& d = data[idx[k]];
        const float A = advN[idx[k]];
        if (policyToo) {
          std::vector<float> mu = st_.policyMean(d.obs, &acts, &actsMirror);
          float lp = gaussianLogp(d.action, mu, st_.logStd);
          float ratio = std::exp(lp - d.logp);
          klSum += d.logp - lp;
          float surr1 = ratio * A, surr2 = std::max(1 - cfg_.clip, std::min(1 + cfg_.clip, ratio)) * A;
          pl += -std::min(surr1, surr2);
          bool active = surr1 <= surr2;  // the unclipped term is the minimum: it has a gradient
          if (!active) ++clipped;
          if (active) {
            float gLogp = -ratio * A / B;  // d(loss)/d(logp)
            std::vector<float> dMu(mu.size());
            for (size_t i = 0; i < mu.size(); ++i) {
              float diff = d.action[i] - mu[i];
              dMu[i] = gLogp * diff / (stdv[i] * stdv[i]);
              gPol[nPol + i] += gLogp * (diff * diff / (stdv[i] * stdv[i]) - 1.0f);
            }
            st_.policyBackward(acts, actsMirror, mu, dMu, gPolNet);
          }
        }
        std::vector<float> v = st_.value.forward(d.obs, &acts);
        float err = v[0] - d.ret;
        vl += 0.5 * err * err;
        st_.value.backward(acts, {err / B}, gVal);
      }
      if (policyToo) {
        std::copy(gPolNet.begin(), gPolNet.end(), gPol.begin());
        for (size_t i = 0; i < nAct; ++i) gPol[nPol + i] -= cfg_.entropyCoef;
        clipNorm(gPol, cfg_.maxGradNorm);
        std::vector<float> all = st_.policy.params;
        all.insert(all.end(), st_.logStd.begin(), st_.logStd.end());
        st_.policyOpt.step(all, gPol);
        std::copy(all.begin(), all.begin() + static_cast<long>(nPol), st_.policy.params.begin());
        for (size_t i = 0; i < nAct; ++i) st_.logStd[i] = std::max(-2.5f, std::min(0.0f, all[nPol + i]));
      }
      clipNorm(gVal, cfg_.maxGradNorm);
      st_.valueOpt.step(st_.value.params, gVal);
    }
    const double n = static_cast<double>(data.size());
    s.policyLoss = static_cast<float>(pl / n);
    s.valueLoss = static_cast<float>(vl / n);
    s.approxKl = static_cast<float>(klSum / n);
    s.clipFrac = static_cast<float>(clipped / n);
    s.epochsRun = ep + 1;
    if (policyToo && s.approxKl > cfg_.targetKl) break;  // moved far enough for this batch
  }
  return s;
}

const PpoState& PpoTrainer::train(const std::atomic<bool>* stop) {
  makeDir(cfg_.stateDir);
  const std::string latest = cfg_.stateDir + "/state_latest.txt", bestState = cfg_.stateDir + "/best_state.txt";
  std::string err;
  bool resumed = false;
  if (cfg_.resume && std::filesystem::exists(latest)) {
    if (!st_.load(latest, err)) throw std::runtime_error(err);
    if (st_.episodesStarted.size() != envs_.size()) st_.episodesStarted.resize(envs_.size(), 0);
    resumed = true;
    if (cfg_.verbose)
      std::printf("Resuming PPO from %s: iteration %d, %lld steps, best validation %.1f%% (iteration %d)\n",
                  latest.c_str(), st_.iteration, st_.envSteps, 100.0 * st_.bestValidation, st_.bestIteration);
  } else {
    initState();
  }
  if (st_.policy.sizes.front() != envs_[0]->obsSize())
    throw std::runtime_error("the policy has " + std::to_string(st_.policy.sizes.front()) + " inputs but the simulator sends " +
                             std::to_string(envs_[0]->obsSize()) + " (use the matching --obs)");
  makeParentDir(cfg_.logPath);
  const bool appendLog = resumed && std::filesystem::exists(cfg_.logPath);
  std::ofstream log(cfg_.logPath, appendLog ? std::ios::app : std::ios::trunc);
  if (!appendLog)
    log << "iteration,env_steps,seconds,episodes,goals,wall_hits,timeouts,mean_return,policy_loss,value_loss,"
           "approx_kl,clip_frac,epochs,std_forward,std_turn,val_score,val_moving,val_static,test_success,"
           "test_mazes,test_levels,test_static,saved,mazes_solved,first_try,attempts_per_solved,gave_up\n";

  auto t0 = std::chrono::steady_clock::now();
  const double secondsBefore = st_.seconds;
  auto elapsed = [&] { return secondsBefore + std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
  const bool testOn = cfg_.test.mazesPerDifficulty > 0 || cfg_.test.levelEpisodes > 0 || cfg_.test.staticMazes > 0;

  // Validation (decides what is saved) + the independent test (only logged).
  auto evaluate = [&](char* csvTail, size_t n) {
    Mlp net = st_.policyMlp();
    ExamResult v = runExam(envs_, net, cfg_.validation);
    double score = validationScore(v);
    bool saved = false;
    if (score > st_.bestValidation) {
      st_.bestValidation = score;
      st_.bestIteration = st_.iteration;
      std::string e2;
      makeParentDir(cfg_.modelPath);
      std::string tmp = cfg_.modelPath + ".tmp";
      if (!net.save(tmp, e2)) throw std::runtime_error(e2);
      std::filesystem::rename(tmp, cfg_.modelPath);
      if (!st_.save(bestState, e2)) throw std::runtime_error(e2);
      saved = true;
    }
    if (cfg_.verbose)
      std::printf("  VALIDATION (picks the saved model): moving %.1f%% (%d/%d), plain %d/%d, score %.1f%%%s\n",
                  100.0 * v.all.successRate(), v.all.goals, v.all.episodes, v.staticMazes.goals, v.staticMazes.episodes,
                  100.0 * score, saved ? "  -> saved" : "");
    std::string testCols = ",,,";
    if (testOn) {
      ExamResult t = runExam(envs_, net, cfg_.test);
      if (cfg_.verbose) std::printf("  TEST (independent, never used for decisions):\n%s", t.table().c_str());
      char b[96];
      std::snprintf(b, sizeof b, "%.4f,%.4f,%.4f,%.4f", t.all.successRate(), t.mazes.successRate(), t.levels.successRate(),
                    t.staticMazes.successRate());
      testCols = b;
    } else {
      testCols = ",,,";
    }
    for (auto& r : runs_) r.active = false;  // the exams used the simulators: training episodes restart
    std::snprintf(csvTail, n, "%.4f,%.4f,%.4f,%s,%d", score, v.all.successRate(), v.staticMazes.successRate(),
                  testCols.c_str(), saved ? 1 : 0);
  };

  char tail[256];
  if (!resumed) {
    if (cfg_.verbose) std::printf("Iteration 0 (the starting model):\n");
    evaluate(tail, sizeof tail);
    log << "0,0,0,,,,,,,,,,," << std::exp(st_.logStd[0]) << ',' << std::exp(st_.logStd.back()) << ',' << tail << ",,,,\n";
    log.flush();
  }
  for (auto& r : runs_) r.active = false;  // episodes always start fresh after (re)starting
  PpoBatchStats report;                     // live report since the last print
  int reportFrom = st_.iteration + 1;
  auto reportT0 = std::chrono::steady_clock::now();

  // --minutes limits THIS session (a resumed run does not count the earlier sessions' time).
  auto sessionSeconds = [&] { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
  while (st_.iteration < cfg_.maxIterations && !(stop && *stop) && !(cfg_.maxSeconds > 0 && sessionSeconds() >= cfg_.maxSeconds)) {
    PpoBatchStats stats;
    auto perEnv = collect(stats, stop);
    if (stop && *stop) break;
    std::vector<Sample> data;
    for (auto& v : perEnv) {
      st_.envSteps += static_cast<long long>(v.size());
      for (auto& s : v) data.push_back(std::move(s));
    }
    const bool policyToo = st_.iteration >= cfg_.criticWarmup;
    PpoBatchStats u = update(data, policyToo);
    ++st_.iteration;
    st_.seconds = elapsed();
    stats.policyLoss = u.policyLoss;
    stats.valueLoss = u.valueLoss;
    stats.approxKl = u.approxKl;
    stats.clipFrac = u.clipFrac;
    stats.epochsRun = u.epochsRun;
    last_ = stats;
    if (cfg_.verbose)
      std::printf("iter %4d  episodes %4d  goals %3d  hits %3d  timeouts %3d  return %6.2f  kl %.4f  clip %.2f  "
                  "std %.2f/%.2f  vloss %.4f%s  steps %lld  %.0fs\n",
                  st_.iteration, stats.episodes, stats.goals, stats.wallHits, stats.timeouts,
                  stats.episodes ? stats.sumReturn / stats.episodes : 0.0, stats.approxKl, stats.clipFrac,
                  std::exp(st_.logStd[0]), std::exp(st_.logStd.back()), stats.valueLoss,
                  policyToo ? "" : "  (critic warm-up)", st_.envSteps, st_.seconds);
    if (cfg_.verbose && cfg_.retryLimit > 0)
      std::printf("          retry mode: %d mazes solved (%d at the first attempt, %.2f attempts each), %d given up after %d attempts\n",
                  stats.mazesSolved, stats.firstTry, stats.mazesSolved ? double(stats.attemptsUsed) / stats.mazesSolved : 0.0,
                  stats.gaveUp, cfg_.retryLimit);
    addReport(report, stats);
    const double sinceReport = std::chrono::duration<double>(std::chrono::steady_clock::now() - reportT0).count();
    if (cfg_.verbose && cfg_.reportSeconds > 0 && sinceReport >= cfg_.reportSeconds) {
      printReport(report, reportFrom, st_.iteration, sinceReport / 60.0, st_.bestValidation, st_.bestIteration);
      report = PpoBatchStats();
      reportFrom = st_.iteration + 1;
      reportT0 = std::chrono::steady_clock::now();
    }
    std::fflush(stdout);
    std::string valCols = ",,,,,,,0";
    if (st_.iteration % cfg_.validateEvery == 0) {
      evaluate(tail, sizeof tail);
      valCols = tail;
    }
    char row[384];
    std::snprintf(row, sizeof row, "%d,%lld,%.1f,%d,%d,%d,%d,%.3f,%.5f,%.5f,%.5f,%.3f,%d,%.4f,%.4f,", st_.iteration,
                  st_.envSteps, st_.seconds, stats.episodes, stats.goals, stats.wallHits, stats.timeouts,
                  stats.episodes ? stats.sumReturn / stats.episodes : 0.0, stats.policyLoss, stats.valueLoss,
                  stats.approxKl, stats.clipFrac, stats.epochsRun, std::exp(st_.logStd[0]), std::exp(st_.logStd.back()));
    char retry[96] = ",,,,";
    if (cfg_.retryLimit > 0)
      std::snprintf(retry, sizeof retry, ",%d,%d,%.2f,%d", stats.mazesSolved, stats.firstTry,
                    stats.mazesSolved ? double(stats.attemptsUsed) / stats.mazesSolved : 0.0, stats.gaveUp);
    log << row << valCols << retry << '\n';
    log.flush();
    // Checkpoints: the latest state every iteration, a numbered snapshot now and then (only the newest few kept).
    if (!st_.save(latest, err)) throw std::runtime_error(err);
    if (cfg_.snapshotEvery > 0 && st_.iteration % cfg_.snapshotEvery == 0) {
      char name[64];
      std::snprintf(name, sizeof name, "/state_iter%05d.txt", st_.iteration);
      if (!st_.save(cfg_.stateDir + name, err)) throw std::runtime_error(err);
      std::vector<std::filesystem::path> snaps;
      for (const auto& entry : std::filesystem::directory_iterator(cfg_.stateDir)) {
        std::string fn = entry.path().filename().string();
        if (entry.is_regular_file() && fn.rfind("state_iter", 0) == 0 && fn.size() == 19 &&
            fn.compare(fn.size() - 4, 4, ".txt") == 0)
          snaps.push_back(entry.path());
      }
      std::sort(snaps.begin(), snaps.end());
      for (size_t i = 0; i + static_cast<size_t>(std::max(1, cfg_.keepSnapshots)) < snaps.size(); ++i) {
        std::error_code ec;
        std::filesystem::remove(snaps[i], ec);
      }
    }
  }
  st_.seconds = elapsed();
  if (!st_.save(latest, err)) throw std::runtime_error(err);
  return st_;
}

}  // namespace rl
