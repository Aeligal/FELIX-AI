// The line protocol between the AI (client) and a world (server, e.g. Godot).
// One JSON object per line, strictly request -> reply:
//
//   -> {"cmd":"hello"}                <- {"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20,
//                                         "levels":6,"level":1}
//   -> {"cmd":"reset","seed":1234}    <- {"obs":[...],"level":1,"name":"..."}
//   -> {"cmd":"step","action":[f,t]}  <- {"obs":[...],"reward":r,"done":b,"truncated":b,"event":"none"}
//   -> {"cmd":"set_level","level":3}  <- {"ok":true,"level":3,"name":"..."}   (used from the next reset)
//   -> {"cmd":"reset","seed":1,"maze":{"seed":42,"difficulty":3}}             (a generated maze)
//                                     <- {"obs":[...],"level":0,"name":"...","route_length":31.5,
//                                         "maze_seed":42,"difficulty":3}
//   -> {"cmd":"set_maze","difficulty":3,"seed":42}  <- {"ok":true,"difficulty":3,"maze_seed":42,"name":"..."}
//   step replies may carry "progress" (fraction of the route driven, 0..1).
// Moving walls (all optional): hello may send "obs_version":2 to get 18
// observation values; "maze" may have "family":"moving"; set_level may have
// "set":"moving"; step replies may have "hit":"wall"|"moving_wall".
//   -> {"cmd":"close"}                <- {"ok":true}
//   any problem                       <- {"error":"..."}
//
// Levels were added later, as optional extras: "levels", "level" and "name"
// may be missing (a server from Part 1), set_level is a new command, and
// "event" can also be "level_changed" (the level was switched in the Godot UI
// during the episode: truncated, the next reset uses the new level).
// Unknown fields in a reply are ignored.
//
// Client side: encode*() builds requests, decode*() checks replies.
// Server side (used by the mock server): decodeRequest() and the reply encoders.
// All decode functions return "" on success, or an error message.
#pragma once
#include <string>
#include <vector>

#include "interfaces.h"

namespace proto {

constexpr int kProtocolVersion = 1;

struct HelloInfo {
  int protocol = 0;
  int obsSize = 0;
  int actionSize = 0;
  int controlHz = 0;
  int levels = 0;  // number of levels; 0 = the server does not report levels
  int level = 0;   // selected level (1-based); 0 = not reported / a generated maze is selected
  int difficulties = 0;  // maze generator difficulties; 0 = no maze generator
  int movingDifficulties = 0;  // ... for mazes with moving walls (family "moving")
  int movingLevels = 0;        // hand-made levels with moving walls (set "moving")
  int obsVersion = 1;          // 1 = 11 observation values, 2 = 18
  std::string guide = "";      // "oracle" | "sensed" ("" = not reported: an older simulator, oracle)
  std::string timeLimit = "";  // "fixed" | "route" ("" = not reported: fixed)
  std::string goalRule = "";   // "center" | "touch" ("" = not reported: center)
  int gpsPlain = -1, gpsMoving = -1;  // "auto" guide: GPS on (1) / off (0) per maze type; -1 = not reported
  // Left-right mirror of the observation (mirrored obs[i] = mirrorSign[i] * obs[mirrorPerm[i]]) and of the
  // action (mirrorActionSign: turn and strafe flip); empty = not reported (an older simulator).
  std::vector<int> mirrorPerm{};
  std::vector<float> mirrorSign{}, mirrorActionSign{};
};

// Optional level information in a reset or set_level reply.
struct LevelInfo {
  int level = 0;     // 0 = not reported, or a generated maze
  std::string name;
  double routeLength = 0.0;  // shortest route at the start, in cells; 0 = not reported
  long long mazeSeed = -1;   // generated maze: its seed and difficulty
  int difficulty = 0;
  std::string family;        // generated maze: "" or "moving"
  std::string set;           // hand-made level: "" or "moving"
  int movingWalls = 0;
};

// A generated maze to ask for in reset (difficulty 0 = none: use the selection).
struct MazeRequest {
  long long seed = 0;
  int difficulty = 0;
  std::string family;  // "" = static mazes, "moving" = mazes with moving walls
};

// ---- client side -----------------------------------------------------------
// guide / timeLimit: "" = do not ask; else "oracle"|"sensed" and "fixed"|"route" (see sim_core.gd).
// extraFields: more ready-made JSON fields (e.g. ,"goal":"touch"), built only from validated options.
std::string encodeHello(int obsVersion = 0, const std::string& guide = "", const std::string& timeLimit = "",
                        const std::string& extraFields = "");  // 0 = do not ask (keep the server's choice)
// startNearGoal > 0 (training only): start at most that many cells from the goal.
// startDodge (training only): start in the path of a moving wall.
std::string encodeReset(unsigned seed, const MazeRequest& maze = MazeRequest(), double startNearGoal = 0,
                        bool startDodge = false);
std::string encodeSetMaze(int difficulty, long long seed);
std::string encodeStep(const std::vector<float>& action);
std::string encodeSetLevel(int level, const std::string& set = "");
std::string encodeClose();

std::string decodeHello(const std::string& line, HelloInfo& out);
std::string decodeReset(const std::string& line, std::vector<float>& obs, LevelInfo* level = nullptr);
std::string decodeStep(const std::string& line, rl::StepResult& out);
std::string decodeSetLevel(const std::string& line, LevelInfo& out);
std::string decodeSetMaze(const std::string& line, LevelInfo& out);

// ---- server side -----------------------------------------------------------
struct Request {
  std::string cmd;              // hello | reset | step | set_level | close
  unsigned seed = 0;            // reset
  std::vector<float> action;    // step
  int level = 0;                // set_level
  MazeRequest maze;             // reset with "maze"
};
std::string decodeRequest(const std::string& line, Request& out);

// The level fields are only written when info.levels / level.level > 0.
std::string encodeHelloReply(const HelloInfo& info);
std::string encodeResetReply(const std::vector<float>& obs, const LevelInfo& level = LevelInfo());
std::string encodeSetLevelReply(const LevelInfo& level);
std::string encodeStepReply(const rl::StepResult& r);
std::string encodeOk();
std::string encodeError(const std::string& message);

}  // namespace proto
