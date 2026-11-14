// Running whole episodes and summarising many of them.
#pragma once
#include <atomic>
#include <functional>
#include <string>

#include "interfaces.h"

namespace rl {

struct EpisodeResult {
  float totalReward = 0.0f;
  int steps = 0;
  std::string event = "none";  // how it ended: goal | wall_hit | timeout | level_changed
  float progress = -1.0f;      // fraction of the route driven at the end (-1 = not reported)
  bool success() const { return event == "goal"; }
  // Cut short because the level was switched in the Godot UI: says nothing
  // about the agent, so it is not counted as an episode.
  bool levelChanged() const { return event == "level_changed"; }
};

// reset(seed), then act/step until done or truncated.
EpisodeResult runEpisode(IEnvironment& env, IAgent& agent, unsigned seed, bool explore = false);

// Totals over several episodes. Episodes ended by "level_changed" are only
// counted in levelChanges, not in episodes or the averages.
struct EpisodeStats {
  int episodes = 0, goals = 0, wallHits = 0, timeouts = 0, levelChanges = 0;
  double sumReward = 0.0, sumSteps = 0.0;
  void add(const EpisodeResult& r);
  double successRate() const { return episodes ? double(goals) / episodes : 0.0; }
  double meanReward() const { return episodes ? sumReward / episodes : 0.0; }
  double meanSteps() const { return episodes ? sumSteps / episodes : 0.0; }
};

// Runs `episodes` counted episodes with seeds firstSeed, firstSeed+1, ...
// An episode cut short by "level_changed" is not counted: the same seed is
// run again (now on the newly selected level). onEpisode (may be empty) is
// called after every episode, including cut-short ones, with the 0-based
// index of the counted episode. Stops early if *stop becomes true.
using EpisodeCallback = std::function<void(int index, unsigned seed, const EpisodeResult& result)>;
EpisodeStats runEpisodes(IEnvironment& env, IAgent& agent, int episodes, unsigned firstSeed,
                         const EpisodeCallback& onEpisode = {}, const std::atomic<bool>* stop = nullptr);

}  // namespace rl
