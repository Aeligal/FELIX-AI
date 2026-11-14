#include "sweep.h"

#include <filesystem>
#include <fstream>

namespace rl {

std::vector<SweepRow> runSweep(IEnvironment& env, ILevelSelectable& levels, IAgent& agent, int episodes,
                               unsigned firstSeed, const std::atomic<bool>* stop, std::FILE* progress) {
  std::vector<SweepRow> rows;
  bool noted = false;
  for (int level = 1; level <= levels.levelCount(); ++level) {
    if (stop && *stop) break;
    levels.setLevel(level);
    SweepRow row;
    row.level = level;
    row.name = levels.levelName();
    for (int i = 0; i < episodes;) {
      if (stop && *stop) break;
      EpisodeResult r = runEpisode(env, agent, firstSeed + static_cast<unsigned>(i));
      if (r.levelChanged()) {
        // Someone switched the level in Godot: go back to ours and redo the episode.
        if (progress && !noted)
          std::fprintf(progress, "Note: the level was changed in Godot during the sweep; "
                                 "switching back to level %d and repeating that episode.\n", level);
        noted = true;
        row.stats.add(r);
        levels.setLevel(level);
        continue;
      }
      row.stats.add(r);
      ++i;
    }
    if (progress) {
      std::fprintf(progress, "level %d (%s): %d/%d goals\n", level, row.name.c_str(), row.stats.goals,
                   row.stats.episodes);
      std::fflush(progress);
    }
    rows.push_back(row);
  }
  return rows;
}

std::string formatSweepTable(const std::vector<SweepRow>& rows) {
  std::string out;
  char line[256];
  std::snprintf(line, sizeof line, "%-5s  %-26s  %9s  %9s  %11s  %10s\n", "level", "name", "success %", "wall hits",
                "mean return", "mean steps");
  out += line;
  for (const SweepRow& r : rows) {
    std::snprintf(line, sizeof line, "%-5d  %-26.26s  %9.0f  %9d  %11.2f  %10.0f\n", r.level, r.name.c_str(),
                  100.0 * r.stats.successRate(), r.stats.wallHits, r.stats.meanReward(), r.stats.meanSteps());
    out += line;
  }
  return out;
}

namespace {
std::string csvField(const std::string& s) {
  if (s.find_first_of(",\"\n") == std::string::npos) return s;
  std::string q = "\"";
  for (char c : s) q += (c == '"') ? std::string("\"\"") : std::string(1, c);
  return q + "\"";
}
}  // namespace

bool writeSweepCsv(const std::string& path, const std::vector<SweepRow>& rows, std::string& error) {
  std::filesystem::path p(path);
  if (p.has_parent_path()) {
    std::error_code ec;
    std::filesystem::create_directories(p.parent_path(), ec);
  }
  std::ofstream f(path);
  if (!f) {
    error = "cannot write '" + path + "'";
    return false;
  }
  f << "level,name,episodes,success_rate,goals,wall_hits,timeouts,mean_return,mean_steps\n";
  for (const SweepRow& r : rows) {
    char nums[160];
    std::snprintf(nums, sizeof nums, "%d,%.3f,%d,%d,%d,%.3f,%.1f", r.stats.episodes, r.stats.successRate(),
                  r.stats.goals, r.stats.wallHits, r.stats.timeouts, r.stats.meanReward(), r.stats.meanSteps());
    f << r.level << "," << csvField(r.name) << "," << nums << "\n";
  }
  if (!f) {
    error = "error while writing '" + path + "'";
    return false;
  }
  return true;
}

}  // namespace rl
