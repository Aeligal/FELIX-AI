// A tiny fake world for tests without Godot: a 1D corridor.
//
// The robot starts near x = 1 and must reach x >= 10. action[0] moves it
// (+ forward, - backward); action[1] is ignored. Going below x = 0 is a
// "wall hit". It deliberately uses obs size 3 (not 11) to prove the client
// reads the size from the hello reply instead of assuming it.
// Fake levels: level N puts the goal at x = 10 + 2 (N - 1).
// Fake generated mazes: maze (seed, d) puts the goal at x = 8 + 2 d + (seed % 3).
#pragma once
#include <atomic>
#include <string>

#include "interfaces.h"
#include "net.h"

namespace rl {

class CorridorEnv : public IEnvironment {
 public:
  std::vector<float> reset(unsigned seed) override;
  StepResult step(const std::vector<float>& action) override;
  int obsSize() const override { return 3; }
  int actionSize() const override { return 2; }
  bool active() const { return active_; }
  void setLevel(int level);   // takes effect immediately (the server decides when)
  void setMaze(long long seed, int difficulty);
  float routeLength() const { return goalX_ - start_; }
  void endEpisode() { active_ = false; }
  std::vector<float> observe() const;

 private:
  float goalX_ = 10.0f;
  float start_ = 1.0f;
  float x_ = 0.0f;
  int steps_ = 0;
  bool active_ = false;
};

// How the mock server behaves (the bad modes test the client's error handling).
enum class MockMode { Normal, DropAfterHello, GarbageAfterHello };

// Level support of the mock server, like the Godot level selector.
struct MockLevels {
  int count = 0;                  // 0 = no levels (behaves like a Part 1 server)
  int difficulties = 0;           // > 0: fake maze generator with this many difficulties
  int initial = 1;                // selected level at start
  // Another thread sets this to N to act like a user picking level N in the
  // Godot UI. The server applies it before handling the next request: if an
  // episode is running, that request (a step) ends it with "level_changed".
  std::atomic<int> uiSelect{0};
};

// Serves clients on `listener` one at a time, speaking the real protocol with
// a CorridorEnv, until `stop` becomes true (checked about every 100 ms) or
// `maxClients` clients have been served (0 = no limit). The selected level is
// kept across clients, as in Godot.
void runMockServer(net::Listener& listener, const std::atomic<bool>& stop, MockMode mode = MockMode::Normal,
                   int maxClients = 0, MockLevels* levels = nullptr);

}  // namespace rl
