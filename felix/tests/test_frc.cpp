// Phase 2 self-play without Godot: the fitness formula, the rank-weighted recombination ("the best move
// up"), and the frc_sim protocol client against a tiny fake simulator.
#include <cmath>
#include <string>
#include <thread>
#include <vector>

#include "frc.h"
#include "json.h"
#include "net.h"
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
  testClient();
  TEST_MAIN_END();
}
