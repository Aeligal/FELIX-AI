# Protected baseline: F.E.L.I.X. Phase 1 presentation

Made 2026-10-15 before the PPO work. This folder is read-only. No training,
cleanup or rollback ever writes to it or deletes it. Restore it with
`~/robot-ai/rollback_baseline.sh`; see that script's header for its options.

## Contents
| File | What it is |
|---|---|
| `felix_moving.txt` | **The baseline**: moving-wall model, a copy of `felix/models/felix_moving.txt` (= `felix_moving_62.5.txt`, the 62.5% exam model) |
| `felix_general.txt` | Static-maze model: 98.8% on 2000 unseen static mazes, 300/300 on the 6 hand-made levels |
| `source_baseline-presentation.tar.gz` | Exact source of the simulator and the AI at git tag `baseline-presentation` (commit 1048aa7) |
| `SHA256SUMS` | Checksums; `rollback_baseline.sh --check` verifies them |

## felix_moving.txt (the baseline)
- **Network:** felix-mlp v1, layers 18 -> 16 -> 16 -> 2, tanh on every layer, 610 parameters.
- **Inputs (observation version 2, 18 values)**, matching `felix_sim/scripts/sim_core.gd` `build_observation`:
  - 0-6: seven ray distances (walls and moving walls), normalised, 1 = nothing in range;
  - 7-8: sin and cos of the bearing to the next waypoint;
  - 9: remaining path distance ÷ starting path distance;
  - 10: forward speed ÷ max speed;
  - 11-17: how fast each ray changes.
- **Outputs:** forward in [-1, 1] (negative = reverse at the reverse factor) and turn in [-1, 1]; 20 decisions per second.
- `felix_agent` asks the simulator for observation v2 automatically, because the model has 18 inputs.
- **Behaviour fingerprint** (`felix_agent --mode fingerprint`): `9518d6d7`. felix_general.txt: `8080a658` (11 inputs, observation v1).

## Independent test results (felix_agent --mode test; seeds 1 800 000 000+, never used in training)
Each round is 120 random moving mazes (40 per difficulty), the 4 moving levels (10 each) and 30 plain Expert mazes.

| Test set | Overall (mazes + levels) | Random moving | Moving levels | Plain Expert | Wall hits | Timeouts |
|---|---|---|---|---|---|---|
| Round 0 (THE independent test) | **59.4%** (95/160) | 70.0% | 27.5% | 46.7% (14/30) | 55 | 26 |
| Round 1 (fresh set) | 64.4% (103/160) | 72.5% | 40.0% | 43.3% | 41 | 33 |
| Round 2 (fresh set) | 67.5% (108/160) | 80.0% | 30.0% | 26.7% | 42 | 32 |
| Average | **63.8%** | 74.2% | 32.5% | 38.9% | | |

Round 0 in detail: Moving 1 33/40, Moving 2 32/40, Moving 3 19/40; levels 0/10, 7/10, 3/10, 1/10; plain
Expert 14/30. The original file and this backup give identical results. Validation exam (seeds 1e9+,
120 moving mazes): 70.0%. The 62.5% figure is the older exam that included the levels.

Reproduce: `cd ~/robot-ai/felix && ./with_sims.sh --mode test --model ../checkpoints/baseline_presentation/felix_moving.txt`
(add `--test-round 1` or `2` for the repeats). Every run gives the same numbers.

## Restore
- `~/robot-ai/rollback_baseline.sh`: puts both models back into `felix/models/`. Any different model is
  first moved to `felix/models/replaced_<date>/`, then checksums and fingerprints are verified.
- `~/robot-ai/rollback_baseline.sh --code`: also rebuilds the exact baseline code in `~/robot-ai/baseline_code/`.
- `git -C ~/robot-ai checkout baseline-presentation -- felix/models/felix_moving.txt`: the same file from git.
