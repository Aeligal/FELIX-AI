# Realism: where FELIX stands against the real 2026 season

- `pull_tba.py` pulls every 2026 match (alliance scores + breakdowns) from The Blue Alliance (key in `.tba_key`, git-ignored). Re-run it to refresh (`python3 realism/pull_tba.py 2027` for the next game).
- `frc_sim/assets/real_scores_2026.json`: alliance-total quantiles per kind of event (the demo shows FELIX's live score against them).
- Sim: `FELIX_REALISM=1` (simulator environment) makes every robot FELIX does not drive a random-skill team (speed, accel, shot rate, capacity, intake, spread, climb level) that may break down for 8-60 s (30% of the weakest, 4% of the best). `FELIX_REALISM_FELIX_FAIL` = chance scale of FELIX's own robots breaking down.
- Train on that field: `FELIX_REALISM=1` before `with_sims.sh --sim frc --mode frc ...`.

## Real 2026 alliance totals (TBA, 38,048 quals)
| event kind | median | p75 | p90 |
|---|---|---|---|
| all quals | 152 | 259 | 382 |
| regional/district quals | 122 | - | 287 |
| district champ quals | 279 | - | 468 |
| worlds division quals | 414 | - | 599 |
| worlds division playoffs | 580 | - | 757 |
| Einstein playoffs | 638 | - | 720 |

## Known limits (honest)
- Scripted drivers with default specs top out near 245 per alliance, below the real p75 (259) and p90 (382): real strong teams out-play the scripted drivers, so the upper tail of real alliances is NOT reproduced by the scripted opponents; FELIX itself (360-425) is the only thing in the sim in that range.
- Skill model is a guess (hardware scaling + breakdowns), checked only on the lower half of the real distribution (median 152).
- Camera detections are from a model with held-out F1 0.27; real hardware would need real images.
