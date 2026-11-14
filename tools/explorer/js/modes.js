// F.E.L.I.X. Neural Explorer - demo data, episode replay, guided tour.
// Demo data is generated HERE in the browser, labelled DEMO everywhere, never sent to the server
// and never recorded as evidence. A real live drive always takes priority over demo and replay.
"use strict";

// ----------------------------------------------------------------------------- demo data
const DEMO = { timer: null, step: 0, episode: 0, obs: null, act: [0, 0] };

function startDemo() {
  if (S.driveLive) { feed("Demo data not started: a real drive is live.", "sys"); return; }
  if (!S.model) return;
  stopReplay(true);
  S.mode = "demo"; DEMO.step = 0; DEMO.episode = 1; DEMO.act = [0, 0];
  feed("DEMO DATA ON: synthetic sensor values, run through the real model. Nothing here is the simulator.", "demo");
  modeChanged();
  DEMO.timer = setInterval(demoTick, 50);   // 20 decisions per second, like the real control rate
}
function stopDemo(silent) {
  if (!DEMO.timer) return;
  clearInterval(DEMO.timer); DEMO.timer = null;
  if (S.mode === "demo") S.mode = null;
  S.obs = null; S.act = null; S.hidden = null;
  if (!silent) feed("Demo data off.", "demo");
  modeChanged();
}
function demoTick() {
  if (S.driveLive) { stopDemo(true); feed("Demo data stopped automatically: a real drive started.", "sys"); return; }
  const n = S.model.sizes[0], t = DEMO.step / 20;
  // smooth synthetic corridor: rays breathe, the waypoint swings left and right, the route shrinks
  const rays = [...Array(7)].map((_, k) => Math.max(0.06, Math.min(1, 0.5 + 0.32 * Math.sin(t * 0.9 + k * 0.8) + 0.14 * Math.sin(t * 2.3 + k * 1.7))));
  const bearing = 0.9 * Math.sin(t * 0.35);
  const prev = DEMO.obs;
  const obs = [...rays, Math.sin(bearing), Math.cos(bearing), Math.max(0, 1 - DEMO.step / 400), Math.max(-0.5, Math.min(1, DEMO.act[0]))];
  if (n >= 18) for (let k = 0; k < 7; k++) obs.push(prev ? Math.max(-1, Math.min(1, (rays[k] - prev[k]) * 20)) : 0);
  while (obs.length < n) obs.push(0);
  obs.length = n;
  const out = forward(S.model, obs).at(-1).map(v => Math.max(-1, Math.min(1, v)));
  DEMO.obs = obs; DEMO.act = out; DEMO.step++;
  handleStep({ episode: DEMO.episode, step: DEMO.step, obs, action: out, reward: null, return: null, progress: DEMO.step / 400 }, "demo");
  if (DEMO.step >= 400) { DEMO.step = 0; DEMO.episode++; }
}

// ----------------------------------------------------------------------------- replay of recorded real episodes
const REPLAY = { timer: null, steps: [], k: 0, info: null, verified: null };

async function startReplay(id) {
  if (S.driveLive) { feed("Replay not started: a real drive is live.", "sys"); return; }
  const r = await fetch("/api/episode?id=" + id);
  const rec = await r.json();
  if (!r.ok || !rec.steps || !rec.steps.length) { feed(`Episode ${id} has no recorded steps.`, "sys"); return; }
  stopDemo(true); stopReplay(true);
  REPLAY.steps = rec.steps; REPLAY.k = 0; REPLAY.info = rec; REPLAY.verified = null;
  S.mode = "replay"; S.replayVerified = false;
  // which model produced these recorded actions? same check as live verification
  const [_, obs0, act0] = rec.steps.find(s => s[1] && s[2]) || [];
  if (obs0) {
    const cands = [S.model, ...S.models.filter(m => m.sizes[0] === obs0.length)].filter(Boolean);
    for (const c of cands) {
      const m = c.params ? c : await fetch("/api/model?id=" + encodeURIComponent(c.id)).then(r => r.json());
      if (m.params && m.sizes[0] === obs0.length && matches(forward(m, obs0), act0)) {
        if (!S.model || m.id !== S.model.id) setModel(m, false);
        S.replayVerified = true; REPLAY.verified = m.name; break;
      }
    }
  }
  feed(`REPLAY of recorded episode ${id} (${rec.steps.length} steps, recorded ${new Date(rec.t * 1000).toLocaleTimeString()})` +
       (REPLAY.verified ? ` · actions reproduced by ${REPLAY.verified}` : " · no model reproduces these actions, network activity hidden"), "replay");
  modeChanged();
  setView("system");
  let ret = 0;
  REPLAY.timer = setInterval(() => {
    if (S.driveLive) { stopReplay(true); feed("Replay stopped: a real drive started.", "sys"); return; }
    const s = REPLAY.steps[REPLAY.k++];
    if (!s) { stopReplay(); return; }
    ret += s[3] || 0;
    handleStep({ episode: id, step: REPLAY.k, obs: s[1], action: s[2], reward: s[3], return: ret, progress: s[5], event: s[4] }, "replay");
    if (REPLAY.k >= REPLAY.steps.length && rec.outcome) onEpisodeEnd({ episode: id, outcome: rec.outcome, steps: REPLAY.k, return: ret, progress: s[5] }, "replay");
  }, 50);
}
function stopReplay(silent) {
  if (!REPLAY.timer) return;
  clearInterval(REPLAY.timer); REPLAY.timer = null;
  if (S.mode === "replay") S.mode = null;
  S.obs = null; S.act = null; S.hidden = null; S.replayVerified = false;
  if (!silent) feed("Replay finished.", "replay");
  modeChanged();
}

// ----------------------------------------------------------------------------- guided tour (curated text)
const TOUR = [
  { view: "system", focus: null, title: "Meet F.E.L.I.X.",
    text: "An AI that learns to drive a robot through mazes it has never seen. On this screen, numbers and bright motion come from FELIX itself; anything synthetic is labelled DEMO, and grey drift is decoration." },
  { view: "system", focus: "world", title: "1 · The world",
    text: "A maze simulator. Twenty times a second it measures seven distances around the robot and the direction to the next waypoint. It never decides how to drive." },
  { view: "system", focus: "link", title: "2 · The link",
    text: "The simulator and the AI are separate programs talking over a network connection, one short message per step. The same link lets a Raspberry Pi drive." },
  { view: "system", focus: "perception", title: "3 · What FELIX sees",
    text: "Just a handful of numbers: distances, a direction, how far is left, its own speed. No camera image and no map." },
  { view: "net", focus: null, title: "4 · The brain",
    text: "A small neural network, drawn from the real model file: every dot a neuron, every line a learned weight. Drag to rotate it. When FELIX drives, you see the signal flow through it." },
  { view: "system", focus: "actions", title: "5 · What FELIX does",
    text: "Two numbers: how fast to drive and how hard to turn. They go back to the simulator, the robot moves, and the loop repeats." },
  { view: "system", focus: "learning", title: "6 · How it learned",
    text: "By trial and error: many slightly different copies of the network drive brand-new mazes, the best one is kept, and the process repeats over thousands of mazes." },
  { view: "evidence", focus: null, title: "7 · The evidence",
    text: "Results are measured on mazes FELIX never trained on: an exam that chooses which version to keep, and a separate independent test that is only recorded. Drops are shown, not hidden." },
  { view: "system", focus: null, title: "8 · What is real here",
    text: "Green ‘live’ = coming from FELIX now. ‘Verified’ = we re-ran the model and it reproduced FELIX's actions exactly. Amber ‘DEMO’ = synthetic inputs. Grey drift = decoration." },
];
const TOURS = { k: 0, on: false, auto: null };

function startTour() { TOURS.on = true; TOURS.k = 0; document.getElementById("tour").classList.add("on"); showTourStep(); }
function stopTour() {
  TOURS.on = false; clearInterval(TOURS.auto); TOURS.auto = null;
  document.getElementById("tour").classList.remove("on");
  document.getElementById("spot").style.display = "none";
  S.tourFocus = null;
}
function showTourStep() {
  const st = TOUR[TOURS.k];
  setView(st.view);
  S.tourFocus = st.focus;
  document.getElementById("tour-title").textContent = st.title;
  document.getElementById("tour-text").textContent = st.text;
  document.getElementById("tour-count").textContent = `${TOURS.k + 1} / ${TOUR.length}`;
  document.getElementById("tour-auto").classList.toggle("on", !!TOURS.auto);
  placeSpot();
  if (st.view === "net") { NET.autoRotate = true; NET.lastInteract = 0; }
}
function placeSpot() {
  const spot = document.getElementById("spot");
  const r = S.tourFocus && S.view === "system" ? areaRect(S.tourFocus) : null;
  if (!r) { spot.style.display = "none"; return; }
  Object.assign(spot.style, { display: "block", left: r.x + "px", top: r.y + "px", width: r.w + "px", height: r.h + "px" });
}
function tourMove(d) { TOURS.k = Math.max(0, Math.min(TOUR.length - 1, TOURS.k + d)); showTourStep(); }
document.getElementById("tour-next").onclick = () => TOURS.k === TOUR.length - 1 ? stopTour() : tourMove(1);
document.getElementById("tour-prev").onclick = () => tourMove(-1);
document.getElementById("tour-close").onclick = stopTour;
document.getElementById("tour-auto").onclick = () => {
  if (TOURS.auto) { clearInterval(TOURS.auto); TOURS.auto = null; }
  else TOURS.auto = setInterval(() => { TOURS.k = (TOURS.k + 1) % TOUR.length; showTourStep(); }, 14000);
  document.getElementById("tour-auto").classList.toggle("on", !!TOURS.auto);
};
document.getElementById("btn-tour").onclick = () => TOURS.on ? stopTour() : startTour();
document.getElementById("btn-demo").onclick = () => DEMO.timer ? stopDemo() : startDemo();
document.getElementById("mode-badge").onclick = () => { stopDemo(); stopReplay(); };
document.addEventListener("keydown", e => {
  if (!TOURS.on) return;
  if (e.key === "ArrowRight" || e.key === " ") { e.preventDefault(); TOURS.k === TOUR.length - 1 ? stopTour() : tourMove(1); }
  if (e.key === "ArrowLeft") tourMove(-1);
  if (e.key === "Escape") stopTour();
});
window.addEventListener("resize", placeSpot);
