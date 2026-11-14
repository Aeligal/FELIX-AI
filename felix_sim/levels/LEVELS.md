# F.E.L.I.X. levels

> **Since the maze generator was added:** these six hand-made levels are no longer trained on. They are part of
> the *exam* for the general model (`felix/models/felix_general.txt`), which solves all six (300/300 drives)
> without ever having seen them. Day-to-day, the simulator generates random mazes; see README section 7. The
> per-level models below are kept in `felix/models/per_level/` for comparison only.

Files: `levelNN.txt` here. The game finds them automatically and sorts them by number. Format:
- `#` wall, `.` floor, `S` start, `G` goal;
- optional comment lines starting with `;` at the top only;
- the first `;name=...` comment sets the display name. Without one, the name is "Level N".

Every level is checked when it loads, and again by `tests/run_tests.gd`:
- exactly one S and one G;
- at most 40 × 24 cells;
- corridors at least 2 cells wide (every floor cell is part of a 2 × 2 block of floor);
- a route from S to G where the robot keeps 18 px from the walls.

## Table

Generated with `godot --headless --path felix_sim --script res://tests/level_report.gd`.
The scripted baseline ran 20 seeded episodes per level (seeds 1–20). The episode limit is 600 steps.

| Level | Name | Size | Route length | Turns | Dead ends | Score | Scripted success | Scripted mean steps (max) |
|---|---|---|---|---|---|---|---|---|
| 1 | Level 1 | 24 x 14 | 51 | 7 | 0 | 72 | 100 % (20/20) | 287 (288) |
| 2 | Wide Serpentine | 19 x 20 | 65 | 6 | 0 | 83 | 100 % (20/20) | 355 (356) |
| 3 | Narrow Switchbacks | 25 x 19 | 75 | 12 | 0 | 111 | 100 % (20/20) | 410 (411) |
| 4 | Dead Ends | 34 x 19 | 68 | 10 | 4 | 118 | 100 % (20/20) | 385 (387) |
| 5 | Zig-Zags and Staircases | 40 x 19 | 70 | 25 | 0 | 145 | 100 % (20/20) | 324 (326) |
| 6 | The Gauntlet | 39 x 23 | 85 | 17 | 5 | 161 | 100 % (20/20) | 473 (475) |

**Difficulty score = route length + 3 × turns + 5 × dead ends.** It increases strictly from level 1 to 6;
`run_tests.gd` checks this. All three numbers are computed from the map by `scripts/level_stats.gd`, not
typed in by hand:
- **Route length:** the fewest cell-to-cell moves (up, down, left, right) from S to G.
- **Turns:** the fewest changes of direction on any route from S to G. A straight 3-wide corridor
  counts 0 turns, even though a cell-by-cell path could wiggle inside it. Each step of a staircase
  counts 2.
- **Dead ends:** side regions that you have to drive into and back out of. For each floor cell, the
  "detour" is the extra moves that S → that cell → G costs compared with the shortest route. Cells
  on the route, and cells next to it (the far side of a wide corridor, or the outer corner of a bend),
  have a detour of 8 or less. A connected region of cells with a detour above 9 counts as one dead end
  when its deepest cell has a detour of 12 or more, which means it reaches about 6 cells off the route.

## The levels

1. **Level 1** (unchanged from Part 1): 2-wide corridors, 7 turns.
2. **Wide Serpentine:** 3-wide corridors in a serpentine with 6 turns. The corridors are wider than in
   level 1, but the route is longer.
3. **Narrow Switchbacks:** 2-wide corridors separated by 1-cell walls, with 12 turns. It has two U-turn
   hairpins: right, down, back left at the top, and up, right, back down at the right side.
4. **Dead Ends:** the same 2-wide corridors, plus 4 dead-end branches. Three of them carry straight on
   past a bend where the real route turns, so they look like the way on. One runs back under the route.
5. **Zig-Zags and Staircases:** three sections:
   - a 45° diagonal staircase: rows 4 cells wide that shift 2 cells every 2 rows, leaving a diagonal
     channel about 1.4 cells wide;
   - a square-wave zig-zag around 1-cell wall stubs, which is a chain of tight hairpins;
   - a stepped staircase up to the goal.
6. **The Gauntlet:** everything combined, and the longest route:
   - two passes exactly 2 cells wide inside 3-wide corridors: the start corridor at columns 5–7, and
     the descent at rows 15–16;
   - 5 dead ends: one going down from the start area, one straight on at the first bend, one where
     the first corridor carries on past the zig-zag, one going down from a zig-zag corner, and the
     left part of the bottom corridor;
   - a square-wave zig-zag;
   - a two-ring spiral that ends at the goal in its centre.

## Design notes

- **Time limit:** the 600-step episode limit is the main constraint on level size. At full speed the
  robot covers about 0.17 cells per step (5.5 px), so a route much longer than about 95 cells cannot be driven
  in time, even perfectly. That is why the score climbs mostly through turns and dead ends, not
  through length. Level 6 (85 cells) takes the scripted baseline 473 of its 600 steps.
- **Dead ends and the scripted baseline:** the scripted baseline steers toward the waypoint on the
  shortest path, so dead ends do not fool it. They matter to a policy that relies on its rays.
- **Fairness:** the scripted baseline reaches 100 % on every level. No level needed changes for
  fairness, and the scripted controller was not changed.

## Calibration (Part 2, measured on the development Mac, game headless)

### Sweep: scripted agent and the level 1 model, 20 episodes per level (seeds 1–20)

`felix_agent --mode sweep` and `felix_agent --mode sweep --model models/felix_level01.txt`:

| Level | Scripted success | Scripted mean steps | Level 1 model success | Wall hits | Mean return | Mean steps |
|---|---|---|---|---|---|---|
| 1 | 100 % | 287 | 100 % | 0 | 54.69 | 469 |
| 2 | 100 % | 355 | 100 % | 0 | 66.01 | 593 |
| 3 | 100 % | 410 | 0 % | 20 | 51.87 | 583 |
| 4 | 100 % | 385 | 0 % | 20 | 36.16 | 445 |
| 5 | 100 % | 324 | 0 % | 20 | 22.76 | 278 |
| 6 | 100 % | 473 | 0 % | 20 | 6.87 | 126 |

As expected, the level 1 model does not generalise to levels 3–6. It does solve level 2, but it is slow there: it
averages 593 of the 600 steps.

### Fresh training per level

Each level was trained with `felix_agent --mode train --level N --generations 300 --model models/per_level/felix_levelNN.txt`:
- Default seed 1, and the trainer unchanged.
- Stopped after 5 minutes of wall-clock time (with Ctrl+C, which saves the model) or after 300 generations,
  whichever came first.
- Afterwards each saved model played 20 seeds never used in training (`--mode play --seed 5000`).

| Level | Generations | Time | Reached the 95 % stop condition? | Last evaluation (20 eval seeds) | Play on 20 unseen seeds | Mean steps |
|---|---|---|---|---|---|---|
| 2 | 7 | 9 s | yes | 100 % | 100 % | 486 |
| 3 | 12 | 6 s | yes | 100 % | 100 % | 587 |
| 4 | 203 | 300 s (time cap) | **no** | 90 % | 85 % (3 wall hits) | 562 |
| 5 | 21 | 14 s | yes | 100 % | 100 % | 511 |
| 6 | 300 | 64 s (generation cap) | **no** | 0 % | 0 % (20 wall hits) | 48 |

What this says about the current learner, a (1+8) evolution strategy with a 16-16 network:
- **Levels 2, 3, 5:** solved quickly with this seed. The models are slow, though: level 3 needs 587 of the
  600 steps, so there is little time to spare.
- **Level 4:** a hard plateau. Fitness stayed near 38 (about 38 cells of progress, then a wall) for
  roughly 100 generations, then climbed to 70.6. At the time cap it reached 90 % on the evaluation seeds,
  just short of 95 %.
- **Level 6:** not learned at all. Every candidate hit a wall within about 50 steps, so the best fitness
  stayed at 0.29. Those episodes are short, which is why 300 generations took only 64 s. Where exactly the
  robot crashes was not investigated. 50 steps is about 8 cells of driving, which puts it in or just after
  the start corridor.
- **Difficulty for the learner vs the score:** the order does not follow the difficulty score. Level 5 (score
  145) was easier for the learner than level 4 (score 118). The score counts turns, and level 5's turns are
  mostly smooth diagonals that this learner handles well.
- **Single seed:** each level was trained with only one seed (seed 1). On level 1 in Part 1, different seeds
  needed between 13 and 197 generations, so treat these numbers as one sample each, not as averages.

### Follow-up: every level solved

Levels 4 and 6 were trained again with seeds 2, 3, 4 and 5, each with up to 1000 generations and no time cap.
The trainer was not changed. Seed 2 solved both:

| Level | Seed | Generations | Last evaluation (20 eval seeds) |
|---|---|---|---|
| 4 | 2 | 29 | 100 % |
| 6 | 2 | 78 | 100 % |

Seed 3 also solved level 6 (59 generations, 95 % on the evaluation seeds). It reached 50/50 unseen seeds,
the same as seed 2. When the runs were stopped, seeds 3–5 on level 4 and seeds 4–5 on level 6 were still stuck.
Level 4 stuck at about fitness 38, the same plateau as the first try; level 6 at about 10–41.

The models in `felix/models/per_level/` (`felix_level04.txt` and `felix_level06.txt` are the seed-2 models) were then
checked on 200 seeds never used in training (`--mode play --level N --episodes 200 --seed 20000`):

| Level | Model | Success | Wall hits | Timeouts | Mean steps |
|---|---|---|---|---|---|
| 1 | felix_level01.txt | 100 % (200/200) | 0 | 0 | 469 |
| 2 | felix_level02.txt | 100 % (200/200) | 0 | 0 | 486 |
| 3 | felix_level03.txt | 100 % (200/200) | 0 | 0 | 587 |
| 4 | felix_level04.txt | 100 % (200/200) | 0 | 0 | 514 |
| 5 | felix_level05.txt | 100 % (200/200) | 0 | 0 | 511 |
| 6 | felix_level06.txt | 100 % (200/200) | 0 | 0 | 497 |

**Main lesson:** with this learner, the training seed matters as much as the level. When a run sits on a
plateau for 50+ generations, try another seed rather than waiting.

**Slow models:** every model is slower than the scripted baseline. Level 3 uses 587 of the 600 steps, so a
small change to the level or the physics could push it into timeouts.

**Start-heading jitter:** it barely matters to these models. Mean returns are nearly identical across seeds,
because a trained model quickly turns onto the same path from any start heading within ±10°.
