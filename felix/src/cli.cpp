#include "cli.h"

#include <cstdio>
#include <stdexcept>

namespace rl {

void printUsage() {
  std::printf(
      "\n"
      "  F.E.L.I.X.  Field Exploration and Locomotion Intelligence Experiment\n"
      "  FRC Team 4091 DRIFT - still in development\n"
      "\n"
      "  Quick start (start a simulator first: godot --path felix_sim -- --ai --realtime):\n"
      "    felix_agent --mode play --episodes 5          watch the shipped model drive\n"
      "    felix_agent --mode test --model M.txt         the independent test of a model\n"
      "    felix_agent --mode ppo --init models/felix.txt --model models/mine.txt --minutes 30\n"
      "  The model file decides the observation size and the actions; --obs / --actions only override it.\n"
      "\n"
      "usage: felix_agent --mode random|scripted|play|train|ppo|frc|exam|test|sweep|fingerprint [options]\n"
      "  --host H         address of the PC running the simulator (default 127.0.0.1)\n"
      "  --port P         TCP port (default 9090)\n"
      "  --difficulty D   play/scripted/random on generated mazes of difficulty D (1-5),\n"
      "                   a new maze every episode (maze number = episode seed)\n"
      "  --maze-seed M    with --difficulty: always maze number M\n"
      "  --level N        a hand-made level instead (train --level N: train on that level only)\n"
      "  --moving         mazes with moving walls: with --difficulty (1-3) for play/scripted/random,\n"
      "                   or train/exam on moving mazes (+ the moving levels in the exam)\n"
      "  --moving-level N a hand-made level with moving walls (levels/moving/movingNN.txt)\n"
      "  --actions N      2 = [forward, turn], 3 = [forward, turn, strafe] (slide sideways; the wheels steer\n"
      "                   360 degrees); default: what the model has, and 2 for training\n"
      "  --obs V          observation version: 1 = 11 values, 2 = 18 (adds how fast each ray changes),\n"
      "                   3 = 23 (adds where the nearest moving wall is and how it moves),\n"
      "                   4 = 58 (adds 3 rear rays and a memory of the readings 1 s and 3 s ago),\n"
      "                   5 = 112 (adds the two-layer memory: 0.5-2 s sensor history + predictive\n"
      "                   working memory of the tracked moving things; the route planner uses it too);\n"
      "                   default: what the model needs, and 2 for train --moving\n"
      "                   without --difficulty/--level: whatever the simulator window has selected\n"
      "  --model PATH     model to load (play, exam, sweep, fingerprint) or save (train);\n"
      "                   default for play/test/exam: models/felix.txt (the current presentation model);\n"
      "                   train: models/felix_general.txt; sweep without --model: the scripted agent\n"
      "  --episodes N     episodes in random/scripted/play, per level in sweep (default 20)\n"
      "  --seed S         first episode seed; train: network/noise seed (default 1)\n"
      "  --servers N      train/exam: use N simulators on ports P, P+1, ... (much faster)\n"
      "  --generations G  train: maximum generations (default 3000; 1000 with --level)\n"
      "  --minutes M      train: stop after M minutes (default: no limit)\n"
      "  --hidden A,B     train/ppo: hidden layer sizes (default 16,16; ppo widens a smaller --init model)\n"
      "  --symmetric      ppo: left-right mirror-symmetric policy (the mirrored situation always gets the\n"
      "                   mirrored action; no side preference). Saved as a normal model with doubled hidden layers\n"
      "  --init MODEL     train: continue from this model instead of starting fresh\n"
      "  --target F       train: stop when the exam reaches this success rate (default 0.95)\n"
      "  --exam-mazes N   train/exam: exam mazes per difficulty (default 20)\n"
      "  --mazes-per-gen N  train: new mazes per generation (default 8; more = less noise, slower)\n"
      "  --sigma S        train: starting noise size (default 0.1; smaller to fine-tune with --init)\n"
      "  --test-mazes N   train: independent TEST every exam: N new mazes per difficulty + the hand-made\n"
      "                   levels (--test-levels, 10 each) + plain Expert mazes (--test-static, 30); only\n"
      "                   logged, never used to save/promote/stop. The levels then leave the validation exam.\n"
      "  --mix-static K   train: K plain mazes in every generation (keeps the maze skills while learning moving walls)\n"
      "  --antithetic     train: noisy copies in mirrored +/- pairs (fairer comparison)\n"
      "  --update U       train: best = keep the best copy (default); nes = every copy's score moves the\n"
      "                   network (OpenAI-style evolution strategy; use with --antithetic)\n"
      "  --lr X           train: step size for --update nes (default 0.005)\n"
      "  --lambda N       train: noisy copies per generation (default 8)\n"
      "  --checkpoints DIR  train: save every examined network as DIR/gen_NNNNN.txt\n"
      "  --promote-at F   train: share of held-out mazes to solve before the next difficulty (default 0.9)\n"
      "  --speed-bonus B  train: extra score for reaching the goal fast (default 0.5; 0 = only care about arriving)\n"
      "  --log PATH       train: CSV log (default logs/train_general.csv); sweep: logs/sweep.csv\n"
      "  --guide G        oracle (default) = route guide from the full maze (like GPS); sensed = the robot's\n"
      "                   own map, built only from its rays (it must find the way itself); auto = sensed in\n"
      "                   plain mazes, oracle in mazes with moving walls\n"
      "  --planner P      the robot's own route planner: old (moving walls as seen), tracked (the moving\n"
      "                   things in the predictive working memory), predictive (also routes around where\n"
      "                   they will be when the robot gets there), auto (tracked with --obs 5; default)\n"
      "  --gps-plain on|off, --gps-moving on|off   with --guide auto: GPS-style guide in plain mazes / in\n"
      "                   mazes with moving walls (the simulator's default: both off)\n"
      "  --goal G         touch (the simulator's default) = the robot's body touching the goal cell counts;\n"
      "                   center = its centre must be inside the goal cell (the original rule)\n"
      "  --time-limit T   fixed = 600 steps (30 s); route (the simulator's default) = scaled to the maze, + 10 s\n"
      "                   with moving walls; long = 6000 steps (5 simulated minutes)\n"
      "  --timeout-penalty P  ppo: a timeout counts as a failure costing P (e.g. 5, like a crash); default 0\n"
      "  --report [S]     ppo: print a readable live report (results, controls used, recent drives) every S\n"
      "                   seconds (default 120; 0 = off); frc: a summary of the training every S seconds (default off)\n"
      "  --dodge F        ppo: share of training drives in moving-wall mazes that start in the path of a moving\n"
      "                   wall arriving within 0.7-2 s (dodge practice; default 0)\n"
      "  --near-goal F    ppo: share of training drives that start 1-4 cells from the goal (practice of the final\n"
      "                   approach; exams and tests always start normally)\n"
      "  --retry N        ppo: like a video game: a maze is driven again until the goal is reached (at most\n"
      "                   N attempts, then a new maze); logs attempts per maze and first-try success\n"
      "  --static-share F ppo: share of training episodes on plain mazes (default 0.2)\n"
      "  --resume         ppo: continue from --checkpoints DIR/state_latest.txt\n"
      "  --steps-per-env N  ppo: steps per simulator per iteration (default 2048)\n"
      "  --test-round K   test: 0 = the independent test (default); 1-9 = extra fresh test sets (repeat checks)\n"
      "  --bench          print time per network forward pass and per network round trip\n"
      "modes:\n"
      "  random       random actions (baseline)\n"
      "  scripted     hand-written controller (sanity check of sim + reward)\n"
      "  play         load --model and drive\n"
      "  train        train ONE model on endless new random mazes (easy to hard), saves the best by exam\n"
      "  ppo          train with PPO (step-by-step RL; --init MODEL, --obs 3, --checkpoints DIR, --resume)\n"
      "  test         THE independent test of --model (moving mazes, moving levels, plain Expert mazes)\n"
      "  exam         test --model on mazes and levels never used in training\n"
      "  sweep        run --model (or the scripted agent) on every hand-made level, print a table\n"
      "  frc          phase 2: self-play on the FRC 2026 REBUILT field (frc_sim, ports --port..+N-1; all 6\n"
      "               robots are F.E.L.I.X. variants, the best move up; --hidden, --sigma, --minutes, --init,\n"
      "               --resume, --checkpoints DIR, --log, --model (champion), --eval-every N,\n"
      "               --opponent MODEL: also check the champion against that frozen model,\n"
      "               --freeze-at N: freeze the champion of generation N as that opponent,\n"
      "               --step-size X: how far the champion moves per generation (default 1),\n"
      "               --matches N: matches per generation, played in pairs on the same seed (default\n"
      "               one per simulator),\n"
      "               --recombine pairs: learn from the difference inside each noise pair (for random rules /\n"
      "               robots; default elite: the best quarter of the variants),\n"
      "               --eval-matches N: matches per side in each progress check (default one per simulator))\n"
      "  fingerprint  print the model's outputs for fixed inputs (no network needed);\n"
      "               compare the last line on two machines to check they match exactly\n");
}

bool parseArgs(int argc, char** argv, Options& o) {
  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    auto value = [&](const char* name) -> std::string {
      if (i + 1 >= argc) throw std::invalid_argument(std::string(name) + " needs a value");
      return argv[++i];
    };
    auto number = [&](const char* name) -> int {
      std::string v = value(name);
      size_t used = 0;
      int n = 0;
      try {
        n = std::stoi(v, &used);
      } catch (const std::exception&) {
        used = 0;
      }
      if (used == 0 || used != v.size()) throw std::invalid_argument(std::string(name) + " needs a whole number, got '" + v + "'");
      return n;
    };
    if (a == "--mode") o.mode = value("--mode");
    else if (a == "--host") o.host = value("--host");
    else if (a == "--port") o.port = number("--port");
    else if (a == "--model") o.model = value("--model");
    else if (a == "--episodes") o.episodes = number("--episodes");
    else if (a == "--seed") o.seed = static_cast<unsigned>(number("--seed"));
    else if (a == "--generations") o.generations = number("--generations");
    else if (a == "--level") {
      o.level = number("--level");
      if (o.level < 1) throw std::invalid_argument("--level counts from 1");
    } else if (a == "--log") o.log = value("--log");
    else if (a == "--difficulty") {
      o.difficulty = number("--difficulty");
      if (o.difficulty < 1) throw std::invalid_argument("--difficulty counts from 1");
    } else if (a == "--maze-seed") {
      o.mazeSeed = number("--maze-seed");
      if (o.mazeSeed < 0) throw std::invalid_argument("--maze-seed must be 0 or more");
    } else if (a == "--servers") {
      o.servers = number("--servers");
      if (o.servers < 1 || o.servers > 64) throw std::invalid_argument("--servers must be 1 to 64");
    } else if (a == "--minutes") {
      std::string v = value("--minutes");
      try {
        o.minutes = std::stod(v);
      } catch (const std::exception&) {
        throw std::invalid_argument("--minutes needs a number, got '" + v + "'");
      }
    } else if (a == "--moving") {
      o.moving = true;
    } else if (a == "--moving-level") {
      o.movingLevel = number("--moving-level");
      if (o.movingLevel < 1) throw std::invalid_argument("--moving-level counts from 1");
    } else if (a == "--actions") {
      o.actions = number("--actions");
      if (o.actions != 2 && o.actions != 3) throw std::invalid_argument("--actions must be 2 or 3");
    } else if (a == "--obs") {
      o.obs = number("--obs");
      if (o.obs < 1 || o.obs > 5) throw std::invalid_argument("--obs must be 1, 2, 3, 4 or 5");
    } else if (a == "--init") {
      o.init = value("--init");
    } else if (a == "--test-mazes") {
      o.testMazes = number("--test-mazes");
    } else if (a == "--test-levels") {
      o.testLevels = number("--test-levels");
    } else if (a == "--test-static") {
      o.testStatic = number("--test-static");
    } else if (a == "--mix-static") {
      o.mixStatic = number("--mix-static");
    } else if (a == "--update") {
      o.update = value("--update");
      if (o.update != "best" && o.update != "nes") throw std::invalid_argument("--update must be best or nes");
    } else if (a == "--lr") {
      std::string v = value("--lr");
      try {
        o.lr = std::stod(v);
      } catch (const std::exception&) {
        o.lr = -1;
      }
      if (!(o.lr > 0 && o.lr < 1)) throw std::invalid_argument("--lr needs a number between 0 and 1");
    } else if (a == "--lambda") {
      o.lambda = number("--lambda");
      if (o.lambda < 2 || o.lambda > 256) throw std::invalid_argument("--lambda must be 2 to 256");
    } else if (a == "--antithetic") {
      o.antithetic = true;
    } else if (a == "--checkpoints") {
      o.checkpoints = value("--checkpoints");
    } else if (a == "--promote-at") {
      std::string v = value("--promote-at");
      try {
        o.promoteAt = std::stod(v);
      } catch (const std::exception&) {
        o.promoteAt = -1;
      }
      if (!(o.promoteAt > 0 && o.promoteAt <= 1)) throw std::invalid_argument("--promote-at needs a number between 0 and 1");
    } else if (a == "--target" || a == "--sigma") {
      std::string name = a, v = value(a.c_str());
      double x = -1;
      try {
        x = std::stod(v);
      } catch (const std::exception&) {
      }
      if (!(x > 0 && x <= 1)) throw std::invalid_argument(name + " needs a number between 0 and 1, got '" + v + "'");
      (name == "--target" ? o.target : o.sigma) = x;
    } else if (a == "--speed-bonus") {
      std::string v = value("--speed-bonus");
      try {
        o.speedBonus = std::stod(v);
      } catch (const std::exception&) {
        o.speedBonus = -1;
      }
      if (o.speedBonus < 0 || o.speedBonus > 10) throw std::invalid_argument("--speed-bonus needs a number from 0 to 10");
    } else if (a == "--exam-mazes") {
      o.examMazes = number("--exam-mazes");
      if (o.examMazes < 1) throw std::invalid_argument("--exam-mazes must be 1 or more");
    } else if (a == "--mazes-per-gen") {
      o.mazesPerGen = number("--mazes-per-gen");
      if (o.mazesPerGen < 2) throw std::invalid_argument("--mazes-per-gen must be 2 or more");
    } else if (a == "--hidden") {
      std::string v = value("--hidden");
      o.hidden.clear();
      size_t start = 0;
      for (;;) {
        size_t comma = v.find(',', start);
        std::string part = v.substr(start, comma == std::string::npos ? std::string::npos : comma - start);
        int n = 0;
        try {
          n = std::stoi(part);
        } catch (const std::exception&) {
        }
        if (n < 1 || n > 1024) throw std::invalid_argument("--hidden needs sizes like 16,16 (got '" + v + "')");
        o.hidden.push_back(n);
        if (comma == std::string::npos) break;
        start = comma + 1;
      }
    }
    else if (a == "--resume") o.resume = true;
    else if (a == "--symmetric") o.symmetric = true;
    else if (a == "--opponent") o.opponent = value("--opponent");
    else if (a == "--freeze-at") o.freezeAt = number("--freeze-at");
    else if (a == "--recombine") {
      const std::string v = value("--recombine");
      if (v != "pairs" && v != "elite") throw std::invalid_argument("--recombine must be pairs or elite");
      o.pairedUpdate = v == "pairs";
    } else if (a == "--eval-matches") {
      o.evalMatches = number("--eval-matches");
      if (o.evalMatches < 1) throw std::invalid_argument("--eval-matches must be 1 or more");
    } else if (a == "--matches") {
      o.matches = number("--matches");
      if (o.matches < 2) throw std::invalid_argument("--matches must be 2 or more");
    } else if (a == "--step-size") {
      std::string v = value("--step-size");
      try {
        o.stepSize = std::stod(v);
      } catch (const std::exception&) {
        o.stepSize = -1;
      }
      if (!(o.stepSize > 0 && o.stepSize <= 1)) throw std::invalid_argument("--step-size needs a number between 0 and 1");
    }
    else if (a == "--eval-every") {
      o.evalEvery = number("--eval-every");
      if (o.evalEvery < 0) throw std::invalid_argument("--eval-every must be 0 or more");
    }
    else if (a == "--timeout-penalty") {
      std::string v = value("--timeout-penalty");
      try {
        o.timeoutPenalty = std::stod(v);
      } catch (const std::exception&) {
        o.timeoutPenalty = -1;
      }
      if (!(o.timeoutPenalty >= 0 && o.timeoutPenalty <= 100)) throw std::invalid_argument("--timeout-penalty needs a number from 0 to 100");
    } else if (a == "--near-goal") {
      std::string v = value("--near-goal");
      try {
        o.nearGoal = std::stod(v);
      } catch (const std::exception&) {
        o.nearGoal = -1;
      }
      if (!(o.nearGoal >= 0 && o.nearGoal <= 1)) throw std::invalid_argument("--near-goal needs a number from 0 to 1");
    } else if (a == "--report") {
      // a bare --report (last argument, or followed by another option) means every 120 s
      std::string v = (i + 1 < argc && std::string(argv[i + 1]).rfind("--", 0) != 0) ? value("--report") : std::string("120");
      try {
        o.report = std::stod(v);
      } catch (const std::exception&) {
        o.report = -2;
      }
      if (!(o.report >= 0 && o.report <= 86400)) throw std::invalid_argument("--report needs a number of seconds (0 = off)");
    } else if (a == "--dodge") {
      std::string v = value("--dodge");
      try {
        o.dodge = std::stod(v);
      } catch (const std::exception&) {
        o.dodge = -1;
      }
      if (!(o.dodge >= 0 && o.dodge <= 1)) throw std::invalid_argument("--dodge needs a number from 0 to 1");
    } else if (a == "--retry") {
      o.retry = number("--retry");
      if (o.retry < 0 || o.retry > 1000) throw std::invalid_argument("--retry must be 0 to 1000");
    } else if (a == "--static-share") {
      std::string v = value("--static-share");
      try {
        o.staticShare = std::stod(v);
      } catch (const std::exception&) {
        o.staticShare = -1;
      }
      if (!(o.staticShare >= 0 && o.staticShare <= 1)) throw std::invalid_argument("--static-share needs a number from 0 to 1");
    } else if (a == "--gps-plain" || a == "--gps-moving") {
      std::string v = value(a.c_str());
      if (v != "on" && v != "off") throw std::invalid_argument(a + " must be on or off");
      (a == "--gps-plain" ? o.gpsPlain : o.gpsMoving) = v;
    } else if (a == "--goal") {
      o.goal = value("--goal");
      if (o.goal != "center" && o.goal != "touch") throw std::invalid_argument("--goal must be center or touch");
    } else if (a == "--planner") {
      o.planner = value("--planner");
      if (o.planner != "old" && o.planner != "tracked" && o.planner != "predictive" && o.planner != "auto")
        throw std::invalid_argument("--planner must be old, tracked, predictive or auto");
    } else if (a == "--guide") {
      o.guide = value("--guide");
      if (o.guide != "oracle" && o.guide != "sensed" && o.guide != "auto")
        throw std::invalid_argument("--guide must be oracle, sensed or auto");
    } else if (a == "--time-limit") {
      o.timeLimit = value("--time-limit");
      if (o.timeLimit != "fixed" && o.timeLimit != "route" && o.timeLimit != "long")
        throw std::invalid_argument("--time-limit must be fixed, route or long");
    }
    else if (a == "--steps-per-env") {
      o.stepsPerEnv = number("--steps-per-env");
      if (o.stepsPerEnv < 16) throw std::invalid_argument("--steps-per-env must be 16 or more");
    } else if (a == "--test-round") {
      o.testRound = number("--test-round");
      if (o.testRound < 0 || o.testRound > 9) throw std::invalid_argument("--test-round must be 0 to 9");
    }
    else if (a == "--bench") o.bench = true;
    else if (a == "--help" || a == "-h") return false;
    else throw std::invalid_argument("unknown option " + a);
  }
  return o.mode == "random" || o.mode == "scripted" || o.mode == "play" || o.mode == "train" ||
         o.mode == "sweep" || o.mode == "fingerprint" || o.mode == "exam" ||
         o.mode == "ppo" || o.mode == "test" || o.mode == "frc";
}

std::string defaultModelPath(int level) {
  char buf[64];
  std::snprintf(buf, sizeof buf, "models/felix_level%02d.txt", level > 0 ? level : 1);
  return buf;
}

void applyLevelOption(const Options& o, ILevelSelectable& levels) {
  if (o.level <= 0) return;
  levels.setLevel(o.level);
}

}  // namespace rl
