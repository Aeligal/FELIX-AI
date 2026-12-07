# Getting started with F.E.L.I.X.

> F.E.L.I.X. is **still in development**. If a command below does not work, please
> [open an issue](../../issues) with the command and the error.

## 1. Install

| You need | For | Get it |
|---|---|---|
| **Godot 4.7** | the simulators (watching, playing, training) | [godotengine.org/download](https://godotengine.org/download) |
| **CMake 3.13+ and a C++17 compiler** | building `felix_agent` (only to train or run the C++ AI) | macOS: `xcode-select --install` + `brew install cmake` · Linux: `sudo apt install build-essential cmake` · Windows: [MinGW-w64](https://www.mingw-w64.org/) + [CMake](https://cmake.org/download/) |
| Python 3.11+ with numpy, opencv, torch | only the camera model in `vision/` | `pip install numpy opencv-python torch` |

### Installing the build tools, step by step

**Windows** (PowerShell):

1. Install [Git](https://git-scm.com/download/win), [CMake](https://cmake.org/download/) (tick *Add CMake to the
   PATH*) and Godot 4.7 (unzip it anywhere).
2. Install the compiler: `winget install BrechtSanders.WinLibs.POSIX.UCRT` (MinGW-w64), or download it from
   [winlibs.com](https://winlibs.com/) and add its `mingw64\bin` folder to the PATH.
3. Open a **new** PowerShell and check: `cmake --version` and `g++ --version` must both print a version.

**macOS:** `xcode-select --install`, then [Homebrew](https://brew.sh/) and `brew install cmake`.

**Linux (Debian / Ubuntu):** `sudo apt install build-essential cmake git`.

Then download F.E.L.I.X.: **Code → Download ZIP** on GitHub, or

```bash
git clone https://github.com/Aeligal/FELIX-AI.git
cd FELIX-AI
```

In every command, `godot` means your Godot program. Make it a short name once:

- **macOS:** `alias godot=/Applications/Godot.app/Contents/MacOS/Godot`
- **Linux:** put the downloaded `Godot_v4.7...` file on your `PATH` as `godot`
- **Windows (PowerShell):** `Set-Alias godot C:\path\to\Godot_v4.7-stable_win64_console.exe`

Or let the setup script do it: it finds Godot, builds the AI and adds the short names `godot` and `felix`
(= `felix/build/felix_agent`) to your shell for good:

- **macOS / Linux:** `./setup.sh`
- **Windows (PowerShell):** `powershell -ExecutionPolicy Bypass -File setup.ps1`

Run all commands from the `FELIX-AI` folder unless a step says `cd felix`.

## 2. Watch F.E.L.I.X. play the 2026 FRC game (Godot only)

```bash
godot --path frc_sim -- --model latest        # all 6 robots driven by the trained champion
godot --path frc_sim                          # scripted robots instead
```

Keys: **H** you drive BLUE 1 (W A S D move, Q / E turn, Space shoot, I intake), **R** new match, **P** pause,
**1-4** speed, **F** full screen. Rules and what is exact or approximate: [frc_sim/README.md](frc_sim/README.md).

The 3D field with six simulated cameras (keys **0** overview, **1-6** look through a robot's camera):

```bash
godot --path frc_sim res://scenes/main3d.tscn
godot --path frc_sim res://scenes/main3d.tscn -- --demo --vision emu    # FELIX playing on camera information only
```

## 3. Drive a maze yourself (Godot only)

```bash
godot --path felix_sim
```

**F1** you drive (arrow keys), **F2** the AI drives. The toolbar picks random or hand-made mazes and moving walls.

## 4. Build the AI program

```bash
cd felix
cmake -S . -B build
cmake --build build -j
ctest --test-dir build --output-on-failure     # all tests should pass
```

The 7 tests need no Godot and take about 30 seconds. If one fails, open an issue with the output of
`ctest --test-dir build --output-on-failure`.

Windows (MinGW): `cmake -S . -B build_win -G "MinGW Makefiles"` then `cmake --build build_win -j`.

## 5. Watch the C++ AI drive the maze simulator

Two terminals:

```bash
godot --path felix_sim -- --ai --realtime                              # terminal 1: the simulator waits for the AI
cd felix && ./build/felix_agent --mode play --episodes 5                # terminal 2: F.E.L.I.X. drives
cd felix && ./build/felix_agent --mode play --moving --difficulty 3     #   moving walls
```

## 6. Train your own models

The helper scripts start several hidden simulators for you (`with_sims.sh` on macOS/Linux, `with_sims.ps1` on
Windows). Tell them where Godot is with `GODOT=/path/to/godot` (PowerShell: `$env:GODOT = "C:\path\to\godot.exe"`).

```bash
cd felix
# maze navigation (PPO), starting from the shipped model
./with_sims.sh --servers 8 --mode ppo --init models/felix.txt --model models/my_maze.txt --minutes 30
./with_sims.sh --mode test --model models/my_maze.txt                    # test it on fresh mazes

# FRC game play (self-play evolution), starting from the shipped champion
./with_sims.sh --sim frc --port 9201 --servers 8 --mode frc --minutes 600 \
  --init models/frc_champion.txt --model models/frc_mine.txt --checkpoints ../checkpoints/frc --log logs/frc.csv --eval-every 10
godot --path ../frc_sim -- --model latest                                # watch the newest frc_*.txt play
```

Add `--resume` to continue a stopped run. `./build/felix_agent --help` lists every option. Fewer `--servers`
uses less CPU. Training is CPU-only; no GPU is needed.

## 7. The Limelight-style camera model (Python)

```bash
cd vision && python -m venv .venv && .venv/bin/pip install numpy opencv-python torch     # Windows: .venv\Scripts\pip
GODOT=/path/to/godot ./gen_data.sh "$PWD/data" 10000 31 32     # labelled camera frames (keep the Godot window visible: it renders them)
.venv/bin/python pack_data.py data/pack data/cap*
.venv/bin/python -m camnet.train data/pack models/camnet.pt --minutes 60 --workers 0      # train the detector
.venv/bin/python calibrate_emulator.py data/pack models/camnet.pt emulator_calib.json      # emulator <- your detector
.venv/bin/python -m camnet.brain --model models/camnet.pt --port 9300 &                  # the camera brain
cd .. && godot --path frc_sim res://scenes/main3d.tscn -- --demo --vision live            # real frames -> detector -> FELIX
```

Every camera's result includes a `limelight` block with `tv tx ty ta tclass tid tl`, the same names a real
Limelight publishes. Without Python, `--vision emu` runs the same demo on the emulator.

More detail on the maze simulator, its protocol and running the AI on a second computer:
[docs/MAZE_SIMULATOR.md](docs/MAZE_SIMULATOR.md). Camera model: [vision/README.md](vision/README.md). The Neural
Explorer (open `tools/explorer/index.html` in a browser): [tools/explorer/README.md](tools/explorer/README.md).

## Help and feedback

Open an [issue](../../issues). F.E.L.I.X. is built by FRC Team 4091 DRIFT — [drift4091.com](https://drift4091.com/).
