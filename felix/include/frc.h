// Phase 2: F.E.L.I.X. learns the FRC 2026 game REBUILT by self-play in frc_sim (the Godot FRC simulator).
//
// Every generation, many matches run at once (one per simulator). In each match ALL 6 robots are driven by
// F.E.L.I.X.: each by its own variant of the current champion network (the champion plus random noise).
// The robots cannot talk to each other; each only sees what its own sensors see (frc_sim/scripts/
// felix_obs.gd) and has to read the others' movements. After the matches, the variants that played best
// for their team are moved up: the next champion is the champion moved towards the best quarter of the
// variants, the best one weighted most (rank-weighted recombination, a robust form of "the best one
// becomes the parent": one lucky match does not decide alone). Variants are seated at random on red and
// blue, so a variant's teammates and opponents are other variants.
//
// A variant's match score (its fitness):
//   its own points (FUEL it scored in an active HUB + its TOWER points) - 2 x the foul points it gave away
//   + 0.5 x (its alliance's total - the opponent's total)             (help the team, win)
//   - 1 per second it spends bumping into a teammate                   (split the work, do not crowd)
//   + 0.05 x FUEL it collected                                          (a small hint while it knows nothing)
//
// Honest progress check every evalEvery generations: the champion drives 3 robots against 3 scripted
// drivers (frc_sim's bot_brain.gd), on fixed match seeds, as blue and as red. Only this decides
// models/frc_best.txt; models/frc_champion.txt is always the newest champion (the demo plays it).
#pragma once
#include <atomic>
#include <string>
#include <vector>

#include "json.h"
#include "mlp.h"
#include "net.h"

namespace rl {

// One frc_sim connection (frc_sim/scripts/ai_match.gd).
class FrcClient {
 public:
  FrcClient(const std::string& host, int port, int timeoutMs = 120000);
  int obsSize() const { return obsSize_; }
  int actionSize() const { return actionSize_; }
  // Starts a match; F.E.L.I.X. drives the robots listed (0-2 blue, 3-5 red), the others are scripted.
  std::vector<std::vector<float>> reset(long long seed, const std::vector<int>& felix);
  // One decision (1/10 s) for every F.E.L.I.X. robot. Returns their next observations; done + result at the end.
  std::vector<std::vector<float>> step(const std::vector<std::vector<float>>& actions, bool& done, json::Value& result);

 private:
  json::Value request(const std::string& line);
  net::Socket sock_;
  int timeoutMs_;
  int obsSize_ = 0, actionSize_ = 0;
};

struct FrcConfig {
  std::string host = "127.0.0.1";
  int port = 9201, servers = 1;
  std::vector<int> hidden = {32, 32};
  bool hiddenGiven = false;      // --hidden was given: a narrower --init / resumed champion is widened to it
  float sigma = 0.06f;           // noise size of a variant
  float stepSize = 1.0f;         // how far the champion moves towards the best variants
  float eliteShare = 0.25f;      // the best quarter of the variants moves up
  // true: frcRecombinePaired instead (only the difference inside each noise pair counts). For training where every
  // match has other rules, robots and pieces: there a variant's raw score says more about its match than about it.
  bool pairedUpdate = false;
  int matchesPerGen = 0;         // matches per generation (0 = one per simulator); played in pairs: see below
  double reportSeconds = 0;      // >0: print a readable summary of the training this often (checked after each generation)
  int evalEvery = 10;            // generations between progress checks against the scripted drivers
  int evalMatchesPerSide = 0;    // 0 = one per simulator
  double maxSeconds = 0;
  int maxGenerations = 1000000;
  unsigned seed = 1;
  std::string initModel;         // start from this model (else random weights)
  std::string opponentModel;     // progress check 2: the champion x3 against this frozen model x3 (e.g. an earlier
                                 // champion); empty = only the check against the scripted drivers
  // Share of each generation's matches played against the scripted team (3 variants vs 3 scripted drivers,
  // sides alternating) instead of pure self-play: a steady, sensible opponent while everyone is still weak.
  float scriptedShare = 0.3f;
  // League (owner, 2026-10-20: play copies of itself, no communication, adapt): every leagueEvery generations the
  // champion is saved into stateDir/league/; this share of each generation's matches puts 3 variants against 3
  // robots driven by one of those earlier champions (picked at random), so F.E.L.I.X. must beat opponents with
  // other habits, not only its current self. Each robot still only sees what its own sensors see.
  float leagueShare = 0.3f;
  int leagueEvery = 25;
  int leagueMax = 10;            // the newest leagueMax snapshots are used (older files stay on disk)
  int freezeAt = 0;              // >0: at this generation the champion is frozen (models/frc_frozen_genN.txt next to
                                 // the champion) and becomes the opponent of progress check 2
  std::string championPath = "models/frc_champion.txt";
  std::string bestPath = "models/frc_best.txt";
  std::string stateDir = "checkpoints/frc";
  std::string logPath = "logs/frc.csv";
  bool resume = false;
};

// Per-robot match result -> fitness (see the header comment).
double frcFitness(const json::Value& result, int robot);

// Rank-weighted recombination: theta += stepSize * sigma * sum_i w_i * eps_i over the best eliteShare of
// the variants (w ~ log, normalised, best first). Public for tests.
void frcRecombine(std::vector<float>& theta, const std::vector<std::vector<float>>& eps, const std::vector<double>& fitness,
                  float sigma, float stepSize, float eliteShare);

// A model made for an earlier, smaller frc_sim (fewer inputs and / or outputs), widened to nIn / nOut. The added
// inputs get weight 0 and the added outputs weight 0 and bias 0, so it plays exactly as before (frc_sim: an output
// of 0 keeps the FREE gate closed). Throws when the model is bigger than the simulator.
// hidden (optional): hidden layers widened to these sizes; the new neurons get small random input weights (seed)
// and feed nothing yet, so the outputs stay the same. Throws when a layer would shrink or the count differs.
Mlp frcFitModel(const Mlp& m, int nIn, int nOut, const std::vector<int>& hidden = {}, unsigned seed = 1);

// For noise pairs that played the same match (eps[2p] = e with fitness[2p], eps[2p + 1] = -e with fitness[2p + 1]):
// theta += stepSize * sigma * sum_p u_p * e_p, where u_p has the sign of fitness[2p] - fitness[2p + 1] and a size
// growing with the rank of that difference's size among the pairs (sum |u_p| = 1; a tie counts 0). What a match
// was worth (its rules, robots, luck) is in both scores of a pair and drops out; frcRecombine ranks the raw scores,
// so there the variants of the richest matches win, plus and minus alike, and mostly cancel.
void frcRecombinePaired(std::vector<float>& theta, const std::vector<std::vector<float>>& eps, const std::vector<double>& fitness,
                        float sigma, float stepSize);

// Trains until the time / generation limit or *stop. Returns 0.
int trainFrc(const FrcConfig& cfg, const std::atomic<bool>* stop);

}  // namespace rl
