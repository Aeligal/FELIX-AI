# Levels with moving walls

Files: `movingNN.txt`. They are found automatically and appear in the simulator's *Maze* list as
"Moving N".

The format is the normal level format, with `#` wall, `.` floor, `S` start and `G` goal. Moving walls are extra
comment lines at the top. All numbers are in cells and may be fractional. Positions are a block's top-left corner.

```
;name=Sliding Doors
;mover patrol size=2x2 from=8,5 to=8,3 speed=0.8 phase=0.5
;mover random size=1x1 zone=7,1,16,10 speed=1.2
```

| Kind | Movement |
|---|---|
| `patrol` (predictable) | Slides back and forth between `from` and `to` at a constant `speed` (cells/s), forever. `phase` (0–1, optional) sets where on its track it starts: 0 = at `from`, 0.5 = at `to`. |
| `random` | Moves at a constant `speed` in a random direction. It picks a new random direction every 1–3 s, and whenever it would leave its `zone` (`x0,y0,x1,y1`, inclusive cells) or touch a wall. `start=x,y` is optional; the default is the middle of the zone. The randomness comes from the episode seed, so the same seed always gives the same motion. |

Rules (checked when the level loads):
- **Speed:** at most 1.6 cells/s. The robot reverses at 1.72 cells/s, so it can always back away.
- **No overlap:** a patrol's whole track, and a random block's zone, must be floor (never overlap a wall) and
  must not cover S or G.
- **Wall hit:** a moving wall touching the robot is a wall hit (`event: wall_hit`, `hit: moving_wall`). This
  includes a moving wall driving into a robot that is standing still.

## Fairness

Every level here must be solvable, so `tests/run_tests.gd` checks two things:
- **Look-ahead reference driver:** it solves at least 4 of 5 seeds. This driver simulates the next second ahead
  and waits, backs off or dodges when the plain route would be hit. It may peek into the future; the AI never can.
- **Blind driving:** the plain scripted driver, which ignores moving walls, fails at least sometimes. Otherwise
  the moving walls would not matter.

Run `godot --headless --path felix_sim --script res://tests/moving_report.gd` for the table:

| Level | Name | Size | Moving walls (predictable / random) | Look-ahead driver | Plain scripted driver |
|---|---|---|---|---|---|
| 1 | Sliding Doors | 30 × 16 | 5 / 0 | 10/10 (mean 411 steps) | 0/10 |
| 2 | Pistons and Sweepers | 34 × 23 | 5 / 0 | 10/10 (mean 353 steps) | 0/10 |
| 3 | Bouncers | 36 × 18 | 0 / 5 | 9/10 (mean 223 steps) | 3/10 |
| 4 | Rush Hour | 38 × 22 | 4 / 2 | 9/10 (mean 465 steps) | 0/10 |

## Design lessons (why the levels look the way they do)

- **The route hugs the inside of each bend.** A door that only blocks the outer half of a corridor never touches
  the robot. Doors therefore slide out of notches on the *inner* side, where the route runs.
- **Sweepers run in the outer lane.** If they used the inner lane, the route would always be blocked.
- **Nothing may block the middle of a corridor for good.** Predictable walls fully clear it regularly, and pistons
  retract completely into their slots.
- **Random blocks are small.** They roam in rooms or corridors at least 4 cells wide, so there is room to wait or
  slip past.
