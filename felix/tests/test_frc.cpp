// Phase 2 self-play without Godot: the fitness formula, the rank-weighted recombination ("the best move
// up"), and the frc_sim protocol client against a tiny fake simulator.
#include <cmath>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include "frc.h"
#include "json.h"
#include "net.h"
#include "rng.h"
#include "test_util.h"

using namespace rl;

static void testFitness() {
  json::Value r;
  std::string err;
  CHECK(json::parse(R"({"score":{"blue":50,"red":30},"robots":[)"
                    R"({"alliance":"blue","fuel_points":12,"climb_points":30,"foul_points":5,"collected":40,"shots_in_zone":20,"ally_contact":3},)"
                    R"({"alliance":"red","fuel_points":3,"climb_points":0,"foul_points":0,"collected":10,"shots_in_zone":5}]})",
                    r, err));
  CHECK(std::fabs(frcFitness(r, 0) - (12 + 30 - 10 + 10 + 2 - 3)) < 1e-9);
  CHECK(std::fabs(frcFitness(r, 1) - (3 - 10 + 0.5)) < 1e-9);
}

static void testRecombine() {
  // 4 variants; the best two (eliteShare 0.5) move the champion, the best one more.
  std::vector<float> theta = {0, 0};
  std::vector<std::vector<float>> eps = {{1, 0}, {0, 1}, {-1, 0}, {0, -1}};
  std::vector<double> fit = {5, 9, 1, 0};
  frcRecombine(theta, eps, fit, 0.1f, 1.0f, 0.5f);
  CHECK(theta[1] > theta[0] && theta[0] > 0);                       // best (+y) weighted more than second (+x)
  CHECK(std::fabs(theta[0] + theta[1] - 0.1f) < 1e-6);              // weights sum to 1: moves sigma * stepSize
}

// Pairs (champion + e at 2p, champion - e at 2p + 1) that played the same match: only the difference inside a pair counts.
static void testRecombinePaired() {
  // Pair 0 played a match worth many points (both variants score high), pair 1 a poor one. Inside pair 0 the - e
  // variant was better, inside pair 1 the + e variant, by more.
  std::vector<float> theta = {0, 0};
  std::vector<std::vector<float>> eps = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}};
  std::vector<double> fit = {900, 901, 3, 1};
  frcRecombinePaired(theta, eps, fit, 0.1f, 1.0f);
  CHECK(theta[0] < 0 && theta[1] > 0);                              // towards - e of pair 0, + e of pair 1
  CHECK(theta[1] > -theta[0]);                                      // the clearer difference weighs more
  CHECK(std::fabs(std::fabs(theta[0]) + std::fabs(theta[1]) - 0.1f) < 1e-6);   // weights sum to 1
  // The old rule is fooled by the rich match: its best variants are both of pair 0, which nearly cancel.
  std::vector<float> old = {0, 0};
  frcRecombine(old, eps, fit, 0.1f, 1.0f, 0.5f);
  CHECK(std::fabs(old[1]) < 1e-9);
  // A tie inside a pair moves nothing.
  std::vector<float> still = {0, 0};
  frcRecombinePaired(still, eps, {5, 5, 2, 2}, 0.1f, 1.0f);
  CHECK(still[0] == 0 && still[1] == 0);
}

// On a noisy problem where every match has its own point scale and luck (like random rules and random robots), the
// paired rule gets much closer to the goal than the elite rule in the same number of matches.
static void testPairedLearnsFaster() {
  const size_t n = 200;
  const int pairs = 60, gens = 150;
  auto run = [&](bool paired) {
    Rng rng(11);
    std::vector<float> theta(n, 0.0f);
    auto dist2 = [&] {
      double d = 0;
      for (size_t i = 0; i < n; ++i) d += (theta[i] - 1.0) * (theta[i] - 1.0);   // the goal: every weight 1
      return d;
    };
    for (int g = 0; g < gens; ++g) {
      std::vector<std::vector<float>> eps(2 * pairs, std::vector<float>(n));
      std::vector<double> fit(2 * pairs);
      for (int p = 0; p < pairs; ++p) {
        const double scale = 1.0 + 4.0 * rng.uniform(), luck = 300.0 * rng.uniform();   // this pair's match
        for (int h = 0; h < 2; ++h) {
          double d = 0;
          for (size_t i = 0; i < n; ++i) {
            if (h == 0) eps[2 * p][i] = rng.gaussian();
            else eps[2 * p + 1][i] = -eps[2 * p][i];
            const double x = theta[i] + 0.05 * eps[2 * p + h][i] - 1.0;
            d += x * x;
          }
          fit[2 * p + h] = luck - scale * d + 0.5 * rng.gaussian();   // + noise of its own
        }
      }
      if (paired) frcRecombinePaired(theta, eps, fit, 0.05f, 1.0f);
      else frcRecombine(theta, eps, fit, 0.05f, 1.0f, 0.25f);
    }
    return dist2();
  };
  const double elite = run(false), paired = run(true);
  std::printf("  noisy test problem, distance left: elite rule %.1f, paired rule %.1f (start 200)\n", elite, paired);
  CHECK(paired < 0.5 * elite);
}

// A fake frc_sim: hello, reset (2 robots), 3 steps, then done with a result.
static void testClient() {
  net::Listener l;
  std::string err;
  CHECK(l.listenOn("127.0.0.1", 0, err));
  std::thread server([&] {
    std::string e;
    net::Socket s = l.accept(5000, e);
    std::string line;
    int steps = 0;
    while (s.readLine(line, 5000, e)) {
      json::Value v;
      json::parse(line, v, e);
      const std::string cmd = v.get("cmd")->text;
      if (cmd == "hello") s.sendLine(R"({"ok":true,"protocol":1,"obs_size":2,"action_size":1,"robots":6,"control_hz":10})", e);
      else if (cmd == "reset") s.sendLine(R"({"obs":[[0.1,0.2],[0.3,0.4]]})", e);
      else if (++steps < 3) s.sendLine(R"({"obs":[[0,0],[0,0]],"done":false})", e);
      else s.sendLine(R"({"obs":[[0,0],[0,0]],"done":true,"result":{"score":{"blue":4,"red":1},"robots":[]}})", e);
    }
  });
  {
    FrcClient c("127.0.0.1", l.port(), 5000);
    CHECK(c.obsSize() == 2 && c.actionSize() == 1);
    auto obs = c.reset(3, {0, 3});
    CHECK(obs.size() == 2 && std::fabs(obs[1][1] - 0.4f) < 1e-6);
    bool done = false;
    json::Value res;
    int n = 0;
    while (!done && n < 10) {
      c.step({{0.5f}, {-0.5f}}, done, res);
      ++n;
    }
    CHECK(done && n == 3 && res.get("score")->get("blue")->number == 4);
  }
  server.join();
}

int main() {
  testFitness();
  testRecombine();
  testRecombinePaired();
  testPairedLearnsFaster();
  testClient();
  TEST_MAIN_END();
}
