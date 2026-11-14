# F.E.L.I.X. — Field Exploration and Locomotion Intelligence Experiment

**An open AI that learns to play *FIRST* Robotics Competition games in simulation.**
Built by students of **FRC Team 4091 DRIFT**.

> 🚧 **Still in development.** F.E.L.I.X. is a working research project, not a finished product. Things change
> every week, models get retrained, and some parts are experimental. Bug reports and ideas are welcome
> (open an [issue](../../issues)).

![F.E.L.I.X. driving all six robots in a REBUILT match](docs/felix_match.png)

## What it does

F.E.L.I.X. is a small neural network plus a training system. It learns entirely inside simulators, with no
hand-written strategy:

| Part | What F.E.L.I.X. learns | Status |
|---|---|---|
| **1. Navigation** — [`felix_sim/`](felix_sim) | Drive through mazes it has never seen, with moving walls, without GPS, using its own map and memory | Done: **91.5%** success on three independent test sets |
| **2. Game play** — [`frc_sim/`](frc_sim) | Play full 3-vs-3 matches of the 2026 FRC game *REBUILT*: collect FUEL, score in the right shift, defend, cooperate without talking | Trained by self-play; current champion wins **100%** of test matches against scripted drivers |
| **3. Vision** — [`vision/`](vision) | A Limelight-style camera model in a 3D version of the field: detects balls and robots, reads AprilTags, tracks and predicts robots it cannot see | Experimental, early results |

The AI program (`felix_agent`) is plain C++17 with no dependencies. It builds on macOS, Windows and Linux,
including small ARM boards. The simulators run in the free [Godot 4.7](https://godotengine.org/) engine.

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

🌐 **[teamdrift.org](https://teamdrift.org)** · 📊 [Team 4091 on The Blue Alliance](https://www.thebluealliance.com/team/4091)

If F.E.L.I.X. helps your team, tell us! Supporting DRIFT through the website keeps projects like this going.

## Using F.E.L.I.X. in your own project

You are welcome to use, study and change this code under the [MIT License](LICENSE). Please keep the credit to
Team 4091 DRIFT. This repository is updated as development continues, so pull often.

*FIRST*®, the *FIRST* logo, and *FIRST* Robotics Competition are trademarks of *FIRST*. F.E.L.I.X. is a student
project and is not endorsed by *FIRST*.
