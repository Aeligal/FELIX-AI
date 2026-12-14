# F.E.L.I.X. — Field Exploration and Locomotion Intelligence Experiment

**An open AI that learns to play *FIRST* Robotics Competition games in simulation.**
Built by students of **FRC Team 4091 DRIFT**.

> 🚧 **Still in development.** F.E.L.I.X. is a working research project, not a finished product. Things change
> every week, models get retrained, and some parts are experimental. Bug reports and ideas are welcome
> (open an [issue](../../issues)).

![F.E.L.I.X. driving all six robots in a REBUILT match](docs/felix_match.png)

## 🎥 Watch it play

### FELIX vs a hand-coded strategy: 30 matches, 30 wins

[![FELIX (blue) against the MECO-style scripted strategy (red)](docs/felix_vs_meco_style.gif)](videos/12_2026-12-13_felix-camera-vs-meco-style_60fps.mp4)

**Blue** is FELIX, trained only through simulated cameras. **Red** is a scripted strategy that DRIFT built from
ideas in another team's public README (a MECO-style strategy, not MECO's own model). Both sides use the same robot
skills; only the decisions differ. FELIX won **all 30** test matches, on average **375 – 309**. The match in the
video ends **435 – 328**.
[Full match, 60 fps](videos/12_2026-12-13_felix-camera-vs-meco-style_60fps.mp4)

### What FELIX actually sees

[![The camera model: six robot cameras, detections, AprilTags and tracks](docs/felix_camera_dashboard.gif)](videos/13_2026-12-13_felix-camera-model-dashboard_60fps.mp4)

Each of the six robots sees the field through its own Limelight-style camera (320×240). On every frame you can see:

- **Boxes:** FUEL and robots it detects, with team, distance and heading.
- **Green squares:** the AprilTags it reads to find where it is.
- **Map on the right:** every robot it is tracking, including robots it can no longer see, with their predicted
  paths.
- **Live scores:** precision and recall against the ground truth.

FELIX chooses what to do from these numbers alone. It never sees the true positions. In this recording the boxes
come from the emulator: the trained detector's measured misses and noise, applied without rendering. The camera
images are real renders.
[First 66 s, 60 fps, 1080p](videos/13_2026-12-13_felix-camera-model-dashboard_60fps.mp4)

## What it does

F.E.L.I.X. is a small neural network plus a training system. It learns entirely inside simulators, with no
hand-written strategy:

| Part | What F.E.L.I.X. learns | Status |
|---|---|---|
| **1. Navigation** — [`felix_sim/`](felix_sim) | Drive through mazes it has never seen, with moving walls, without GPS, using its own map and memory | Done: **91.5%** success on three independent test sets |
| **2. Game play** — [`frc_sim/`](frc_sim) | Play full 3-vs-3 matches of the 2026 FRC game *REBUILT*: collect FUEL, score in the right shift, defend, cooperate without talking | Trained by self-play; current champion wins **100%** of test matches against scripted drivers |
| **3. Vision** — [`vision/`](vision) | A Limelight-style camera model in a 3D version of the field: detects balls and robots, reads AprilTags, tracks and predicts robots it cannot see | Experimental, early results |

The AI program (`felix_agent`) is plain C++17 with no dependencies. It builds on macOS, Windows, Linux and the
**Raspberry Pi**. The simulators run in the free [Godot 4.7](https://godotengine.org/) engine.

## Try it in 5 minutes

1. Install **Godot 4.7** from [godotengine.org/download](https://godotengine.org/download).
2. Download this repo: green **Code** button → **Download ZIP**, then unzip it (or `git clone`).
3. Open a terminal in the unzipped folder and watch F.E.L.I.X. drive all six robots in a REBUILT match:

```bash
godot --path frc_sim -- --model latest
```

`godot` means your Godot program (on macOS `/Applications/Godot.app/Contents/MacOS/Godot`, on Windows the
`Godot_v4.7...exe` you downloaded). Press **H** to take over BLUE 1 yourself.

**Full guide** (every OS, driving the mazes, building and training your own model):
**[GETTING_STARTED.md](GETTING_STARTED.md)**.

## 👁️ Limelight-style vision: FELIX only knows what its camera sees

Real FRC robots don't get a perfect map of the field. Most of them see through a **Limelight** camera. So
FELIX is trained the same way:

- **Every robot has a simulated Limelight.** The 3D version of the REBUILT field renders a real camera image
  for each of the six robots. The camera is 320×240 with a 91° wide lens like a Limelight 3G, mounted 42 cm
  up and tilted 12° down, with realistic latency.
- **A neural detector reads the image.** It is a small CenterNet-style network of about 0.2 M parameters. It
  finds FUEL and robots, tells blue from red, and estimates distance and heading.
- **AprilTags and botpose.** It finds the 36h11 AprilTags on the HUB, TOWER and OUTPOST and computes the
  robot's field position from all visible tag corners at once (MegaTag-style PnP).
- **It speaks Limelight.** For every camera, the "camera brain" (`vision/camnet/brain.py`) publishes the
  same numbers a Limelight sends to NetworkTables: `tv`, `tx`, `ty`, `ta`, `tclass`, `tid`, `tl`, plus
  `botpose`. Code written against these values reads the simulated camera like a real one.
- **Memory for what it can't see.** A world model tracks every robot the camera has seen. It keeps unseen
  robots for 6 seconds and assumes they keep moving along their last speed, which fades. (A learned path
  predictor exists, off by default: the one trained so far measured worse. `FELIX_PREDICTOR=1` turns it on.)
- **Thousands of matches without rendering.** For fast headless training, an emulator gives FELIX the same
  output format. `vision/calibrate_emulator.py` sets its misses and noise from your trained detector, so
  they are measured, not guessed.

```bash
godot --path frc_sim res://scenes/main3d.tscn -- --demo --vision emu   # two windows: the match + every camera and its numbers
```

Full details: [vision/README.md](vision/README.md).

## 🍓 Runs on a Raspberry Pi

The AI is one small C++17 program, `felix_agent`. It needs nothing beyond the standard library and sockets,
so it builds on a **Raspberry Pi 4** with `cmake` in a few minutes:

- **Bit-exact everywhere.** The network computes the same output bits on a Mac, a Windows PC and a Pi.
  It uses its own portable math and no fused multiply-add, and a reference-model test proves the match on
  your own board (`ctest`).
- **Fast enough to spare.** A forward pass takes microseconds, far below FELIX's 50 ms (20 Hz) control step.
  `--bench` measures the Pi's speed and network round trip on your setup.
- **Plug it into anything.** FELIX talks to its world through one line of JSON per step over TCP:
  observations in, actions out. The simulator is one world. Your own program can be another: a different
  simulator, a test rig or your team's robot code. Write the same small adapter and FELIX doesn't know the
  difference.
- **Try it now.** Run the simulator on your PC and FELIX on the Pi, connected over your network:

```bash
# on the PC:  godot --path felix_sim -- --ai --realtime
# on the Pi:
sudo apt install -y build-essential cmake
cd felix && cmake -S . -B build && cmake --build build -j4 && ctest --test-dir build
./build/felix_agent --mode play --host <PC-IP> --episodes 5 --bench
```

Step-by-step Pi setup, the protocol and troubleshooting:
[docs/MAZE_SIMULATOR.md](docs/MAZE_SIMULATOR.md#4-connecting-the-pi-to-the-pc).

## What is in here

```
felix/        the AI: C++ trainers (evolution, PPO, self-play), network, tests, trained models
felix_sim/    Phase 1 simulator: mazes, moving walls, sensors
frc_sim/      Phase 2 simulator: the REBUILT field, 504 FUEL, 6 robots, the 2026 rules (2D and 3D)
vision/       camera model: detector, AprilTag pose, tracking and path prediction
realism/      real 2026 match scores (from The Blue Alliance) used to make the simulation realistic
tools/explorer/  F.E.L.I.X. Neural Explorer: see the network think, live in a browser
docs/         design documents and the maze simulator guide
videos/       recordings of F.E.L.I.X. learning
```

## About Team 4091 DRIFT

**DRIFT** is the *FIRST* Robotics Competition team of **The Carol Morgan School** in **Santo Domingo,
Dominican Republic**, competing since **2012**. F.E.L.I.X. is built by the team's AI division, led by a
teacher and developed by students who are learning machine learning by doing it.

Some of the team's recognitions:

- Regional Chairman's Award (2017, 2018)
- Engineering Inspiration Award (2013, 2023, 2024, 2025)
- Woodie Flowers Finalist Award (2017, 2018), *FIRST* Dean's List Finalist (2018, 2024)
- Team Spirit Award and *FIRST* Leadership Award Finalist (2026)

🌐 **[drift4091.com](https://drift4091.com/)** · 📊 [Team 4091 on The Blue Alliance](https://www.thebluealliance.com/team/4091)

If F.E.L.I.X. helps your team, tell us! Supporting DRIFT through the website keeps projects like this going.

## Using F.E.L.I.X. in your own project

You are welcome to use, study and change this code under the [MIT License](LICENSE). Please keep the credit to
Team 4091 DRIFT. This repository is updated as development continues, so pull often.

*FIRST*®, the *FIRST* logo, and *FIRST* Robotics Competition are trademarks of *FIRST*. F.E.L.I.X. is a student
project and is not endorsed by *FIRST*.
