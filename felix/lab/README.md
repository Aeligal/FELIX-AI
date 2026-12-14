# F.E.L.I.X. Evolutionary Experiment Laboratory

Answers questions like "is step size 1.0 better than 0.5?" with evidence instead of one lucky run.
It starts the existing trainer (`with_sims` + `felix_agent --mode frc`) several times with different
settings and seeds, records everything, and writes a report with statistics and graphs.

It changes nothing in the trainer or the evolution rule, and the network only when an arm asks for `wider_hidden`. Python standard library only.

## Use

Run from `felix/lab`. On Windows use `python` in place of `python3`.

```
python3 lab.py plan   experiments/step_size.json   # what would run and how long. Starts nothing.
python3 lab.py run    experiments/step_size.json   # runs every arm x seed, one after the other
python3 lab.py report step_size                    # writes experiments/step_size/report.html
python3 lab.py check  step_size                    # exit code 1 if something got worse
python3 test_lab.py                                # the laboratory's own tests (no simulator needed)
```

- **Stop:** Ctrl+C, or create a file named `STOP` in the experiment's folder (stops before the next run).
- **Continue:** run the same `run` command again. Finished runs are skipped; a half-done run resumes.
- **Report at any time:** `report` works on a half-finished experiment and uses the seeds that exist.
- Results go to `experiments/NAME/` at the top of the repository (`--out DIR` changes that).

## Ready-made experiments (`experiments/`)

| File | Question | Arms |
|---|---|---|
| `smoke.json` | Does the laboratory work on this machine? (about 2 generations) | 2 |
| `step_size.json` | Step size 0.5 or 1.0? | `step_0.5`, `step_1.0` |
| `recombination.json` | Old elite rule or the paired rule? | `elite`, `pairs` |
| `predictor.json` | Path predictor off or on? | `predictor_off`, `predictor_on` |
| `mutation_strength.json` | Noise size 0.015, 0.03 or 0.06? | 3 |
| `population.json` | 18, 54 or 108 matches per generation, same total matches? | 3 |

## An experiment file

```json
{
  "name": "step_size",
  "question": "Does a full step (1.0) learn faster than the half step (0.5)?",
  "seeds": [1, 2, 3, 4, 5, 6],
  "generations": 60,
  "final_checks": 3,
  "baseline": "step_0.5",
  "base": { "servers": 9, "matches": 54, "sigma": 0.03, "step_size": 0.5, "recombine": "pairs",
            "eval_every": 10, "eval_matches": 18,
            "init": "models/lab_start.txt", "opponent": "models/frc_frozen_gen150.txt",
            "env": { "FELIX_RULES": "random", "FELIX_PREDICTOR": "" } },
  "arms": { "step_0.5": {}, "step_1.0": { "step_size": 1.0 } }
}
```

- `base`: the settings every arm shares. An arm lists only what it changes.
- Settings: `servers`, `port`, `matches` (per generation), `sigma` (mutation strength), `step_size`,
  `recombine` (`elite` or `pairs`), `eval_every`, `eval_matches` (per side), `init`, `opponent`, `env`,
  `generations`, `wider_hidden`. Paths are relative to `felix/`.
- `env`: environment variables of the simulators. `""` means "not set".
- `final_checks`: a run's final value is the mean of its last this-many progress checks.
- The network: every run keeps the network of its `init` model, and the record states it. The one exception is
  explicit: `"wider_hidden": [64, 64]` in an arm widens the two hidden layers (the trainer's `--hidden`). The new
  neurons feed nothing at the start, so the arm plays exactly like the others at generation 0. Other settings that
  would change the network (`hidden`, `network`, `layers`) are refused.
- Unknown settings are refused, so a typo cannot silently run the baseline twice.
- `local.json` (optional, next to `lab.py`): settings added to every experiment's `base` on this machine.

## What is recorded

Each run has its own folder `experiments/NAME/ARM/seed_N/`:

| File | Content |
|---|---|
| `record.json` | Git commit, hash of the trainer + simulator source, hash of the trainer program, full configuration, environment, seed, network, init model + hash, opponents + hash, matches per check, the exact command, machine, start / end, every progress check, checkpoint paths + hashes |
| `results.csv` | One row per progress check |
| `champion.txt`, `frc_best.txt` | The run's last and best model |
| `checkpoints/` | Trainer state (resume) and its league |
| `log.csv`, `out.txt` | The trainer's own log and printed output |

`experiments/NAME/experiment.json` is the resolved configuration, `summary.json` all statistics,
`report.html` the report.

## Statistical method

**What is measured.** The trainer's two progress checks, every `eval_every` generations, on fixed match
seeds, both sides:

1. the champion x3 against the scripted teams;
2. the champion x3 against the frozen October champion (`opponent`).

For each: the margin (points per match, F.E.L.I.X. minus opponent) and the win rate. A margin above 0
against the October champion means F.E.L.I.X. is now better than it was in October.

**Why several seeds.** Evolution is random: two runs with the same settings end at different levels.
One run per setting cannot tell a better setting from a lucky run. Each arm is run once per seed. The
runs are the independent samples; the matches inside one check are not.

**A run's final value** is the mean of its last `final_checks` checks. One check is noisy; the mean of
three is steadier.

**Paired comparison.** Arm A seed 3 and arm B seed 3 start from the same model, get the same noise
seed and the same match seeds, and are checked on the same matches. So the laboratory compares them
seed by seed: difference = arm minus baseline, per seed. Luck that both share drops out, which makes
the comparison sharper than comparing two averages.

**Numbers in the report.**

- Mean, median and standard deviation (between seeds) of each arm.
- 95% confidence interval of a mean: Student t, `mean +/- t * SD / sqrt(n)`.
- Paired difference to the baseline: mean, median, 95% t interval.
- p value: exact sign-flip permutation test. If the two arms did not differ, each seed's difference
  could as well have had the opposite sign. p is the share of all sign patterns that give a mean at
  least as far from 0 as the one observed.
- Holm correction of p when several arms are compared with one baseline.
- Win rates: mean over seeds with its t interval, and the Wilson interval over all matches of the last
  checks. Matches played by one model are not independent, so the Wilson interval is too narrow; read
  it as the least uncertainty there can be.

**Verdict.** "better" or "worse" only when the 95% interval of the paired difference excludes 0.
Otherwise "no clear difference", which means "not shown", not "equal".

**How many seeds.** With n seeds the smallest possible p is `2 / 2^n`: 0.25 with 3 seeds, 0.063 with 5,
0.031 with 6. So 6 seeds is the least that can reach p < 0.05. Fewer seeds can still show a large
effect through the interval, but weakly.

**Regression detection** (`lab.py check`, also in the report):

- An arm is a regression when its paired difference to the baseline is "worse" on a margin.
- A run is a regression when the mean of its last 3 checks is below the best 3 checks in a row earlier
  in the same run by more than 2 standard errors. The check-to-check noise is estimated from the
  differences between neighbouring checks (median absolute deviation).

**Limits to keep in mind.**

- The checks use a fixed set of matches (18 per side by default). A model can be good on them by
  chance; more `eval_matches` reduces that.
- There is no check before the first generation. All arms start from the same model, so paired
  differences are not affected.
- `population.json` gives every arm the same number of training matches, not the same number of
  generations. Compare its final values, not its curves generation by generation.
- An experiment answers its question for this starting model and these settings.

## The graphs

- Margin against the October champion over generations: mean line per arm, band from the lowest to the
  highest seed.
- The same against the scripted teams.
- Variance between runs: every seed of every arm, one panel per arm, same scale.
- Final value per arm with its 95% interval, for each opponent type (margin and win rate).
