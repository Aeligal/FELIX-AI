#include "es_trainer.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>

#include "agents.h"
#include "episode.h"
#include "level_select.h"
#include "rng.h"

namespace rl {

namespace {
const unsigned kEvalSeedBase = 1000000u;  // evaluation seeds never used in training
const unsigned kTrainSeedBase = 1u;

void makeParentDir(const std::string& path) {
  std::filesystem::path p(path);
  if (p.has_parent_path()) {
    std::error_code ec;
    std::filesystem::create_directories(p.parent_path(), ec);
  }
}
}  // namespace

EsTrainer::EsTrainer(IEnvironment& env, EsConfig cfg) : env_(env), cfg_(std::move(cfg)) {}

EsTrainer::Score EsTrainer::evaluate(const Mlp& net, unsigned firstSeed, int episodes) {
  MlpAgent agent(net);
  Score s;
  for (int k = 0; k < episodes; ++k) {
    EpisodeResult r = runEpisode(env_, agent, firstSeed + static_cast<unsigned>(k));
    envSteps_ += r.steps;
    if (r.levelChanged()) {
      levelChanged_ = true;
      break;
    }
    s.fitness += r.totalReward;
    if (r.success()) ++s.goals;
  }
  s.fitness /= episodes;
  return s;
}

int EsTrainer::currentLevel() const {
  const auto* lv = dynamic_cast<const ILevelSelectable*>(&env_);
  return lv ? lv->currentLevel() : 0;
}

void EsTrainer::noteLevelChange() {
  ++levelChanges_;
  levelChanged_ = false;
  if (!cfg_.verbose) return;
  if (levelChanges_ == 1)
    std::printf("Note: the level was changed in Godot during training. This is not an error: the episode\n"
                "      that was cut short is not counted, and this generation restarts on the new level.\n"
                "      The model is still saved to %s.\n", cfg_.modelPath.c_str());
  else
    std::printf("Note: level changed again; restarting this generation.\n");
  std::fflush(stdout);
}

void EsTrainer::save(const Mlp& net) {
  makeParentDir(cfg_.modelPath);
  std::string err;
  if (!net.save(cfg_.modelPath, err)) std::fprintf(stderr, "warning: %s\n", err.c_str());
}

Mlp EsTrainer::train(const std::atomic<bool>* stop) {
  // Network shape comes from the environment (never hard-coded).
  std::vector<int> sizes = {env_.obsSize()};
  sizes.insert(sizes.end(), cfg_.hidden.begin(), cfg_.hidden.end());
  sizes.push_back(env_.actionSize());
  Mlp parent(sizes);
  parent.initRandom(cfg_.seed);
  Rng noise(cfg_.seed * 7919u + 17u);

  makeParentDir(cfg_.logPath);
  std::ofstream log(cfg_.logPath);
  log << "generation,best_fitness,success_rate,eval_success_rate,sigma,env_steps,seconds,level\n";
  if (cfg_.verbose) {
    std::string shape;
    for (int n : sizes) shape += (shape.empty() ? "" : "-") + std::to_string(n);
    std::printf("ES training: network %s (%zu weights), lambda %d, K %d episodes, sigma %.3f\n", shape.c_str(),
                parent.params().size(), cfg_.lambda, cfg_.episodesPerCandidate, static_cast<double>(cfg_.sigma));
  }

  const auto t0 = std::chrono::steady_clock::now();
  float sigma = cfg_.sigma;
  const int K = cfg_.episodesPerCandidate;
  for (int gen = 1; gen <= cfg_.maxGenerations; ++gen) {
    if (stop && *stop) break;
    // Same seeds for every candidate in this generation; new seeds next time.
    unsigned seeds = kTrainSeedBase + static_cast<unsigned>((gen - 1) * K);

    Score best;
    Mlp bestNet = parent;
    for (;;) {
      best = evaluate(parent, seeds, K);  // the parent competes too
      bestNet = parent;
      for (int c = 0; c < cfg_.lambda && !levelChanged_; ++c) {
        if (stop && *stop) break;
        Mlp child = parent;
        for (float& w : child.params()) w += sigma * noise.gaussian();
        Score s = evaluate(child, seeds, K);
        if (!levelChanged_ && s.fitness > best.fitness) {
          best = s;
          bestNet = std::move(child);
        }
      }
      if (!levelChanged_ || (stop && *stop)) break;
      noteLevelChange();  // compare all candidates on the new level: run the generation again
    }
    if (stop && *stop) break;
    parent = std::move(bestNet);
    sigma = std::max(cfg_.sigmaMin, sigma * cfg_.sigmaDecay);
    generations_ = gen;

    // Evaluate on fixed, never-trained-on seeds now and then.
    std::string evalText;  // empty in the CSV when there was no evaluation
    bool evalNow = gen % cfg_.evalEvery == 0 || best.goals == K;
    if (evalNow) {
      Score e = evaluate(parent, kEvalSeedBase, cfg_.evalEpisodes);
      if (levelChanged_) {
        noteLevelChange();  // the evaluation is meaningless now: skip it this time
        evalNow = false;
      } else {
        lastEval_ = double(e.goals) / cfg_.evalEpisodes;
        char buf[64];
        std::snprintf(buf, sizeof buf, "%.3f", lastEval_);
        evalText = buf;
      }
    }

    double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    const int level = currentLevel();
    log << gen << "," << best.fitness << "," << double(best.goals) / K << "," << evalText << "," << sigma << ","
        << envSteps_ << "," << secs << "," << (level > 0 ? std::to_string(level) : "") << "\n";
    log.flush();
    if (cfg_.verbose) {
      char evalCol[32] = "";
      if (evalNow) std::snprintf(evalCol, sizeof evalCol, "eval %3.0f%%", lastEval_ * 100.0);
      char levelCol[24] = "";
      if (level > 0) std::snprintf(levelCol, sizeof levelCol, "  level %d", level);
      std::printf("gen %4d  best fitness %8.2f  success %3.0f%%  %-9s  sigma %.4f  steps %lld  %.0fs%s\n", gen,
                  best.fitness, 100.0 * best.goals / K, evalCol, static_cast<double>(sigma), envSteps_, secs, levelCol);
      std::fflush(stdout);
    }

    if (gen % cfg_.saveEvery == 0) save(parent);
    if (evalNow && lastEval_ >= cfg_.targetSuccess) {
      if (cfg_.verbose)
        std::printf("Target reached: %.0f%% success over %d evaluation episodes.\n", lastEval_ * 100,
                    cfg_.evalEpisodes);
      break;
    }
  }
  save(parent);
  if (cfg_.verbose) std::printf("Saved model to %s\n", cfg_.modelPath.c_str());
  return parent;
}

}  // namespace rl
