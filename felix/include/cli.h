// Command-line options of felix_agent (kept out of main.cpp so tests can use them).
#pragma once
#include <string>
#include <vector>

#include "level_select.h"

namespace rl {

struct Options {
  std::string mode, host = "127.0.0.1", model, log;
  int port = 9090, episodes = 20, generations = 0;  // generations 0 = the mode's default
  int level = 0;  // --level N; 0 = use whatever level Godot has selected
  int difficulty = 0;       // --difficulty D: generated mazes of difficulty D
  long long mazeSeed = -1;  // --maze-seed M: always maze M (else a new maze every episode)
  int servers = 1;          // --servers N: simulators on ports port .. port+N-1 (train, exam)
  std::vector<int> hidden = {16, 16};  // --hidden 32,32
  double minutes = 0;       // --minutes M: training time limit (0 = none)
  std::string init;         // --init MODEL: continue training this model
  double target = 0;        // --target 0.99: exam success to stop at (0 = default 0.95)
  int examMazes = 0;        // --exam-mazes N: exam mazes per difficulty (0 = default 20)
  int mazesPerGen = 0;      // --mazes-per-gen N (0 = default 8)
  double sigma = 0;         // --sigma S: starting noise size (0 = default 0.1)
  double speedBonus = -1;   // --speed-bonus B: score for a fast goal (-1 = default 0.5)
  bool moving = false;      // --moving: mazes with moving walls (play/scripted/random/train/exam)
  int movingLevel = 0;      // --moving-level N: hand-made moving level N
  int actions = 0;          // --actions 2|3: [forward, turn] or [forward, turn, strafe] (0 = automatic)
  int obs = 0;              // --obs 1|2|3: observation version (0 = automatic)
  double promoteAt = 0;     // --promote-at F: check success needed for the next difficulty (0 = default 0.9)
  int testMazes = 0;        // --test-mazes N: independent test, N mazes per difficulty (0 = no test)
  int testLevels = 10;      // --test-levels N: test episodes per hand-made level
  int testStatic = 30;      // --test-static N: test plain Expert mazes (skill kept?)
  int mixStatic = 0;        // --mix-static K: plain mazes per generation
  bool antithetic = false;  // --antithetic: mirrored noise pairs
  std::string update;       // --update best|nes
  double lr = 0;            // --lr X: step size for --update nes
  int lambda = 0;           // --lambda N: noisy copies per generation
  std::string checkpoints;  // --checkpoints DIR: save every examined network
  // PPO (--mode ppo) and the independent test (--mode test)
  bool resume = false;      // --resume: continue PPO from --checkpoints DIR/state_latest.txt
  bool symmetric = false;   // --symmetric: ppo trains a left-right mirror-symmetric policy
  int evalEvery = 10;       // --eval-every N: frc: generations between progress checks against scripted drivers
  std::string opponent;     // --opponent MODEL: frc: also check the champion against this frozen model
  double stepSize = 0;      // --step-size X: frc: how far the champion moves towards the best variants (0 = 1.0)
  int matches = 0;          // --matches N: frc: matches per generation (0 = one per simulator)
  bool pairedUpdate = false; // --recombine pairs: frc: learn from the difference inside each noise pair (frc.h)
  int evalMatches = 0;      // --eval-matches N: frc: matches per side in each progress check (0 = one per simulator)
  int freezeAt = 0;         // --freeze-at N: frc: freeze the champion at generation N as that opponent
  int stepsPerEnv = 0;      // --steps-per-env N: PPO steps per simulator per iteration (0 = default 2048)
  double staticShare = -1;  // --static-share F: ppo: share of plain-maze episodes (-1 = default 0.2)
  double timeoutPenalty = 0; // --timeout-penalty P: ppo: a timeout is a failure costing P (like -5 for a crash)
  double report = -1;       // --report S: ppo: print a readable live report every S seconds (0 = off; default 120)
  double dodge = 0;         // --dodge F: ppo: share of moving-maze training episodes that start in a wall's path
  double nearGoal = 0;      // --near-goal F: ppo: share of training episodes that start 1-4 cells from the goal
  int retry = 0;            // --retry N: ppo: retry a failed maze until solved, at most N attempts (0 = off)
  int testRound = 0;        // --test-round K: test mode: 0 = THE independent test; 1, 2, ... = extra fresh test sets
  std::string planner;            // --planner old|tracked|predictive|auto ("" = the simulator's)
  std::string guide;              // --guide oracle|sensed|auto ("" = keep the simulator's setting): route guide from the full maze, or the robot's own map
  std::string gpsPlain, gpsMoving;  // --gps-plain on|off, --gps-moving on|off ("" = keep the simulator's)
  std::string goal;                 // --goal center|touch ("" = keep the simulator's)
  std::string timeLimit;          // --time-limit fixed|route ("" = keep the simulator's setting): 600 steps, or scaled to the maze
  unsigned seed = 1;
  bool bench = false;
};

// Parses argv. Returns false for --help or a missing/unknown --mode;
// throws std::invalid_argument for bad options.
bool parseArgs(int argc, char** argv, Options& o);
void printUsage();

// models/felix_levelNN.txt (NN = level, 01 if unknown): for --level training.
std::string defaultModelPath(int level);
// The general model: models/felix_general.txt.
constexpr const char* kGeneralModelPath = "models/felix_general.txt";
// The current presentation model, used by play/test/exam/sweep without --model.
constexpr const char* kCurrentModelPath = "models/felix.txt";

// --level: sends set_level before the first reset. Without --level nothing
// is sent and the level selected in Godot is used. Throws on error.
void applyLevelOption(const Options& o, ILevelSelectable& levels);

}  // namespace rl
