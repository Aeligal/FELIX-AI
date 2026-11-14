# F.E.L.I.X. Neural Explorer

A fullscreen, animated view of F.E.L.I.X. for demonstrations and for checking the evidence. It has three
views:
- **System:** simulator → link → inputs → network → actions, with training underneath.
- **Network 3D:** the real neural network, rotatable and inspectable.
- **Evidence:** live performance, training results and the inference trace.

Two more parts sit on top:
- **Read-only source inspector:** click a file to read its code.
- **Guided tour:** for a nontechnical audience.

It is a **presentation layer only**:
- **Nothing in training or the AI changes.** It never touches training, the AI, a model file, or a source
  file. The web server answers GET requests only (POST/PUT/DELETE get `501`).
- **It only reads.** It reads `felix/logs/` and `felix/models/`, the source files listed in the code map,
  CPU/memory counters and the process list.
- **Demo drives are optional.** Only if you route a drive through it does it copy the bytes between
  `felix_agent` and the simulator, unchanged.
- **Offline and dependency-free.** Python standard library, one HTML page and four small scripts. **No
  third-party libraries are bundled** (the 3D view is about 500 lines of plain canvas code), no CDN, no
  cloud, no paid service.

## Start it (one command)

From the project folder (`cd FELIX-AI`):

```bash
tools/explorer/start.sh             # opens http://127.0.0.1:8765/
tools/explorer/start.sh --present   # straight into presentation mode (large labels)
```

| Key | Action |
|---|---|
| 1 / 2 / 3 | System / Network 3D / Evidence |
| P | Presentation mode (fullscreen, large labels, fewer controls) |
| T | Guided tour (→ / ← / Space to move, Esc to end, *Auto-play* advances every 14 s) |
| Esc | Close the source inspector |

- **Stopping:** Ctrl+C.
- **Code graph:** `start.sh` rebuilds the Graphify code graph first if sources changed
  (`graphify extract . --code-only`; local, about 20 s).

## What is real and what is not

Every value on screen comes from one of these sources, and each is labelled the same way everywhere:

| Label | Meaning |
|---|---|
| **live** (green) | From FELIX now: the relay (a drive), the training logs, or the system counters |
| **verified** | The page re-ran the model file on the live input and got exactly the action `felix_agent` sent (tolerance 0.002; in tests about 0.000001). Neuron activity is only drawn while this holds |
| **replay** (blue) | A recorded real episode played back, labelled REPLAY. It is re-verified against the recorded actions |
| **DEMO DATA** (amber) | Synthetic inputs made in the browser and run through the real model. It is always labelled with a banner, a status chip and amber tiles. It is never sent to the server and never shown in the Evidence view. A real drive stops it automatically |
| model file / from the code | Weights and structure from `felix/models/*.txt`; source text from disk |
| curated / generated explanation | Plain-English text written for the Explorer from README.md and the source comments |
| grey drift, breathing grey neurons, dust, floor grid | Decoration, no data |

Unavailable data is shown as *unavailable*, never filled in. Charts plot raw values, with no smoothing, and
gaps are not interpolated.

## The views

**System.** The whole pipeline:
- the area titles glow on real events;
- click an area, neuron or file for an explanation; source files open in the inspector.

**Network 3D.** Built from the real layer sizes and weights of any model file or training checkpoint
(`felix/logs/checkpoints_*/`):
- **Camera:** drag to rotate, shift-drag to pan, wheel to zoom, double-click to reset.
- **2D / 3D** morphs between a flat layered diagram and the 3D view.
- **Inspection:** click a neuron (bias, strongest incoming and outgoing weights, activation) or a layer label
  (weight statistics, saturation).
- **Colours:** cyan = positive, magenta = negative. With verified, replay or demo data, brightness shows
  activation, and signals travel along the connections that contributed most (|weight × input|).
- **Compare with** a model of the same shape:
  - per-layer weight distance;
  - the share of weights that changed;
  - both outputs on the current input;
  - *Show difference* colours the lines by weight change.
- **Large models:** they are sampled for display only, and the model is never changed:
  - at most 512 neurons per layer;
  - the 6 000 strongest connections;
  - models above 3 000 000 weights are not sent to the browser.

  A synthetic 64-512-512-8 model (300 000 weights) rendered at about 46 frames/s in a headless test.

**Evidence.** Rolling, timestamped charts. Hover a point for its exact value and time. The view contains:
- **Training run.** Pick any training log (live or past). Three measures, never mixed:
  - training mazes reached per generation;
  - **exam** (never-seen validation mazes, chooses the saved model);
  - **independent test** (only logged).

  It also shows difficulty stages, deltas from the previous value (▲/▼), and milestones: every exam/test
  change, improvement or regression, new bests and stage changes.
- **Model verification:**
  - status;
  - model;
  - last successful verification time;
  - steps verified;
  - largest difference seen.
- **Machine (whole system):**
  - CPU % from the kernel's tick counters;
  - memory used/total from `vm_stat` (active + wired + compressed pages, close to Activity Monitor's *Memory
    Used*);
  - load average.

  Sampled every 5 s, last hour kept.
- **FELIX processes (per process, `ps`):**
  - trainer, simulators, other `felix_agent`, and the Explorer server itself;
  - %CPU per core (100 % = one core, averaged by macOS over recent seconds), and resident memory;
  - a chart compares FELIX's CPU with the Explorer's own overhead.
- **Live drive:**
  - episodes, goals, wall hits, moving-wall hits, timeouts;
  - reward per episode (coloured by outcome);
  - the cumulative success rate (goals ÷ episodes so far).
- **Inference timing (measured at the relay):**
  - decisions per second;
  - agent decision time, from the reply being forwarded to the next action arriving (median / 95th
    percentile);
  - simulator step time.
- **Recorded episodes:** the relay keeps the last 25 episodes step by step. *Replay* plays one back in the
  System and Network views.
- **Inference trace:** the last steps, each showing observation → network output (if verified) → action
  sent → result.

**Source inspector (read-only).** Opens from file dots, explanation links and references. It shows:
- the real file with line numbers and syntax highlighting;
- symbols (click one to jump there);
- references out and *referenced by*, with file names and line numbers, from Graphify's graph for C++ and
  from `preload(...)` / `Alias.func()` for GDScript (Graphify does not parse GDScript);
- back/forward navigation.

Only files in the code map are served, so there is no path access and no model or log files. There are no
editing controls. The panel separates three kinds of text:
- **source code;**
- **generated explanation;**
- **live runtime** (e.g. "runs on every step of the current drive").

**Status bar** (bottom, always visible):
- **Simulator:** connected via the relay / unreachable / number of training simulators.
- **Relay:** listening / live / port busy.
- **Training:** live with generation number, or offline.
- **Model verification:** with the time.
- **Mode:** live / DEMO / REPLAY / idle.
- **Data age:** for drive, training log and system.

The Explorer never probes the simulator itself, because the simulator accepts only one client.

**Timeline** (right panel). Important events with timestamps, a short explanation, and their source (relay,
training log, this browser, DEMO, replay):
- episode results;
- generations;
- exam/test changes;
- stage promotions;
- model file updates;
- verification;
- connections and errors.

## Live telemetry

### Training (automatic)

If `felix_agent --mode train` is running, the Explorer finds it (`ps`) and follows its `--log` CSV and the
simulators' `sim_*.log` status lines. Nothing is sent to the trainer. The watcher polls every 2 s, and the
system monitor samples every 5 s. The Explorer's own CPU is shown in the Evidence view.

### A demo drive (through the relay)

The relay listens on port **9300** and forwards everything, unchanged, to the simulator on **9090**. The
self-test proves the forwarding is byte-exact, including for malformed data. Telemetry is parsed after
forwarding (replies) or with a microsecond parse before forwarding (requests, so each reply finds its
request), and never blocks the drive.

```bash
# 1. the simulator, AI mode, real speed (window)
godot --path felix_sim -- --ai --realtime
# 2. the Explorer
tools/explorer/start.sh
# 3. the AI, pointed at the relay instead of the simulator
cd felix && ./build/felix_agent --mode play --port 9300 --model models/felix_general.txt --difficulty 3 --episodes 50
#    moving walls: ./build/felix_agent --mode play --port 9300 --model models/felix_moving.txt --moving --difficulty 2 --episodes 50
```

- **Without the relay:** the drive works exactly the same with `--port 9090`, with the Explorer simply not
  seeing it.
- **Other ports:** `tools/explorer/start.sh --tap-port 9301 --sim-port 9191`.
- **During a training run:** do not start extra heavy Godot jobs. One real-time window is
  light.

### When nothing is running

- **What you see:** the System view shows the real structure and weights with grey idle motion and "No live
  telemetry". The Evidence view shows the last training logs and *unavailable* for everything live.
- **For a presentation without the simulator:** use **Demo data** (labelled DEMO), or **replay** a recorded
  episode. Recordings exist only while the Explorer server keeps running.

## Tests

```bash
python3 tools/explorer/selftest.py                                   # server: 43 checks, no Godot needed
node tools/explorer/uitest.mjs http://127.0.0.1:8765/ /tmp/shots     # browser: needs Node 22+ and Chrome
```

**`selftest.py`** runs the real `felix_agent` through the relay against a fake simulator. It uses temporary
folders and never touches `felix/logs`. It checks:
- the drive, events, recordings (every step), the forward pass, the timeline, timing and the system monitor;
- the source allowlist (path traversal, model files and the Explorer's own files are refused);
- that POST/PUT/DELETE are rejected;
- broken, oversized and foreign model files;
- malformed and empty training CSVs;
- byte-exact relay forwarding of malformed traffic.

**`uitest.mjs`** opens the page in headless Chrome, walks through every view, fails on any JavaScript error
and saves screenshots. Scenarios:

| Scenario | What it checks |
|---|---|
| `offline` (default, includes demo mode) | the idle and demo states |
| `live` | needs a drive through the relay |
| `bignet` | needs a model above 50 000 weights, via `server.py --extra-models DIR` |

## Files

| File | What it is |
|---|---|
| `server.py` | Web server, training watcher, system monitor, relay, recordings, timeline, read-only source endpoint (standard library only) |
| `index.html` | Page shell and the System view (canvas) |
| `js/net3d.js` | Network 3D view (own perspective renderer) |
| `js/source.js` | Read-only source inspector |
| `js/evidence.js` | Evidence view and charts |
| `js/modes.js` | Demo data, replay, guided tour |
| `start.sh` | One-command start |
| `selftest.py`, `uitest.mjs` | Tests |

As the code grows:
- **New source files:** they appear automatically (placed by `AREA_RULES` in `server.py`).
- **New models and checkpoints:** they are listed automatically.
- **New observation inputs:** they need labels in `INPUT_LABELS` (`index.html`).

## Ideas not done yet

- **Robot position on the maze:** the protocol only carries what the AI senses, not where the robot is.
  Showing it would need an optional extra field in the simulator's step reply.
- **Per-episode events during training:** the trainer logs per generation only. Per-episode events would need
  an opt-in, rate-limited log line in the trainer.
- **Recordings across restarts:** recordings are kept in memory and lost when the Explorer stops. Saving them
  to disk would be a small addition.
