#include "general_trainer.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <exception>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <thread>

#include "agents.h"
#include "level_select.h"
#include "rng.h"

namespace rl {

namespace {
// Seed ranges: training mazes count up from 1; the exam and the promotion
// checks use their own ranges, far above anything training reaches.
const long long kCheckSeedBase = 1500000000LL;
const long long kSeedsPerDifficulty = 100000LL;

void makeParentDir(const std::string& path) {
  std::filesystem::path p(path);
  if (p.has_parent_path()) {
    std::error_code ec;
    std::filesystem::create_directories(p.parent_path(), ec);
  }
}

IMazeSelectable& mazes(IEnvironment* env) {
  auto* m = dynamic_cast<IMazeSelectable*>(env);
  if (!m) throw std::runtime_error("this environment cannot generate mazes");
  return *m;
}

double successOf(const EpisodeStats& s) { return s.successRate(); }
}  // namespace

double episodeScore(const EpisodeResult& r, int maxSteps, double speedBonus) {
  if (r.progress < 0.0f) return r.totalReward;  // world without progress: plain return
  double score = r.progress;
  if (r.success()) score += 1.0 + speedBonus * std::max(0.0, 1.0 - double(r.steps) / maxSteps);
  return score;
}

std::vector<EpisodeResult> runJobs(const std::vector<IEnvironment*>& envs, const std::vector<const Mlp*>& nets,
                                   const std::vector<EpisodeJob>& jobs) {
  std::vector<EpisodeResult> results(jobs.size());
  std::vector<std::exception_ptr> errors(envs.size());
  auto work = [&](size_t e) {
    try {
      IEnvironment* env = envs[e];
      for (size_t j = 0; j < jobs.size(); ++j) {
        const EpisodeJob& job = jobs[j];
        if (static_cast<size_t>(job.env) % envs.size() != e) continue;
        if (job.difficulty > 0) {
          mazes(env).useMaze(job.mazeSeed, job.difficulty, job.family);
        } else {
          mazes(env).useMaze(0, 0);
          auto* lv = dynamic_cast<ILevelSelectable*>(env);
          if (!lv) throw std::runtime_error("this environment has no hand-made levels");
          lv->setLevelIn(job.level, job.levelSet);
        }
        MlpAgent agent(*nets[static_cast<size_t>(job.net)]);
        results[j] = runEpisode(*env, agent, job.seed);
      }
    } catch (...) {
      errors[e] = std::current_exception();
    }
  };
  if (envs.size() == 1) {
    work(0);
  } else {
    std::vector<std::thread> threads;
    for (size_t e = 0; e < envs.size(); ++e) threads.emplace_back(work, e);
    for (std::thread& t : threads) t.join();
  }
  for (const std::exception_ptr& err : errors)
    if (err) std::rethrow_exception(err);
  return results;
}

std::string ExamResult::table() const {
  std::string out;
  char line[160];
  for (size_t d = 0; d < perDifficulty.size(); ++d) {
    const EpisodeStats& s = perDifficulty[d];
    std::snprintf(line, sizeof line, "  random mazes, difficulty %zu: %3d/%-3d goals (%3.0f%%)  wall hits %d  timeouts %d\n",
                  d + 1, s.goals, s.episodes, 100.0 * s.successRate(), s.wallHits, s.timeouts);
    out += line;
  }
  for (size_t l = 0; l < perLevel.size(); ++l) {
    const EpisodeStats& s = perLevel[l];
    std::snprintf(line, sizeof line, "  hand-made level %zu:           %3d/%-3d goals (%3.0f%%)  wall hits %d  timeouts %d\n",
                  l + 1, s.goals, s.episodes, 100.0 * s.successRate(), s.wallHits, s.timeouts);
    out += line;
  }
  if (staticMazes.episodes) {
    std::snprintf(line, sizeof line, "  plain Expert mazes (skill kept?): %3d/%-3d goals (%3.0f%%)\n", staticMazes.goals,
                  staticMazes.episodes, 100.0 * staticMazes.successRate());
    out += line;
  }
  std::snprintf(line, sizeof line, "  EXAM: random mazes %.0f%%, hand-made levels %s, overall %.1f%% (%d/%d)\n",
                100.0 * mazes.successRate(),
                levels.episodes ? (std::to_string(static_cast<int>(100.0 * levels.successRate() + 0.5)) + "%").c_str() : "-",
                100.0 * all.successRate(), all.goals, all.episodes);
  out += line;
  return out;
}

ExamResult runExam(const std::vector<IEnvironment*>& envs, const Mlp& net, const ExamConfig& cfg) {
  if (envs.empty()) throw std::invalid_argument("runExam needs at least one environment");
  const int difficulties = mazes(envs[0]).mazeDifficulties(cfg.family);
  auto* lv = dynamic_cast<ILevelSelectable*>(envs[0]);
  const int levelCount = (lv && cfg.levelEpisodes > 0) ? lv->levelCountIn(cfg.levelSet) : 0;
  std::vector<EpisodeJob> jobs;
  int slot = 0;
  for (int d = 1; d <= difficulties; ++d)
    for (int i = 0; i < cfg.mazesPerDifficulty; ++i) {
      EpisodeJob j;
      j.mazeSeed = cfg.seedBase + d * kSeedsPerDifficulty + i;
      j.difficulty = d;
      j.family = cfg.family;
      j.seed = cfg.episodeSeedOffset + static_cast<unsigned>(i + 1);
      j.env = slot++;
      jobs.push_back(j);
    }
  // Plain (static) Expert mazes: does it still drive ordinary mazes well?
  for (int i = 0; i < cfg.staticMazes; ++i) {
    EpisodeJob j;
    j.mazeSeed = cfg.seedBase + 50000 + i;
    j.difficulty = 5;
    j.family = "";
    j.seed = cfg.episodeSeedOffset + static_cast<unsigned>(i + 1);
    j.env = slot++;
    jobs.push_back(j);
  }
  // Hand-made levels: all episodes of a level on one environment (fewer set_level calls).
  for (int l = 1; l <= levelCount; ++l) {
    for (int i = 0; i < cfg.levelEpisodes; ++i) {
      EpisodeJob j;
      j.level = l;
      j.levelSet = cfg.levelSet;
      j.seed = cfg.episodeSeedOffset + static_cast<unsigned>(i + 1);
      j.env = l - 1;
      jobs.push_back(j);
    }
  }
  std::vector<EpisodeResult> results = runJobs(envs, {&net}, jobs);
  ExamResult out;
  out.perDifficulty.resize(static_cast<size_t>(difficulties));
  out.perLevel.resize(static_cast<size_t>(levelCount));
  for (size_t j = 0; j < jobs.size(); ++j) {
    const EpisodeJob& job = jobs[j];
    if (job.difficulty > 0 && job.family != cfg.family) {
      out.staticMazes.add(results[j]);
      continue;
    }
    if (job.difficulty > 0) {
      out.perDifficulty[static_cast<size_t>(job.difficulty - 1)].add(results[j]);
      out.mazes.add(results[j]);
    } else {
      out.perLevel[static_cast<size_t>(job.level - 1)].add(results[j]);
      out.levels.add(results[j]);
    }
    out.all.add(results[j]);
  }
  return out;
}

GeneralTrainer::GeneralTrainer(std::vector<IEnvironment*> envs, GeneralConfig cfg)
    : envs_(std::move(envs)), cfg_(std::move(cfg)) {
  if (envs_.empty()) throw std::invalid_argument("GeneralTrainer needs at least one environment");
  maxDifficulty_ = mazes(envs_[0]).mazeDifficulties(cfg_.family);
  if (maxDifficulty_ <= 0)
    throw std::runtime_error("the simulator has no maze generator" +
                             (cfg_.family.empty() ? std::string() : " for '" + cfg_.family + "' mazes") +
                             " (start the new F.E.L.I.X. Simulator)");
  cfg_.exam.family = cfg_.family;
  cfg_.exam.levelSet = cfg_.family;  // moving mazes are examined on the moving levels
  difficulty_ = std::max(1, std::min(cfg_.startDifficulty, maxDifficulty_));
}

Mlp GeneralTrainer::train(const std::atomic<bool>* stop) {
  std::vector<int> sizes = {envs_[0]->obsSize()};
  sizes.insert(sizes.end(), cfg_.hidden.begin(), cfg_.hidden.end());
  sizes.push_back(envs_[0]->actionSize());
  Mlp parent(sizes);
  parent.initRandom(cfg_.seed);
  if (!cfg_.initModel.empty()) {
    std::string err;
    if (!Mlp::load(cfg_.initModel, parent, err)) throw std::runtime_error(err);
    if (parent.inputSize() < sizes.front()) {
      if (cfg_.verbose)
        std::printf("Widening %s from %d to %d inputs (the new ones start at weight 0)\n", cfg_.initModel.c_str(),
                    parent.inputSize(), sizes.front());
      parent = parent.withMoreInputs(sizes.front());
    }
    if (parent.inputSize() != sizes.front() || parent.outputSize() != sizes.back())
      throw std::runtime_error(cfg_.initModel + " does not fit this simulator's inputs/outputs");
    sizes = parent.layerSizes();
  }
  Rng noise(cfg_.seed * 7919u + 17u);
  Rng pick(cfg_.seed * 104729u + 3u);  // which easier difficulties to mix in
  Mlp best = parent;
  bool saved = false;
  auto save = [&](const Mlp& net) {
    makeParentDir(cfg_.modelPath);
    std::string err;
    if (!net.save(cfg_.modelPath, err)) std::fprintf(stderr, "warning: %s\n", err.c_str());
    saved = true;
  };

  makeParentDir(cfg_.logPath);
  std::ofstream log(cfg_.logPath);
  log << "generation,difficulty,best_fitness,train_success,check_success,exam_success,exam_mazes,exam_levels,"
         "sigma,env_steps,seconds,test_success,test_mazes,test_levels,test_static\n";
  const bool testOn = cfg_.test.mazesPerDifficulty > 0 || cfg_.test.levelEpisodes > 0 || cfg_.test.staticMazes > 0;
  // The independent test: measured and logged only; nothing ever depends on it.
  auto runTest = [&](const Mlp& net, int gen) -> std::string {
    if (!testOn) return ",,,";
    ExamResult t = runExam(envs_, net, cfg_.test);
    envSteps_ += static_cast<long long>(t.all.sumSteps + t.staticMazes.sumSteps);
    if (cfg_.verbose) std::printf("  TEST (independent, never used for decisions) after generation %d:\n%s", gen, t.table().c_str());
    char buf[96];
    std::snprintf(buf, sizeof buf, "%.3f,%.3f,%s,%s", t.all.successRate(), t.mazes.successRate(),
                  t.levels.episodes ? std::to_string(t.levels.successRate()).substr(0, 5).c_str() : "",
                  t.staticMazes.episodes ? std::to_string(t.staticMazes.successRate()).substr(0, 5).c_str() : "");
    return buf;
  };
  auto checkpoint = [&](const Mlp& net, int gen) {
    if (cfg_.checkpointDir.empty()) return;
    char name[64];
    std::snprintf(name, sizeof name, "/gen_%05d.txt", gen);
    std::string path = cfg_.checkpointDir + name, err;
    makeParentDir(path);
    if (!net.save(path, err)) std::fprintf(stderr, "warning: %s\n", err.c_str());
  };
  if (cfg_.verbose) {
    std::string shape;
    for (int n : sizes) shape += (shape.empty() ? "" : "-") + std::to_string(n);
    std::printf("General training: network %s (%zu weights) %s, lambda %d, sigma %.3f, %d new mazes per generation, "
                "%zu simulator(s), %s difficulties 1-%d, starting at %d, exam target %.0f%%\n",
                shape.c_str(), parent.params().size(),
                cfg_.initModel.empty() ? "from scratch" : ("continuing " + cfg_.initModel).c_str(), cfg_.lambda,
                static_cast<double>(cfg_.sigma), cfg_.mazesPerGeneration, envs_.size(),
                cfg_.family.empty() ? "maze" : "moving-maze", maxDifficulty_, difficulty_,
                100.0 * cfg_.targetSuccess);
    std::fflush(stdout);
  }

  if (!cfg_.initModel.empty()) {
    // The starting model sets the score to beat: never save anything worse.
    lastExam_ = runExam(envs_, parent, cfg_.exam);
    bestExam_ = successOf(lastExam_.all);
    best = parent;
    if (cfg_.verbose) std::printf("  exam of the starting model:\n%s", lastExam_.table().c_str());
    log << "0," << difficulty_ << ",,,," << bestExam_ << "," << successOf(lastExam_.mazes) << ",,,0,0,"
        << runTest(parent, 0) << "\n";
    checkpoint(parent, 0);
  }
  const auto t0 = std::chrono::steady_clock::now();
  auto seconds = [&] { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
  float sigma = cfg_.sigma;
  const int M = cfg_.mazesPerGeneration;
  long long nextMaze = 1 + static_cast<long long>(cfg_.seed - 1) * 50000000LL;  // other --seed = other training mazes
  for (int gen = 1; gen <= cfg_.maxGenerations; ++gen) {
    if (stop && *stop) break;
    if (cfg_.maxSeconds > 0 && seconds() >= cfg_.maxSeconds) {
      if (cfg_.verbose) std::printf("Time limit reached.\n");
      break;
    }
    // This generation's mazes: new seeds; most at the current difficulty.
    std::vector<std::pair<long long, int>> genMazes;
    std::vector<std::string> genFamily;
    for (int k = 0; k < M; ++k) {
      int d = difficulty_;
      std::string fam = cfg_.family;
      if (k < cfg_.mixStatic) {  // plain mazes of any difficulty, so the maze skills are kept
        fam = "";
        d = 1 + static_cast<int>(pick.next() % static_cast<std::uint32_t>(mazes(envs_[0]).mazeDifficulties("")));
      } else if (k >= M - cfg_.easierMazes && difficulty_ > 1) {
        d = 1 + static_cast<int>(pick.next() % static_cast<std::uint32_t>(difficulty_ - 1));
      }
      genMazes.push_back({nextMaze++, d});
      genFamily.push_back(fam);
    }
    // Candidates: the parent (index 0) and lambda noisy copies.
    std::vector<Mlp> nets(1, parent);
    std::vector<float> eps;
    for (int c = 0; c < cfg_.lambda; ++c) {
      Mlp child = parent;
      if (cfg_.antithetic && c % 2 == 1) {
        for (size_t k = 0; k < eps.size(); ++k) child.params()[k] -= eps[k];  // mirror of the previous copy
      } else {
        eps.assign(parent.params().size(), 0.0f);
        for (size_t k = 0; k < eps.size(); ++k) {
          eps[k] = sigma * noise.gaussian();
          child.params()[k] += eps[k];
        }
      }
      nets.push_back(std::move(child));
    }
    std::vector<const Mlp*> netPtrs;
    for (const Mlp& n : nets) netPtrs.push_back(&n);
    std::vector<EpisodeJob> jobs;
    for (size_t c = 0; c < nets.size(); ++c)
      for (int k = 0; k < M; ++k) {
        EpisodeJob j;
        j.net = static_cast<int>(c);
        j.mazeSeed = genMazes[static_cast<size_t>(k)].first;
        j.difficulty = genMazes[static_cast<size_t>(k)].second;
        j.family = genFamily[static_cast<size_t>(k)];
        j.seed = static_cast<unsigned>(j.mazeSeed);
        j.env = k;  // the same maze always goes to the same simulator (it caches it)
        jobs.push_back(j);
      }
    std::vector<EpisodeResult> results = runJobs(envs_, netPtrs, jobs);
    if (stop && *stop) break;
    std::vector<double> fitness(nets.size(), 0.0);
    std::vector<int> goals(nets.size(), 0);
    for (size_t j = 0; j < jobs.size(); ++j) {
      fitness[static_cast<size_t>(jobs[j].net)] += episodeScore(results[j], 600, cfg_.speedBonus) / M;
      if (results[j].success()) ++goals[static_cast<size_t>(jobs[j].net)];
      envSteps_ += results[j].steps;
    }
    size_t winner = 0;
    for (size_t c = 1; c < nets.size(); ++c)
      if (fitness[c] > fitness[winner]) winner = c;
    if (cfg_.update == "nes" && nets.size() > 2) {
      // Centred rank weights of the copies (-0.5 .. +0.5): robust to the scale of the scores.
      const size_t n = nets.size() - 1;
      std::vector<size_t> order(n);
      for (size_t i = 0; i < n; ++i) order[i] = i + 1;
      std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) { return fitness[a] < fitness[b]; });
      std::vector<double> weight(nets.size(), 0.0);
      for (size_t r = 0; r < n; ++r) weight[order[r]] = double(r) / double(n - 1) - 0.5;
      // Gradient estimate from every copy: sum(w_i * (copy_i - parent)) / (n * sigma^2).
      std::vector<float>& p = parent.params();
      std::vector<double> step(p.size(), 0.0);
      for (size_t c = 1; c < nets.size(); ++c)
        for (size_t k = 0; k < p.size(); ++k) step[k] += weight[c] * double(nets[c].params()[k] - p[k]);
      const double scale = cfg_.learningRate / (double(n) * double(sigma) * double(sigma));
      for (size_t k = 0; k < p.size(); ++k) p[k] = static_cast<float>(p[k] + scale * step[k]);
      winner = 0;  // the log shows the old parent's score on this generation's mazes
    } else {
      parent = nets[winner];
    }
    sigma = std::max(cfg_.sigmaMin, sigma * cfg_.sigmaDecay);
    generations_ = gen;

    // Promotion check on held-out mazes of the current difficulty.
    std::string checkText;
    bool examNow = gen % cfg_.examEvery == 0;
    if (gen % cfg_.checkEvery == 0) {
      std::vector<EpisodeJob> check;
      for (int i = 0; i < cfg_.checkMazes; ++i) {
        EpisodeJob j;
        j.mazeSeed = kCheckSeedBase + difficulty_ * kSeedsPerDifficulty + i;
        j.difficulty = difficulty_;
        j.family = cfg_.family;
        j.seed = static_cast<unsigned>(i + 1);
        j.env = i;
        check.push_back(j);
      }
      EpisodeStats cs;
      for (const EpisodeResult& r : runJobs(envs_, {&parent}, check)) {
        cs.add(r);
        envSteps_ += r.steps;
      }
      char buf[32];
      std::snprintf(buf, sizeof buf, "%.3f", cs.successRate());
      checkText = buf;
      if (cfg_.verbose)
        std::printf("  check: difficulty %d, %d/%d held-out mazes solved\n", difficulty_, cs.goals, cs.episodes);
      if (cs.successRate() >= cfg_.promoteAt) {
        if (difficulty_ < maxDifficulty_) {
          ++difficulty_;
          if (cfg_.verbose) std::printf("  >>> promoted to difficulty %d\n", difficulty_);
        } else {
          examNow = true;  // top difficulty passed: see if the exam is passed too
        }
      }
    }

    // The exam: mazes and hand-made levels never used in training.
    std::string examText, examMazes, examLevels;
    bool done = false;
    if (examNow || gen == cfg_.maxGenerations) {
      lastExam_ = runExam(envs_, parent, cfg_.exam);
      envSteps_ += static_cast<long long>(lastExam_.all.sumSteps);
      double s = successOf(lastExam_.all);
      char buf[32];
      std::snprintf(buf, sizeof buf, "%.3f", s);
      examText = buf;
      std::snprintf(buf, sizeof buf, "%.3f", successOf(lastExam_.mazes));
      examMazes = buf;
      if (lastExam_.levels.episodes) {
        std::snprintf(buf, sizeof buf, "%.3f", successOf(lastExam_.levels));
        examLevels = buf;
      }
      if (cfg_.verbose) std::printf("  exam after generation %d:\n%s", gen, lastExam_.table().c_str());
      if (s >= bestExam_) {
        bestExam_ = s;
        best = parent;
        save(best);
        if (cfg_.verbose) std::printf("  saved %s (best exam so far)\n", cfg_.modelPath.c_str());
      }
      checkpoint(parent, gen);
      done = difficulty_ == maxDifficulty_ && s >= cfg_.targetSuccess;
    }

    const std::string testText = examText.empty() ? ",,," : runTest(parent, gen);
    double secs = seconds();
    log << gen << "," << difficulty_ << "," << fitness[winner] << "," << double(goals[winner]) / M << "," << checkText
        << "," << examText << "," << examMazes << "," << examLevels << "," << sigma << "," << envSteps_ << "," << secs
        << "," << testText << "\n";
    log.flush();
    if (cfg_.verbose) {
      std::printf("gen %4d  difficulty %d  fitness %6.3f  goals %d/%d  sigma %.4f  steps %lld  %.0fs\n", gen,
                  difficulty_, fitness[winner], goals[winner], M, static_cast<double>(sigma), envSteps_, secs);
      std::fflush(stdout);
    }
    if (done) {
      if (cfg_.verbose)
        std::printf("Target reached: %.1f%% on the exam (mazes and levels it never trained on).\n",
                    100.0 * successOf(lastExam_.all));
      break;
    }
  }
  if (!saved) {
    if (bestExam_ < 0) best = parent;  // no exam at all: keep the latest network
    save(best);                        // (else the starting model was never beaten: keep it)
  }
  if (cfg_.verbose) std::printf("Saved model to %s\n", cfg_.modelPath.c_str());
  return best;
}

}  // namespace rl
