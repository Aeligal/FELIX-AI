# FRC 2026 REBUILT simulator (phase 2: game play)

A clean, separate Godot 4.7 project: a 2D top-down replica of the 2026 *FIRST* Robotics Competition game
**REBUILT**, for training F.E.L.I.X. on real match tasks (collect FUEL, shoot into the HUB during the right
shifts, climb the TOWER, play around opponents and allies). It shares nothing with `felix_sim/` (the maze
simulator) except the language.

```bash
godot --path frc_sim                                                   # watch / play a match
godot --headless --path frc_sim --script res://tests/match_test.gd    # tests (~35 s)
```
Keys: **H** = you drive BLUE 1 (W A S D move in screen directions, Q / E turn, Space shoot, C climb, I intake),
R new match, P pause, 1-4 speed x1 / x2 / x4 / x8, F full screen. The view scales with the window (drag it
bigger and the field gets bigger). Command line: `-- --seed N --speed N`.

## What is in it

| Part | File | Notes |
|---|---|---|
| Numbers from the 2026 Game Manual | `scripts/rules.gd` | field, elements, FUEL, timing, points, fouls |
| Field geometry | `scripts/field.gd` | HUBS, BUMPS, TRENCHES, TOWERS, DEPOTS, OUTPOST openings; red = blue rotated 180 degrees |
| FUEL physics | `scripts/fuel.gd` | 504 balls: roll / bounce / push each other, 3D ballistic flight, into the HUB's top opening, out of its 4 exits into the NEUTRAL ZONE |
| Robots | `scripts/robot.gd` | swerve-style drive (forward / turn / strafe like F.E.L.I.X.), front intake, shooter, climber; specs are variables |
| Match | `scripts/game_core.gd` | clock, HUB shifts, scoring, climbing, OUTPOST human player, fouls G407 / G418 / G420, ranking points |
| Scripted drivers | `scripts/bot_brain.gd` | reference opponents / allies: collect, wait for the active shift, shoot, climb |
| Window | `scripts/main.gd` | drawing, HUD, keyboard |

## Accuracy

From the manual (exact): field 651.2 x 317.7 in; ALLIANCE ZONE 158.6 in; HUB 47 x 47 in on the zone edge,
top opening 41.7 in at 72 in, 4 exits; BUMPS 73.0 x 44.4 in; TRENCH 47 in deep, 50.34 x 22.25 in clearance;
TOWER 49.25 x 45 in, rungs 27 / 45 / 63 in; DEPOT 42 x 27 in with 24 FUEL; OUTPOST 32 in opening, 24 FUEL
in the chute; FUEL 5.91 in, 504 total, 8 preload per robot, 360 in the NEUTRAL ZONE box (206 x 72 in);
match 20 s AUTO + 10 s TRANSITION + 4 x 25 s SHIFTS + 30 s END GAME; HUB shift order (AUTO winner inactive
first, coin flip on a tie), 3 s grace after a HUB deactivates and after AUTO; 1 point per FUEL in an
active HUB; TOWER 15 (AUTO L1, max 2 robots) / 10 / 20 / 30; fouls 5 / 15; robot limits (110 in perimeter,
30 in height).

Approximate (only in the field drawings, not the manual text): where the TOWER, DEPOT and OUTPOST sit along
each alliance wall (`TOWER_CENTER_Y`, `DEPOT_CENTER_Y`, `OUTPOST_CENTER_Y` in `rules.gd`); the TRENCH leg
widths (the manual's widths add up to 6.6 in more than the field width, so the TRENCH runs from the BUMP to
the guardrail with the 50.34 in clearance centred). The HUB exits' speed and spread, rolling friction and
bounce are estimates.

Harder robot rules (owner, 2026-10-19): a **fixed shooter** (it fires where the robot faces, within 4 degrees of
its HUB; no turret), **short range** (at most 3.2 m from the HUB centre), **no shooting while moving** (at most
0.25 m/s; turning is fine), a **slower intake** (4 balls per second), and a **random capacity of 15-40 FUEL per
robot every match**. Shots have a small spread (1 degree, 2% speed). HUB exits throw FUEL 2.5-5 m/s, up to 57
degrees to the side, into the NEUTRAL ZONE. G408: catching FUEL a HUB just released (within 2 s, near a HUB) is a
foul; the coded drivers switch the intake off for it.

**Climbing is switched off** for training (owner, 2026-10-19): robots only learned to climb, which teaches nothing
about strategy. The TOWERS stay on the field as obstacles; F.E.L.I.X.'s CLIMB behaviour cannot be chosen;
`game_core.climbing_enabled = true` restores REBUILT's climbing (the tests use it).

Simplified: robots are circles for collisions (drawn as their bumper squares); climbing is a timed action
while touching the TOWER (2 / 4 / 6 s for LEVEL 1 / 2 / 3); the OUTPOST human player only passes FUEL to a
robot waiting at the opening (no throwing into the HUB); a PIN is a contact that lasts more than 3 s; the
default robot (34 in square with bumpers, 4.5 m/s, 40 FUEL, 8 shots/s, 65 degree hood) is a typical
competitive design, your own robot specs can be loaded from `assets/robots/NAME.json` (`FELIX_ROBOT=NAME`).
