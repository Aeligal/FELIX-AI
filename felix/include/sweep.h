// --mode sweep: run the same agent for N episodes on every level and
// summarise each level (success %, wall hits, mean return, mean steps).
#pragma once
#include <atomic>
#include <cstdio>
#include <string>
#include <vector>

#include "episode.h"
#include "interfaces.h"
#include "level_select.h"

namespace rl {

struct SweepRow {
  int level = 0;
  std::string name;
  EpisodeStats stats;
};

// For level = 1 .. levels.levelCount(): setLevel(level), then `episodes`
// episodes with seeds firstSeed, firstSeed+1, ... Progress lines go to
// `progress` (nullptr = quiet). If the level is switched in the UI during the
// sweep, the cut-short episode is run again on the sweep's level.
// Leaves the world on the last level. Stops early if *stop becomes true.
std::vector<SweepRow> runSweep(IEnvironment& env, ILevelSelectable& levels, IAgent& agent, int episodes,
                               unsigned firstSeed, const std::atomic<bool>* stop = nullptr,
                               std::FILE* progress = stdout);

// The table printed at the end, one line per level plus a header.
std::string formatSweepTable(const std::vector<SweepRow>& rows);

// CSV: level,name,episodes,success_rate,goals,wall_hits,timeouts,mean_return,mean_steps
bool writeSweepCsv(const std::string& path, const std::vector<SweepRow>& rows, std::string& error);

}  // namespace rl
