#include "frc.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <exception>
#include <filesystem>
#include <fstream>
#include <numeric>
#include <stdexcept>
#include <atomic>
#include <thread>

#include "rng.h"

namespace rl {

namespace {

const json::Value* field(const json::Value& v, const char* name) {
  const json::Value* f = v.get(name);
  if (!f) throw std::runtime_error(std::string("frc_sim reply without \"") + name + "\"");
  return f;
}

double num(const json::Value& v, const char* name) {
  const json::Value* f = v.get(name);
  return f && f->isNumber() ? f->number : 0.0;
}

std::vector<std::vector<float>> readObs(const json::Value& reply) {
  std::vector<std::vector<float>> out;
  for (const json::Value& row : field(reply, "obs")->items) {
    std::vector<float> o;
    o.reserve(row.items.size());
    for (const json::Value& x : row.items) o.push_back(static_cast<float>(x.number));
    out.push_back(std::move(o));
  }
  return out;
}

void saveAtomic(const Mlp& m, const std::string& path) {
  std::filesystem::path p(path);
  if (p.has_parent_path()) std::filesystem::create_directories(p.parent_path());
  std::string err;
  const std::string tmp = path + ".tmp";
  if (!m.save(tmp, err)) throw std::runtime_error(err);
  // The demo never reads a half-written file. On Windows the rename fails while another program has the
  // file open (the demo loading it, a copy to the Mac): retry for 2 s, then skip this save (the next one comes
  // a minute later) instead of stopping the training.
  for (int attempt = 0; attempt < 20; ++attempt) {
    std::error_code ec;
    std::filesystem::rename(tmp, path, ec);
    if (!ec) return;
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
  }
  std::printf("warning: could not replace %s (in use); skipped this save\n", path.c_str());
  std::error_code ec;
  std::filesystem::remove(tmp, ec);
}

struct MatchOut {
  std::vector<double> fitness;  // per seat (robot 0..5, or the F.E.L.I.X. robots in order)
  double blue = 0, red = 0;
  int fouls = 0;
};

// Plays one match: nets[k] drives robot felix[k].
MatchOut playMatch(FrcClient& c, long long seed, const std::vector<int>& felix, const std::vector<const Mlp*>& nets) {
  std::vector<std::vector<float>> obs = c.reset(seed, felix);
  bool done = false;
  json::Value result;
  std::vector<std::vector<float>> acts(felix.size());
  while (!done) {
    for (size_t k = 0; k < felix.size(); ++k) acts[k] = nets[k]->forward(obs[k]);
    obs = c.step(acts, done, result);
  }
  MatchOut m;
  for (int r : felix) m.fitness.push_back(frcFitness(result, r));
  const json::Value* score = field(result, "score");
  m.blue = num(*score, "blue");
  m.red = num(*score, "red");
  m.fouls = static_cast<int>(num(result, "fouls"));
  return m;
}

// Runs fn(server index) on every client in parallel; rethrows the first error.
template <class F>
void parallel(std::vector<FrcClient>& clients, F fn) {
  std::vector<std::exception_ptr> errors(clients.size());
  std::vector<std::thread> threads;
  for (size_t s = 0; s < clients.size(); ++s)
    threads.emplace_back([&, s] {
      try {
        fn(s);
      } catch (...) {
        errors[s] = std::current_exception();
      }
    });
  for (std::thread& t : threads) t.join();
  for (const std::exception_ptr& e : errors)
    if (e) std::rethrow_exception(e);
}

// Plays jobs 0..n-1 on the simulators: each simulator takes the next free job when it finishes one, so a fast
// simulator never waits for a slow one. Results do not depend on which simulator plays a job (the seed is per job).
template <class F>
void parallelJobs(std::vector<FrcClient>& clients, size_t n, F fn) {
  std::atomic<size_t> next{0};
  parallel(clients, [&](size_t c) {
    for (size_t j = next++; j < n; j = next++) fn(c, j);
  });
}

}  // namespace

FrcClient::FrcClient(const std::string& host, int port, int timeoutMs) : timeoutMs_(timeoutMs) {
  std::string err;
  for (int attempt = 0; attempt < 60 && !sock_.valid(); ++attempt) {
    sock_ = net::Socket::connectTo(host, port, 2000, err);
    if (!sock_.valid()) std::this_thread::sleep_for(std::chrono::milliseconds(500));
  }
  if (!sock_.valid()) throw std::runtime_error("cannot connect to frc_sim at " + host + ":" + std::to_string(port) + ": " + err);
  json::Value h = request("{\"cmd\":\"hello\"}");
  obsSize_ = static_cast<int>(num(h, "obs_size"));
  actionSize_ = static_cast<int>(num(h, "action_size"));
  if (obsSize_ <= 0 || actionSize_ <= 0) throw std::runtime_error("frc_sim hello without sizes (is it the FRC simulator?)");
}

json::Value FrcClient::request(const std::string& line) {
  std::string err, reply;
  if (!sock_.sendLine(line, err) || !sock_.readLine(reply, timeoutMs_, err)) throw std::runtime_error("frc_sim: " + err);
  json::Value v;
  if (!json::parse(reply, v, err)) throw std::runtime_error("frc_sim sent bad JSON: " + err);
  if (const json::Value* e = v.get("error")) throw std::runtime_error("frc_sim error: " + (e->isString() ? e->text : "?"));
  return v;
}

std::vector<std::vector<float>> FrcClient::reset(long long seed, const std::vector<int>& felix) {
  std::string list;
  for (size_t k = 0; k < felix.size(); ++k) list += (k ? "," : "") + std::to_string(felix[k]);
  return readObs(request("{\"cmd\":\"reset\",\"seed\":" + std::to_string(seed) + ",\"felix\":[" + list + "]}"));
}

std::vector<std::vector<float>> FrcClient::step(const std::vector<std::vector<float>>& actions, bool& done, json::Value& result) {
  std::string line = "{\"cmd\":\"step\",\"actions\":[";
  for (size_t k = 0; k < actions.size(); ++k) line += (k ? "," : "") + json::floatArray(actions[k]);
  json::Value v = request(line + "]}");
  const json::Value* d = v.get("done");
  done = d && d->isBool() && d->boolean;
  if (done) result = *field(v, "result");
  return readObs(v);
}

double frcFitness(const json::Value& result, int robot) {
  const json::Value& r = field(result, "robots")->items.at(static_cast<size_t>(robot));
  const json::Value* score = field(result, "score");
  const bool blue = field(r, "alliance")->text == "blue";
  const double own = num(*score, blue ? "blue" : "red"), opp = num(*score, blue ? "red" : "blue");
  return num(r, "fuel_points") + num(r, "climb_points") - 2.0 * num(r, "foul_points") + 0.5 * (own - opp) +
         0.05 * num(r, "collected") - 1.0 * num(r, "ally_contact");
}

void frcRecombine(std::vector<float>& theta, const std::vector<std::vector<float>>& eps, const std::vector<double>& fitness,
                  float sigma, float stepSize, float eliteShare) {
  const size_t n = eps.size();
  std::vector<size_t> order(n);
  std::iota(order.begin(), order.end(), 0);
  std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) { return fitness[a] > fitness[b]; });
  const size_t mu = std::max<size_t>(1, static_cast<size_t>(std::lround(eliteShare * static_cast<double>(n))));
  std::vector<double> w(mu);
  double sum = 0;
  for (size_t k = 0; k < mu; ++k) sum += (w[k] = std::log(mu + 0.5) - std::log(k + 1.0));
  for (size_t k = 0; k < mu; ++k) {
    const std::vector<float>& e = eps[order[k]];
    const float c = static_cast<float>(stepSize * sigma * w[k] / sum);
    for (size_t i = 0; i < theta.size(); ++i) theta[i] += c * e[i];
  }
}

Mlp frcFitModel(const Mlp& m, int nIn, int nOut, const std::vector<int>& hidden, unsigned seed) {
  if (m.inputSize() > nIn || m.outputSize() > nOut)
    throw std::runtime_error("the model has " + std::to_string(m.inputSize()) + " inputs / " + std::to_string(m.outputSize()) +
                             " outputs, frc_sim needs " + std::to_string(nIn) + " / " + std::to_string(nOut));
  Mlp out = m;
  if (out.inputSize() < nIn) out = out.withMoreInputs(nIn);
  if (out.outputSize() < nOut) out = out.withMoreOutputs(nOut);
  if (!hidden.empty()) {
    std::vector<int> now(out.layerSizes().begin() + 1, out.layerSizes().end() - 1);
    if (now != hidden) out = out.withWiderHidden(hidden, seed);
  }
  return out;
}

void frcRecombinePaired(std::vector<float>& theta, const std::vector<std::vector<float>>& eps, const std::vector<double>& fitness,
                        float sigma, float stepSize) {
  const size_t pairs = eps.size() / 2;
  std::vector<double> d(pairs);
  std::vector<size_t> order;
  for (size_t p = 0; p < pairs; ++p) {
    d[p] = fitness[2 * p] - fitness[2 * p + 1];
    if (d[p] != 0) order.push_back(p);
  }
  if (order.empty()) return;
  std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) { return std::fabs(d[a]) < std::fabs(d[b]); });
  const double sum = 0.5 * static_cast<double>(order.size()) * static_cast<double>(order.size() + 1);   // 1 + 2 + ... + n
  for (size_t k = 0; k < order.size(); ++k) {
    const size_t p = order[k];
    const float c = static_cast<float>(stepSize * sigma * (d[p] > 0 ? 1.0 : -1.0) * static_cast<double>(k + 1) / sum);
    const std::vector<float>& e = eps[2 * p];
    for (size_t i = 0; i < theta.size(); ++i) theta[i] += c * e[i];
  }
}

int trainFrc(const FrcConfig& cfg, const std::atomic<bool>* stop) {
  std::printf("Connecting to %d FRC simulators on ports %d-%d ...\n", cfg.servers, cfg.port, cfg.port + cfg.servers - 1);
  std::vector<FrcClient> clients;
  for (int s = 0; s < cfg.servers; ++s) clients.emplace_back(cfg.host, cfg.port + s);
  const int nIn = clients[0].obsSize(), nOut = clients[0].actionSize();
  std::vector<int> sizes = {nIn};
  sizes.insert(sizes.end(), cfg.hidden.begin(), cfg.hidden.end());
  sizes.push_back(nOut);

  Mlp champ(sizes);
  champ.initRandom(cfg.seed);
  int gen = 0;
  double bestEval = -1e18, secondsBefore = 0;
  const std::string stateModel = cfg.stateDir + "/champion.txt", stateFile = cfg.stateDir + "/state.txt";
  std::string err;
  if (cfg.resume && std::filesystem::exists(stateFile)) {
    if (!Mlp::load(stateModel, champ, err)) throw std::runtime_error(err);
    std::ifstream f(stateFile);
    int combined = 0;
    f >> gen >> bestEval >> secondsBefore >> combined;
    if (!combined) {
      bestEval = -1e18;   // an older run kept the best on the check against the scripted drivers only
      std::printf("Resuming at generation %d (the best model is now chosen on both progress checks: starting over)\n", gen);
    } else {
      std::printf("Resuming at generation %d (best progress checks, summed margins %.1f)\n", gen, bestEval);
    }
  } else if (!cfg.initModel.empty()) {
    if (!Mlp::load(cfg.initModel, champ, err)) throw std::runtime_error(err);
  }
  if (champ.inputSize() < nIn || champ.outputSize() < nOut) {
    std::printf("Widening the champion from %d inputs / %d outputs to %d / %d (the new ones start at weight 0: same behaviour)\n",
                champ.inputSize(), champ.outputSize(), nIn, nOut);
  }
  {
    const std::vector<int> before = champ.layerSizes();
    champ = frcFitModel(champ, nIn, nOut, cfg.hiddenGiven ? cfg.hidden : std::vector<int>{}, static_cast<unsigned>(cfg.seed));
    if (champ.layerSizes().size() == before.size() &&
        !std::equal(before.begin() + 1, before.end() - 1, champ.layerSizes().begin() + 1)) {
      std::printf("Widening the champion's hidden layers to");
      for (size_t l = 1; l + 1 < champ.layerSizes().size(); ++l) std::printf(" %d", champ.layerSizes()[l]);
      std::printf(" (--hidden; the new neurons feed nothing yet: same behaviour)\n");
    }
  }
  std::filesystem::create_directories(cfg.stateDir);
  std::filesystem::path lp(cfg.logPath);
  if (lp.has_parent_path()) std::filesystem::create_directories(lp.parent_path());
  const bool append = cfg.resume && std::filesystem::exists(cfg.logPath);
  std::ofstream log(cfg.logPath, append ? std::ios::app : std::ios::trunc);
  if (!append)
    log << "generation,seconds,variants,fitness_best,fitness_elite,fitness_mean,match_points_mean,fouls_per_match,"
           "eval_margin,eval_win_rate,eval_felix,eval_scripted,saved_best\n";

  const int evalM = cfg.evalMatchesPerSide > 0 ? cfg.evalMatchesPerSide : cfg.servers;
  const size_t nParams = champ.params().size();
  auto t0 = std::chrono::steady_clock::now();
  auto seconds = [&] { return secondsBefore + std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
  const int nMatches = std::max(2, (cfg.matchesPerGen > 0 ? cfg.matchesPerGen : cfg.servers) / 2 * 2);
  std::printf("Self-play: %d matches per generation (%.0f%% against the scripted team, %.0f%% against earlier champions), "
              "%zu weights, sigma %.3f, step %.2f, update: %s\n",
              nMatches, 100.0 * cfg.scriptedShare, 100.0 * cfg.leagueShare, nParams, cfg.sigma, cfg.stepSize,
              cfg.pairedUpdate ? "the difference inside each noise pair" : "the best quarter of the variants");

  // Progress check: the champion (3 robots) against 3 scripted drivers, as blue and as red, fixed seeds.
  auto evaluate = [&](double& margin, double& winRate, double& felixPts, double& scriptedPts) {
    std::vector<std::pair<long long, int>> jobs;  // seed, side (0 = F.E.L.I.X. blue)
    for (int side = 0; side < 2; ++side)
      for (int k = 0; k < evalM; ++k) jobs.push_back({7000000LL + k, side});
    std::vector<MatchOut> outs(jobs.size());
    parallelJobs(clients, jobs.size(), [&](size_t s, size_t j) {
      std::vector<int> felix = jobs[j].second == 0 ? std::vector<int>{0, 1, 2} : std::vector<int>{3, 4, 5};
      outs[j] = playMatch(clients[s], jobs[j].first, felix, {&champ, &champ, &champ});
    });
    margin = winRate = felixPts = scriptedPts = 0;
    for (size_t j = 0; j < jobs.size(); ++j) {
      const double f = jobs[j].second == 0 ? outs[j].blue : outs[j].red, o = jobs[j].second == 0 ? outs[j].red : outs[j].blue;
      felixPts += f;
      scriptedPts += o;
      margin += f - o;
      winRate += f > o ? 1.0 : (f == o ? 0.5 : 0.0);
    }
    const double n = static_cast<double>(jobs.size());
    margin /= n;
    winRate /= n;
    felixPts /= n;
    scriptedPts /= n;
  };

  // Progress check 2: the champion (3 robots) against a frozen model (3 robots), both sides, fixed seeds.
  Mlp frozen;
  bool haveFrozen = !cfg.opponentModel.empty();
  std::string frozenName = cfg.opponentModel;
  if (haveFrozen) {
    if (!Mlp::load(cfg.opponentModel, frozen, err)) throw std::runtime_error(err);
    try { frozen = frcFitModel(frozen, nIn, nOut); }
    catch (const std::exception&) { throw std::runtime_error(cfg.opponentModel + " does not fit frc_sim"); }
    std::printf("Progress check 2: against the frozen model %s\n", cfg.opponentModel.c_str());
  }
  auto evaluateFrozen = [&](double& margin, double& winRate) {
    std::vector<std::pair<long long, int>> jobs;
    for (int side = 0; side < 2; ++side)
      for (int k = 0; k < evalM; ++k) jobs.push_back({7200000LL + k, side});
    std::vector<MatchOut> outs(jobs.size());
    parallelJobs(clients, jobs.size(), [&](size_t s, size_t j) {
      const bool champBlue = jobs[j].second == 0;
      const Mlp* b = champBlue ? &champ : &frozen;
      const Mlp* r = champBlue ? &frozen : &champ;
      outs[j] = playMatch(clients[s], jobs[j].first, {0, 1, 2, 3, 4, 5}, {b, b, b, r, r, r});
    });
    margin = winRate = 0;
    for (size_t j = 0; j < jobs.size(); ++j) {
      const double f = jobs[j].second == 0 ? outs[j].blue : outs[j].red, o = jobs[j].second == 0 ? outs[j].red : outs[j].blue;
      margin += f - o;
      winRate += f > o ? 1.0 : (f == o ? 0.5 : 0.0);
    }
    margin /= static_cast<double>(jobs.size());
    winRate /= static_cast<double>(jobs.size());
  };

  // League of earlier champions (loaded from stateDir/league/, newest leagueMax), plus the frozen opponent if any.
  std::vector<Mlp> league;
  const std::string leagueDir = cfg.stateDir + "/league";
  std::filesystem::create_directories(leagueDir);
  auto loadLeague = [&] {
    std::vector<std::string> files;
    for (const auto& e : std::filesystem::directory_iterator(leagueDir))
      if (e.path().extension() == ".txt") files.push_back(e.path().string());
    std::sort(files.begin(), files.end());
    if (static_cast<int>(files.size()) > cfg.leagueMax) files.erase(files.begin(), files.end() - cfg.leagueMax);
    league.clear();
    for (const std::string& f : files) {
      Mlp m;
      std::string e;
      if (!Mlp::load(f, m, e)) continue;
      try { league.push_back(frcFitModel(m, nIn, nOut)); }
      catch (const std::exception&) {}   // made for a bigger simulator: not usable here
    }
    if (haveFrozen && league.size() < static_cast<size_t>(cfg.leagueMax)) league.push_back(frozen);
  };
  loadLeague();
  if (cfg.leagueShare > 0)
    std::printf("League: %zu earlier champions as opponents (%.0f%% of matches; a new snapshot every %d generations)\n",
                league.size(), 100.0 * cfg.leagueShare, cfg.leagueEvery);

  Rng rng(cfg.seed * 7919u + static_cast<unsigned>(gen) * 31u + 17u);
  std::vector<double> ptsHistory;     // alliance points per match, every generation (for --report)
  double lastReportAt = 0, lastCheckMargin = 0, lastCheckWin = 0;
  bool haveCheck = false;
  while (gen < cfg.maxGenerations && !(stop && *stop) && !(cfg.maxSeconds > 0 && seconds() >= cfg.maxSeconds)) {
    // A file named PAUSE in the state folder pauses training between generations (e.g. the Mac's temperature
    // guard); the simulators just wait. Delete the file to continue.
    if (std::filesystem::exists(cfg.stateDir + "/PAUSE")) {
      std::printf("Paused (%s/PAUSE exists) ...\n", cfg.stateDir.c_str());
      std::fflush(stdout);
      while (std::filesystem::exists(cfg.stateDir + "/PAUSE") && !(stop && *stop))
        std::this_thread::sleep_for(std::chrono::seconds(5));
      std::printf("Resumed.\n");
      std::fflush(stdout);
      continue;
    }
    // Matches come in pairs that share everything (seed, sides, opponent): seat k of the first match gets the
    // variant champion + e, the same seat of the second gets champion - e. Both variants of a noise pair then face
    // the same field, so their difference shows the noise, not the luck of the match. Pairs: the first nS matches
    // against the scripted team, the next nL against an earlier champion from the league (3 variants each, sides
    // alternating per pair), the rest self-play (6 variants).
    auto evenCount = [&](float share) { return 2 * static_cast<int>(std::lround(share * nMatches / 2.0)); };
    const int nS = std::max(0, std::min(evenCount(cfg.scriptedShare), nMatches));
    const int nL = league.empty() ? 0 : std::max(0, std::min(evenCount(cfg.leagueShare), nMatches - nS));
    std::vector<std::vector<int>> felixOf(static_cast<size_t>(nMatches));   // robots driven by variants (first) then league robots
    std::vector<size_t> nVariants(static_cast<size_t>(nMatches)), firstSeat(static_cast<size_t>(nMatches));
    std::vector<int> leagueOf(static_cast<size_t>(nMatches), -1);
    int P = 0;
    for (int m = 0; m < nMatches; m += 2) {
      const std::vector<int> blue = {0, 1, 2}, red = {3, 4, 5};
      std::vector<int> robots = {0, 1, 2, 3, 4, 5};
      size_t n = 6;
      int lg = -1;
      if (m < nS + nL) {
        const bool felixBlue = (m / 2) % 2 == 0;
        robots = felixBlue ? blue : red;
        n = 3;
        if (m >= nS) {
          lg = static_cast<int>(rng.uniform() * float(league.size())) % static_cast<int>(league.size());
          for (int r : (felixBlue ? red : blue)) robots.push_back(r);
        }
      }
      for (int h = 0; h < 2; ++h) {
        const size_t s = static_cast<size_t>(m + h);
        felixOf[s] = robots;
        nVariants[s] = n;
        leagueOf[s] = lg;
      }
      firstSeat[static_cast<size_t>(m)] = static_cast<size_t>(P);   // + e seats
      firstSeat[static_cast<size_t>(m + 1)] = static_cast<size_t>(P);   // - e seats (same pairs)
      P += 2 * static_cast<int>(n);
    }
    // Variants: antithetic noise pairs (champion + e at 2p, champion - e at 2p + 1).
    std::vector<std::vector<float>> eps(static_cast<size_t>(P), std::vector<float>(nParams));
    for (int k = 0; k < P; k += 2)
      for (size_t i = 0; i < nParams; ++i) {
        const float g = rng.gaussian();
        eps[static_cast<size_t>(k)][i] = g;
        eps[static_cast<size_t>(k + 1)][i] = -g;
      }
    std::vector<Mlp> variants(static_cast<size_t>(P), champ);
    for (int k = 0; k < P; ++k)
      for (size_t i = 0; i < nParams; ++i) variants[static_cast<size_t>(k)].params()[i] += cfg.sigma * eps[static_cast<size_t>(k)][i];
    // Random seats: the noise pairs are shuffled over the seat pairs of all match pairs.
    std::vector<int> pairOf(static_cast<size_t>(P / 2));
    std::iota(pairOf.begin(), pairOf.end(), 0);
    for (int i = P / 2 - 1; i > 0; --i) {
      size_t j = std::min(static_cast<size_t>(i), static_cast<size_t>(rng.uniform() * float(i + 1)));
      std::swap(pairOf[static_cast<size_t>(i)], pairOf[j]);
    }
    auto variantAt = [&](size_t s, size_t k) {   // variant index in seat k of match s
      const size_t pairSeat = firstSeat[s] / 2 + k;
      return static_cast<size_t>(2 * pairOf[pairSeat] + static_cast<int>(s % 2));
    };
    std::vector<double> fitness(static_cast<size_t>(P), 0.0);
    std::vector<MatchOut> outs(static_cast<size_t>(nMatches));
    parallelJobs(clients, static_cast<size_t>(nMatches), [&](size_t c, size_t s) {
      std::vector<const Mlp*> nets;
      for (size_t k = 0; k < nVariants[s]; ++k) nets.push_back(&variants[variantAt(s, k)]);
      for (size_t k = nVariants[s]; k < felixOf[s].size(); ++k) nets.push_back(&league[static_cast<size_t>(leagueOf[s])]);
      outs[s] = playMatch(clients[c], static_cast<long long>(cfg.seed) * 1000003LL + gen * 1000LL + static_cast<long long>(s / 2),
                          felixOf[s], nets);
      for (size_t k = 0; k < nVariants[s]; ++k) fitness[variantAt(s, k)] = outs[s].fitness[k];
    });
    std::vector<float> theta = champ.params();
    if (cfg.pairedUpdate) frcRecombinePaired(theta, eps, fitness, cfg.sigma, cfg.stepSize);
    else frcRecombine(theta, eps, fitness, cfg.sigma, cfg.stepSize, cfg.eliteShare);
    champ.params() = theta;
    ++gen;
    saveAtomic(champ, cfg.championPath);
    if (cfg.leagueShare > 0 && cfg.leagueEvery > 0 && gen % cfg.leagueEvery == 0) {
      char name[64];
      std::snprintf(name, sizeof name, "/gen_%06d.txt", gen);
      saveAtomic(champ, leagueDir + name);
      loadLeague();
    }
    if (cfg.freezeAt > 0 && gen == cfg.freezeAt) {
      frozen = champ;
      haveFrozen = true;
      std::filesystem::path dir = std::filesystem::path(cfg.championPath).parent_path();
      frozenName = (dir / ("frc_frozen_gen" + std::to_string(gen) + ".txt")).string();
      saveAtomic(frozen, frozenName);
      std::printf("Frozen the champion of generation %d as %s: progress check 2 now measures against it\n", gen, frozenName.c_str());
    }
    saveAtomic(champ, stateModel);

    std::vector<double> sorted = fitness;
    std::sort(sorted.rbegin(), sorted.rend());
    const size_t mu = std::max<size_t>(1, static_cast<size_t>(std::lround(cfg.eliteShare * P)));
    const double elite = std::accumulate(sorted.begin(), sorted.begin() + static_cast<long>(mu), 0.0) / mu;
    const double mean = std::accumulate(fitness.begin(), fitness.end(), 0.0) / P;
    double pts = 0, fouls = 0;
    for (const MatchOut& m : outs) {
      pts += (m.blue + m.red) / 2.0;
      fouls += m.fouls;
    }
    pts /= outs.size();
    fouls /= outs.size();
    ptsHistory.push_back(pts);
    std::printf("gen %5d  %6.0f s  fitness best %7.1f  best quarter %7.1f  mean %7.1f  | alliance points per match %6.1f, fouls %4.1f\n",
                gen, seconds(), sorted[0], elite, mean, pts, fouls);
    std::fflush(stdout);
    if (cfg.reportSeconds > 0 && seconds() - lastReportAt >= cfg.reportSeconds) {
      lastReportAt = seconds();
      const size_t n = ptsHistory.size(), k = std::min<size_t>(n, 10);
      double recent = 0;
      for (size_t q = n - k; q < n; ++q) recent += ptsHistory[q];
      recent /= static_cast<double>(k);
      std::printf("\n==== LIVE REPORT  generation %d  %.1f h ====\n  points per match: first %.0f, last 10 average %.0f, now %.0f (%+.0f since the first generation)\n"
                  "  fitness: best %.0f, best quarter %.0f, mean %.0f   fouls/match %.1f\n",
                  gen, seconds() / 3600.0, ptsHistory.front(), recent, pts, recent - ptsHistory.front(), sorted[0], elite, mean, fouls);
      if (haveCheck) std::printf("  last progress check: margin %+.0f, wins %.0f%%\n", lastCheckMargin, 100.0 * lastCheckWin);
      std::printf("====\n\n");
      std::fflush(stdout);
    }
    double margin = 0, win = 0, fp = 0, sp = 0;
    bool saved = false, evaluated = false;
    if (cfg.evalEvery > 0 && gen % cfg.evalEvery == 0) {
      evaluate(margin, win, fp, sp);
      evaluated = true;
      std::printf("  PROGRESS CHECK (champion x3 vs 3 scripted drivers, %d matches): F.E.L.I.X. %.1f - scripted %.1f, "
                  "margin %+.1f, wins %.0f%%\n",
                  2 * evalM, fp, sp, margin, 100.0 * win);
      std::fflush(stdout);
      lastCheckMargin = margin;
      lastCheckWin = win;
      haveCheck = true;
      // The best model must do well on both checks: the summed margins against the scripted drivers and against
      // the frozen earlier champion (only the first when there is no frozen model).
      double score = margin;
      if (haveFrozen) {
        double fm = 0, fw = 0;
        evaluateFrozen(fm, fw);
        score += fm;
        std::printf("  PROGRESS CHECK 2 (champion x3 vs frozen %s x3, %d matches): margin %+.1f, wins %.0f%%\n",
                    frozenName.c_str(), 2 * evalM, fm, 100.0 * fw);
      }
      if (score > bestEval) {
        bestEval = score;
        saveAtomic(champ, cfg.bestPath);
        saved = true;
      }
      std::printf("  both checks: summed margins %+.1f%s\n", score, saved ? "  -> best so far, saved" : "");
      std::fflush(stdout);
    }
    log << gen << ',' << seconds() << ',' << P << ',' << sorted[0] << ',' << elite << ',' << mean << ',' << pts << ',' << fouls << ',';
    if (evaluated)
      log << margin << ',' << win << ',' << fp << ',' << sp << ',' << (saved ? 1 : 0) << '\n';
    else
      log << ",,,,\n";
    log.flush();
    std::ofstream st(stateFile + ".tmp");
    st << gen << ' ' << bestEval << ' ' << seconds() << " 1\n";   // 1: bestEval is the summed margins of both checks
    st.close();
    std::filesystem::rename(stateFile + ".tmp", stateFile);
  }
  std::printf("Self-play stopped after generation %d (%.0f s). Champion: %s, best progress checks: %s (summed margins %+.1f)\n", gen,
              seconds(), cfg.championPath.c_str(), cfg.bestPath.c_str(), bestEval);
  return 0;
}

}  // namespace rl
