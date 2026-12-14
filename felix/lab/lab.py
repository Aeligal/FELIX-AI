#!/usr/bin/env python3
"""F.E.L.I.X. Evolutionary Experiment Laboratory: compare training settings fairly and keep a full record.

  python3 lab.py plan   experiments/step_size.json    what would run, how long; starts nothing
  python3 lab.py run    experiments/step_size.json    every arm x seed, one after the other; safe to stop and rerun
  python3 lab.py report step_size                     statistics + graphs -> experiments/step_size/report.html
  python3 lab.py check  step_size                     exit code 1 if a run or an arm got worse

It only starts the existing trainer (with_sims + felix_agent --mode frc) with other settings; the trainer and the
network are not changed. Standard library only. How to read the numbers: README.md."""
import csv, hashlib, json, os, platform, re, socket, statistics, subprocess, sys, time
from pathlib import Path

import stats

HERE = Path(__file__).resolve().parent
FELIX = HERE.parent
REPO = FELIX.parent
OUT = REPO / "experiments"
SETTINGS = ("servers", "port", "matches", "sigma", "step_size", "recombine", "eval_every", "eval_matches", "init", "opponent",
            "env", "generations", "wider_hidden")
NETWORK_KEYS = ("hidden", "network", "layers")
METRICS = {"champion_margin": "margin against the October champion (points per match)",
           "champion_win": "win rate against the October champion",
           "scripted_margin": "margin against the scripted teams (points per match)",
           "scripted_win": "win rate against the scripted teams"}


# ---------- configuration ----------

def _merge(base, over):
    out = dict(base)
    for k, v in over.items():
        out[k] = {**base.get("env", {}), **v} if k == "env" else v
    return out


def load_config(path, local="auto"):
    """Reads an experiment file and returns it with every arm fully resolved (base + local.json + the arm's changes)."""
    path = Path(path)
    c = json.loads(path.read_text())
    if local == "auto":
        local = json.loads((HERE / "local.json").read_text()) if (HERE / "local.json").exists() else None
    for k in ("name", "seeds", "generations", "baseline", "base", "arms"):
        if k not in c:
            raise ValueError("%s: \"%s\" is missing" % (path.name, k))
    if not c["seeds"] or len(set(c["seeds"])) != len(c["seeds"]):
        raise ValueError("\"seeds\" needs at least one seed, each once")
    if c["baseline"] not in c["arms"]:
        raise ValueError("the baseline \"%s\" is not one of the arms" % c["baseline"])
    base = _merge(c["base"], local or {})
    arms = {}
    for name, over in c["arms"].items():
        arm = _merge(_merge({"generations": c["generations"], "port": 9401, "env": {}}, base), over)
        for k in arm:
            if k in NETWORK_KEYS:
                raise ValueError("arm \"%s\": \"%s\" would change the network; a run keeps the network of its init model "
                                 "unless the arm says \"wider_hidden\": [A, B] (wider hidden layers, same behaviour at the start)"
                                 % (name, k))
            if k not in SETTINGS:
                raise ValueError("arm \"%s\": unknown setting \"%s\" (known: %s)" % (name, k, ", ".join(SETTINGS)))
        for k in ("servers", "matches", "sigma", "step_size", "recombine", "eval_every", "eval_matches", "init", "opponent"):
            if k not in arm:
                raise ValueError("arm \"%s\": \"%s\" is not set (put it in \"base\")" % (name, k))
        if "wider_hidden" in arm:
            h = arm["wider_hidden"]
            if not (isinstance(h, list) and len(h) == 2 and all(isinstance(n, int) and 1 <= n <= 1024 for n in h)):
                raise ValueError("arm \"%s\": wider_hidden needs two layer sizes like [64, 64]" % name)
        if arm["recombine"] not in ("pairs", "elite"):
            raise ValueError("arm \"%s\": recombine must be pairs or elite" % name)
        for k in ("init", "opponent"):
            p = Path(arm[k])
            arm[k] = str(p if p.is_absolute() else FELIX / p)
        arms[name] = arm
    return {"name": c["name"], "question": c.get("question", ""), "seeds": list(c["seeds"]), "baseline": c["baseline"],
            "final_checks": int(c.get("final_checks", 3)), "arms": arms, "file": str(path)}


def _launcher():
    if os.environ.get("FELIX_LAB_LAUNCHER"):          # tests: a fake trainer
        return json.loads(os.environ["FELIX_LAB_LAUNCHER"])
    if platform.system() == "Windows":
        return ["powershell", "-ExecutionPolicy", "Bypass", "-File", str(FELIX / "with_sims.ps1")]
    return [str(FELIX / "with_sims.sh")]


def command(arm, seed, run_dir, generations, port, resume):
    """The trainer command of one run. No --hidden (the network is the init model's) unless the arm has wider_hidden."""
    cmd = _launcher() + [
        "--sim", "frc", "--port", str(port), "--servers", str(arm["servers"]), "--mode", "frc",
        "--generations", str(generations), "--seed", str(seed), "--sigma", str(arm["sigma"]),
        "--step-size", str(arm["step_size"]), "--recombine", arm["recombine"], "--matches", str(arm["matches"]),
        "--eval-every", str(arm["eval_every"]), "--eval-matches", str(arm["eval_matches"]),
        "--init", arm["init"], "--opponent", arm["opponent"], "--model", str(run_dir / "champion.txt"),
        "--checkpoints", str(run_dir / "checkpoints"), "--log", str(run_dir / "log.csv")]
    if "wider_hidden" in arm:
        cmd += ["--hidden", ",".join(str(n) for n in arm["wider_hidden"])]
    return cmd + (["--resume"] if resume else [])


# ---------- the trainer's output ----------

_GEN = re.compile(r"^gen\s+(\d+)\s+(\d+) s ")
_CHECK1 = re.compile(r"PROGRESS CHECK \(.*?, (\d+) matches\): F\.E\.L\.I\.X\. ([-\d.]+) - scripted ([-\d.]+), margin ([-+\d.]+), wins (\d+)%")
_CHECK2 = re.compile(r"PROGRESS CHECK 2 \(.*, (\d+) matches\): margin ([-+\d.]+), wins (\d+)%")


def parse_output(text):
    """Progress checks from the trainer's printed lines, one row per generation checked (a resumed run printed some
    generations twice: the last one counts)."""
    rows, gen, seconds = {}, None, None
    for line in text.splitlines():
        m = _GEN.match(line)
        if m:
            gen, seconds = int(m.group(1)), int(m.group(2))
            continue
        m = _CHECK1.search(line)
        if m and gen is not None:
            rows[gen] = {"generation": gen, "seconds": seconds, "scripted_matches": int(m.group(1)), "scripted_felix": float(m.group(2)),
                         "scripted_points": float(m.group(3)), "scripted_margin": float(m.group(4)), "scripted_win": int(m.group(5)) / 100.0}
            continue
        m = _CHECK2.search(line)
        if m and gen in rows:
            rows[gen].update({"champion_matches": int(m.group(1)), "champion_margin": float(m.group(2)), "champion_win": int(m.group(3)) / 100.0})
    return [rows[g] for g in sorted(rows)]


def last_generation(text):
    gens = [int(m.group(1)) for m in map(_GEN.match, text.splitlines()) if m]
    return max(gens) if gens else 0


# ---------- records ----------

def _sha(path):
    p = Path(path)
    return hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else None


def code_sha256():
    """One hash of the trainer and simulator source as it is on this machine (the laptop gets code by copy, not by
    git, so the commit alone does not prove what ran)."""
    h = hashlib.sha256()
    for folder, pattern in ((FELIX / "src", "*.cpp"), (FELIX / "include", "*.h"), (REPO / "frc_sim" / "scripts", "**/*.gd")):
        for f in sorted(folder.glob(pattern)):
            h.update(f.relative_to(REPO).as_posix().encode())
            h.update(f.read_bytes().replace(b"\r\n", b"\n"))
    return h.hexdigest()


def git_state():
    deployed = HERE / "DEPLOYED_COMMIT"        # written by the Mac when it copies code to the laptop
    if deployed.exists():
        return deployed.read_text().strip(), None
    try:
        commit = subprocess.run(["git", "rev-parse", "HEAD"], cwd=REPO, capture_output=True, text=True).stdout.strip()
        dirty = subprocess.run(["git", "status", "--porcelain", "--", "felix/src", "felix/include", "frc_sim/scripts"], cwd=REPO,
                               capture_output=True, text=True).stdout.strip() != ""
        return commit or "unknown", dirty
    except OSError:
        return "unknown", None


def _network(model):
    try:
        return Path(model).read_text().split("\n", 3)[2].strip()
    except (OSError, IndexError):
        return None


def _runs(cfg, out):
    for seed in cfg["seeds"]:                  # seed by seed: a stopped experiment still has every arm on the same seeds
        for arm in cfg["arms"]:
            yield arm, seed, Path(out) / cfg["name"] / arm / ("seed_%d" % seed)


def _record(run_dir):
    p = run_dir / "record.json"
    return json.loads(p.read_text()) if p.exists() else None


def plan(config_path, out=OUT, local="auto"):
    cfg = load_config(config_path, local)
    todo = [(a, s, d) for a, s, d in _runs(cfg, out) if (_record(d) or {}).get("status") != "done"]
    total = len(cfg["seeds"]) * len(cfg["arms"])
    gens = sum(cfg["arms"][a]["generations"] for a, _, _ in todo)
    matches = sum(cfg["arms"][a]["generations"] * cfg["arms"][a]["matches"] for a, _, _ in todo)
    checks = sum(cfg["arms"][a]["generations"] // cfg["arms"][a]["eval_every"] * 4 * cfg["arms"][a]["eval_matches"] for a, _, _ in todo)
    lines = ["Experiment %s: %s" % (cfg["name"], cfg["question"]),
             "%d runs (%d arms x %d seeds), %d still to do: %d generations, %d training matches + %d check matches"
             % (total, len(cfg["arms"]), len(cfg["seeds"]), len(todo), gens, matches, checks)]
    rate = [r["seconds"] / r["results"][-1]["generation"] for r in (_record(d) for _, _, d in _runs(cfg, out))
            if r and r.get("results") and r.get("seconds")]
    lines.append("Time left: about %.1f hours (measured: %.0f s per generation, checks included)" % (gens * statistics.fmean(rate) / 3600, statistics.fmean(rate))
                 if rate else "Time: unknown until the first run is done (then `plan` shows it)")
    for name, arm in cfg["arms"].items():
        same = {k: v for k, v in arm.items() if k not in ("init", "opponent", "env", "port")}
        lines.append("  arm %-14s %s%s" % (name, "(baseline) " if name == cfg["baseline"] else "", json.dumps({**same, "env": arm["env"]})))
        for k in ("init", "opponent"):
            if not Path(arm[k]).is_file():
                lines.append("    MISSING %s: %s" % (k, arm[k]))
    if todo:
        a, s, d = todo[0]
        lines.append("First command (from %s):\n  %s" % (FELIX, " ".join(command(cfg["arms"][a], s, d, cfg["arms"][a]["generations"], cfg["arms"][a]["port"], False))))
    return "\n".join(lines)


def run(config_path, out=OUT, local="auto", quiet=False):
    """Runs every arm x seed that is not done. Returns how many runs it ran. Stop: Ctrl+C, or a file named STOP in the
    experiment folder (stops before the next run). Rerun the same command to continue where it stopped."""
    cfg = load_config(config_path, local)
    exp = Path(out) / cfg["name"]
    exp.mkdir(parents=True, exist_ok=True)
    (exp / "experiment.json").write_text(json.dumps(cfg, indent=1))
    say = (lambda *a: None) if quiet else (lambda *a: print(*a, flush=True))
    commit, dirty = git_state()
    done = 0
    for arm_name, seed, run_dir in _runs(cfg, out):
        if (exp / "STOP").exists():
            say("STOP file found: stopping before %s seed %d" % (arm_name, seed))
            break
        if (_record(run_dir) or {}).get("status") == "done":
            continue
        arm = cfg["arms"][arm_name]
        for k in ("init", "opponent"):
            if not Path(arm[k]).is_file():
                raise FileNotFoundError("%s model not found: %s" % (k, arm[k]))
        run_dir.mkdir(parents=True, exist_ok=True)
        resume = (run_dir / "checkpoints" / "state.txt").exists()
        cmd = command(arm, seed, run_dir, arm["generations"], arm["port"], resume)
        rec = {"experiment": cfg["name"], "question": cfg["question"], "arm": arm_name, "seed": seed, "status": "running",
               "git_commit": commit, "git_dirty": dirty, "code_sha256": code_sha256(),
               "agent_sha256": _sha(FELIX / "build_win" / "felix_agent.exe") or _sha(FELIX / "build" / "felix_agent"),
               "config": arm, "network": _network(arm["init"]), "init": {"path": arm["init"], "sha256": _sha(arm["init"])},
               "opponents": {"scripted_teams": "the simulator's scripted drivers and MECO-style teams (FELIX_SCRIPTED=%s), match seeds 7000000.., both sides"
                             % arm["env"].get("FELIX_SCRIPTED", ""),
                             "october_champion": {"path": arm["opponent"], "sha256": _sha(arm["opponent"]), "match_seeds": "7200000.., both sides"}},
               "matches_per_check": 2 * arm["eval_matches"], "matches_per_generation": arm["matches"], "command": cmd,
               "host": socket.gethostname(), "platform": platform.platform(), "started": time.strftime("%Y-%m-%d %H:%M:%S"), "resumed": resume}
        (run_dir / "record.json").write_text(json.dumps(rec, indent=1))
        say("%s  %s seed %d%s" % (rec["started"], arm_name, seed, " (resuming)" if resume else ""))
        env = {**os.environ, **{k: str(v) for k, v in arm["env"].items()}}
        for k, v in arm["env"].items():
            if v in ("", None):
                env.pop(k, None)               # "" = this variable must not be set
        t0 = time.time()
        with open(run_dir / "out.txt", "a") as log:
            code = subprocess.run(cmd, cwd=FELIX, env=env, stdout=log, stderr=subprocess.STDOUT).returncode
        text = (run_dir / "out.txt").read_text(errors="replace")
        rec["results"] = parse_output(text)
        rec["finished"] = time.strftime("%Y-%m-%d %H:%M:%S")
        rec["seconds"] = rec["results"][-1]["seconds"] if rec["results"] else round(time.time() - t0)
        rec["exit_code"] = code
        rec["status"] = "done" if last_generation(text) >= arm["generations"] else "incomplete"
        rec["checkpoints"] = {"champion": {"path": str(run_dir / "champion.txt"), "sha256": _sha(run_dir / "champion.txt")},
                              "best": {"path": str(run_dir / "frc_best.txt"), "sha256": _sha(run_dir / "frc_best.txt")},
                              "state": str(run_dir / "checkpoints")}
        (run_dir / "record.json").write_text(json.dumps(rec, indent=1))
        if rec["results"]:
            with open(run_dir / "results.csv", "w", newline="") as f:
                keys = sorted({k for r in rec["results"] for k in r}, key=lambda k: (k != "generation", k))
                w = csv.DictWriter(f, keys)
                w.writeheader()
                w.writerows(rec["results"])
        if rec["status"] != "done":
            say("  stopped at generation %d of %d (exit code %d): see %s. Run the same command again to continue."
                % (last_generation(text), arm["generations"], code, run_dir / "out.txt"))
            break
        done += 1
        if rec["results"]:
            r = rec["results"][-1]
            say("  done: vs October champion %+.1f, vs scripted %+.1f" % (r.get("champion_margin", float("nan")), r["scripted_margin"]))
    return done


# ---------- analysis ----------

def _exp_dir(name_or_dir, out=OUT):
    p = Path(name_or_dir)
    return p if (p / "experiment.json").exists() else Path(out) / str(name_or_dir)


def analyse(exp_dir):
    """Statistics of an experiment folder (also written to summary.json). See README.md for the method."""
    exp_dir = Path(exp_dir)
    cfg = json.loads((exp_dir / "experiment.json").read_text())
    k = cfg["final_checks"]
    arms, finals = {}, {}
    for name in cfg["arms"]:
        runs = {}
        for seed in cfg["seeds"]:
            rec = _record(exp_dir / name / ("seed_%d" % seed))
            if rec and rec.get("results"):
                runs[seed] = rec
        a = {"n": len(runs), "seeds": sorted(runs), "incomplete": sorted(s for s, r in runs.items() if r["status"] != "done"),
             "metrics": {}, "curves": {}, "runs": {}, "win_pooled": {}}
        finals[name] = {}
        for metric in METRICS:
            per_seed = {s: [row[metric] for row in r["results"] if metric in row] for s, r in runs.items()}
            per_seed = {s: v for s, v in per_seed.items() if v}
            finals[name][metric] = {s: statistics.fmean(v[-k:]) for s, v in per_seed.items()}
            a["metrics"][metric] = stats.summary(list(finals[name][metric].values()))
            gens = sorted({row["generation"] for r in runs.values() for row in r["results"] if metric in row})
            curve = []
            for g in gens:
                vals = [row[metric] for r in runs.values() for row in r["results"] if row["generation"] == g and metric in row]
                s = stats.summary(vals)
                curve.append({"generation": g, "n": s["n"], "mean": s["mean"], "sd": s["sd"], "min": s["min"], "max": s["max"]})
            a["curves"][metric] = curve
            a["runs"][metric] = {str(s): [[row["generation"], row[metric]] for row in runs[s]["results"] if metric in row] for s in per_seed}
        for who in ("champion", "scripted"):
            wins = n = 0
            for r in runs.values():
                for row in r["results"][-k:]:
                    if who + "_win" in row:
                        wins += row[who + "_win"] * row[who + "_matches"]
                        n += row[who + "_matches"]
            a["win_pooled"][who] = {"matches": n, "rate": wins / n if n else None, "wilson": stats.wilson(wins, n)}
        arms[name] = a
    comparisons, regressions = {}, []
    others = [n for n in cfg["arms"] if n != cfg["baseline"]]
    for name in others:
        comparisons[name] = {}
        for metric in METRICS:
            common = sorted(set(finals[name][metric]) & set(finals[cfg["baseline"]][metric]))
            c = stats.paired([finals[name][metric][s] for s in common], [finals[cfg["baseline"]][metric][s] for s in common])
            c["seeds"] = common
            comparisons[name][metric] = c
    for metric in METRICS:                     # several arms against one baseline: Holm
        with_p = [n for n in others if comparisons[n][metric]["p"] is not None]
        for n, p in zip(with_p, stats.holm([comparisons[n][metric]["p"] for n in with_p])):
            comparisons[n][metric]["p_holm"] = p
    for name in others:
        for metric in ("champion_margin", "scripted_margin"):
            c = comparisons[name][metric]
            if c["verdict"] == "worse":
                regressions.append({"kind": "arm", "arm": name, "metric": metric,
                                    "text": "%s is worse than %s on %s: %+.1f (95%% interval %+.1f to %+.1f, %d seeds)"
                                    % (name, cfg["baseline"], METRICS[metric], c["mean_diff"], c["ci"][0], c["ci"][1], c["n"])})
    for name, a in arms.items():
        for metric in ("champion_margin", "scripted_margin"):
            for seed, pts in a["runs"][metric].items():
                r = stats.regression([v for _, v in pts], window=k)
                if r:
                    regressions.append({"kind": "run", "arm": name, "seed": int(seed), "metric": metric,
                                        "text": "%s seed %s fell on %s: best %d checks in a row %+.1f, last %d %+.1f (drop %.1f, noise limit %.1f)"
                                        % (name, seed, METRICS[metric], k, r["best"], k, r["last"], r["drop"], r["threshold"])})
    result = {"name": cfg["name"], "question": cfg["question"], "baseline": cfg["baseline"], "final_checks": k, "seeds": cfg["seeds"],
              "arms": arms, "comparisons": comparisons, "regressions": regressions, "config": cfg}
    (exp_dir / "summary.json").write_text(json.dumps(result, indent=1))
    return result


def check(exp_dir, quiet=False):
    a = analyse(exp_dir)
    if not quiet:
        print("\n".join("REGRESSION: " + r["text"] for r in a["regressions"]) or "No regression found.")
    return 1 if a["regressions"] else 0


def main(argv):
    out = OUT
    if "--out" in argv:
        i = argv.index("--out")
        out = Path(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    if len(argv) != 2 or argv[0] not in ("plan", "run", "report", "check"):
        print(__doc__)
        return 2
    verb, what = argv
    if verb == "plan":
        print(plan(what, out))
    elif verb == "run":
        print(plan(what, out))
        n = run(what, out)
        print("%d runs finished. Next: python3 lab.py report %s" % (n, load_config(what)["name"]))
    elif verb == "report":
        import report
        report.build(_exp_dir(what, out))
        print("written: %s" % (_exp_dir(what, out) / "report.html"))
    else:
        return check(_exp_dir(what, out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
