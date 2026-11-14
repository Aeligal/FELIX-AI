// Optional extra for environments that have several levels (the Godot maze).
// IEnvironment stays exactly as it was; code that cares about levels asks
// for this interface with dynamic_cast and works without it otherwise.
#pragma once
#include <stdexcept>
#include <string>

namespace rl {

class ILevelSelectable {
 public:
  virtual ~ILevelSelectable() = default;
  // Number of levels, or 0 if the world does not report levels.
  virtual int levelCount() const = 0;
  // The level of the current / last episode (1-based); before the first
  // reset, the level that is selected. 0 = unknown.
  virtual int currentLevel() const = 0;
  // Display name of currentLevel() ("" if unknown).
  virtual std::string levelName() const = 0;
  // Selects the level used from the next reset. Only allowed between episodes.
  // Throws std::runtime_error with the server's message if refused.
  virtual void setLevel(int level) = 0;
  // Hand-made levels of another set ("moving" = levels with moving walls).
  virtual int levelCountIn(const std::string& set) const { return set.empty() ? levelCount() : 0; }
  virtual void setLevelIn(int level, const std::string& set) {
    if (!set.empty()) throw std::runtime_error("this world has no level set '" + set + "'");
    setLevel(level);
  }
};

// Optional extra for worlds with a random maze generator (the Godot simulator).
class IMazeSelectable {
 public:
  virtual ~IMazeSelectable() = default;
  // Number of generator difficulties (1..N), or 0 if there is no generator.
  // family: "" = static mazes, "moving" = mazes with moving walls.
  virtual int mazeDifficulties(const std::string& family = "") const = 0;
  // From the next reset on, every episode uses generated maze (seed, difficulty).
  // difficulty 0 = stop asking: use whatever the window has selected again.
  virtual void useMaze(long long mazeSeed, int difficulty, const std::string& family = "") = 0;
  // Shortest route of the current episode at its start, in cells (0 = unknown).
  virtual double routeLength() const = 0;
  // The generated maze of the current episode (difficulty 0 = not a generated maze).
  virtual long long currentMazeSeed() const = 0;
  virtual int currentDifficulty() const = 0;
  // Training only: the NEXT reset starts at most `cells` from the goal (then normal starts again).
  // Environments without this option ignore it.
  virtual void startNearGoalNext(double /*cells*/) {}
  // Training only: the NEXT reset starts in the path of a moving wall (mazes with moving walls only).
  virtual void startDodgeNext() {}
};

// The event of a step that ended because the level was switched in the UI.
constexpr const char* kLevelChangedEvent = "level_changed";

}  // namespace rl
