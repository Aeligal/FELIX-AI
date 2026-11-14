# F.E.L.I.X. - Field Exploration and Locomotion Intelligence Experiment

A top-down maze simulator in **Godot 4** (the *F.E.L.I.X. Simulator*) and an **AI program (C++17)**, `felix_agent`,
that drives the robot in it over TCP. The AI program also builds and runs on a **Raspberry Pi 4**.

**Step-by-step guide and every command: [GETTING_STARTED.md](../GETTING_STARTED.md). Project status and plans: [README.md](../README.md).**

**The goal: one model that can drive any maze.**
- **Endless mazes:** the simulator generates as many random mazes as you want, at 5 difficulties.
- **One model:** F.E.L.I.X. learns a single model, `felix/models/felix_general.txt`, on brand-new mazes every
  training round, so it cannot memorize them.
- **Honest test:** it is judged on mazes it has never seen, plus six hand-made levels it never trains on.

```
<project folder>/
  felix_sim/    Godot project "F.E.L.I.X. Simulator" (stays on the PC)
    scripts/maze_generator.gd  random mazes from a seed (always valid and drivable, see section 7)
    scripts/level_manager.gd   what is selected (random maze / hand-made level) and what is loaded
    scripts/sim_core.gd     the simulation (no nodes, no physics engine) + build_observation()
    scripts/config.gd       ALL tunable numbers (speeds, reward, rays, port, maze difficulties...)
    scripts/level.gd        maze text parsing + validation
    scripts/level_stats.gd  route length / turns / dead ends / score of a maze
    scripts/level_catalog.gd  finds levels/levelNN.txt
    scripts/nav_field.gd    shortest-path distances / waypoints
    scripts/ai_protocol.gd  JSON request -> JSON reply
    scripts/ai_server.gd    TCP plumbing (one client)
    scripts/main.gd         rendering, HUD, maze selector, keyboard, modes
    levels/levelNN.txt      six hand-made levels (used as an exam); levels/LEVELS.md describes them
    tests/                  headless tests, maze_stress.gd, level_report.gd
  felix/        C++ AI (copy this folder to the Pi)
    include/ src/           interfaces, JSON, protocol, sockets, MLP, agents, trainers, exam, CLI
    tests/                  ctest tests (no Godot needed)
    tools/mock_server.cpp   fake 1D world for testing without Godot
    train_general.sh        starts 8 hidden simulators and trains the general model
    models/felix_general.txt   THE model: drives any maze
    models/per_level/       older one-model-per-level models (Part 2), kept for comparison only
```

In the commands below, `godot` means `/Applications/Godot.app/Contents/MacOS/Godot`. It is set up as an alias in
`~/.zshrc` on this Mac. Run `godot` commands from the project folder (`cd FELIX-AI`), and `felix_agent` commands
from `felix/` (`cd felix`).

---

## 1. The simulator

| What | Command (from `FELIX-AI`) |
|---|---|
| Drive yourself | `godot --path felix_sim` |
| AI mode, watch at real speed | `godot --path felix_sim -- --ai --realtime` |
| AI mode, 5× / full speed | `godot --path felix_sim -- --ai --speed 5` / `godot --path felix_sim -- --ai` |
| AI mode, no window | `godot --headless --path felix_sim -- --ai` |
| Start on random mazes of difficulty 3 / on maze #42 | `godot --path felix_sim -- --difficulty 3` / `-- --maze 42` |
| Start on hand-made level 4 | `godot --path felix_sim -- --level 4` |
| Other port / local connections only | `godot --path felix_sim -- --ai --port 9191 --bind 127.0.0.1` |

The options after `--` are the simulator's own options. Its controls are in this table:

| Key / control | What it does |
|---|---|
| W / S or Up / Down | forward / back (human mode) |
| A / D | slide left / right without turning (strafe; the wheels steer 360 degrees) |
| Left / Right or Q / E | turn |
| **N**, *New maze* button | the next random maze |
| **[** **]**, *<* *>* buttons | easier / harder maze (with a hand-made level: previous / next level) |
| difficulty list | 1 Easy, 2 Medium, 3 Narrow, 4 Hard, 5 Expert |
| *Maze* list, **1**–**6**, **R** | *Random maze* or a hand-made level; R = back to random mazes |
| *New maze each attempt* | Human: a new maze after you reach the goal (a crash retries the same maze). AI: a new maze every episode. |
| F1 / F2 | human mode / AI mode |

- **Crashes and goals:** touching a wall sends you back to the start with a red message. Reaching the green cell
  shows your time.
- **The HUD** shows the counters for the current kind of maze (each difficulty and each hand-made level has its
  own), the AI connection state and steps/s.
- **The thin orange lines** are the 7 distance rays the AI sees. The green dot is the waypoint it is given.
- **The window can be resized.** The maze scales to fit below the top bar.
- **Saved selection:** the selection is remembered between runs, in `user://felix_settings.cfg`. On macOS that is
  `~/Library/Application Support/Godot/app_userdata/F.E.L.I.X. Simulator/`.
- **Arrow keys:** the selector never takes keyboard focus, so the arrow keys always drive. The one exception is
  while a dropdown list is open.

**Changing the maze while the AI drives what the window shows:** the AI's episode in progress ends with
`level_changed`, and its next episode uses the new selection. Training asks for its own mazes, so clicking in the
window never disturbs training.

### Simulator tests (headless)

```bash
cd FELIX-AI
godot --headless --path felix_sim --script res://tests/run_tests.gd        # sim, generator, levels, protocol (~35 s)
godot --headless --path felix_sim --script res://tests/human_mode_test.gd  # real scene: keys, selector, random mazes
godot --headless --path felix_sim --script res://tests/ai_mode_test.gd     # real scene + real TCP client
godot --headless --path felix_sim --script res://tests/maze_stress.gd -- --count 400   # 2000 mazes, all checked
godot --headless --path felix_sim --script res://tests/level_report.gd     # table of the hand-made levels
```
Expected: `0 failures` for each; the exit code is 0 when everything passed. The tests never change your saved
selection.

---

## 2. Building the AI

You need CMake ≥ 3.13 and a C++17 compiler (macOS: Xcode command line tools; Linux/Pi: `build-essential cmake`;
Windows: Visual Studio 2019+ or MinGW).

```bash
cd felix
rm -rf build                     # never reuse a build folder from another machine or an older copy
cmake -S . -B build              # Release (-O2) by default
cmake --build build -j
ctest --test-dir build --output-on-failure
```
Expected: `100% tests passed, 0 tests failed out of 5`. The tests do not need Godot; they use a built-in fake world.

---

## 3. Using the AI

Start the simulator in AI mode first (section 1). Then, from `felix`:

```bash
./build/felix_agent --mode play --episodes 5                    # drive what the window shows
./build/felix_agent --mode play --difficulty 5 --episodes 20    # 20 new Expert mazes (maze number = episode seed)
./build/felix_agent --mode play --difficulty 3 --maze-seed 42   # always maze #42
./build/felix_agent --mode play --level 6                       # a hand-made level
./build/felix_agent --mode scripted --difficulty 4              # the hand-written driver (a baseline)
./build/felix_agent --mode random                               # random actions (crashes)
./build/felix_agent --mode exam                                 # the exam: never-seen mazes + hand-made levels
./build/felix_agent --mode sweep --model models/felix_general.txt   # every hand-made level, table + logs/sweep.csv
./build/felix_agent --mode play --episodes 20 --bench           # also prints timing
./build/felix_agent --mode fingerprint                          # no simulator needed, see section 6
```
- **Another machine:** add `--host <PC-IP> --port 9090` when the simulator runs on another computer.
- **Default model:** `models/felix_general.txt`. Use `--model PATH` for another one.
- **Help:** `./build/felix_agent --help` lists every option.

### Training

```bash
cd felix && ./train_general.sh
```
- **The simulators:** it starts 8 simulators without windows (more parallel episodes = faster training), trains,
  and closes them afterwards.
- **One fresh model on random mazes:** it trains a single model from random weights. Every generation has
  brand-new mazes.
- **Generations:** each generation makes 8 slightly changed copies of the current network. All 9 drive the same
  8 new mazes, and the best one becomes the new current network.
- **Score of one drive:** the fraction of the route driven, plus 1 for reaching the goal, plus up to 0.5 for
  getting there fast. So short and long mazes count the same.
- **Easy to hard:** training starts on Easy mazes. Every 5 generations the model drives 20 held-out mazes of the
  current difficulty. If it solves 90 % of them, the next difficulty unlocks. Every generation also mixes in 2
  mazes of the easier difficulties, so it does not forget them.
- **The exam:** every 25 generations it takes an exam on 20 never-used mazes of each difficulty, plus 5 drives of
  each hand-made level. The best model by exam score is saved.
- **When it stops:** once the exam reaches 95 % at the top difficulty, or on Ctrl+C, which keeps the best model.
- **Output:** the log goes to `logs/train_general.csv`.

Options (all optional):

| Option | Meaning |
|---|---|
| `--model PATH` | where to save (default `models/felix_general.txt`, which is **overwritten**) |
| `--minutes M` | stop after M minutes |
| `--seed S` | another random start |
| `--hidden 32,32` | a bigger network |
| `--init MODEL` | keep training an existing model instead of starting fresh. The model is only replaced if its exam gets better. |
| `--target 0.99` | exam success to stop at |
| `--exam-mazes 40` | exam mazes per difficulty |
| `--mazes-per-gen 16` | mazes per generation (less noisy, slower) |
| `--sigma 0.05` | size of the changes (smaller for fine-tuning with `--init`) |
| `--difficulty D` | start at difficulty D |
| `--servers N` | number of simulators (default 8) |

Training one level only, as in Part 2, still works: `./build/felix_agent --mode train --level 4`, with a simulator
running.

**Watching it learn** (slow, but nice to see):
```bash
cd FELIX-AI && godot --path felix_sim -- --ai --speed 10                                       # terminal 1
cd felix && ./build/felix_agent --mode train --model models/watch.txt --minutes 15    # terminal 2
```

**Columns of `logs/train_general.csv`:**
- generation, difficulty;
- best_fitness (mean score of the winner on this generation's mazes), train_success (its goal rate on them);
- check_success (held-out mazes of the current difficulty, every 5 generations);
- exam_success, exam_mazes, exam_levels (when an exam ran);
- sigma, env_steps, seconds.

### How the model was made, and how good it is

The model in `felix/models/felix_general.txt` was made on this Mac in three stages, all with the commands above:

1. **Fresh training:**
   ```bash
   ./train_general.sh
   ```
   A random network learned all 5 difficulties in about 5 minutes (120 generations). Its first exam was 97.7 %.
   On 1 000 brand-new mazes it then reached the goal in 953 (95.3 %).
2. **Fine-tuning** with less noise (16 or 32 mazes per generation, smaller changes, a bigger exam):
   ```bash
   ./train_general.sh --init models/felix_general.txt --difficulty 5 --target 0.99 --exam-mazes 100 --mazes-per-gen 32 --sigma 0.03
   ```
   Two short rounds raised the result to about 99 % on new mazes.
3. **A careful-driving round:** the same command plus `--speed-bonus 0.1`, so arriving matters more than
   arriving fast. Most remaining failures were clipped corners.

**Final check:** mazes never used in training or in any exam (seeds 8 000 000+ and 9 000 000+):

| | Easy | Medium | Narrow | Hard | Expert | All |
|---|---|---|---|---|---|---|
| set 1 (1 000 mazes) | 200/200 | 200/200 | 198/200 | 197/200 | 196/200 | 991 (99.1 %) |
| set 2 (1 000 mazes) | 200/200 | 200/200 | 196/200 | 197/200 | 192/200 | 985 (98.5 %) |

- **Hand-made levels:** 300/300 (50 drives of each of the six). It never trained on them.
- **Failures:** every one was a wall hit, never a timeout. Most happened in the narrow (2-wide) mazes, often
  near the start or at a hairpin around a 1-cell wall.
- **Compared with the scripted driver:** the scripted driver reaches the goal in essentially every maze, so a
  network of this size could in principle too.
- **Where training stopped:** more fine-tuning rounds bounced between 98 % and 99 % without a clear gain. That
  is the limit of this simple learner (no gradients) and of the 16-16 network.
- **What would push it further:** a bigger network (`--hidden 32,32`), much longer training, or PPO.

---

## 4. Connecting the Pi to the PC

### 4.1 Find the PC's IP address
- **macOS:** `ipconfig getifaddr en0` (Wi-Fi), or `ipconfig getifaddr en1`. You can also look in System Settings → Network.
- **Windows:** `ipconfig` and look for "IPv4 Address" under your Wi-Fi or Ethernet adapter.
- **Linux:** `hostname -I`

The Pi and the PC must be on the same network. From the Pi, test with `ping <PC-IP>`.

### 4.2 Open port 9090 on the PC's firewall
- **macOS:** System Settings → Network → Firewall → Options → add Godot and set it to "Allow incoming connections".
  macOS usually also asks "Allow incoming connections?" the first time Godot listens; click **Allow**. Or, in a terminal:
  ```bash
  sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add /Applications/Godot.app
  sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp /Applications/Godot.app
  ```
- **Windows** (PowerShell as Administrator):
  ```powershell
  New-NetFirewallRule -DisplayName "Godot FELIX 9090" -Direction Inbound -Protocol TCP -LocalPort 9090 -Action Allow
  ```
  Windows may also show a popup the first time Godot listens; allow it for **Private** networks.
- **Linux (ufw):** `sudo ufw allow 9090/tcp`

Start the game with the default bind address (0.0.0.0): `godot --path felix_sim -- --ai --realtime`.

### 4.3 Copy `felix/` to the Pi
Replace `pi` with your user name and `raspberrypi.local` with the Pi's IP if the name does not resolve.
Run this from the top-level project folder on the PC:
```bash
rsync -av --exclude build/ --exclude logs/ felix/ pi@raspberrypi.local:~/felix/
```
If you do not have rsync (for example on Windows), use scp. Then delete the PC's build folder on the Pi:
```bash
scp -r felix pi@raspberrypi.local:~/
ssh pi@raspberrypi.local "rm -rf ~/felix/build"
```
**Coming from Part 1?** The folder used to be called `ai/`, and the program `ai_agent`. On the Pi, the old copy
in `~/ai` (including its `build/`) is not used any more. Delete it with `rm -rf ~/ai` once `~/felix` works.
Always build `felix` in a fresh `build/` folder.

### 4.4 Build on the Pi
```bash
ssh pi@raspberrypi.local
sudo apt update
sudo apt install -y build-essential cmake
cd ~/felix
rm -rf build                     # never reuse a build folder from another machine or an older copy
cmake -S . -B build
cmake --build build -j4
ctest --test-dir build --output-on-failure
```
`test_mlp` includes a **reference model test**. It checks that the Pi computes exactly the same output bits as
the development PC did. If it passes, the Pi's network math matches the PC's bit for bit.

### 4.5 Run on the Pi against the game on the PC
```bash
./build/felix_agent --mode play --host <PC-IP> --episodes 5                     # what the window shows
./build/felix_agent --mode play --host <PC-IP> --difficulty 4 --episodes 20 --bench
./build/felix_agent --mode exam --host <PC-IP>
```
Train on the PC with `train_general.sh`. It needs Godot, which only runs on the PC, and training over the network
would be much slower.
`--bench` shows what the Pi can do: forward-pass time and round-trip time over the real network.
Over Wi-Fi, expect a round trip of a few milliseconds instead of microseconds. That is still far below the 50 ms control step.

---

## 5. Troubleshooting

**`connection refused by <ip>:9090`**
- The game is not in AI mode. Press F2, or start it with `-- --ai`. The window HUD should say "waiting for client".
- The port differs. `--port` must match on both sides.
- The game was started with `--bind 127.0.0.1`. That only accepts connections from the same machine; use the default 0.0.0.0.
- Another client is already connected. The game serves one client at a time; a second one gets `server busy`.

**`connection ... timed out`** (instead of refused)
- Wrong IP, the machines are on different networks, or the PC firewall silently drops the port (section 4.2).
  On a guest Wi-Fi network, devices often cannot reach each other.

**`no reply within 120000 ms`**: the game is paused or stuck. For example, a window that is minimised on some
systems, or a breakpoint in the Godot editor.

**Build fails on the Pi**
- `cmake: command not found` or `c++: not found`: run `sudo apt install -y build-essential cmake`.
- `CMakeCache.txt ... different` or "does not match the source": you copied the PC's `build/` folder.
  Run `rm -rf build` and configure again.
- `CMake 3.13 or higher is required`: your OS is very old. Update Raspberry Pi OS, or install a newer CMake.
- The compiler runs out of memory, or the Pi freezes: use `cmake --build build -j2` (or `-j1`).
- `filesystem` errors with GCC 8 or older: update the OS. Raspberry Pi OS Bullseye and Bookworm ship GCC 10 and 12, which work.

**The robot in human mode does not move**: click on the game window to give it keyboard focus, and press F1.
If the level dropdown list is open, close it first (Esc or click elsewhere).

**`no model file models/felix_general.txt yet`**: train one (`./train_general.sh`), or pass `--model PATH`.

**`has no maze generator`**: the simulator is an older version. Start the one in `felix_sim`.

**`set_level ...: an episode is running`**: `set_level` is only accepted between episodes. `felix_agent` only sends it
before the first episode, so you will only see this with your own client.

**`does not report levels`**: the game is an older version (Part 1) that has no levels. `scripted`, `play` and `train`
still work against it, but `--level` and `sweep` do not.

**`Cannot listen on ... Is the port in use?`**: another simulator is still running (for example one left over from
training). Close it, or run `pkill -f "Godot.*--ai"`.

**Level error at start-up**: a hand-made level file is invalid. The message says which file, and what is wrong with it: no S or G,
larger than 40 × 24, a passage only 1 cell wide, or no route the robot fits through.

---

## 6. Checking that a model behaves identically on two machines

```bash
./build/felix_agent --mode fingerprint                     # models/felix_general.txt
./build/felix_agent --mode fingerprint --model models/per_level/felix_level01.txt   # always 57bbfcdc
```
This prints the network's outputs for 8 fixed inputs and a hash of their exact bits (the last line). Run it on the PC and on the Pi. The same hash means the same actions for the same observations.
How this is guaranteed:
- weights are saved with 9 significant digits, which restores every float exactly;
- the network sums in a fixed order;
- the build disables fused multiply-add (`-ffp-contract=off`);
- `tanh` is computed with plain arithmetic instead of the C library (which can differ in the last bit).

---

## 7. How it works (short)

**Simulation** (`sim_core.gd`). It does not use Godot physics. The robot has a fixed step of 1/20 s, made of
3 ticks of 1/60 s. It turns by `turn × 2.5 rad/s` (positive = clockwise) and moves forward at
`forward × 110 px/s` (reverse is half speed). Collision is a 10 px circle against wall cells. The distance
rays are cast through the grid with DDA. Everything is deterministic: same seed + same actions = same
episode. The tests check this.

**Observation** (11 floats, built only in `build_observation()`):

| Index | Meaning | Range |
|---|---|---|
| 0–6 | ray distance at −90, −60, −30, 0, +30, +60, +90° (negative = left) ÷ 6 cells | 0..1 |
| 7–8 | sin, cos of the bearing from heading to the next waypoint (positive = to the right) | −1..1 |
| 9 | remaining shortest-path distance ÷ distance at the start | 0..1 |
| 10 | forward speed ÷ max speed | −0.5..1 |

> **Where the route guide (7–9) comes from** depends on `--guide`:
> - **`oracle`** (the original, still the default): the simulator's shortest path on the WHOLE maze, like a GPS
>   arrow. The network stores no map, but this arrow is computed from one, so with it F.E.L.I.X. only has to
>   follow the arrow without crashing. It does not have to find the way.
> - **`sensed`** (added 2026-10-15): F.E.L.I.X.'s own map, built only from its 7 rays as it drives
>   (`sensed_map.gd`). It knows only its own position (odometry) and where the goal is. Unseen space is
>   assumed open, so the arrow can lead into dead ends; once their walls are seen it re-plans. Anything a ray
>   hits is a wall in this map, moving walls included, and a cell is cleared again when a ray sees it empty.
>   When the only way is through a moving wall, the arrow keeps pointing that way and F.E.L.I.X. must wait.
>   `tests/sensed_guide_test.gd` proves it has no maze knowledge: opening a far-away shortcut it has not seen
>   leaves its inputs exactly unchanged (the oracle's inputs do change).

**Random mazes** (`maze_generator.gd`). A seed and a difficulty always give the same maze:
1. **Carving:** the map is a grid of square "blocks" (corridors 3 cells wide on Easy and Medium, 2 cells wide
   above), separated by 1-cell walls. A randomized depth-first search carves a *perfect maze* through the blocks:
   exactly one way between any two places. A "straight" setting decides how often it keeps going straight,
   which gives long corridors, or turns, which gives zig-zags.
2. **Start and goal:** S and G go on two blocks whose route is within the difficulty's range. That keeps every
   route short enough to drive in 600 steps.
3. **Side branches:** branches off the route become dead ends, or get filled in, depending on the difficulty.
4. **Checks before use:** a maze is only used if it passes the level validator (S, G, size, 2-wide corridors),
   the robot-clearance check, **and** a real drive by the scripted controller to the goal within 600 steps.
   Otherwise the next variant of the same seed is tried, also deterministically.

In 2 000 test mazes (400 per difficulty), every one passed on the first try. The slowest scripted drive took 445
of the 600 steps. Difficulties:

| Difficulty | Corridors | Blocks | Route (blocks) | Dead ends kept | Map |
|---|---|---|---|---|---|
| 1 Easy | 3 wide | 5 × 4 | 4–8 | none | 21 × 17 |
| 2 Medium | 3 wide | 7 × 5 | 6–12 | 30 % | 29 × 21 |
| 3 Narrow | 2 wide | 8 × 6 | 8–16 | 50 % | 25 × 19 |
| 4 Hard | 2 wide | 11 × 7 | 12–22 | 80 % | 34 × 22 |
| 5 Expert | 2 wide | 13 × 7 | 16–28 | all | 40 × 22 |

**Moving walls** (`movers.gd`, levels in `felix_sim/levels/moving/`; see its README).
- **Kinds:** predictable *patrol* blocks slide back and forth on a fixed track. *Random* blocks move at a constant
  speed and pick a new random direction every 1–3 s, or when they reach the edge of their zone.
- **Determinism:** the walls move before the robot in every tick, and everything is deterministic from the
  episode seed.
- **Contact:** touching one is a wall hit (`hit: moving_wall`). The rays see moving walls.
- **Where they appear:** the four hand-made moving levels, and the generator family `moving`: 3 difficulties,
  4-wide corridors, with doors, sweepers and random blocks placed on the route.
- **Fairness:** every moving maze must be solved by a look-ahead reference driver before it is used.

**Observation version 2** (18 values). A client asks for it with `{"cmd":"hello","obs_version":2}`;
`felix_agent` does this automatically for 18-input models and for `--moving` training.

| Index | Meaning | Range |
|---|---|---|
| 0–10 | the same 11 values as version 1 | |
| 11–17 | how fast each ray changes: (ray now − ray one step ago) × 20; negative = something is getting closer | −1..1 |

A single snapshot of distances cannot show whether a wall is coming closer or moving away; these rates can.
Version 1 stays the default, so the 11-input model and older clients work unchanged.

**Waypoint (`oracle` guide).** The shortest path is computed once per maze, on a 4×4 grid inside each cell, and it keeps
18 px away from walls. The waypoint is the farthest point on that path, at most 2 cells ahead, that the
robot can reach in a straight line without touching a wall. (A plain 2-cell look-ahead sometimes pointed
"through" a corner and steered the robot into it.)

**Waypoint (`sensed` guide).** The plan comes from A* on a half-cell grid of the robot's own map, with an extra
cost next to known walls so it keeps to the middle of corridors. It is re-planned when a newly seen wall
touches the route, or when a blocked cell is seen empty again (at most every 3 steps; every 10 for cleared
cells). The waypoint is picked like the oracle's, keeping 18 px from known walls.

**Time limit** (`--time-limit`): `fixed` = 600 steps (30 s). `route` = 4× the time to drive the true route at
full speed, plus 10 s when there are moving walls (waiting is part of the task), between 600 and 2400 steps.

**Reward** (all values in `config.gd`):
- +1 per cell of path distance gained;
- −0.01 per step;
- +10 for the goal (episode ends);
- −5 for touching a wall (episode ends);
- truncated after 600 steps (`timeout`).

`reset(seed)` adds ±10° of random heading at the start.

**Protocol:** one JSON object per line over TCP, strictly request → reply. Errors come back as
`{"error":"..."}` and the connection stays open. See `felix/include/protocol.h`.

| Request | Reply |
|---|---|
| `{"cmd":"hello"}` | `{"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20,"levels":6,"level":0,"difficulties":5,"source":"random","difficulty":1,"maze_seed":1}` |
| `{"cmd":"reset","seed":1234}` | `{"obs":[...],"level":0,"name":"Random maze #1 (Easy)","route_length":21.5,"maze_seed":1,"difficulty":1}`. Uses what the window has selected. |
| `{"cmd":"reset","seed":7,"maze":{"seed":42,"difficulty":3}}` | the same, but on generated maze #42 of difficulty 3, whatever the window shows |
| `{"cmd":"step","action":[f,t]}` | `{"obs":[...],"reward":r,"done":b,"truncated":b,"event":"none","progress":0.12}` |
| `{"cmd":"set_maze","difficulty":4,"seed":7}` | `{"ok":true,"difficulty":4,"maze_seed":7,"name":"..."}`: the window switches to random mazes. Both fields are optional. |
| `{"cmd":"set_level","level":3}` | `{"ok":true,"level":3,"name":"Narrow Switchbacks"}`: the window switches to hand-made level 3 |
| `{"cmd":"close"}` | `{"ok":true}`, then the server disconnects |
| moving walls | `hello` may send `"obs_version":2`; `maze` may have `"family":"moving"`; `set_level` may have `"set":"moving"`; `set_maze` may have `"family"`; step replies may have `"hit":"wall"` or `"moving_wall"`; reset replies have `"moving_walls"`. |

`event` is one of `none`, `wall_hit`, `goal`, `timeout`, `level_changed`. `level` is 0 for a generated maze. `progress`
is the fraction of the route driven (0..1). `set_level` and `set_maze` are refused while an episode is running.
Everything beyond Part 1's `hello`/`reset`/`step`/`close` was *added* as optional fields, so older clients still work.
Clients ignore fields they do not know.

**Learners:**
- **The general trainer** (`felix/src/general_trainer.cpp`, section 3) trains one model on new random mazes.
- **The single-level trainer** (`felix/src/es_trainer.cpp`) is the original one, used with `--level N`.
- **How both learn:** both are (1+8) evolution strategies. Each generation they make 8 noisy copies of the best
  network, score those copies *and the current best* on the same episodes, and keep the winner. No gradients are
  needed. PPO comes in a later phase.
