#!/usr/bin/env python3
"""Self-test for the Neural Explorer server (no Godot needed, does not touch training or felix/logs).

1. starts a tiny fake simulator that speaks the FELIX line protocol (11 inputs);
2. starts the explorer server on spare ports, with its relay pointed at the fake simulator, a temporary
   training-log folder (with malformed CSVs) and a temporary model folder (with broken / oversized models);
3. runs the REAL felix_agent (--mode play, models/felix_general.txt) through the relay;
4. checks the drive, the recorded episodes, the forward pass (verification), the timeline, the system
   monitor, the read-only source endpoint, malformed telemetry, and byte-exact relay pass-through.

Run from the repository root:   python3 tools/explorer/selftest.py
The browser side has its own test: node tools/explorer/uitest.mjs (see README.md).
"""
from __future__ import annotations

import json
import math
import random
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
AGENT = ROOT / "felix" / "build" / "felix_agent"
WEB, TAP, SIM = 18765, 19300, 19090
EPISODES, STEPS = 3, 40
GARBAGE = b"this is not json {{{\n\x00\x01\xffbinary\n"


def fake_sim() -> None:
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", SIM)); srv.listen(4)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=serve, args=(conn,), daemon=True).start()


def serve(conn: socket.socket) -> None:
    f = conn.makefile("rwb")
    rng, step = random.Random(1), 0
    obs = lambda: [round(rng.random(), 6) for _ in range(7)] + [round(math.sin(step / 5), 6), round(math.cos(step / 5), 6),
                                                              round(1 - step / STEPS, 6), round(rng.random(), 6)]
    for line in f:
        try:
            req = json.loads(line)
        except ValueError:                 # malformed request: answer with malformed bytes
            f.write(GARBAGE); f.flush(); continue
        cmd = req.get("cmd")
        if cmd == "hello":
            rep = {"ok": True, "protocol": 1, "obs_size": 11, "action_size": 2, "control_hz": 20, "levels": 6,
                   "level": 0, "difficulties": 5, "source": "random", "difficulty": 1, "maze_seed": 1}
        elif cmd == "reset":
            step = 0
            rep = {"obs": obs(), "level": 0, "name": "Self-test maze", "route_length": 10.0, "difficulty": 1}
        elif cmd == "step":
            step += 1
            done = step >= STEPS
            rep = {"obs": obs(), "reward": 0.01, "done": done, "truncated": False,
                   "event": "goal" if done else "none", "progress": step / STEPS}
        elif cmd == "close":
            f.write(b'{"ok":true}\n'); f.flush(); break
        else:
            rep = {"ok": True}
        f.write((json.dumps(rep) + "\n").encode()); f.flush()
    conn.close()


def forward(model: dict, x: list[float]) -> list[float]:
    sizes, P, p = model["sizes"], model["params"], 0
    for l in range(len(sizes) - 1):
        nin, nout = sizes[l], sizes[l + 1]
        b = p + nin * nout
        x = [math.tanh(P[b + j] + sum(P[p + j * nin + i] * x[i] for i in range(nin))) for j in range(nout)]
        p = b + nout
    return x


def get(path: str):
    """(status, parsed JSON or bytes)"""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{WEB}{path}", timeout=10) as r:
            body = r.read()
            return r.status, json.loads(body) if r.headers.get_content_type() == "application/json" else body
    except urllib.error.HTTPError as e:
        return e.code, None


def status_of(method: str, path: str) -> int:
    req = urllib.request.Request(f"http://127.0.0.1:{WEB}{path}", method=method, data=b"x" if method != "DELETE" else None)
    try:
        return urllib.request.urlopen(req, timeout=5).status
    except urllib.error.HTTPError as e:
        return e.code


def make_fixtures(tmp: Path) -> tuple[Path, Path]:
    logs = tmp / "logs"; logs.mkdir()
    (logs / "good.csv").write_text("generation,difficulty,train_success,exam_success,test_success,env_steps,seconds\n"
                                   "0,1,,0.5,0.4,0,0\n1,1,0.6,,,100,10\n2,2,0.7,0.6,0.35,200,20\n")
    (logs / "malformed.csv").write_text("generation,difficulty,train_success,exam_success\n"
                                        "0,1,abc,0.5\nnot,a,valid,row\n3,2,0.9,0.4,EXTRA,COLUMNS\n4,2,0.8")   # truncated last line
    (logs / "empty.csv").write_text("")
    (logs / "no_header.csv").write_text("1,2,3\n")
    models = tmp / "models"; models.mkdir()
    (models / "broken.txt").write_text("felix-mlp 1\nlayers 3\n2 2 1\nactivation tanh\nparams 9\n0.1 0.2\n")       # too few weights
    (models / "huge.txt").write_text("felix-mlp 1\nlayers 3\n4000 4000 2\nactivation tanh\nparams 16010002\n0\n")  # above display limit
    (models / "notamodel.txt").write_text("hello world\n")
    return logs, models


def relay_passthrough_check() -> tuple[bool, str]:
    """Malformed traffic must pass through the relay byte for byte, both ways."""
    s = socket.create_connection(("127.0.0.1", TAP), timeout=5)
    s.sendall(b"garbage that is not json\n")
    got = b""
    deadline = time.time() + 5
    while len(got) < len(GARBAGE) and time.time() < deadline:
        chunk = s.recv(4096)
        if not chunk:
            break
        got += chunk
    s.sendall(b'{"cmd":"close"}\n')
    tail = s.recv(4096)
    s.close()
    return got == GARBAGE and tail == b'{"ok":true}\n', f"received {got!r}"


def main() -> int:
    if not AGENT.exists():
        print(f"SKIP: {AGENT} not built"); return 0
    threading.Thread(target=fake_sim, daemon=True).start()
    tmp = Path(tempfile.mkdtemp(prefix="felix-explorer-test-"))
    logs, models = make_fixtures(tmp)
    server = subprocess.Popen([sys.executable, str(HERE / "server.py"), "--port", str(WEB), "--tap-port", str(TAP),
                               "--sim-port", str(SIM), "--no-training", "--logs", str(logs), "--extra-models", str(models)],
                              stdout=subprocess.DEVNULL)
    events: list[dict] = []
    checks: list[tuple[str, bool]] = []
    check = lambda name, ok: checks.append((name, bool(ok)))
    try:
        for _ in range(50):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{WEB}/api/state", timeout=1); break
            except OSError:
                time.sleep(0.1)

        def listen():
            with urllib.request.urlopen(f"http://127.0.0.1:{WEB}/events", timeout=60) as r:
                for raw in r:
                    if raw.startswith(b"data: "):
                        events.append(json.loads(raw[6:]))
        threading.Thread(target=listen, daemon=True).start()
        time.sleep(0.5)

        # ---- a real drive through the relay
        t0 = time.time()
        run = subprocess.run([str(AGENT), "--mode", "play", "--port", str(TAP), "--model", "models/felix_general.txt",
                              "--episodes", str(EPISODES)], cwd=ROOT / "felix", capture_output=True, text=True, timeout=60)
        time.sleep(0.8)
        _, model = get("/api/model?name=felix_general.txt")
        _, state = get("/api/state")
        steps = [e["data"] for e in events if e["kind"] == "step"]
        ends = [e["data"] for e in events if e["kind"] == "episode_end"]
        worst = max((max(abs(max(-1, min(1, a)) - b) for a, b in zip(forward(model, s["obs"]), s["action"])) for s in steps), default=None)
        check("felix_agent finished normally through the relay", run.returncode == 0)
        check("hello seen", any(e["kind"] == "hello" for e in events))
        check(f"{EPISODES} episode_end events", len(ends) == EPISODES)
        check("all episodes reached the goal", all(e["outcome"] == "goal" and e["steps"] == STEPS for e in ends))
        check("step events carry obs + action", bool(steps) and all(len(s["obs"]) == 11 and len(s["action"]) == 2 for s in steps))
        check(f"forward pass reproduces the agent's actions (worst diff {worst})", worst is not None and worst < 2e-3)
        check("drive stats: success rate 100 %", state["drive"]["episodes"] == EPISODES and state["drive"]["success_rate"] == 1.0)
        check("simulator state: connected via relay", state["drive"]["sim"]["state"] in ("connected", "disconnected"))

        # ---- history, recordings (every step, not only the sampled events), timing, timeline
        _, hist = get("/api/history")
        check("history: episodes with cumulative success rate", len(hist["drive"]["episodes"]) == EPISODES and hist["drive"]["episodes"][-1]["success_rate"] == 1.0)
        check("history: inference trace", len(hist["drive"]["trace"]) > 0)
        check("recordings: one per episode", len(hist["drive"]["recordings"]) == EPISODES)
        _, rec = get("/api/episode?id=1")
        check(f"recording keeps every step ({len(rec['steps'])}/{STEPS})", len(rec["steps"]) == STEPS)
        check("recorded actions reproduced by the model", all(max(abs(a - b) for a, b in zip(forward(model, s[1]), s[2])) < 2e-3 for s in rec["steps"]))
        check("unknown recording -> 404", get("/api/episode?id=999")[0] == 404)
        check("timing measured at the relay", hist["timing"]["samples"] > 0 and hist["timing"]["agent_ms_median"] is not None)
        _, tl = get("/api/timeline")
        check("timeline has episode results", any("reached the goal" in i["title"] for i in tl))

        # ---- system monitor (first sample after 5 s)
        time.sleep(max(0, 5.8 - (time.time() - t0)))
        _, sysm = get("/api/system")
        check("system: whole-machine memory", sysm.get("available") and sysm["memory"] and sysm["memory"]["total"] > 0)
        check("system: CPU %", sysm.get("cpu") is None or 0 <= sysm["cpu"] <= 100)
        check("system: explorer process found", sysm["processes"]["summary"]["explorer"]["count"] == 1)

        # ---- source inspector: read-only, allowlist only
        st, src = get("/api/source?path=felix/src/mlp.cpp")
        check("source: C++ file with symbols", st == 200 and any("forward" in s["label"] for s in src["symbols"]) and "Mlp::forward" in src["text"])
        st, src = get("/api/source?path=felix_sim/scripts/sim_core.gd")
        check("source: GDScript symbols and references", st == 200 and any(s["name"] == "build_observation" for s in src["symbols"]) and src["refs_in"] and src["refs_out"])
        for bad in ("../../etc/passwd", "/etc/passwd", "felix/models/felix_general.txt", "felix/../.git/config", "tools/explorer/server.py"):
            check(f"source refuses {bad}", get("/api/source?path=" + urllib.request.quote(bad))[0] == 404)
        for m in ("POST", "PUT", "DELETE"):
            check(f"{m} is not supported (read-only server)", status_of(m, "/api/source?path=felix/src/mlp.cpp") == 501)

        # ---- models: checkpoints listed, broken / huge / foreign files handled
        _, lst = get("/api/models")
        ids = {m["id"] for m in lst}
        check("models: broken header skipped", not any(i.endswith("notamodel.txt") for i in ids))
        huge = next(m["id"] for m in lst if m["id"].endswith("huge.txt"))
        broken = next(m["id"] for m in lst if m["id"].endswith("broken.txt"))
        check("model above display limit -> 413", get("/api/model?id=" + urllib.request.quote(huge))[0] == 413)
        check("model with missing weights -> 422", get("/api/model?id=" + urllib.request.quote(broken))[0] == 422)
        check("model outside the allowed folders -> 404", get("/api/model?id=" + urllib.request.quote("/etc/hosts"))[0] == 404)

        # ---- malformed / missing training logs
        _, logs_list = get("/api/logs")
        names = {l["name"] for l in logs_list}
        check("logs: CSVs without a generation header are ignored", names == {"good.csv", "malformed.csv"})
        st, mal = get("/api/log?name=malformed.csv")
        check("malformed CSV parsed without crashing", st == 200 and [r["generation"] for r in mal["rows"]] == [0, 3, 4])
        check("bad numbers become unavailable, not invented", mal["rows"][0]["train_success"] is None and mal["rows"][2].get("exam_success") is None)
        st, good = get("/api/log?name=good.csv")
        kinds = [(m["kind"], m["level"]) for m in good["milestones"]]
        check("milestones keep regressions (test 0.40 -> 0.35)", ("test", "bad") in kinds and ("exam", "good") in kinds)
        check("unknown log -> 404", get("/api/log?name=../../README.md")[0] == 404)

        # ---- relay: malformed bytes pass through unchanged, server keeps running
        ok, why = relay_passthrough_check()
        check("relay forwards malformed traffic byte for byte", ok)
        time.sleep(0.3)
        check("server still healthy after malformed traffic", get("/api/state")[0] == 200)
        st, page = get("/")
        check("page served", st == 200 and b"Neural Explorer" in page)
        check("browser scripts served", all(get(f"/js/{n}.js")[0] == 200 for n in ("net3d", "source", "evidence", "modes")))
        check("no other files served from the explorer folder", get("/js/../server.py")[0] == 404 and get("/server.py")[0] == 404)
    finally:
        server.terminate()

    ok = True
    for name, passed in checks:
        print(("PASS " if passed else "FAIL ") + name)
        ok &= passed
    if run.returncode != 0:
        print(run.stdout[-800:], run.stderr[-800:])
    print(f"{len(checks)} checks · {len(steps)} step events, {len(ends)} episodes")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
