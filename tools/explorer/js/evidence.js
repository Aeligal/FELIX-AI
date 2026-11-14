// F.E.L.I.X. Neural Explorer - Evidence view: live performance and training evidence.
// Every number here comes from the server (/api/*, /events). Missing data is shown as unavailable.
// Charts plot raw values (no smoothing); a failure stays visible as a dip.
"use strict";

const EV = {
  system: [], systemLatest: null, drive: { episodes: [], trace: [], recordings: [] }, timing: null,
  logs: [], logName: null, logData: null, dirty: true, lastDraw: 0,
  verify: { status: "not checked", model: null, lastAt: null, steps: 0, maxDiff: 0 },
};

const fmtTime = t => t ? new Date(t * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" }) : "—";
const fmtHM = t => new Date(t * 1000).toLocaleTimeString([], EV.system.length && EV.system.at(-1).t - EV.system[0].t < 600 ? { hour: "2-digit", minute: "2-digit", second: "2-digit" } : { hour: "2-digit", minute: "2-digit" });
const GB = b => b == null ? "—" : (b / 1024 ** 3).toFixed(1) + " GB";
const MB = b => b == null ? "—" : (b / 1024 ** 2).toFixed(0) + " MB";
const pct = (v, d = 1) => v == null ? "—" : (v * 100).toFixed(d) + " %";
const na = (why) => `<div class="na">Unavailable · ${esc(why)}</div>`;

// ----------------------------------------------------------------------------- generic chart
// series: [{name, color, points:[[x,y],...], style:'line'|'dots'|'bars', colors?:[]}]
function drawChart(cv, series, o = {}) {
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const r = cv.getBoundingClientRect();
  if (!r.width) return;
  cv.width = r.width * dpr; cv.height = r.height * dpr;
  const g = cv.getContext("2d"); g.setTransform(dpr, 0, 0, dpr, 0, 0);
  const W = r.width, H = r.height, pl = 44, pr = 10, pt = 10, pb = 22;
  g.clearRect(0, 0, W, H);
  const pts = series.flatMap(s => s.points.filter(p => p[1] != null));
  if (!pts.length) {
    g.fillStyle = "#4b5873"; g.font = `12px ${getVar("--sans")}`; g.textAlign = "center";
    g.fillText(o.empty || "no data yet", W / 2, H / 2); g.textAlign = "left"; cv._chart = null; return;
  }
  let x0 = o.xMin ?? Math.min(...pts.map(p => p[0])), x1 = o.xMax ?? Math.max(...pts.map(p => p[0]));
  if (x1 === x0) { x0 -= 1; x1 += 1; }
  let y0 = o.yMin ?? Math.min(...pts.map(p => p[1])), y1 = o.yMax ?? Math.max(...pts.map(p => p[1]));
  if (y1 === y0) { y0 -= 1; y1 += 1; }
  const X = x => pl + (x - x0) / (x1 - x0) * (W - pl - pr), Y = y => pt + (1 - (y - y0) / (y1 - y0)) * (H - pt - pb);
  // grid + y labels
  g.strokeStyle = "rgba(120,170,255,0.08)"; g.fillStyle = "#4b5873"; g.font = `9.5px ${getVar("--mono")}`;
  for (let k = 0; k <= 4; k++) {
    const v = y0 + (y1 - y0) * k / 4, y = Y(v);
    g.beginPath(); g.moveTo(pl, y); g.lineTo(W - pr, y); g.stroke();
    g.fillText((o.yFmt || (v => v.toFixed(1)))(v), 2, y + 3);
  }
  // x labels
  for (let k = 0; k <= 4; k++) {
    const v = x0 + (x1 - x0) * k / 4;
    g.textAlign = k === 0 ? "left" : k === 4 ? "right" : "center";
    g.fillText((o.xFmt || (v => v.toFixed(0)))(v), X(v), H - 6);
  }
  g.textAlign = "left";
  // bands (e.g. difficulty stages)
  (o.bands || []).forEach(b => { g.fillStyle = b.color; g.fillRect(X(b.from), pt, X(b.to) - X(b.from), H - pt - pb); });
  for (const s of series) {
    const P = s.points.filter(p => p[1] != null);
    g.strokeStyle = s.color; g.fillStyle = s.color; g.lineWidth = s.width || 1.6;
    if (s.style === "bars") {
      const bw = Math.max(2, Math.min(14, (W - pl - pr) / Math.max(1, P.length) * 0.7));
      P.forEach((p, k) => { g.fillStyle = (s.colors && s.colors[k]) || s.color; const y = Y(Math.max(y0, Math.min(y1, p[1]))), yb = Y(Math.max(y0, 0)); g.fillRect(X(p[0]) - bw / 2, Math.min(y, yb), bw, Math.abs(yb - y) || 1); });
      continue;
    }
    if (s.style !== "dots") {
      g.beginPath();
      let pen = false;
      for (const p of s.points) {   // null = gap, never interpolated
        if (p[1] == null) { pen = false; continue; }
        pen ? g.lineTo(X(p[0]), Y(p[1])) : g.moveTo(X(p[0]), Y(p[1])); pen = true;
      }
      g.stroke();
    }
    if (s.style === "dots" || s.markers) P.forEach(p => { g.beginPath(); g.arc(X(p[0]), Y(p[1]), s.r || 3, 0, 7); g.fill(); });
  }
  cv._chart = { series, X, Y, x0, x1, o, pl, pr, W };
}

// hover tooltip for any chart: exact value + time / generation
document.addEventListener("mousemove", e => {
  const tip = document.getElementById("tip");
  const cv = e.target.closest && e.target.closest("canvas.chart");
  if (!cv || !cv._chart) { tip.style.display = "none"; return; }
  const c = cv._chart, r = cv.getBoundingClientRect(), x = e.clientX - r.left;
  let best = null;
  for (const s of c.series) for (const p of s.points) {
    if (p[1] == null) continue;
    const d = Math.abs(c.X(p[0]) - x);
    if (!best || d < best.d) best = { d, s, p };
  }
  if (!best || best.d > 24) { tip.style.display = "none"; return; }
  tip.innerHTML = `<b style="color:${best.s.color}">${esc(best.s.name)}</b> ${esc((c.o.yFmt || (v => v.toFixed(2)))(best.p[1]))}<br><span>${esc((c.o.xTip || c.o.xFmt || (v => v))(best.p[0]))}${best.p[2] ? " · " + esc(best.p[2]) : ""}</span>`;
  tip.style.display = "block"; tip.style.left = (e.clientX + 14) + "px"; tip.style.top = (e.clientY + 12) + "px";
});

// ----------------------------------------------------------------------------- rendering
function evRender() {
  if (S.view !== "evidence") return;
  const now = performance.now();
  if (now - EV.lastDraw < 400) { if (!EV.timer) EV.timer = setTimeout(() => { EV.timer = null; evRender(); }, 450); return; }
  EV.lastDraw = now;
  renderTraining(); renderSystem(); renderDrive(); renderTiming(); renderTrace(); renderVerify();
}

function trainingRows() { return (EV.logData && EV.logData.rows) || []; }

function renderTraining() {
  const tr = S.training || {};
  const live = EV.logName && tr.log && tr.log.endsWith(EV.logName);
  const rows = trainingRows();
  const sel = document.getElementById("ev-log");
  sel.innerHTML = EV.logs.map(l => `<option value="${esc(l.name)}">${esc(l.name)}${tr.log && tr.log.endsWith(l.name) && tr.live ? " · LIVE" : ""} · ${new Date(l.mtime * 1000).toLocaleString([], { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" })}</option>`).join("");
  if (EV.logName) sel.value = EV.logName;
  const last = rows[rows.length - 1] || {};
  const exams = rows.filter(r => r.exam_success != null), tests = rows.filter(r => r.test_success != null);
  const delta = (arr, k) => arr.length > 1 ? arr[arr.length - 1][k] - arr[arr.length - 2][k] : null;
  const dExam = delta(exams, "exam_success"), dTest = delta(tests, "test_success");
  const arrow = d => d == null ? "" : d > 1e-9 ? `<span class="up">▲ ${(d * 100).toFixed(1)}</span>` : d < -1e-9 ? `<span class="down">▼ ${(-d * 100).toFixed(1)}</span>` : `<span class="flat">= 0.0</span>`;
  document.getElementById("ev-train-stats").innerHTML = rows.length ? `
    <div class="kv"><span>Status</span><b>${live && tr.live ? '<i class="dot-live"></i>training live' : "finished / not running"}</b></div>
    <div class="kv"><span>Generation</span><b>${last.generation ?? "—"}</b></div>
    <div class="kv"><span>Difficulty stage</span><b>${last.difficulty ?? "—"}</b></div>
    <div class="kv"><span>Training mazes reached (last gen)</span><b>${pct(last.train_success, 0)}</b></div>
    <div class="kv"><span>Exam (validation, latest)</span><b>${pct(exams.at(-1)?.exam_success)}${exams.length ? ` · gen ${exams.at(-1).generation}` : ""} ${arrow(dExam)}</b></div>
    <div class="kv"><span>Independent test (latest)</span><b>${pct(tests.at(-1)?.test_success)}${tests.length ? ` · gen ${tests.at(-1).generation}` : ""} ${arrow(dTest)}</b></div>
    <div class="kv"><span>Simulator steps so far</span><b>${last.env_steps != null ? last.env_steps.toLocaleString() : "—"}</b></div>
    <div class="kv"><span>Training time</span><b>${last.seconds != null ? (last.seconds / 60).toFixed(1) + " min" : "—"}</b></div>`
    : na(live ? "this run has not finished a generation yet" : "no generation rows in this log");
  const xFmt = v => "gen " + Math.round(v);
  const bands = [];
  rows.forEach((r, k) => { if (r.difficulty != null && (k === 0 || r.difficulty !== rows[k - 1].difficulty)) bands.push({ from: r.generation, to: r.generation, d: r.difficulty }); if (bands.length) bands[bands.length - 1].to = r.generation; });
  const bandCols = ["rgba(120,170,255,0.03)", "rgba(120,170,255,0.07)"];
  drawChart(document.getElementById("ev-train-chart"), [
    { name: "Training mazes reached", color: "#9b8cff", points: rows.map(r => [r.generation, r.train_success]), markers: true, r: 2 },
    { name: "Exam (never-seen validation mazes)", color: "#3dffa8", points: exams.map(r => [r.generation, r.exam_success]), markers: true, r: 4 },
    { name: "Independent test (only logged)", color: "#ffbe3d", points: tests.map(r => [r.generation, r.test_success]), markers: true, r: 4 },
  ], { yMin: 0, yMax: 1, yFmt: v => (v * 100).toFixed(0) + "%", xFmt, xTip: xFmt, empty: "no generations in this log yet",
       bands: bands.map((b, k) => ({ from: b.from - 0.5, to: b.to + 0.5, color: bandCols[k % 2] })) });
  const ms = (EV.logData && EV.logData.milestones) || [];
  document.getElementById("ev-milestones").innerHTML = ms.length ? ms.slice().reverse().map(m =>
    `<div class="ms ${m.level}"><span class="g">gen ${m.generation}</span><b>${esc(m.title)}</b><span class="d">${esc(m.detail)}</span></div>`).join("") : na("no exam or test results in this log yet");
}

function renderSystem() {
  const s = EV.systemLatest;
  const box = document.getElementById("ev-sys-stats");
  if (!s || !s.available) { box.innerHTML = na(s && s.error ? s.error : "first sample arrives within 5 s"); }
  else {
    const mem = s.memory;
    box.innerHTML = `
      <div class="kv"><span>CPU, whole machine (${s.ncpu} cores)</span><b>${s.cpu != null ? s.cpu.toFixed(0) + " %" : "—"}</b></div>
      <div class="kv"><span>Memory used, whole machine</span><b>${mem ? GB(mem.used) + " of " + GB(mem.total) : "unavailable"}</b></div>
      <div class="kv"><span>Load average (1 / 5 / 15 min)</span><b>${s.load ? s.load.map(v => v.toFixed(1)).join(" / ") : "—"}</b></div>
      <div class="note">${esc(s.notes.cpu)}. Memory: ${esc(s.notes.memory)}. Sampled every 5 s at ${fmtTime(s.t)}.</div>`;
  }
  const pts = EV.system;
  drawChart(document.getElementById("ev-cpu-chart"), [
    { name: "CPU whole machine", color: "#38e1ff", points: pts.map(p => [p.t, p.cpu]) },
  ], { yMin: 0, yMax: 100, yFmt: v => v.toFixed(0) + "%", xFmt: fmtHM, xTip: fmtTime, empty: "collecting…" });
  const tot = pts.find(p => p.mem_total)?.mem_total;
  drawChart(document.getElementById("ev-mem-chart"), [
    { name: "Memory used", color: "#9b8cff", points: pts.map(p => [p.t, p.mem_used != null ? p.mem_used / 1024 ** 3 : null]) },
  ], { yMin: 0, yMax: tot ? tot / 1024 ** 3 : undefined, yFmt: v => v.toFixed(0) + " GB", xFmt: fmtHM, xTip: fmtTime, empty: "collecting…" });
  // FELIX processes
  const pbox = document.getElementById("ev-proc");
  if (!s || !s.available || !s.processes.available) { pbox.innerHTML = na("process list (ps) not available"); }
  else {
    const sm = s.processes.summary;
    const row = (k, label) => `<tr><td>${label}</td><td>${sm[k].count}</td><td>${sm[k].count ? sm[k].cpu.toFixed(0) + " %" : "—"}</td><td>${sm[k].count ? MB(sm[k].rss) : "—"}</td></tr>`;
    pbox.innerHTML = `<table class="tbl"><tr><th>FELIX process</th><th>count</th><th>CPU (100 % = 1 core)</th><th>memory (RSS)</th></tr>
      ${row("trainer", "Trainer (felix_agent --mode train)")}${row("simulator", "Simulators (Godot, AI mode)")}${row("agent", "Other felix_agent (play / exam / imitate)")}${row("explorer", "This Explorer server")}</table>
      <div class="note">${esc(s.notes.processes)}. The Explorer's own share shows its overhead.</div>`;
  }
  drawChart(document.getElementById("ev-felix-chart"), [
    { name: "FELIX processes CPU", color: "#3dffa8", points: pts.map(p => [p.t, p.felix_cpu]) },
    { name: "Explorer server CPU", color: "#ff4fd8", points: pts.map(p => [p.t, p.explorer_cpu]) },
  ], { yMin: 0, yFmt: v => v.toFixed(0) + "%", xFmt: fmtHM, xTip: fmtTime, empty: "collecting…" });
}

function renderDrive() {
  const eps = EV.drive.episodes;
  const counts = {};
  eps.forEach(e => counts[e.outcome] = (counts[e.outcome] || 0) + 1);
  const box = document.getElementById("ev-drive-stats");
  if (!eps.length) box.innerHTML = na("no episode has finished through the relay since the Explorer started");
  else {
    const goals = counts.goal || 0;
    box.innerHTML = `
      <div class="kv"><span>Episodes finished</span><b>${eps.length}</b></div>
      <div class="kv"><span>Goals</span><b class="good">${goals}</b></div>
      <div class="kv"><span>Wall hits</span><b class="bad">${counts.wall_hit || 0}</b></div>
      <div class="kv"><span>Moving-wall hits</span><b class="bad">${counts.moving_wall || 0}</b></div>
      <div class="kv"><span>Timeouts / stopped</span><b>${(counts.timeout || 0) + (counts.truncated || 0)}</b></div>
      <div class="kv"><span>Success rate (goals ÷ episodes)</span><b>${pct(goals / eps.length, 0)}</b></div>
      <div class="note">Only real episodes driven through the relay. Demo data is never recorded here.</div>`;
  }
  const col = o => o === "goal" ? "#3dffa8" : o === "timeout" ? "#ffbe3d" : "#ff5a6a";
  drawChart(document.getElementById("ev-drive-chart"), [
    { name: "Episode reward", color: "#38e1ff", style: "bars", points: eps.map(e => [e.episode, e.return, e.outcome]), colors: eps.map(e => col(e.outcome)) },
  ], { xFmt: v => "ep " + Math.round(v), yFmt: v => v.toFixed(2), empty: "no episodes yet" });
  drawChart(document.getElementById("ev-rate-chart"), [
    { name: "Success rate so far (cumulative)", color: "#3dffa8", points: eps.map(e => [e.episode, e.success_rate, fmtTime(e.t)]), markers: true, r: 2 },
  ], { yMin: 0, yMax: 1, yFmt: v => (v * 100).toFixed(0) + "%", xFmt: v => "ep " + Math.round(v), empty: "no episodes yet" });
  const rec = EV.drive.recordings.slice().reverse();
  document.getElementById("ev-recordings").innerHTML = rec.length ? rec.map(r =>
    `<div class="recrow"><span>Episode ${r.episode}</span><span>${esc(r.name || "")}</span><span class="${r.outcome === "goal" ? "good" : r.outcome ? "bad" : ""}">${esc(r.outcome || "in progress")}</span><span>${r.steps} steps · ${fmtTime(r.t)}</span><button class="mini" data-replay="${r.episode}" ${r.steps ? "" : "disabled"}>Replay</button></div>`).join("")
    : na("recordings appear when episodes are driven through the relay");
}

function renderTiming() {
  const t = EV.timing;
  const box = document.getElementById("ev-timing");
  if (!t || !t.samples) box.innerHTML = na("needs a drive through the relay (measured at the relay)");
  else box.innerHTML = `
    <div class="kv"><span>Decisions per second (last 5 s)</span><b>${t.steps_per_s.toFixed(1)}</b></div>
    <div class="kv"><span>Agent decision time, median / 95th pct</span><b>${t.agent_ms_median.toFixed(2)} / ${t.agent_ms_p95.toFixed(2)} ms</b></div>
    <div class="kv"><span>Simulator step time, median / 95th pct</span><b>${t.sim_ms_median != null ? t.sim_ms_median.toFixed(2) + " / " + t.sim_ms_p95.toFixed(2) + " ms" : "—"}</b></div>
    <div class="note">Measured at the relay: decision time = from the simulator's reply being forwarded to felix_agent until its next action arrives (network forward pass + local TCP). With --realtime the simulator paces steps at 20 per second.</div>`;
  drawChart(document.getElementById("ev-timing-chart"), [
    { name: "Decisions / s", color: "#38e1ff", points: EV.system.map(p => [p.t, p.steps_per_s || null]) },
  ], { yMin: 0, yFmt: v => v.toFixed(0), xFmt: fmtHM, xTip: fmtTime, empty: "no drive yet" });
}

function renderTrace() {
  const tr = EV.drive.trace.slice(-10).reverse();
  const box = document.getElementById("ev-trace");
  if (!tr.length) { box.innerHTML = na("no live steps yet: observation → network → action → result appears here during a drive"); return; }
  const model = S.model;
  box.innerHTML = `<table class="tbl trace"><tr><th>time</th><th>ep · step</th><th>observation (excerpt)</th><th>network output</th><th>action sent</th><th>result</th></tr>` +
    tr.map(s => {
      const o = s.obs || [];
      const minRay = o.length >= 7 ? Math.min(...o.slice(0, 7)) : null;
      const bearing = o.length >= 9 ? Math.atan2(o[7], o[8]) * 180 / Math.PI : null;
      let net = "not verified";
      if (model && o.length === model.sizes[0] && EV.verify.model === model.id && EV.verify.status === "verified") {
        const out = forward(model, o).at(-1);
        const ok = matches([out], s.action);
        net = `${out.map(v => v.toFixed(2)).join(" / ")} ${ok ? "✓" : "✗"}`;
      }
      return `<tr><td>${fmtTime(s.t)}</td><td>${s.episode} · ${s.step}</td>
        <td>${minRay != null ? `nearest wall ${minRay.toFixed(2)} · waypoint ${bearing >= 0 ? "+" : ""}${bearing.toFixed(0)}°` : "—"}</td>
        <td>${net}</td><td>${s.action ? s.action.map(v => v.toFixed(2)).join(" / ") : "—"}</td>
        <td class="${s.event === "goal" ? "good" : s.event === "wall_hit" ? "bad" : ""}">reward ${(s.reward ?? 0).toFixed(3)}${s.event && s.event !== "none" ? " · " + esc(s.event) : ""}</td></tr>`;
    }).join("") + `</table><div class="note">Sampled at most 30 steps per second (every step is still counted and recorded for replay).</div>`;
}

function renderVerify() {
  const v = EV.verify;
  document.getElementById("ev-verify").innerHTML = `
    <div class="kv"><span>Status</span><b class="${v.status === "verified" ? "good" : v.status === "mismatch" ? "bad" : ""}">${esc(v.status)}</b></div>
    <div class="kv"><span>Model</span><b>${esc(v.model || "—")}</b></div>
    <div class="kv"><span>Last successful verification</span><b>${v.lastAt ? new Date(v.lastAt).toLocaleTimeString() : "never (this session)"}</b></div>
    <div class="kv"><span>Live steps verified</span><b>${v.steps}</b></div>
    <div class="kv"><span>Largest difference seen</span><b>${v.steps ? v.maxDiff.toExponential(1) : "—"}</b></div>
    <div class="note">The page runs the model file on each live observation and compares its output with the action felix_agent really sent (tolerance 0.002). Neuron activity is only drawn while this holds.</div>`;
}

// ----------------------------------------------------------------------------- data
async function evLoadLog(name) {
  EV.logName = name;
  const r = await fetch("/api/log?name=" + encodeURIComponent(name));
  EV.logData = r.ok ? await r.json() : null;
  evRender();
}
async function evInit() {
  const [hist, logs] = await Promise.all([fetch("/api/history").then(r => r.json()), fetch("/api/logs").then(r => r.json())]);
  EV.system = hist.system || []; EV.drive = hist.drive; EV.timing = hist.timing;
  EV.logs = logs;
  const liveLog = S.training && S.training.log ? S.training.log.split("/").pop() : null;
  const withRows = logs.find(l => l.name === liveLog) || logs[0];
  if (withRows) await evLoadLog(withRows.name);
  EV.systemLatest = await fetch("/api/system").then(r => r.json());
  evRender();
}
document.getElementById("ev-log").onchange = e => evLoadLog(e.target.value);
document.addEventListener("click", e => {
  const b = e.target.closest("[data-replay]");
  if (b) startReplay(+b.dataset.replay);
});

window.addEventListener("felix:event", e => {
  const ev = e.detail, d = ev.data;
  if (ev.kind === "system") { EV.systemLatest = d; EV.system.push(d.point); if (EV.system.length > 720) EV.system.shift(); EV.timing = d.timing; }
  else if (ev.kind === "step") { EV.drive.trace.push(d); if (EV.drive.trace.length > 80) EV.drive.trace.shift(); }
  else if (ev.kind === "episode_end") {
    const tot = d.totals || {};
    EV.drive.episodes.push({ ...d, success_rate: tot.episodes ? tot.goals / tot.episodes : null });
    fetch("/api/history").then(r => r.json()).then(h => { EV.drive.recordings = h.drive.recordings; evRender(); });
  }
  else if (ev.kind === "episode_start") fetch("/api/history").then(r => r.json()).then(h => { EV.drive.recordings = h.drive.recordings; });
  else if (ev.kind === "generation" || (ev.kind === "training_status" && d.log && EV.logName && d.log.endsWith(EV.logName) && (d.rows || []).length !== trainingRows().length)) {
    if (d.log && EV.logName && d.log.endsWith(EV.logName)) evLoadLog(EV.logName);
    fetch("/api/logs").then(r => r.json()).then(l => { EV.logs = l; });
  }
  evRender();
});
window.addEventListener("felix:verify", e => { Object.assign(EV.verify, e.detail); evRender(); });
window.addEventListener("felix:view", e => { if (e.detail === "evidence") { EV.lastDraw = 0; evRender(); } });
window.addEventListener("resize", () => { EV.lastDraw = 0; evRender(); });
