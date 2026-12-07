// felix_driver_ppo: driver plan stage 5. PPO on the DRIVER (driver_obs.gd: 30 inputs -> forward, strafe, turn), starting
// from the DAgger driver, with a pull towards that start model (the "stay near the teacher" term of the plan):
// loss += anchor * |mean(obs) - start(obs)|^2 on every training state. The worlds are Godot driver servers
// (frc_sim/tests/driver_server.gd, one per port). Uses ppo.h's networks, Adam and Gaussian policy.
//
//   felix_driver_ppo --init models/driver/driver_dag2.txt --out models/driver/driver_ppo.txt
//                    [--port 9500 --servers 7] [--minutes 60] [--steps 1024] [--anchor 1] [--std 0.15] [--lr 1e-4]
//                    [--validate-every 5] [--seed 1] [--log logs/driver_ppo.csv]
//
// Validation (picks the saved model): the mean policy on worlds 9000-9039 (4 goals each), scored like
// driver_gym.gd: -(seconds per goal, a miss counts 25, + 5 x contact seconds) per goal; higher is better.
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <numeric>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include "mlp.h"
#include "net.h"
#include "ppo.h"
#include "rng.h"

using namespace rl;

namespace {

constexpr int kObs = 30, kAct = 3;
constexpr float kDt = 0.02f;         // physics tick (s)
constexpr float kMaxGoalS = 25.0f;   // driver_gym.gd MAX_GOAL_S

struct Reply {
  std::vector<float> obs;
  float reward = 0, contact = 0, tGoal = 0;
  int event = 0;
  bool worldDone = false;
};

struct World {
  net::Socket sock;
  int port = 0;
  std::vector<float> obs;
  long long nextSeed = 0;

  std::vector<float> ask(const std::string& line, size_t expect) {
    std::string err, reply;
    if (!sock.sendLine(line, err) || !sock.readLine(reply, 60000, err))
      throw std::runtime_error("driver server :" + std::to_string(port) + ": " + err);
    std::istringstream in(reply);
    std::vector<float> v;
    float x;
    while (in >> x) v.push_back(x);
    if (v.size() != expect) throw std::runtime_error("driver server :" + std::to_string(port) + ": bad reply '" + reply.substr(0, 60) + "'");
    return v;
  }
  void reset(long long seed) { obs = ask("reset " + std::to_string(seed), kObs); }
  Reply step(const std::vector<float>& a) {
    char line[96];
    std::snprintf(line, sizeof line, "step %.5f %.5f %.5f", a[0], a[1], a[2]);
    std::vector<float> v = ask(line, kObs + 5);
    Reply r;
    r.obs.assign(v.begin(), v.begin() + kObs);
    r.reward = v[kObs];
    r.event = static_cast<int>(v[kObs + 1]);
    r.contact = v[kObs + 2];
    r.tGoal = v[kObs + 3];
    r.worldDone = v[kObs + 4] > 0.5f;
    return r;
  }
};

struct Sample {
  std::vector<float> obs, action, teacher;
  float logp = 0, adv = 0, ret = 0;
};

struct Stats {
  int goals = 0, reached = 0, timeouts = 0;
  double sumTime = 0, contactTicks = 0, sumReward = 0;
  void add(const Stats& o) {
    goals += o.goals; reached += o.reached; timeouts += o.timeouts;
    sumTime += o.sumTime; contactTicks += o.contactTicks; sumReward += o.sumReward;
  }
  double score() const { return -(sumTime + (goals - reached) * kMaxGoalS + 5.0 * contactTicks * kDt) / std::max(goals, 1); }
};

void count(Stats& s, const Reply& r) {
  s.contactTicks += r.contact;
  s.sumReward += r.reward;
  if (r.event == 0) return;
  ++s.goals;
  if (r.event == 1) { ++s.reached; s.sumTime += r.tGoal; } else { ++s.timeouts; }
}

void clipNorm(std::vector<float>& g, float maxNorm) {
  double n = 0;
  for (float v : g) n += double(v) * v;
  n = std::sqrt(n);
  if (n > maxNorm) for (float& v : g) v = static_cast<float>(v * maxNorm / n);
}

// The LAST occurrence of an option wins (driver_ppo.sh passes defaults first, then yours).
std::string sarg(int argc, char** argv, const char* key, const std::string& def) {
  std::string v = def;
  for (int i = 1; i + 1 < argc; ++i) if (std::string(argv[i]) == key) v = argv[i + 1];
  return v;
}
double arg(int argc, char** argv, const char* key, double def) {
  std::string v = sarg(argc, argv, key, "");
  return v.empty() ? def : std::atof(v.c_str());
}

}  // namespace

int main(int argc, char** argv) {
  const std::string init = sarg(argc, argv, "--init", ""), out = sarg(argc, argv, "--out", "");
  if (init.empty() || out.empty()) {
    std::fprintf(stderr, "usage: felix_driver_ppo --init MODEL --out MODEL [--port 9500 --servers 7 --minutes 60 ...]\n");
    return 2;
  }
  const int port = static_cast<int>(arg(argc, argv, "--port", 9500)), servers = static_cast<int>(arg(argc, argv, "--servers", 7));
  const double minutes = arg(argc, argv, "--minutes", 60);
  const int maxIters = static_cast<int>(arg(argc, argv, "--iters", 1e9)), T = static_cast<int>(arg(argc, argv, "--steps", 1024));
  const float anchor = static_cast<float>(arg(argc, argv, "--anchor", 1.0));
  const int validateEvery = static_cast<int>(arg(argc, argv, "--validate-every", 5));
  const unsigned seed = static_cast<unsigned>(arg(argc, argv, "--seed", 1));
  const std::string logPath = sarg(argc, argv, "--log", "");
  const float gamma = 0.99f, lam = 0.95f, clip = 0.2f, targetKl = 0.015f, rewardScale = 0.3f;
  const int epochs = 6, minibatch = 512, criticWarmup = 3;
  // Threads for the PPO update (default: all hardware threads; the Godot worlds are idle while it runs).
  const size_t threads = static_cast<size_t>(std::max(1.0, arg(argc, argv, "--threads", std::max(1u, std::thread::hardware_concurrency()))));

  Mlp start;
  std::string err;
  if (!Mlp::load(init, start, err)) { std::fprintf(stderr, "error: %s\n", err.c_str()); return 1; }
  if (start.inputSize() != kObs || start.outputSize() != kAct) { std::fprintf(stderr, "error: %s is not a 30 -> 3 driver\n", init.c_str()); return 1; }
  PpoState st;
  st.policy.sizes = start.layerSizes();
  st.policy.params = start.params();
  DenseNet teacher = st.policy;  // frozen start model (the anchor)
  st.value.init({kObs, 64, 64, 1}, true, seed + 7);
  for (size_t i = st.value.params.size() - 65; i < st.value.params.size(); ++i) st.value.params[i] *= 0.1f;
  st.logStd.assign(kAct, std::log(static_cast<float>(arg(argc, argv, "--std", 0.15))));
  st.policyOpt.lr = static_cast<float>(arg(argc, argv, "--lr", 1e-4));
  st.valueOpt.lr = 1e-3f;

  std::vector<World> worlds(static_cast<size_t>(servers));
  for (int e = 0; e < servers; ++e) {
    World& w = worlds[size_t(e)];
    w.port = port + e;
    w.sock = net::Socket::connectTo("127.0.0.1", w.port, 20000, err);
    if (!w.sock.valid()) { std::fprintf(stderr, "error: driver server :%d: %s\n", w.port, err.c_str()); return 1; }
    w.nextSeed = 1000000LL * seed + 100000LL * e;
    w.reset(w.nextSeed++);
  }

  // Validation: worlds 9000-9039, mean policy, split over the servers.
  auto validate = [&](const DenseNet& pol) {
    std::vector<Stats> per(worlds.size());
    std::vector<std::thread> th;
    std::atomic<int> next{0};  // a free server takes the next world: no server waits while another runs its third
    for (size_t e = 0; e < worlds.size(); ++e)
      th.emplace_back([&, e] {
        World& w = worlds[e];
        for (int k; (k = next++) < 40;) {
          w.reset(9000 + static_cast<long long>(k));
          for (;;) {
            std::vector<float> a = pol.forward(w.obs);
            Reply r = w.step(a);
            count(per[e], r);
            if (r.worldDone) break;
            w.obs = r.obs;
          }
        }
        w.reset(w.nextSeed++);  // back to training worlds
      });
    for (std::thread& t : th) t.join();
    Stats s;
    for (const Stats& p : per) s.add(p);
    return s;
  };

  std::FILE* logf = logPath.empty() ? nullptr : std::fopen(logPath.c_str(), "a");
  if (logf) std::fprintf(logf, "iter,seconds,steps,train_goals,train_reached,train_reward,kl,val_score,val_reached,val_time,val_contact,saved\n");
  const auto t0 = std::chrono::steady_clock::now();
  auto secs = [&] { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
  Stats v = validate(st.policy);
  double best = v.score();
  if (!st.policyMlp().save(out, err)) { std::fprintf(stderr, "error: %s\n", err.c_str()); return 1; }
  std::printf("start %s: validation %.3f (reached %.1f%%, %.2f s/goal, contact %.2f s/goal), %d worlds\n", init.c_str(), best,
              100.0 * v.reached / std::max(v.goals, 1), v.sumTime / std::max(v.reached, 1), v.contactTicks * kDt / std::max(v.goals, 1), servers);
  std::fflush(stdout);

  long long totalSteps = 0;
  double tRoll = 0, tUpd = 0, tVal = 0;  // seconds spent collecting, updating, validating (since the last report)
  for (int it = 1; it <= maxIters && secs() < minutes * 60; ++it) {
    // ---- Collect T decisions per world, then GAE.
    double tc = secs();
    std::vector<std::vector<Sample>> batches(worlds.size());
    std::vector<Stats> per(worlds.size());
    std::vector<std::thread> th;
    for (size_t e = 0; e < worlds.size(); ++e)
      th.emplace_back([&, e] {
        World& w = worlds[e];
        Rng noise(seed * 7919u + static_cast<unsigned>(it) * 131u + static_cast<unsigned>(e));
        std::vector<Sample>& tr = batches[e];
        std::vector<float> values, rewards;
        std::vector<char> done;
        for (int t = 0; t < T; ++t) {
          Sample s;
          s.obs = w.obs;
          std::vector<float> mean = st.policy.forward(s.obs);
          s.action.resize(kAct);
          for (int i = 0; i < kAct; ++i) s.action[size_t(i)] = mean[size_t(i)] + std::exp(st.logStd[size_t(i)]) * noise.gaussian();
          s.logp = gaussianLogp(s.action, mean, st.logStd);
          values.push_back(st.value.forward(s.obs)[0]);
          std::vector<float> sent = s.action;
          for (float& x : sent) x = std::max(-1.0f, std::min(1.0f, x));
          Reply r = w.step(sent);
          count(per[e], r);
          rewards.push_back(r.reward * rewardScale);
          done.push_back(r.event != 0);  // a goal or a timeout ends the episode (the next goal starts fresh)
          w.obs = r.obs;
          tr.push_back(std::move(s));
        }
        float nextV = st.value.forward(w.obs)[0], nextAdv = 0;
        for (size_t t = tr.size(); t-- > 0;) {
          if (done[t]) { nextV = 0; nextAdv = 0; }
          float delta = rewards[t] + gamma * nextV - values[t];
          float adv = delta + gamma * lam * nextAdv;
          tr[t].adv = adv;
          tr[t].ret = adv + values[t];
          nextAdv = adv;
          nextV = values[t];
        }
      });
    for (std::thread& t : th) t.join();
    std::vector<Sample> data;
    Stats train;
    for (size_t e = 0; e < worlds.size(); ++e) {
      for (Sample& s : batches[e]) data.push_back(std::move(s));
      train.add(per[e]);
    }
    totalSteps += static_cast<long long>(data.size());
    tRoll += secs() - tc;
    tc = secs();
    {
      std::vector<std::thread> pool;
      for (size_t p = 0; p < threads; ++p)
        pool.emplace_back([&, p] { for (size_t k = p; k < data.size(); k += threads) data[k].teacher = teacher.forward(data[k].obs); });
      for (std::thread& t : pool) t.join();
    }

    // ---- PPO update (clipped objective + anchor to the start model), critic regression.
    const bool policyToo = it > criticWarmup;
    double mean = 0, sq = 0;
    for (const Sample& d : data) mean += d.adv;
    mean /= double(data.size());
    for (const Sample& d : data) sq += (d.adv - mean) * (d.adv - mean);
    const float sd = static_cast<float>(std::sqrt(sq / double(data.size()))) + 1e-8f;
    const size_t nPol = st.policy.params.size();
    std::vector<size_t> idx(data.size());
    std::iota(idx.begin(), idx.end(), size_t(0));
    Rng shuffle(seed * 31u + static_cast<unsigned>(it));
    double kl = 0;
    for (int ep = 0; ep < epochs; ++ep) {
      for (size_t i = idx.size(); i > 1; --i) std::swap(idx[i - 1], idx[shuffle.next() % i]);
      double klSum = 0;
      for (size_t b0 = 0; b0 < idx.size(); b0 += minibatch) {
        size_t b1 = std::min(idx.size(), b0 + minibatch);
        const float B = static_cast<float>(b1 - b0);
        // Each thread sums the gradients of its slice of the minibatch; slices are added in a fixed order (reproducible).
        const size_t P = std::min<size_t>(threads, b1 - b0);
        std::vector<std::vector<float>> tPol(P, std::vector<float>(nPol + kAct, 0.0f)), tNet(P, std::vector<float>(nPol, 0.0f)),
            tVal(P, std::vector<float>(st.value.params.size(), 0.0f));
        std::vector<double> tKl(P, 0.0);
        auto work = [&](size_t p) {
          std::vector<std::vector<float>> acts;
          std::vector<float>&gPol = tPol[p], &gNet = tNet[p], &gVal = tVal[p];
          for (size_t k = b0 + p; k < b1; k += P) {
            const Sample& d = data[idx[k]];
            if (policyToo) {
              std::vector<float> mu = st.policy.forward(d.obs, &acts);
              float lp = gaussianLogp(d.action, mu, st.logStd);
              float ratio = std::exp(lp - d.logp);
              tKl[p] += d.logp - lp;
              const float A = static_cast<float>((d.adv - mean) / sd);
              float surr1 = ratio * A, surr2 = std::max(1 - clip, std::min(1 + clip, ratio)) * A;
              std::vector<float> dMu(kAct, 0.0f);
              for (int i = 0; i < kAct; ++i) dMu[size_t(i)] = 2.0f * anchor * (mu[size_t(i)] - d.teacher[size_t(i)]) / B;
              if (surr1 <= surr2) {  // the unclipped term is the minimum: it has a gradient
                float gLogp = -ratio * A / B;
                for (int i = 0; i < kAct; ++i) {
                  float s2 = std::exp(2.0f * st.logStd[size_t(i)]), diff = d.action[size_t(i)] - mu[size_t(i)];
                  dMu[size_t(i)] += gLogp * diff / s2;
                  gPol[nPol + size_t(i)] += gLogp * (diff * diff / s2 - 1.0f);
                }
              }
              st.policy.backward(acts, dMu, gNet);
            }
            std::vector<float> vv = st.value.forward(d.obs, &acts);
            st.value.backward(acts, {(vv[0] - d.ret) / B}, gVal);
          }
        };
        std::vector<std::thread> pool;
        for (size_t p = 1; p < P; ++p) pool.emplace_back(work, p);
        work(0);
        for (std::thread& t : pool) t.join();
        std::vector<float>&gPol = tPol[0], &gNet = tNet[0], &gVal = tVal[0];
        klSum += tKl[0];
        for (size_t p = 1; p < P; ++p) {
          for (size_t i = 0; i < gPol.size(); ++i) gPol[i] += tPol[p][i];
          for (size_t i = 0; i < gNet.size(); ++i) gNet[i] += tNet[p][i];
          for (size_t i = 0; i < gVal.size(); ++i) gVal[i] += tVal[p][i];
          klSum += tKl[p];
        }
        if (policyToo) {
          std::copy(gNet.begin(), gNet.end(), gPol.begin());
          clipNorm(gPol, 0.5f);
          std::vector<float> all = st.policy.params;
          all.insert(all.end(), st.logStd.begin(), st.logStd.end());
          st.policyOpt.step(all, gPol);
          std::copy(all.begin(), all.begin() + static_cast<long>(nPol), st.policy.params.begin());
          for (int i = 0; i < kAct; ++i) st.logStd[size_t(i)] = std::max(-3.0f, std::min(-1.0f, all[nPol + size_t(i)]));
        }
        clipNorm(gVal, 0.5f);
        st.valueOpt.step(st.value.params, gVal);
      }
      kl = klSum / double(data.size());
      if (policyToo && kl > targetKl) break;
    }

    tUpd += secs() - tc;
    // ---- Report, validate, save on improvement.
    char line[400];
    int n = std::snprintf(line, sizeof line, "%d,%.0f,%lld,%d,%d,%.3f,%.4f", it, secs(), totalSteps, train.goals, train.reached,
                          train.sumReward / std::max<double>(1.0, double(data.size())), kl);
    if (it % validateEvery == 0) {
      tc = secs();
      v = validate(st.policy);
      tVal += secs() - tc;
      const bool saved = v.score() > best;
      if (saved) {
        best = v.score();
        if (!st.policyMlp().save(out, err)) std::fprintf(stderr, "error: %s\n", err.c_str());
      }
      std::snprintf(line + n, sizeof line - size_t(n), ",%.4f,%.2f,%.3f,%.3f,%d", v.score(), 100.0 * v.reached / std::max(v.goals, 1),
                    v.sumTime / std::max(v.reached, 1), v.contactTicks * kDt / std::max(v.goals, 1), saved ? 1 : 0);
      std::printf("iter %d  %.0f s  train: %d/%d goals  validation %.3f (reached %.1f%%, %.2f s/goal, contact %.2f s/goal)%s"
                  "  [worlds %.1f s, update %.1f s, validation %.1f s]\n",
                  it, secs(), train.reached, train.goals, v.score(), 100.0 * v.reached / std::max(v.goals, 1),
                  v.sumTime / std::max(v.reached, 1), v.contactTicks * kDt / std::max(v.goals, 1), saved ? "  SAVED" : "", tRoll, tUpd, tVal);
      tRoll = tUpd = tVal = 0;
      std::fflush(stdout);
    } else {
      std::snprintf(line + n, sizeof line - size_t(n), ",,,,,");
    }
    if (logf) { std::fprintf(logf, "%s\n", line); std::fflush(logf); }
  }
  for (World& w : worlds) { std::string e2; w.sock.sendLine("quit", e2); }
  std::printf("done: best validation %.3f -> %s\n", best, out.c_str());
  if (logf) std::fclose(logf);
  return 0;
}
