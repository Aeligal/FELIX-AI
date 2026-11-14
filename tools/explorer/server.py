#!/usr/bin/env python3
"""F.E.L.I.X. Neural Explorer - local server (Python standard library only).

A presentation layer. It never changes training or the AI: it only READS files
and, if you choose to route a demo drive through it, COPIES the bytes that pass
between felix_agent and the simulator.

Real data sources (each event says which one it came from):
  training  - felix/logs/*.csv          one row per training generation (felix_agent --log)
            - felix/logs/sim_*.log      status lines from the training simulators
  drive     - the drive tap: a pass-through TCP relay. Point felix_agent at
              --tap-port (default 9300); it forwards every byte unchanged to the
              simulator (--sim-port, default 9090) and reports the observations,
              actions, rewards and episode ends it sees.

  system    - CPU and memory of the whole machine (kernel counters / vm_stat) and of the
              FELIX processes (ps), sampled every 5 s.

Everything is served to the browser at http://127.0.0.1:<port>/ and streamed as
Server-Sent Events on /events. No cloud, no third-party packages. The HTTP server only
answers GET requests: nothing in the browser can change a file.
"""
from __future__ import annotations

import argparse
import ctypes
import csv
import json
import math
import platform
import statistics
import os
import queue
import re
import socket
import subprocess
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
LOGS = ROOT / "felix" / "logs"
MODELS = ROOT / "felix" / "models"
GRAPH = ROOT / "graphify-out" / "graph.json"

# A source counts as "live" only if it changed this recently.
TRAINING_LIVE_S = 180
DRIVE_STEP_EVENTS_PER_S = 30   # step events sent to the browser (all steps are still counted)
SYSTEM_SAMPLE_S = 5.0          # CPU / memory / process sampling interval
RECORD_EPISODES = 25           # episodes kept for replay
RECORD_STEPS = 3000            # steps kept per recorded episode
MAX_DISPLAY_PARAMS = 3_000_000 # larger models are not sent to the browser (the model file is never changed)
EXTRA_MODEL_DIRS: list[Path] = []


# ----------------------------------------------------------------------------- event bus

class Bus:
    """Fan-out of events to every connected browser. Never blocks a producer."""

    def __init__(self) -> None:
        self._subs: list[queue.Queue] = []
        self._lock = threading.Lock()
        self._seq = 0

    def subscribe(self) -> queue.Queue:
        q: queue.Queue = queue.Queue(maxsize=2000)
        with self._lock:
            self._subs.append(q)
        return q

    def unsubscribe(self, q: queue.Queue) -> None:
        with self._lock:
            if q in self._subs:
                self._subs.remove(q)

    def publish(self, kind: str, source: str, data: dict) -> None:
        with self._lock:
            self._seq += 1
            ev = {"seq": self._seq, "kind": kind, "source": source, "t": time.time(), "data": data}
            for q in self._subs:
                try:
                    q.put_nowait(ev)
                except queue.Full:  # a stalled browser loses events, the producer never waits
                    pass


BUS = Bus()


class Timeline:
    """Important events with timestamps and a short plain-English explanation (kept in memory)."""

    def __init__(self) -> None:
        self.items: deque = deque(maxlen=400)
        self.lock = threading.Lock()

    def add(self, source: str, title: str, detail: str = "", level: str = "info", **extra) -> None:
        item = {"t": time.time(), "source": source, "title": title, "detail": detail, "level": level, **extra}
        with self.lock:
            self.items.append(item)
        BUS.publish("timeline", source, item)

    def snapshot(self) -> list[dict]:
        with self.lock:
            return list(self.items)


TIMELINE = Timeline()


# ----------------------------------------------------------------------------- training (read-only)

SIM_LINE = re.compile(r"episodes (\d+), goals (\d+), wall hits (\d+), (\d+) steps/s")
NUM_KEYS = ("generation", "difficulty", "best_fitness", "train_success", "check_success", "exam_success",
            "test_success", "sigma", "env_steps", "seconds")


def _num(v: str | None):
    if v is None or v == "":
        return None
    try:
        f = float(v)
        return int(f) if f.is_integer() and "." not in v else f
    except ValueError:
        return None


def _tail_lines(path: Path, max_bytes: int = 4096) -> list[str]:
    with path.open("rb") as f:
        f.seek(0, os.SEEK_END)
        size = f.tell()
        f.seek(max(0, size - max_bytes))
        return f.read().decode("utf-8", "replace").splitlines()


def _training_process() -> str | None:
    """The command line of a running `felix_agent --mode train`, if any (read via ps)."""
    try:
        out = subprocess.run(["ps", "-Ao", "command"], capture_output=True, text=True, timeout=5).stdout
    except Exception:
        return None
    for line in out.splitlines():
        if "felix_agent" in line and "--mode train" in line:
            return line.strip()
    return None


def _pct(v) -> str:
    return "-" if v is None else f"{v * 100:.1f} %"


def training_milestones(rows: list[dict]) -> list[dict]:
    """Improvements and regressions straight from the CSV: every exam / test result compared with the
    previous one, new bests, and stage (difficulty) changes. Nothing is smoothed or dropped."""
    out: list[dict] = []
    prev_exam = prev_test = prev_diff = None
    best = None
    for r in rows:
        g = r.get("generation")
        if g is None:
            continue
        base = {"generation": g, "seconds": r.get("seconds")}
        d = r.get("difficulty")
        if d is not None and prev_diff is not None and d != prev_diff:
            up = d > prev_diff
            out.append({**base, "kind": "stage", "level": "good" if up else "warn",
                        "title": f"{'Promoted to' if up else 'Back to'} difficulty {d}",
                        "detail": "The trainer passed its check on held-out mazes and moved to harder ones." if up else
                                  "The trainer moved back to an easier stage."})
        if d is not None:
            prev_diff = d
        e = r.get("exam_success")
        if e is not None:
            if prev_exam is None:
                out.append({**base, "kind": "exam", "level": "info", "title": f"Starting exam: {_pct(e)}",
                            "detail": "Exam on mazes the trainer never trains on, before any change."})
            else:
                diff = e - prev_exam
                lvl = "good" if diff > 1e-9 else "bad" if diff < -1e-9 else "info"
                word = "up" if diff > 1e-9 else "down" if diff < -1e-9 else "unchanged"
                out.append({**base, "kind": "exam", "level": lvl, "value": e, "previous": prev_exam,
                            "title": f"Exam {word}: {_pct(e)} (was {_pct(prev_exam)})",
                            "detail": "Exam = never-seen validation mazes; it decides which version is saved."})
            if best is None or e > best + 1e-9:
                if best is not None:
                    out.append({**base, "kind": "best", "level": "good", "value": e,
                                "title": f"New best exam: {_pct(e)}", "detail": "A new best model file is saved."})
                best = e
            prev_exam = e
        t = r.get("test_success")
        if t is not None:
            if prev_test is None:
                out.append({**base, "kind": "test", "level": "info", "value": t, "title": f"Independent test: {_pct(t)}",
                            "detail": "Separate never-seen mazes, only logged, never used to choose a model."})
            else:
                diff = t - prev_test
                lvl = "good" if diff > 1e-9 else "bad" if diff < -1e-9 else "info"
                out.append({**base, "kind": "test", "level": lvl, "value": t, "previous": prev_test,
                            "title": f"Independent test {'up' if diff > 1e-9 else 'down' if diff < -1e-9 else 'unchanged'}: "
                                     f"{_pct(t)} (was {_pct(prev_test)})",
                            "detail": "Only logged, never used to choose a model: the honest measure."})
            prev_test = t
    return out


class TrainingWatcher(threading.Thread):
    daemon = True

    def __init__(self) -> None:
        super().__init__(name="training-watcher")
        self.state: dict = {"live": False}
        self._csv: Path | None = None
        self._rows: list[dict] = []
        self._proc_checked = 0.0
        self._proc: str | None = None

    def snapshot(self) -> dict:
        return dict(self.state)

    def _log_from_cmd(self) -> Path | None:
        m = re.search(r"--log\s+(\S+)", self._proc or "")
        if not m:
            return None
        p = Path(m.group(1))
        return p if p.is_absolute() else ROOT / "felix" / p

    def _pick_csv(self) -> Path | None:
        p = self._log_from_cmd()
        if p and p.exists():
            return p
        csvs = [c for c in LOGS.glob("*.csv") if c.is_file()]
        return max(csvs, key=lambda c: c.stat().st_mtime) if csvs else None

    def _read_rows(self, path: Path) -> list[dict]:
        rows = []
        with path.open(newline="", encoding="utf-8", errors="replace") as f:
            for r in csv.DictReader(f):
                rows.append({k: _num(r.get(k)) for k in NUM_KEYS if k in r})
        return rows

    def _sims(self) -> dict | None:
        now = time.time()
        total = {"episodes": 0, "goals": 0, "wall_hits": 0, "steps_per_s": 0, "simulators": 0}
        for log in LOGS.glob("sim_*.log"):
            try:
                if now - log.stat().st_mtime > 60:
                    continue
                for line in reversed(_tail_lines(log)):
                    m = SIM_LINE.search(line)
                    if m:
                        total["episodes"] += int(m.group(1))
                        total["goals"] += int(m.group(2))
                        total["wall_hits"] += int(m.group(3))
                        total["steps_per_s"] += int(m.group(4))
                        total["simulators"] += 1
                        break
            except OSError:
                continue
        return total if total["simulators"] else None

    def run(self) -> None:
        while True:
            try:
                self._poll()
            except Exception as e:  # keep watching whatever happens
                self.state = {"live": False, "error": str(e)}
            time.sleep(2.0)

    def _poll(self) -> None:
        now = time.time()
        if now - self._proc_checked > 10:
            self._proc = _training_process()
            self._proc_checked = now
        path = self._pick_csv()
        if path is None:
            self.state = {"live": False}
            return
        rows = self._read_rows(path)
        if path != self._csv:          # existing rows are history, not new events
            self._csv, self._rows = path, rows
            self._milestones_seen = len(training_milestones(rows))
        new = rows[len(self._rows):] if len(rows) >= len(self._rows) else rows
        self._rows = rows
        age = now - path.stat().st_mtime
        sims = self._sims()
        live = bool(self._proc) and (age < TRAINING_LIVE_S or sims is not None)
        gens = [r for r in rows if r.get("generation") is not None]
        exams = [r for r in rows if r.get("exam_success") is not None]
        tests = [r for r in rows if r.get("test_success") is not None]
        last = gens[-1] if gens else {}
        if live != getattr(self, "_was_live", False):
            TIMELINE.add("training", "Training detected" if live else "Training stopped",
                         f"Following {path.relative_to(ROOT)}" if live else "No recent activity in the training log.",
                         "info" if live else "warn")
        self._was_live = live
        miles = training_milestones(rows)
        for m in miles[getattr(self, "_milestones_seen", 0):]:
            TIMELINE.add("training", f"Gen {m['generation']}: {m['title']}", m["detail"], m["level"])
        self._milestones_seen = len(miles)
        self.state = {
            "live": live,
            "checked_at": now,
            "log": str(path.relative_to(ROOT)),
            "log_age_s": round(age),
            "process": self._proc,
            "generation": last.get("generation"),
            "difficulty": last.get("difficulty"),
            "train_success": last.get("train_success"),
            "sigma": last.get("sigma"),
            "env_steps": last.get("env_steps"),
            "exam_success": exams[-1]["exam_success"] if exams else None,
            "best_exam": max(r["exam_success"] for r in exams) if exams else None,
            "start_exam": exams[0]["exam_success"] if exams else None,
            "test_success": tests[-1]["test_success"] if tests else None,
            "history": [{"g": r.get("generation"), "train": r.get("train_success"), "exam": r.get("exam_success")}
                        for r in gens[-80:]],
            "sims": sims,
            "rows": gens,
            "milestones": miles[-60:],
            "mazes_per_gen": int(m.group(1)) if (m := re.search(r"--mazes-per-gen\s+(\d+)", self._proc or "")) else None,
        }
        for r in new:
            if r.get("generation") is not None:
                BUS.publish("generation", "training", {**r, "log": self.state["log"]})
        BUS.publish("training_status", "training", self.state)


# ----------------------------------------------------------------------------- drive tap (pass-through)

class DriveStats:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.connected = 0
        self.episodes = 0
        self.goals = 0
        self.outcomes: dict[str, int] = {}
        self.last_step_t = 0.0
        self.obs_size = None
        self.last_episode: dict | None = None
        self.listening = False
        self.error: str | None = None
        self.sim_state = {"state": "not used yet", "t": None, "addr": None}
        self.episode_hist: deque = deque(maxlen=500)
        self.trace: deque = deque(maxlen=80)
        self.recordings: dict[int, dict] = {}
        self.step_times: deque = deque(maxlen=5000)
        self.agent_ms: deque = deque(maxlen=2000)   # reply delivered -> next action request (agent decision + network)
        self.sim_ms: deque = deque(maxlen=2000)     # action request -> simulator reply
        self.timing_hist: deque = deque(maxlen=720)

    def timing(self) -> dict:
        now = time.time()
        with self.lock:
            recent = [t for t in self.step_times if now - t < 5]
            a = [v for t, v in self.agent_ms if now - t < 30]
            s = [v for t, v in self.sim_ms if now - t < 30]
        q = lambda xs, p: sorted(xs)[min(len(xs) - 1, int(p * len(xs)))] if xs else None
        return {"steps_per_s": len(recent) / 5 if recent else 0.0,
                "agent_ms_median": statistics.median(a) if a else None, "agent_ms_p95": q(a, 0.95),
                "sim_ms_median": statistics.median(s) if s else None, "sim_ms_p95": q(s, 0.95),
                "samples": len(a)}

    def snapshot(self) -> dict:
        with self.lock:
            return {
                "listening": self.listening,
                "connected": self.connected,
                "live": self.connected > 0 and time.time() - self.last_step_t < 5,
                "episodes": self.episodes,
                "goals": self.goals,
                "success_rate": (self.goals / self.episodes) if self.episodes else None,
                "outcomes": dict(self.outcomes),
                "obs_size": self.obs_size,
                "last_episode": self.last_episode,
                "error": self.error,
                "sim": dict(self.sim_state),
                "last_step_t": self.last_step_t or None,
            }


DRIVE = DriveStats()


class TapSession:
    """One felix_agent <-> simulator connection. Bytes are forwarded first, then parsed."""

    def __init__(self, client: socket.socket, sim_addr: tuple[str, int]) -> None:
        self.client = client
        self.sim_addr = sim_addr
        self.pending: deque = deque()   # request cmds waiting for their reply (the protocol is strictly in order)
        self.last_obs = None
        self.episode = None
        self.ep_steps = 0
        self.ep_return = 0.0
        self.last_emit = 0.0
        self.last_action = None
        self.t_request = None       # when the current step request arrived from the agent
        self.t_reply = None         # when the last reply was delivered to the agent

    def start(self) -> None:
        try:
            sim = socket.create_connection(self.sim_addr, timeout=5)
            sim.settimeout(None)
        except OSError as e:
            msg = f"cannot reach the simulator at {self.sim_addr[0]}:{self.sim_addr[1]} ({e})"
            DRIVE.sim_state = {"state": "unreachable", "t": time.time(), "addr": f"{self.sim_addr[0]}:{self.sim_addr[1]}"}
            BUS.publish("drive_error", "drive", {"message": msg})
            TIMELINE.add("drive", "Simulator unreachable", msg + ". Start the simulator in AI mode first.", "bad")
            self.client.close()
            return
        DRIVE.sim_state = {"state": "connected", "t": time.time(), "addr": f"{self.sim_addr[0]}:{self.sim_addr[1]}"}
        for s in (self.client, sim):
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        with DRIVE.lock:
            DRIVE.connected += 1
        BUS.publish("drive_connected", "drive", {"sim": f"{self.sim_addr[0]}:{self.sim_addr[1]}"})
        TIMELINE.add("drive", "felix_agent connected through the relay",
                     f"Every byte is forwarded unchanged to the simulator at {self.sim_addr[0]}:{self.sim_addr[1]}.")
        # Requests are noted before they are forwarded (so their reply always finds them);
        # replies are forwarded first and parsed after.
        a = threading.Thread(target=self._pump, args=(self.client, sim, self._on_request, True), daemon=True)
        b = threading.Thread(target=self._pump, args=(sim, self.client, self._on_reply, False), daemon=True)
        a.start(); b.start()
        a.join(); b.join()
        for s in (self.client, sim):
            s.close()
        with DRIVE.lock:
            DRIVE.connected -= 1
        DRIVE.sim_state = {**DRIVE.sim_state, "state": "disconnected", "t": time.time()}
        BUS.publish("drive_disconnected", "drive", {})
        TIMELINE.add("drive", "Drive ended", "felix_agent disconnected from the relay.")

    def _pump(self, src: socket.socket, dst: socket.socket, on_line, note_first: bool) -> None:
        buf = b""
        try:
            while True:
                chunk = src.recv(65536)
                if not chunk:
                    break
                if not note_first:
                    dst.sendall(chunk)      # forward unchanged before doing anything else
                buf += chunk
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    try:
                        on_line(json.loads(line))
                    except Exception:
                        pass                # telemetry must never break the drive
                if note_first:
                    dst.sendall(chunk)      # the same bytes, unchanged
        except OSError:
            pass
        finally:
            for s in (src, dst):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def _on_request(self, msg: dict) -> None:
        cmd = msg.get("cmd")
        now = time.time()
        if cmd == "step":
            self.t_request = now
            if self.t_reply is not None:
                with DRIVE.lock:
                    DRIVE.agent_ms.append((now, (now - self.t_reply) * 1000))
        self.pending.append((cmd, msg))

    def _on_reply(self, msg: dict) -> None:
        if not self.pending:
            return
        cmd, req = self.pending.popleft()
        self.t_reply = time.time()
        if "error" in msg:
            BUS.publish("drive_error", "drive", {"message": msg["error"]})
            TIMELINE.add("drive", "Simulator reported an error", str(msg["error"])[:200], "bad")
            return
        if cmd == "hello":
            with DRIVE.lock:
                DRIVE.obs_size = msg.get("obs_size")
            BUS.publish("hello", "drive", {"obs_size": msg.get("obs_size"), "action_size": msg.get("action_size"),
                                           "control_hz": msg.get("control_hz")})
        elif cmd == "reset":
            self.last_obs = msg.get("obs")
            self.ep_steps, self.ep_return = 0, 0.0
            with DRIVE.lock:
                self.episode = DRIVE.episodes + 1
                DRIVE.recordings[self.episode] = {"episode": self.episode, "t": time.time(), "name": msg.get("name"),
                                                  "difficulty": msg.get("difficulty"), "steps": [], "outcome": None,
                                                  "first_obs": self.last_obs}
                for old in sorted(DRIVE.recordings)[:-RECORD_EPISODES]:
                    del DRIVE.recordings[old]
            BUS.publish("episode_start", "drive", {
                "episode": self.episode, "name": msg.get("name"), "level": msg.get("level"),
                "difficulty": msg.get("difficulty"), "maze_seed": msg.get("maze_seed"),
                "route_length": msg.get("route_length"), "obs": self.last_obs})
        elif cmd == "step":
            action = req.get("action")
            obs_before = self.last_obs
            self.last_obs = msg.get("obs")
            self.ep_steps += 1
            r = msg.get("reward") or 0.0
            self.ep_return += r
            now = time.time()
            done = bool(msg.get("done")) or bool(msg.get("truncated"))
            with DRIVE.lock:
                DRIVE.last_step_t = now
                DRIVE.step_times.append(now)
                if self.t_request is not None:
                    DRIVE.sim_ms.append((now, (now - self.t_request) * 1000))
                rec = DRIVE.recordings.get(self.episode)
                if rec is not None and len(rec["steps"]) < RECORD_STEPS:
                    rec["steps"].append([round(now, 3), obs_before, action, r, msg.get("event"), msg.get("progress")])
            if done or now - self.last_emit >= 1.0 / DRIVE_STEP_EVENTS_PER_S:
                self.last_emit = now
                step_ev = {
                    "episode": self.episode, "step": self.ep_steps, "obs": obs_before, "action": action,
                    "reward": r, "return": round(self.ep_return, 4), "progress": msg.get("progress"),
                    "event": msg.get("event"), "hit": msg.get("hit"), "next_obs": self.last_obs, "t": now}
                with DRIVE.lock:
                    DRIVE.trace.append(step_ev)
                BUS.publish("step", "drive", step_ev)
            if done:
                outcome = msg.get("event") or "none"
                if outcome == "wall_hit" and msg.get("hit"):
                    outcome = "moving_wall" if msg.get("hit") == "moving_wall" else "wall_hit"
                if msg.get("truncated") and outcome == "none":
                    outcome = "truncated"
                ep = {"episode": self.episode, "steps": self.ep_steps, "return": round(self.ep_return, 4),
                      "outcome": outcome, "progress": msg.get("progress"), "t": now}
                with DRIVE.lock:
                    DRIVE.episodes += 1
                    DRIVE.goals += outcome == "goal"
                    DRIVE.outcomes[outcome] = DRIVE.outcomes.get(outcome, 0) + 1
                    DRIVE.last_episode = ep
                    DRIVE.episode_hist.append({**ep, "success_rate": DRIVE.goals / DRIVE.episodes})
                    if (rec := DRIVE.recordings.get(self.episode)) is not None:
                        rec["outcome"], rec["return"] = outcome, ep["return"]
                BUS.publish("episode_end", "drive", {**ep, "totals": DRIVE.snapshot()})
                words = {"goal": "reached the goal", "wall_hit": "hit a wall", "moving_wall": "was hit by a moving wall",
                         "timeout": "ran out of time", "truncated": "was stopped"}
                TIMELINE.add("drive", f"Episode {self.episode} {words.get(outcome, outcome)}",
                             f"{self.ep_steps} steps, reward {self.ep_return:.2f}"
                             + (f", {msg.get('progress') * 100:.0f} % of the route" if isinstance(msg.get("progress"), (int, float)) else ""),
                             "good" if outcome == "goal" else "bad", episode=self.episode)


def tap_server(port: int, sim_addr: tuple[str, int], bind: str) -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((bind, port))
    except OSError as e:
        DRIVE.error = f"drive tap port {port} is busy ({e})"
        print("[explorer] " + DRIVE.error, flush=True)
        return
    srv.listen(4)
    DRIVE.listening = True
    print(f"[explorer] drive tap on {bind}:{port} -> simulator {sim_addr[0]}:{sim_addr[1]}", flush=True)
    while True:
        client, _ = srv.accept()
        threading.Thread(target=TapSession(client, sim_addr).start, daemon=True).start()


# ----------------------------------------------------------------------------- architecture (models + code map)

def load_model(path: Path) -> dict:
    """Parses felix/models/*.txt (format of felix/src/mlp.cpp: 'felix-mlp 1', layers, sizes, activation, params)."""
    words = path.read_text().split()
    if words[0] not in ("felix-mlp", "robot-ai-mlp"):
        raise ValueError("not a FELIX model")
    i = 2
    assert words[i] == "layers"
    n = int(words[i + 1]); i += 2
    sizes = [int(w) for w in words[i:i + n]]; i += n
    assert words[i] == "activation"; act = words[i + 1]; i += 2
    assert words[i] == "params"; count = int(words[i + 1]); i += 2
    params = [float(w) for w in words[i:i + count]]
    if len(params) != count or len(params) != sum(sizes[i] * sizes[i + 1] + sizes[i + 1] for i in range(n - 1)):
        raise ValueError(f"model file has {len(params)} weights, header says {count}")
    return {"id": model_id(path), "name": path.name, "path": model_id(path), "sizes": sizes, "activation": act,
            "params": params, "mtime": path.stat().st_mtime}


def model_header(path: Path) -> dict:
    """Only the first lines (format, layer sizes): cheap even for big models."""
    with path.open() as f:
        words = f.read(512).split()
    if not words or words[0] not in ("felix-mlp", "robot-ai-mlp") or words[2] != "layers":
        raise ValueError("not a FELIX model")
    n = int(words[3])
    sizes = [int(w) for w in words[4:4 + n]]
    count = sum(sizes[i] * sizes[i + 1] + sizes[i + 1] for i in range(n - 1))
    return {"sizes": sizes, "params_count": count}


def model_files() -> list[tuple[str, Path]]:
    """(group, file): the main models, the training checkpoints, and any --extra-models folders."""
    out = [("models", p) for p in sorted(MODELS.glob("*.txt"))]
    for d in sorted(LOGS.glob("checkpoints_*")):
        out += [(d.name, p) for p in sorted(d.glob("*.txt"))]
    for d in EXTRA_MODEL_DIRS:
        out += [(d.name, p) for p in sorted(d.glob("*.txt"))]
    return out


def model_id(p: Path) -> str:
    try:
        return str(p.relative_to(ROOT))
    except ValueError:
        return str(p)


def list_models() -> list[dict]:
    out = []
    for group, p in model_files():
        try:
            h = model_header(p)
        except Exception:
            continue
        out.append({"id": model_id(p), "name": p.name if group == "models" else f"{group}/{p.name}",
                    "group": group, "path": model_id(p), "mtime": p.stat().st_mtime, **h})
    return out


def find_model(query: dict) -> Path | None:
    """Only files that list_models() offers can be loaded (no arbitrary paths)."""
    want_id, want_name = query.get("id"), query.get("name")
    for group, p in model_files():
        if (want_id and model_id(p) == want_id) or (want_name and group == "models" and p.name == want_name):
            return p
    return None


# Which area of the FELIX pipeline a source file belongs to (by path; used for the code map).
AREA_RULES = [
    (r"felix_sim/scripts/(scripted|lookahead|reactive)_policy", "reference"),
    (r"felix_sim/scripts/(ai_protocol|ai_server)", "link"),
    (r"felix/(src|include)/(protocol|remote_env|net|json|mock_env)", "link"),
    (r"felix_sim/scripts/(sim_core|nav_field|movers)", "perception"),
    (r"felix_sim/scripts/", "world"),
    (r"felix/(src|include)/(mlp|agents|interfaces)", "policy"),
    (r"felix/(src|include)/(es_trainer|general_trainer|imitation|episode|sweep|level_select|rng)", "learning"),
    (r"felix/(train_general\.sh|tools/imitate)", "learning"),
    (r"felix/(src|include)/(cli)|felix/src/main", "control"),
    (r"(felix/tests|felix_sim/tests|felix/tools/mock_server)", "tests"),
]


def area_of(path: str) -> str:
    for pat, area in AREA_RULES:
        if re.search(pat, path):
            return area
    return "other"


def header_doc(text: str, max_lines: int = 9) -> str:
    """The file's own opening comment ('##' in GDScript, '//' in C++, '#' in shell), verbatim."""
    out = []
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("#!"):
            continue
        m = re.match(r"^(##|//|#)\s?(.*)$", s)
        if not m:
            break
        out.append(m.group(2))
        if len(out) >= max_lines:
            out.append("...")
            break
    return "\n".join(out).strip()


def code_map() -> dict:
    """File-level map of the code. C++/shell come from Graphify's graph.json when it exists;
    GDScript (which Graphify does not parse) comes from its preload(...) lines."""
    files: dict[str, dict] = {}
    edges: dict[tuple[str, str], int] = {}
    source = "none"
    if GRAPH.exists():
        try:
            g = json.loads(GRAPH.read_text())
            source = "graphify"
            node_file = {}
            for n in g.get("nodes", []):
                sf = n.get("source_file") or ""
                if not sf:
                    continue
                node_file[n["id"]] = sf
                f = files.setdefault(sf, {"path": sf, "symbols": 0, "lang": Path(sf).suffix[1:]})
                f["symbols"] += 1
            for e in g.get("links", g.get("edges", [])):
                a, b = node_file.get(e["source"]), node_file.get(e["target"])
                if a and b and a != b and e.get("relation") in ("imports", "calls", "inherits", "references"):
                    k = tuple(sorted((a, b)))
                    edges[k] = edges.get(k, 0) + 1
        except Exception:
            source = "graphify (unreadable)"
    pre = re.compile(r'preload\("res://([^"]+)"\)')
    func = re.compile(r"^(static\s+)?func\s", re.M)
    for gd in sorted((ROOT / "felix_sim").glob("**/*.gd")):
        rel = str(gd.relative_to(ROOT))
        text = gd.read_text(errors="replace")
        files[rel] = {"path": rel, "symbols": len(func.findall(text)), "lang": "gd"}
        for target in pre.findall(text):
            t = "felix_sim/" + target
            k = tuple(sorted((rel, t)))
            edges[k] = edges.get(k, 0) + 1
    out_files = []
    for f in files.values():
        f["area"] = area_of(f["path"])
        f["name"] = Path(f["path"]).name
        try:
            f["doc"] = header_doc((ROOT / f["path"]).read_text(errors="replace"))
        except OSError:
            f["doc"] = ""
        out_files.append(f)
    return {"source": source, "graph_built": GRAPH.stat().st_mtime if GRAPH.exists() else None,
            "files": sorted(out_files, key=lambda f: f["path"]),
            "edges": [{"a": a, "b": b, "w": w} for (a, b), w in edges.items() if a in files and b in files]}


# ----------------------------------------------------------------------------- system resources (read-only)

class _CpuTicks:
    """Whole-machine CPU use from the kernel's tick counters (macOS host_statistics, Linux /proc/stat)."""

    def __init__(self) -> None:
        self.prev = None
        self.lib = None
        if platform.system() == "Darwin":
            try:
                self.lib = ctypes.CDLL("/usr/lib/libSystem.dylib")
                self.lib.mach_host_self.restype = ctypes.c_uint
            except OSError:
                self.lib = None

    def _read(self):
        if self.lib is not None:
            ticks = (ctypes.c_uint * 4)()
            count = ctypes.c_uint(4)
            if self.lib.host_statistics(self.lib.mach_host_self(), 3, ctypes.byref(ticks), ctypes.byref(count)) != 0:
                return None
            user, system, idle, nice = ticks
            return user + system + nice, user + system + idle + nice
        try:
            parts = [int(x) for x in Path("/proc/stat").read_text().split("\n", 1)[0].split()[1:]]
            idle = parts[3] + (parts[4] if len(parts) > 4 else 0)
            return sum(parts) - idle, sum(parts)
        except Exception:
            return None

    def percent(self) -> float | None:
        cur = self._read()
        prev, self.prev = self.prev, cur
        if cur is None or prev is None or cur[1] == prev[1]:
            return None
        return 100.0 * (cur[0] - prev[0]) / (cur[1] - prev[1])


def _memory() -> dict | None:
    """Whole-machine memory. macOS: hw.memsize + vm_stat (used = active + wired + compressed pages,
    close to Activity Monitor's 'Memory Used'). Linux: /proc/meminfo (MemTotal - MemAvailable)."""
    try:
        if platform.system() == "Darwin":
            total = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True, timeout=3).stdout)
            out = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=3).stdout
            page = int(re.search(r"page size of (\d+) bytes", out).group(1))
            val = lambda k: int(re.search(re.escape(k) + r":\s+(\d+)", out).group(1)) if re.search(re.escape(k) + r":\s+(\d+)", out) else 0
            used = (val("Pages active") + val("Pages wired down") + val("Pages occupied by compressor")) * page
            return {"total": total, "used": min(used, total), "method": "vm_stat: active + wired + compressed pages"}
        info = dict(l.split(":", 1) for l in Path("/proc/meminfo").read_text().splitlines() if ":" in l)
        kb = lambda k: int(info[k].strip().split()[0]) * 1024
        return {"total": kb("MemTotal"), "used": kb("MemTotal") - kb("MemAvailable"), "method": "/proc/meminfo"}
    except Exception:
        return None


def _processes() -> dict:
    """FELIX's own processes, from ps. %CPU is per core (100 = one full core), averaged by the OS over
    the last seconds; RSS is resident memory."""
    me = os.getpid()
    groups = {"trainer": [], "agent": [], "simulator": [], "explorer": []}
    try:
        out = subprocess.run(["ps", "-Ao", "pid=,%cpu=,rss=,command="], capture_output=True, text=True, timeout=5).stdout
    except Exception:
        return {"available": False, "groups": groups}
    for line in out.splitlines():
        parts = line.split(None, 3)
        if len(parts) < 4:
            continue
        pid, cpu, rss, cmd = int(parts[0]), float(parts[1]), int(parts[2]) * 1024, parts[3]
        row = {"pid": pid, "cpu": cpu, "rss": rss, "command": cmd[:160]}
        if pid == me:
            groups["explorer"].append(row)
        elif "felix_agent" in cmd and "--mode train" in cmd:
            groups["trainer"].append(row)
        elif "felix_agent" in cmd or "felix_imitate" in cmd:
            groups["agent"].append(row)
        elif "Godot" in cmd and ("felix_sim" in cmd or "--ai" in cmd):
            groups["simulator"].append(row)
    summary = {k: {"count": len(v), "cpu": round(sum(r["cpu"] for r in v), 1), "rss": sum(r["rss"] for r in v)}
               for k, v in groups.items()}
    return {"available": True, "groups": groups, "summary": summary}


class SystemMonitor(threading.Thread):
    daemon = True

    def __init__(self) -> None:
        super().__init__(name="system-monitor")
        self.cpu = _CpuTicks()
        self.cpu.percent()
        self.hist: deque = deque(maxlen=720)     # 1 hour at 5 s
        self.latest: dict = {"available": False}
        self.ncpu = os.cpu_count()
        self.model_mtimes: dict[str, float] = {}

    def run(self) -> None:
        while True:
            time.sleep(SYSTEM_SAMPLE_S)
            try:
                self._sample()
            except Exception as e:
                self.latest = {"available": False, "error": str(e), "t": time.time()}

    def _sample(self) -> None:
        now = time.time()
        cpu = self.cpu.percent()
        mem = _memory()
        procs = _processes()
        try:
            load = os.getloadavg()
        except OSError:
            load = None
        felix = procs.get("summary", {})
        fcpu = sum(felix.get(k, {}).get("cpu", 0) for k in ("trainer", "agent", "simulator")) if procs["available"] else None
        frss = sum(felix.get(k, {}).get("rss", 0) for k in ("trainer", "agent", "simulator")) if procs["available"] else None
        timing = DRIVE.timing()
        point = {"t": now, "cpu": cpu, "mem_used": mem and mem["used"], "mem_total": mem and mem["total"],
                 "felix_cpu": fcpu, "felix_rss": frss,
                 "explorer_cpu": felix.get("explorer", {}).get("cpu") if procs["available"] else None,
                 "steps_per_s": timing["steps_per_s"], "agent_ms": timing["agent_ms_median"], "sim_ms": timing["sim_ms_median"]}
        self.hist.append(point)
        self.latest = {"available": True, "t": now, "cpu": cpu, "ncpu": self.ncpu, "load": load, "memory": mem,
                       "processes": procs, "timing": timing,
                       "notes": {"cpu": "whole machine, all cores (kernel tick counters)",
                                 "memory": "whole machine" + (f" ({mem['method']})" if mem else ""),
                                 "processes": "ps: %CPU per core (100 = one full core), averaged by the OS over recent seconds"}}
        BUS.publish("system", "system", {**self.latest, "point": point})
        # model files changed on disk (e.g. training saved a new best)
        for group, mp in model_files():
            try:
                mt = mp.stat().st_mtime
            except OSError:
                continue
            key = model_id(mp)
            if key in self.model_mtimes and mt != self.model_mtimes[key] and group == "models":
                TIMELINE.add("training", f"Model file updated: {mp.name}", "New weights were saved to disk (usually a new best by exam).", "good")
            self.model_mtimes[key] = mt


SYSTEM: SystemMonitor | None = None


# ----------------------------------------------------------------------------- source inspector (read-only)

_graph_cache: dict = {"mtime": None, "graph": None}
_code_cache: dict = {"t": 0.0, "map": None}
SOURCE_MAX_BYTES = 600_000


def _graph() -> dict | None:
    try:
        mt = GRAPH.stat().st_mtime
    except OSError:
        return None
    if _graph_cache["mtime"] != mt:
        try:
            _graph_cache.update(mtime=mt, graph=json.loads(GRAPH.read_text()))
        except Exception:
            return None
    return _graph_cache["graph"]


def cached_code_map() -> dict:
    if _code_cache["map"] is None or time.time() - _code_cache["t"] > 20:
        _code_cache.update(t=time.time(), map=code_map())
    return _code_cache["map"]


def _line(loc) -> int | None:
    m = re.match(r"L(\d+)", str(loc or ""))
    return int(m.group(1)) if m else None


GD_SYMBOL = re.compile(r"^(?P<indent>\s*)(?:(?P<static>static\s+)?func\s+(?P<func>\w+)|signal\s+(?P<signal>\w+)|class_name\s+(?P<cname>\w+)|class\s+(?P<cls>\w+)|const\s+(?P<const>\w+)\s*=\s*preload)")
GD_PRELOAD = re.compile(r'const\s+(\w+)\s*=\s*preload\("res://([^"]+)"\)')


def _gd_symbols(text: str) -> list[dict]:
    out = []
    for i, line in enumerate(text.splitlines(), 1):
        m = GD_SYMBOL.match(line)
        if not m:
            continue
        kind, name = next((k, m.group(k)) for k in ("func", "signal", "cname", "cls", "const") if m.group(k))
        out.append({"name": name, "label": name + ("()" if kind == "func" else ""), "line": i,
                    "kind": {"func": "function", "signal": "signal", "cname": "class", "cls": "class", "const": "preload"}[kind]})
    return out


def source_info(rel: str) -> dict | None:
    """The file's text plus symbols and cross-file references. Only files in the code map are served."""
    cm = cached_code_map()
    allowed = {f["path"]: f for f in cm["files"]}
    if rel not in allowed:
        return None
    path = (ROOT / rel).resolve()
    if not path.is_relative_to(ROOT) or not path.is_file():
        return None
    raw = path.read_bytes()[:SOURCE_MAX_BYTES]
    text = raw.decode("utf-8", "replace")
    lang = path.suffix[1:]
    symbols: list[dict] = []
    refs_out: list[dict] = []
    refs_in: list[dict] = []
    g = _graph()
    if lang == "gd":
        symbols = _gd_symbols(text)
        funcs_by_file: dict[str, dict[str, int]] = {}

        def funcs(file: str) -> dict[str, int]:
            if file not in funcs_by_file:
                try:
                    t = (ROOT / file).read_text(errors="replace")
                    funcs_by_file[file] = {s["name"]: s["line"] for s in _gd_symbols(t) if s["kind"] == "function"}
                except OSError:
                    funcs_by_file[file] = {}
            return funcs_by_file[file]

        aliases = {}
        lines = text.splitlines()
        for i, line in enumerate(lines, 1):
            m = GD_PRELOAD.search(line)
            if m:
                target = "felix_sim/" + m.group(2)
                aliases[m.group(1)] = target
                refs_out.append({"line": i, "relation": "preloads", "file": target, "label": m.group(1), "target_line": 1})
        if aliases:
            call = re.compile(r"\b(" + "|".join(map(re.escape, aliases)) + r")\.(\w+)\s*\(")
            for i, line in enumerate(lines, 1):
                code = line.split("#", 1)[0]
                for m in call.finditer(code):
                    target = aliases[m.group(1)]
                    tl = funcs(target).get(m.group(2))
                    if tl or m.group(2) == "new":
                        refs_out.append({"line": i, "relation": "creates" if m.group(2) == "new" else "calls",
                                         "file": target, "label": f"{m.group(1)}.{m.group(2)}()", "target_line": tl or 1})
        for f in cm["files"]:
            if f["lang"] != "gd" or f["path"] == rel:
                continue
            try:
                t = (ROOT / f["path"]).read_text(errors="replace")
            except OSError:
                continue
            for i, line in enumerate(t.splitlines(), 1):
                m = GD_PRELOAD.search(line)
                if m and "felix_sim/" + m.group(2) == rel:
                    refs_in.append({"file": f["path"], "line": i, "relation": "preloads", "label": m.group(1)})
    elif g is not None:
        nodes = {n["id"]: n for n in g.get("nodes", [])}
        mine = {nid for nid, n in nodes.items() if n.get("source_file") == rel}
        for nid in mine:
            n = nodes[nid]
            ln = _line(n.get("source_location"))
            if ln is None or n.get("label", "").endswith(path.name):
                continue
            symbols.append({"name": n.get("label"), "label": n.get("label"), "line": ln,
                            "kind": "function" if n.get("_callable") and not n.get("_callable_class") else
                                    "class" if n.get("_callable_class") else "symbol", "id": nid})
        for e in g.get("links", g.get("edges", [])):
            a, b = nodes.get(e["source"]), nodes.get(e["target"])
            if not a or not b:
                continue
            af, bf = a.get("source_file"), b.get("source_file")
            ln = _line(e.get("source_location"))
            if e["source"] in mine and bf and bf != rel:
                refs_out.append({"line": ln, "relation": e.get("relation"), "file": bf, "label": b.get("label"),
                                 "from": a.get("label"), "target_line": _line(b.get("source_location")),
                                 "confidence": e.get("confidence")})
            elif e["target"] in mine and af and af != rel:
                refs_in.append({"file": af, "line": ln, "relation": e.get("relation"), "label": b.get("label"),
                                "from": a.get("label"), "confidence": e.get("confidence")})
    symbols.sort(key=lambda x: x["line"])
    return {"path": rel, "name": path.name, "lang": lang, "text": text, "truncated": len(raw) >= SOURCE_MAX_BYTES,
            "mtime": path.stat().st_mtime, "lines": text.count("\n") + 1, "area": allowed[rel]["area"],
            "doc": allowed[rel].get("doc", ""), "symbols": symbols,
            "refs_out": sorted(refs_out, key=lambda r: (r.get("line") or 0))[:400],
            "refs_in": sorted(refs_in, key=lambda r: (r["file"], r.get("line") or 0))[:400],
            "references_from": "graphify graph.json" if lang != "gd" else "GDScript preload(...) and Alias.func() lines"}


# ----------------------------------------------------------------------------- HTTP

TRAINING: TrainingWatcher | None = None


class Handler(BaseHTTPRequestHandler):
    server_version = "FelixExplorer/1"

    def log_message(self, fmt, *args):  # quiet
        pass

    def _send(self, code: int, body: bytes, ctype: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, obj, code: int = 200) -> None:
        self._send(code, json.dumps(obj).encode(), "application/json")

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0]
        query = dict(p.split("=", 1) for p in self.path.split("?", 1)[1].split("&") if "=" in p) if "?" in self.path else {}
        from urllib.parse import unquote
        query = {k: unquote(v) for k, v in query.items()}
        if path in ("/", "/index.html"):
            return self._send(200, (HERE / "index.html").read_bytes(), "text/html; charset=utf-8")
        if re.fullmatch(r"/js/[a-z0-9_]+\.js", path) and (HERE / path[1:]).is_file():
            return self._send(200, (HERE / path[1:]).read_bytes(), "text/javascript; charset=utf-8")
        if path == "/api/state":
            return self._json({"training": TRAINING.snapshot() if TRAINING else None, "drive": DRIVE.snapshot(),
                               "system_t": SYSTEM.latest.get("t") if SYSTEM else None, "server_time": time.time()})
        if path == "/api/models":
            return self._json(list_models())
        if path == "/api/model":
            p = find_model(query)
            if p is None:
                return self._json({"error": "no such model"}, 404)
            try:
                h = model_header(p)
                if h["params_count"] > MAX_DISPLAY_PARAMS:
                    return self._json({"error": f"{h['params_count']} weights is above the display limit ({MAX_DISPLAY_PARAMS})",
                                       "sizes": h["sizes"]}, 413)
                return self._json(load_model(p))
            except Exception as e:
                return self._json({"error": f"unreadable model file: {e}"}, 422)
        if path == "/api/system":
            return self._json(SYSTEM.latest if SYSTEM else {"available": False})
        if path == "/api/history":
            with DRIVE.lock:
                drive = {"episodes": list(DRIVE.episode_hist), "trace": list(DRIVE.trace)[-40:],
                         "recordings": [{k: r[k] for k in ("episode", "t", "name", "difficulty", "outcome")} | {"steps": len(r["steps"])}
                                        for r in DRIVE.recordings.values()]}
            return self._json({"system": list(SYSTEM.hist) if SYSTEM else [], "drive": drive,
                               "timing": DRIVE.timing(), "training": TRAINING.snapshot() if TRAINING else None})
        if path == "/api/logs":
            out = []
            for c in sorted(LOGS.glob("*.csv"), key=lambda c: c.stat().st_mtime, reverse=True):
                try:
                    with c.open(encoding="utf-8", errors="replace") as f:
                        header = f.readline()
                except OSError:
                    continue
                if "generation" in header:
                    out.append({"name": c.name, "mtime": c.stat().st_mtime, "size": c.stat().st_size})
            return self._json(out)
        if path == "/api/log":
            name = Path(query.get("name", "")).name
            c = LOGS / name
            if not name.endswith(".csv") or not c.is_file():
                return self._json({"error": "no such training log"}, 404)
            rows = [r for r in TrainingWatcher._read_rows(None, c) if r.get("generation") is not None]
            return self._json({"name": name, "mtime": c.stat().st_mtime, "rows": rows, "milestones": training_milestones(rows)})
        if path == "/api/timeline":
            return self._json(TIMELINE.snapshot())
        if path == "/api/episode":
            try:
                ep = int(query.get("id", ""))
            except ValueError:
                return self._json({"error": "bad id"}, 400)
            with DRIVE.lock:
                rec = DRIVE.recordings.get(ep)
                rec = dict(rec, steps=list(rec["steps"])) if rec else None
            return self._json(rec) if rec else self._json({"error": "not recorded"}, 404)
        if path == "/api/source":
            info = source_info(query.get("path", ""))
            return self._json(info) if info else self._json({"error": "not a FELIX source file"}, 404)
        if path == "/api/code":
            return self._json(cached_code_map())
        if path == "/events":
            return self._events()
        self._send(404, b"not found", "text/plain")

    def _events(self) -> None:
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        q = BUS.subscribe()
        try:
            self.wfile.write(b"retry: 2000\n\n")
            self.wfile.flush()
            while True:
                try:
                    ev = q.get(timeout=10)
                    self.wfile.write(b"data: " + json.dumps(ev).encode() + b"\n\n")
                except queue.Empty:
                    self.wfile.write(b": keep-alive\n\n")
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            BUS.unsubscribe(q)


def main() -> None:
    ap = argparse.ArgumentParser(description="F.E.L.I.X. Neural Explorer (local, read-only presentation server)")
    ap.add_argument("--port", type=int, default=8765, help="web page port (default 8765)")
    ap.add_argument("--bind", default="127.0.0.1", help="address to serve on (default 127.0.0.1, this Mac only)")
    ap.add_argument("--tap-port", type=int, default=9300, help="drive tap port felix_agent connects to (default 9300)")
    ap.add_argument("--sim-host", default="127.0.0.1", help="simulator the tap forwards to")
    ap.add_argument("--sim-port", type=int, default=9090, help="simulator port the tap forwards to (default 9090)")
    ap.add_argument("--no-tap", action="store_true", help="do not open the drive tap")
    ap.add_argument("--no-training", action="store_true", help="do not watch the training logs")
    ap.add_argument("--open", action="store_true", help="open the page in the default browser")
    ap.add_argument("--no-system", action="store_true", help="do not sample CPU / memory / processes")
    ap.add_argument("--logs", metavar="DIR", help="training log folder to watch (default felix/logs)")
    ap.add_argument("--extra-models", action="append", default=[], metavar="DIR",
                    help="also list the model files in DIR (e.g. a copy of checkpoints); read-only")
    args = ap.parse_args()

    EXTRA_MODEL_DIRS.extend(Path(d).resolve() for d in args.extra_models)
    global TRAINING, SYSTEM, LOGS
    if args.logs:
        LOGS = Path(args.logs).resolve()
    if not args.no_system:
        SYSTEM = SystemMonitor()
        SYSTEM.start()
    if not args.no_training:
        TRAINING = TrainingWatcher()
        TRAINING.start()
    if not args.no_tap:
        threading.Thread(target=tap_server, args=(args.tap_port, (args.sim_host, args.sim_port), args.bind),
                         daemon=True).start()

    httpd = ThreadingHTTPServer((args.bind, args.port), Handler)
    httpd.daemon_threads = True
    url = f"http://{'127.0.0.1' if args.bind == '0.0.0.0' else args.bind}:{args.port}/"
    print(f"[explorer] F.E.L.I.X. Neural Explorer: {url}", flush=True)
    if args.open:
        subprocess.Popen(["open", url])
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
