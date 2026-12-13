"""Stands in for with_sims + felix_agent in test_lab.py: prints what the real trainer prints, writes the files it
writes, plays no match. Scores depend only on the seed, the generation and the step size, so tests know the answer."""
import os, sys
from pathlib import Path

a = sys.argv[1:]
get = lambda flag, d=None: a[a.index(flag) + 1] if flag in a else d
seed, gens, every = int(get("--seed")), int(get("--generations")), int(get("--eval-every"))
m = 2 * int(get("--eval-matches"))
bonus = (20.0 if float(get("--step-size")) == 1.0 else 0.0) + (float(os.environ.get("FAKE_B_OFFSET", 0)) if get("--recombine") == "pairs" else 0.0)
ck = Path(get("--checkpoints"))
ck.mkdir(parents=True, exist_ok=True)
start = int((ck / "state.txt").read_text().split()[0]) if "--resume" in a and (ck / "state.txt").exists() else 0
print("Self-play: fake trainer")
for g in range(start + 1, gens + 1):
    print("gen %5d  %6.0f s  fitness best   277.9  best quarter   227.1  mean   160.1  | alliance points per match  373.6, fouls  0.0" % (g, g * 60))
    if g % every == 0:
        wobble = ((seed * 7 + g) % 5) - 2
        sm, cm = 150 + g * 0.5 + wobble + bonus, -10 + g * 0.2 + wobble + bonus
        print("  PROGRESS CHECK (champion x3 vs 3 scripted drivers, %d matches): F.E.L.I.X. %.1f - scripted %.1f, margin %+.1f, wins %.0f%%" % (m, 200 + sm, 200.0, sm, 90))
        print("  PROGRESS CHECK 2 (champion x3 vs frozen %s x3, %d matches): margin %+.1f, wins %.0f%%" % (get("--opponent"), m, cm, 50 + cm / 4))
    (ck / "state.txt").write_text("%d 0 %d 1\n" % (g, g * 60))
Path(get("--model")).write_text("felix-mlp 1\nfake champion seed %d\n" % seed)
(Path(get("--model")).parent / "frc_best.txt").write_text("felix-mlp 1\nfake best seed %d\n" % seed)
