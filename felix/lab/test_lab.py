"""Tests of the experiment laboratory. No simulator, no training: a fake trainer stands in for with_sims.
   python3 -m unittest felix/lab/test_lab.py      (or: cd felix/lab; python3 test_lab.py)"""
import json, os, sys, tempfile, unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import lab, report, stats   # noqa: E402

SAMPLE = """Self-play: 54 matches per generation (30% against the scripted team, 30% against earlier champions), 6439 weights, sigma 0.030, step 0.50, update: the difference inside each noise pair
gen     9     810 s  fitness best   277.9  best quarter   227.1  mean   160.1  | alliance points per match  373.6, fouls  0.0
gen    10     900 s  fitness best   270.0  best quarter   220.0  mean   150.0  | alliance points per match  370.0, fouls  0.1
  PROGRESS CHECK (champion x3 vs 3 scripted drivers, 36 matches): F.E.L.I.X. 369.7 - scripted 190.9, margin +178.8, wins 94%
  PROGRESS CHECK 2 (champion x3 vs frozen models/frc_frozen_gen150.txt x3, 36 matches): margin -12.5, wins 42%
  both checks: summed margins +166.3  -> best so far, saved
gen    20    1800 s  fitness best   270.0  best quarter   220.0  mean   150.0  | alliance points per match  371.0, fouls  0.1
  PROGRESS CHECK (champion x3 vs 3 scripted drivers, 36 matches): F.E.L.I.X. 380.0 - scripted 190.0, margin +190.0, wins 100%
  PROGRESS CHECK 2 (champion x3 vs frozen models/frc_frozen_gen150.txt x3, 36 matches): margin +3.0, wins 53%
"""


class Stats(unittest.TestCase):
    def test_summary_and_t_interval(self):
        s = stats.summary([1, 2, 3, 4, 5])
        self.assertEqual((s["n"], s["mean"], s["median"]), (5, 3, 3))
        self.assertAlmostEqual(s["sd"], 1.5811, places=3)
        self.assertAlmostEqual(s["ci"][0], 3 - 1.963, places=2)   # t(4) = 2.776, sd / sqrt(5) = 0.7071
        self.assertAlmostEqual(s["ci"][1], 3 + 1.963, places=2)
        one = stats.summary([7.0])
        self.assertEqual(one["mean"], 7.0)
        self.assertIsNone(one["ci"])                              # one run: no interval, never a made-up one

    def test_paired_exact_sign_flip(self):
        p = stats.paired([10, 12, 9, 14, 11], [8, 9, 8, 10, 10])   # differences 2 3 1 4 1: all positive
        self.assertAlmostEqual(p["mean_diff"], 2.2)
        self.assertAlmostEqual(p["p"], 2 / 32)                     # only + + + + + and - - - - - are as extreme
        self.assertTrue(p["ci"][0] > 0)
        self.assertEqual(p["verdict"], "better")
        q = stats.paired([1, 2, 3, 4], [2, 1, 4, 3])
        self.assertEqual(q["verdict"], "no clear difference")
        self.assertEqual(stats.paired([1, 2, 3], [3, 4, 5.5])["verdict"], "worse")

    def test_wilson(self):
        lo, hi = stats.wilson(8, 10)
        self.assertAlmostEqual(lo, 0.490, places=2)
        self.assertAlmostEqual(hi, 0.943, places=2)
        self.assertEqual(stats.wilson(0, 0), None)

    def test_holm(self):
        self.assertEqual([round(x, 3) for x in stats.holm([0.01, 0.04, 0.03])], [0.03, 0.06, 0.06])

    def test_regression_in_a_run(self):
        steady = [100, 104, 98, 102, 101, 99, 103, 100, 102, 98]
        self.assertIsNone(stats.regression(steady))
        fell = [100, 104, 98, 102, 101, 99, 60, 58, 62]
        r = stats.regression(fell)
        self.assertIsNotNone(r)
        self.assertGreater(r["drop"], 30)
        self.assertIsNone(stats.regression([1, 2]))               # too few checks to say anything


class Parsing(unittest.TestCase):
    def test_trainer_output(self):
        rows = lab.parse_output(SAMPLE)
        self.assertEqual([r["generation"] for r in rows], [10, 20])
        self.assertEqual(rows[0]["scripted_margin"], 178.8)
        self.assertEqual(rows[0]["scripted_win"], 0.94)
        self.assertEqual(rows[0]["scripted_matches"], 36)
        self.assertEqual(rows[0]["champion_margin"], -12.5)
        self.assertEqual(rows[1]["champion_win"], 0.53)
        self.assertEqual(rows[1]["seconds"], 1800)

    def test_a_resumed_run_repeats_nothing(self):
        rows = lab.parse_output(SAMPLE + SAMPLE.split("\n", 1)[1])
        self.assertEqual([r["generation"] for r in rows], [10, 20])


def config(tmp, **over):
    c = {"name": "t", "question": "test", "seeds": [1, 2, 3], "generations": 30, "baseline": "a",
         "base": {"servers": 2, "matches": 4, "sigma": 0.03, "step_size": 0.5, "recombine": "elite", "eval_every": 10,
                  "eval_matches": 2, "init": str(tmp / "init.txt"), "opponent": str(tmp / "oct.txt"), "env": {"FELIX_REALISM": "1"}},
         "arms": {"a": {}, "b": {"step_size": 1.0, "recombine": "pairs", "env": {"FELIX_PREDICTOR": "1"}}}}
    c.update(over)
    (tmp / "init.txt").write_text("felix-mlp 1\nlayers 4\n160 32 32 7\nactivation tanh\nparams 1\n0\n")
    (tmp / "oct.txt").write_text("felix-mlp 1\nlayers 4\n104 32 32 7\nactivation tanh\nparams 1\n0\n")
    p = tmp / "t.json"
    p.write_text(json.dumps(c))
    return p


class Config(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())

    def test_arms_resolve(self):
        c = lab.load_config(config(self.tmp), local=None)
        self.assertEqual(c["arms"]["a"]["step_size"], 0.5)
        self.assertEqual(c["arms"]["b"]["step_size"], 1.0)
        self.assertEqual(c["arms"]["b"]["env"], {"FELIX_REALISM": "1", "FELIX_PREDICTOR": "1"})

    def test_the_network_cannot_be_changed_here(self):
        with self.assertRaises(ValueError) as e:
            lab.load_config(config(self.tmp, arms={"a": {}, "wide": {"hidden": "64,64"}}), local=None)
        self.assertIn("network", str(e.exception))
        self.assertIn("wider_hidden", str(e.exception))

    def test_wider_hidden_is_the_one_explicit_way_to_grow_the_network(self):
        c = lab.load_config(config(self.tmp, arms={"a": {}, "wide": {"wider_hidden": [64, 64]}}), local=None)
        cmd = lab.command(c["arms"]["wide"], seed=3, run_dir=Path("/r"), generations=30, port=9401, resume=False)
        self.assertEqual(cmd[cmd.index("--hidden") + 1], "64,64")
        self.assertNotIn("--hidden", lab.command(c["arms"]["a"], 3, Path("/r"), 30, 9401, resume=False))
        for bad in ("64,64", [64], [0, 64], [64.5, 64], [64, 64, 64]):
            with self.assertRaises(ValueError):
                lab.load_config(config(self.tmp, arms={"a": {}, "wide": {"wider_hidden": bad}}), local=None)

    def test_typos_are_refused(self):
        for bad in ({"arms": {"a": {}, "b": {"stepsize": 1}}}, {"baseline": "nope"}, {"seeds": []}):
            with self.assertRaises(ValueError):
                lab.load_config(config(self.tmp, **bad), local=None)

    def test_local_file_adds_private_settings(self):
        c = lab.load_config(config(self.tmp), local={"env": {"FELIX_ROBOT": "random"}})
        self.assertEqual(c["arms"]["a"]["env"]["FELIX_ROBOT"], "random")

    def test_command(self):
        c = lab.load_config(config(self.tmp), local=None)
        cmd = lab.command(c["arms"]["b"], seed=3, run_dir=Path("/r"), generations=30, port=9401, resume=False)
        for flag, val in (("--seed", "3"), ("--step-size", "1.0"), ("--recombine", "pairs"), ("--generations", "30"),
                          ("--eval-matches", "2"), ("--matches", "4"), ("--sigma", "0.03"), ("--mode", "frc")):
            self.assertEqual(cmd[cmd.index(flag) + 1], val)
        self.assertNotIn("--hidden", cmd)
        self.assertNotIn("--resume", cmd)
        self.assertIn("--resume", lab.command(c["arms"]["a"], 3, Path("/r"), 30, 9401, resume=True))


class EndToEnd(unittest.TestCase):
    """plan -> run (fake trainer) -> report -> check, in a temporary folder."""
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.cfg = config(self.tmp)
        self.out = self.tmp / "experiments"
        os.environ["FELIX_LAB_LAUNCHER"] = json.dumps([sys.executable, str(HERE / "fake_trainer.py")])

    def tearDown(self):
        os.environ.pop("FELIX_LAB_LAUNCHER", None)

    def test_plan_starts_nothing(self):
        text = lab.plan(self.cfg, self.out, local=None)
        self.assertIn("6 runs", text)
        self.assertFalse(self.out.exists())

    def test_run_records_everything_and_resumes(self):
        self.assertEqual(lab.run(self.cfg, self.out, local=None, quiet=True), 6)
        rec = json.loads((self.out / "t" / "b" / "seed_2" / "record.json").read_text())
        for key in ("git_commit", "code_sha256", "config", "seed", "opponents", "matches_per_check", "results", "checkpoints",
                    "command", "network", "started", "finished", "status"):
            self.assertIn(key, rec)
        self.assertEqual((rec["seed"], rec["status"], rec["matches_per_check"]), (2, "done", 4))
        self.assertEqual(rec["config"]["step_size"], 1.0)
        self.assertEqual(rec["network"], "160 32 32 7")
        self.assertEqual(len(rec["opponents"]["october_champion"]["sha256"]), 64)
        self.assertEqual(len(rec["checkpoints"]["champion"]["sha256"]), 64)
        self.assertEqual([r["generation"] for r in rec["results"]], [10, 20, 30])
        self.assertEqual(lab.run(self.cfg, self.out, local=None, quiet=True), 0)   # all done: nothing runs twice

    def test_report_and_check(self):
        lab.run(self.cfg, self.out, local=None, quiet=True)
        html = report.build(self.out / "t")
        self.assertTrue((self.out / "t" / "report.html").exists())
        for part in ("<svg", "October champion", "scripted", "seed", "95%"):
            self.assertIn(part, html)
        a = lab.analyse(self.out / "t")
        self.assertEqual(a["arms"]["b"]["n"], 3)
        # the fake trainer makes arm b (step 1.0) 20 points better against the October champion on every seed
        self.assertAlmostEqual(a["comparisons"]["b"]["champion_margin"]["mean_diff"], 20.0, places=4)
        self.assertEqual(a["comparisons"]["b"]["champion_margin"]["verdict"], "better")
        self.assertEqual(lab.check(self.out / "t", quiet=True), 0)

    def test_check_flags_an_arm_that_got_worse(self):
        os.environ["FAKE_B_OFFSET"] = "-40"
        try:
            lab.run(self.cfg, self.out, local=None, quiet=True)
        finally:
            os.environ.pop("FAKE_B_OFFSET")
        self.assertEqual(lab.check(self.out / "t", quiet=True), 1)


if __name__ == "__main__":
    unittest.main()
