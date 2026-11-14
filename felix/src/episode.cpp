#include "episode.h"

namespace rl {

EpisodeResult runEpisode(IEnvironment& env, IAgent& agent, unsigned seed, bool explore) {
  EpisodeResult out;
  std::vector<float> obs = env.reset(seed);
  for (;;) {
    std::vector<float> action = agent.act(obs, explore);
    StepResult r = env.step(action);
    agent.record(obs, action, r);
    out.totalReward += r.reward;
    ++out.steps;
    obs = r.obs;
    if (r.done || r.truncated) {
      out.event = r.event;
      out.progress = r.progress;
      return out;
    }
  }
}

void EpisodeStats::add(const EpisodeResult& r) {
  if (r.levelChanged()) {
    ++levelChanges;
    return;
  }
  ++episodes;
  if (r.event == "goal") ++goals;
  else if (r.event == "wall_hit") ++wallHits;
  else if (r.event == "timeout") ++timeouts;
  sumReward += r.totalReward;
  sumSteps += r.steps;
}

EpisodeStats runEpisodes(IEnvironment& env, IAgent& agent, int episodes, unsigned firstSeed,
                         const EpisodeCallback& onEpisode, const std::atomic<bool>* stop) {
  EpisodeStats stats;
  for (int i = 0; i < episodes && !(stop && *stop);) {
    unsigned seed = firstSeed + static_cast<unsigned>(i);
    EpisodeResult r = runEpisode(env, agent, seed);
    stats.add(r);
    if (onEpisode) onEpisode(i, seed, r);
    if (!r.levelChanged()) ++i;
  }
  return stats;
}

}  // namespace rl
