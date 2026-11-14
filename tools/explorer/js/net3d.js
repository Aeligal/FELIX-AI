// F.E.L.I.X. Neural Explorer - 3D network view.
// Draws the REAL topology and weights of a model file (felix/models/*.txt or a checkpoint).
// No 3D library: a small perspective projection on a 2D canvas (the FELIX networks have a few
// hundred weights; big models are sampled for display only, the model itself is never changed).
"use strict";

const NET = {
  model: null,          // model shown here (may differ from the one in the System view)
  compare: null,        // optional second model with the same layer sizes
  showDiff: false,
  neurons: [], edges: [], shownEdges: [], layerInfo: [],
  sampled: { neurons: false, edges: false, totalEdges: 0 },
  cam: { yaw: -0.55, pitch: 0.32, dist: 7.2, tx: 0, ty: 0, vyaw: 0, vpitch: 0 },
  morph: 1, morphTarget: 1,            // 1 = 3D, 0 = flat 2D
  autoRotate: true, lastInteract: 0,
  acts: null, actsKind: null,          // activations of NET.model on the current input, and why we trust them
  pulses: [],
  hover: null, selected: null, selectedLayer: null,
  W: 0, H: 0, dpr: 1,
};
const MAX_NEURONS_PER_LAYER = 512;
const MAX_EDGES = 6000;

const c3 = document.getElementById("c3d");
const g3 = c3.getContext("2d");

function net3dResize() {
  NET.dpr = Math.min(window.devicePixelRatio || 1, 2);
  const r = c3.getBoundingClientRect();
  NET.W = r.width; NET.H = r.height;
  c3.width = NET.W * NET.dpr; c3.height = NET.H * NET.dpr;
  g3.setTransform(NET.dpr, 0, 0, NET.dpr, 0, 0);
}

// ----------------------------------------------------------------------------- building the scene
function net3dSetModel(model) {
  NET.model = model; NET.selected = null; NET.selectedLayer = null; NET.pulses = [];
  if (NET.compare && (!model || NET.compare.sizes.join() !== model.sizes.join())) NET.compare = null;
  buildScene();
  net3dRefreshActs();
  renderNetControls();
  net3dInspect();
}

function sampleIdx(n, cap) {
  if (n <= cap) return [...Array(n).keys()];
  const out = [];
  for (let k = 0; k < cap; k++) out.push(Math.round(k * (n - 1) / (cap - 1)));
  return out;
}

function buildScene() {
  NET.neurons = []; NET.edges = []; NET.layerInfo = [];
  NET.sampled = { neurons: false, edges: false, totalEdges: 0 };
  const m = NET.model;
  if (!m) return;
  const sizes = m.sizes, L = sizes.length, P = m.params;
  const spacing = 2.4;
  const byLayer = [];
  for (let l = 0; l < L; l++) {
    const idx = sampleIdx(sizes[l], MAX_NEURONS_PER_LAYER);
    if (idx.length < sizes[l]) NET.sampled.neurons = true;
    const n = idx.length;
    const cols = Math.ceil(Math.sqrt(n)), rows = Math.ceil(n / cols);
    const cell = Math.min(0.62, 3.4 / Math.max(cols, rows));
    const flatGap = Math.min(0.42, 7.2 / Math.max(1, n - 1));
    const arr = idx.map((i, k) => {
      const x = (l - (L - 1) /2) * spacing;
      const r = Math.floor(k / cols), c = k % cols;
      const p3 = [x, (r - (rows - 1) / 2) * cell, (c - (cols - 1) / 2) * cell];
      const p2 = [x, (k - (n - 1) / 2) * flatGap, 0];
      // FELIX's input / output names only apply to FELIX-shaped models (11, 18 or 23 inputs, 2 outputs)
      const felixIn = [11, 18, 23].includes(sizes[0]), felixOut = sizes[L - 1] === 2;
      const label = l === 0 ? (felixIn ? INPUT_LABELS[i] : `Input ${i}`) : l === L - 1 ? (felixOut ? OUTPUT_LABELS[i] : `Output ${i}`) : `L${l} · N${i + 1}`;
      const node = { l, i, p3, p2, p: p3.slice(), label, sx: 0, sy: 0, sz: 0, phase: Math.random() * 6.28 };
      NET.neurons.push(node);
      return node;
    });
    byLayer.push(arr);
  }
  // edges: weights of layer l are stored row-major [out j][in i], followed by the biases (mlp.cpp)
  let p = 0;
  const all = [];
  for (let l = 0; l + 1 < L; l++) {
    const nin = sizes[l], nout = sizes[l + 1];
    const A = new Map(byLayer[l].map(n => [n.i, n])), B = byLayer[l + 1];
    let sumAbs = 0, maxAbs = 0, pos = 0;
    for (let j = 0; j < nout; j++)
      for (let i = 0; i < nin; i++) {
        const w = P[p + j * nin + i];
        sumAbs += Math.abs(w); maxAbs = Math.max(maxAbs, Math.abs(w)); pos += w > 0;
      }
    const biases = P.slice(p + nin * nout, p + nin * nout + nout);
    NET.layerInfo.push({ l, nin, nout, offset: p, weights: nin * nout, meanAbs: sumAbs / (nin * nout), maxAbs,
                         positive: pos / (nin * nout), biasMin: Math.min(...biases), biasMax: Math.max(...biases) });
    for (const b of B) {
      for (const [i, a] of A) {
        const w = P[p + b.i * nin + i];
        all.push({ a, b, w, l, wi: p + b.i * nin + i });
      }
    }
    p += nin * nout + nout;
  }
  NET.sampled.totalEdges = sizes.slice(0, -1).reduce((s, n, l) => s + n * sizes[l + 1], 0);
  const maxW = all.reduce((m, e) => Math.max(m, Math.abs(e.w)), 1e-9);
  all.forEach(e => e.n = Math.abs(e.w) / maxW);
  NET.edges = all;
  if (all.length > MAX_EDGES || all.length < NET.sampled.totalEdges) {
    NET.sampled.edges = true;
    NET.shownEdges = all.slice().sort((x, y) => Math.abs(y.w) - Math.abs(x.w)).slice(0, MAX_EDGES);
  } else NET.shownEdges = all;
  NET.byLayer = byLayer;
}

// ----------------------------------------------------------------------------- activations (only from real or labelled data)
function net3dRefreshActs() {
  NET.acts = null; NET.actsKind = null;
  if (!NET.model || !S.obs || !showing() || S.obs.length !== NET.model.sizes[0]) return;
  const same = S.model && NET.model.id === S.model.id;
  if (S.mode === "demo") { NET.acts = forward(NET.model, S.obs); NET.actsKind = "demo"; return; }
  if (same && activationsOK()) { NET.acts = forward(NET.model, S.obs); NET.actsKind = S.mode === "replay" ? "replay-verified" : "verified"; return; }
  if (!same && (S.driveLive || S.mode === "replay")) { NET.acts = forward(NET.model, S.obs); NET.actsKind = "response"; }
}

function net3dOnStep() {
  net3dRefreshActs();
  if (!NET.acts || S.view !== "net") return;
  const now = performance.now();
  if (now - (NET.lastWave || 0) < 140) return;
  NET.lastWave = now;
  // signals: the strongest real contributions |w * activation| travel layer by layer
  const L = NET.model.sizes.length;
  for (let l = 0; l + 1 < L; l++) {
    const cand = NET.shownEdges.filter(e => e.l === l)
      .map(e => ({ e, c: Math.abs(e.w * NET.acts[l][e.a.i]) })).sort((x, y) => y.c - x.c).slice(0, 18);
    const top = cand[0] ? cand[0].c : 1;
    cand.forEach(({ e, c }) => NET.pulses.push({ e, t: -l * 0.32, k: c / (top || 1), pos: (e.w * NET.acts[l][e.a.i]) >= 0 }));
  }
  if (NET.pulses.length > 900) NET.pulses.splice(0, NET.pulses.length - 900);
}

// ----------------------------------------------------------------------------- camera + projection
function project(p) {
  const c = NET.cam;
  const cy = Math.cos(c.yaw), sy = Math.sin(c.yaw), cp = Math.cos(c.pitch), sp = Math.sin(c.pitch);
  let x = p[0] * cy - p[2] * sy, z = p[0] * sy + p[2] * cy, y = p[1];
  const y2 = y * cp - z * sp; z = y * sp + z * cp; y = y2;
  const depth = z + c.dist;
  const f = Math.min(NET.W, NET.H) * 1.05 / Math.max(0.5, depth);
  return [NET.W / 2 + (x + c.tx) * f, NET.H / 2 - (y + c.ty) * f, depth, f];
}

let drag = null;
c3.addEventListener("mousedown", e => { drag = { x: e.clientX, y: e.clientY, pan: e.shiftKey || e.button === 2, moved: 0 }; NET.lastInteract = performance.now(); });
c3.addEventListener("contextmenu", e => e.preventDefault());
window.addEventListener("mouseup", e => {
  if (drag && drag.moved < 4 && S.view === "net") net3dClick(e);
  drag = null;
});
window.addEventListener("mousemove", e => {
  if (S.view !== "net") return;
  const r = c3.getBoundingClientRect();
  if (drag) {
    const dx = e.clientX - drag.x, dy = e.clientY - drag.y;
    drag.moved += Math.abs(dx) + Math.abs(dy);
    drag.x = e.clientX; drag.y = e.clientY;
    if (drag.pan) { const f = Math.min(NET.W, NET.H) / NET.cam.dist; NET.cam.tx += dx / f; NET.cam.ty -= dy / f; }
    else if (NET.morph > 0.5) { NET.cam.vyaw = dx * 0.006; NET.cam.vpitch = dy * 0.006; NET.cam.yaw += dx * 0.006; NET.cam.pitch = Math.max(-1.45, Math.min(1.45, NET.cam.pitch + dy * 0.006)); }
    NET.lastInteract = performance.now();
  }
  NET.hover = pickNeuron(e.clientX - r.left, e.clientY - r.top);
  c3.style.cursor = NET.hover ? "pointer" : drag ? "grabbing" : "grab";
});
c3.addEventListener("wheel", e => {
  e.preventDefault();
  NET.cam.dist = Math.max(2.5, Math.min(30, NET.cam.dist * Math.exp(e.deltaY * 0.0012)));
  NET.lastInteract = performance.now();
}, { passive: false });
c3.addEventListener("dblclick", () => net3dResetView());

function net3dResetView() {
  Object.assign(NET.cam, { yaw: NET.morphTarget ? -0.55 : 0, pitch: NET.morphTarget ? 0.32 : 0, dist: 7.2, tx: 0, ty: 0, vyaw: 0, vpitch: 0 });
  NET.selected = null; NET.selectedLayer = null; net3dInspect();
}

function pickNeuron(x, y) {
  let best = null, bd = 16;
  for (const n of NET.neurons) {
    const d = Math.hypot(n.sx - x, n.sy - y);
    if (d < Math.max(bd, n.r || 0)) { bd = d; best = n; }
  }
  return best;
}
function net3dClick(e) {
  const r = c3.getBoundingClientRect();
  const x = e.clientX - r.left, y = e.clientY - r.top;
  const n = pickNeuron(x, y);
  if (n) { NET.selected = n; NET.selectedLayer = null; net3dInspect(); return; }
  const lab = (NET.layerLabels || []).find(b => x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h);
  if (lab) { NET.selectedLayer = lab.l; NET.selected = null; net3dInspect(); return; }
  NET.selected = null; NET.selectedLayer = null; net3dInspect();
}

// ----------------------------------------------------------------------------- drawing
function net3dDraw(dt) {
  if (!NET.model) { g3.clearRect(0, 0, NET.W, NET.H); return; }
  const cam = NET.cam;
  // morph 2D <-> 3D, camera eases to face-on in 2D
  NET.morph += (NET.morphTarget - NET.morph) * Math.min(1, dt * 4);
  if (NET.morphTarget === 0) { cam.yaw += (0 - cam.yaw) * Math.min(1, dt * 4); cam.pitch += (0 - cam.pitch) * Math.min(1, dt * 4); }
  else if (!drag) {
    cam.yaw += cam.vyaw; cam.pitch = Math.max(-1.45, Math.min(1.45, cam.pitch + cam.vpitch));
    cam.vyaw *= 0.92; cam.vpitch *= 0.92;
    if (NET.autoRotate && performance.now() - NET.lastInteract > 4000) cam.yaw += dt * 0.12;
  }
  const m = NET.morph;
  for (const n of NET.neurons) {
    n.p[0] = n.p2[0] + (n.p3[0] - n.p2[0]) * m; n.p[1] = n.p2[1] + (n.p3[1] - n.p2[1]) * m; n.p[2] = n.p2[2] + (n.p3[2] - n.p2[2]) * m;
    const q = project(n.p); n.sx = q[0]; n.sy = q[1]; n.sz = q[2]; n.f = q[3];
  }
  g3.clearRect(0, 0, NET.W, NET.H);
  const bg = g3.createRadialGradient(NET.W / 2, NET.H / 2, 20, NET.W / 2, NET.H / 2, Math.max(NET.W, NET.H) * 0.75);
  bg.addColorStop(0, "#0c1630"); bg.addColorStop(1, "#03060b");
  g3.fillStyle = bg; g3.fillRect(0, 0, NET.W, NET.H);
  drawFloor();

  const sel = NET.selected, acts = NET.acts;
  const depthMin = cam.dist - 4, depthMax = cam.dist + 4;
  const fog = z => Math.max(0.25, Math.min(1, 1 - (z - depthMin) / (depthMax - depthMin) * 0.7));
  // edges
  g3.lineWidth = 1;
  const diff = NET.showDiff && NET.compare;
  const edges = sel ? NET.edges.filter(e => e.a === sel || e.b === sel) : NET.shownEdges;
  for (const e of edges) {
    if (NET.selectedLayer != null && e.l !== NET.selectedLayer && e.l !== NET.selectedLayer - 1) continue;
    let a, pos;
    if (diff) {
      const d = NET.compare.params[e.wi] - e.w;
      a = Math.min(1, Math.abs(d) / 0.15) * 0.8; pos = d >= 0;
      if (a < 0.02) continue;
    } else if (acts) {
      a = 0.03 + Math.min(1, Math.abs(e.w * acts[e.l][e.a.i]) / 1.0) * 0.8; pos = e.w * acts[e.l][e.a.i] >= 0;
    } else { a = 0.06 + e.n * 0.45; pos = e.w >= 0; }
    if (sel) a = Math.max(a, 0.25 + e.n * 0.6);
    a *= fog((e.a.sz + e.b.sz) / 2);
    g3.strokeStyle = diff ? (pos ? `rgba(255,190,61,${a})` : `rgba(155,140,255,${a})`) : pos ? `rgba(56,225,255,${a})` : `rgba(255,79,216,${a})`;
    g3.beginPath(); g3.moveTo(e.a.sx, e.a.sy); g3.lineTo(e.b.sx, e.b.sy); g3.stroke();
  }
  // signals
  for (let k = NET.pulses.length - 1; k >= 0; k--) {
    const p = NET.pulses[k];
    p.t += dt * 1.6;
    if (p.t >= 1) { NET.pulses.splice(k, 1); continue; }
    if (p.t < 0) continue;
    const x = p.e.a.sx + (p.e.b.sx - p.e.a.sx) * p.t, y = p.e.a.sy + (p.e.b.sy - p.e.a.sy) * p.t;
    const col = p.pos ? "127,243,255" : "255,120,230";
    g3.fillStyle = `rgba(${col},${0.35 + 0.65 * p.k})`;
    g3.shadowColor = `rgb(${col})`; g3.shadowBlur = 12;
    g3.beginPath(); g3.arc(x, y, 1.6 + 2.2 * p.k, 0, 7); g3.fill();
  }
  g3.shadowBlur = 0;
  // neurons, far to near
  const order = NET.neurons.slice().sort((x, y) => y.sz - x.sz);
  const T = performance.now() / 1000;
  for (const n of order) {
    const base = n.l === 0 || n.l === NET.model.sizes.length - 1 ? 0.07 : 0.085;
    const r = Math.max(2, base * n.f * (NET.neurons.length > 300 ? 0.6 : 1));
    n.r = r;
    const v = acts ? acts[n.l][n.i] : null;
    const fg = fog(n.sz);
    if (v != null) {
      const mag = Math.min(1, Math.abs(v)), col = v >= 0 ? "56,225,255" : "255,79,216";
      g3.fillStyle = `rgba(${col},${(0.15 + mag * 0.35) * fg})`;
      g3.beginPath(); g3.arc(n.sx, n.sy, r * (1.6 + mag * 0.9), 0, 7); g3.fill();
      g3.fillStyle = `rgba(${col},${(0.45 + mag * 0.55) * fg})`;
    } else {
      const b = 0.30 + 0.10 * Math.sin(T * 1.2 + n.phase);   // idle: decorative breathing, grey
      g3.fillStyle = `rgba(140,160,200,${b * fg})`;
    }
    g3.beginPath(); g3.arc(n.sx, n.sy, r, 0, 7); g3.fill();
    if (n === sel || n === NET.hover) {
      g3.strokeStyle = n === sel ? "#ffffff" : "rgba(255,255,255,0.6)"; g3.lineWidth = 2;
      g3.beginPath(); g3.arc(n.sx, n.sy, r + 4, 0, 7); g3.stroke();
    }
    const showLabel = n === sel || n === NET.hover || (n.l === NET.model.sizes.length - 1 && NET.neurons.length < 1200) || (n.l === 0 && NET.morph < 0.5 && NET.byLayer[0].length <= 40);
    if (showLabel) {
      g3.font = `${11 * SCn()}px ${getVar("--sans")}`;
      g3.fillStyle = `rgba(214,226,246,${0.9 * fg})`;
      const right = n.l === NET.model.sizes.length - 1;
      g3.textAlign = right ? "left" : "right";
      const txt = n.label + (v != null ? `  ${v >= 0 ? "+" : ""}${v.toFixed(2)}` : "");
      g3.fillText(txt, n.sx + (right ? r + 8 : -r - 8), n.sy + 4);
      g3.textAlign = "left";
    }
  }
  drawLayerLabels();
  drawNetHud();
}

function SCn() { return parseFloat(getVar("--s")) || 1; }

function drawFloor() {
  // a faint reference grid under the network (decoration, gives depth)
  if (NET.morph < 0.05) return;
  g3.save();
  g3.globalAlpha = 0.5 * NET.morph;
  g3.strokeStyle = "rgba(90,130,210,0.10)";
  const y = -2.6;
  for (let k = -6; k <= 6; k++) {
    let a = project([k, y, -6]), b = project([k, y, 6]);
    g3.beginPath(); g3.moveTo(a[0], a[1]); g3.lineTo(b[0], b[1]); g3.stroke();
    a = project([-6, y, k]); b = project([6, y, k]);
    g3.beginPath(); g3.moveTo(a[0], a[1]); g3.lineTo(b[0], b[1]); g3.stroke();
  }
  g3.restore();
}

function drawLayerLabels() {
  NET.layerLabels = [];
  const sizes = NET.model.sizes, L = sizes.length;
  g3.font = `600 ${10.5 * SCn()}px ${getVar("--sans")}`;
  for (let l = 0; l < L; l++) {
    const layer = NET.byLayer[l];
    const low = layer.reduce((m, n) => Math.max(m, n.sy), -1e9);
    const cx = layer.reduce((s, n) => s + n.sx, 0) / layer.length;
    const name = l === 0 ? "INPUTS" : l === L - 1 ? "OUTPUTS" : `HIDDEN ${l}`;
    const sub = `${sizes[l]} neurons${layer.length < sizes[l] ? ` (${layer.length} shown)` : ""}${l > 0 ? " · tanh" : ""}`;
    const y = low + 30 * SCn();
    const w = Math.max(g3.measureText(name).width, g3.measureText(sub).width) + 18;
    const selL = NET.selectedLayer === l;
    g3.fillStyle = selL ? "rgba(155,140,255,0.25)" : "rgba(9,16,28,0.7)";
    g3.strokeStyle = selL ? "rgba(155,140,255,0.8)" : "rgba(120,170,255,0.18)";
    roundRect(g3, cx - w / 2, y - 14, w, 34, 8); g3.fill(); g3.stroke();
    g3.fillStyle = "#cfd9ee"; g3.textAlign = "center";
    g3.fillText(name, cx, y + 1);
    g3.fillStyle = "#8796b0"; g3.font = `${9.5 * SCn()}px ${getVar("--sans")}`; g3.fillText(sub, cx, y + 14);
    g3.font = `600 ${10.5 * SCn()}px ${getVar("--sans")}`; g3.textAlign = "left";
    NET.layerLabels.push({ l, x: cx - w / 2, y: y - 14, w, h: 34 });
  }
}
function roundRect(g, x, y, w, h, r) { g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r); g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath(); }

function drawNetHud() {
  const k = NET.actsKind;
  const txt = !NET.model ? "" :
    k === "verified" ? "LIVE · verified: this model reproduces the agent's actions" :
    k === "replay-verified" ? "REPLAY · recorded real data, verified against the recorded actions" :
    k === "demo" ? "DEMO DATA · the model's real computation on synthetic inputs" :
    k === "response" ? "This model's response to the current input · it is NOT the model driving" :
    "No verified activity · showing structure and weights only";
  const col = k === "verified" || k === "replay-verified" ? "#3dffa8" : k === "demo" ? "#ffbe3d" : k === "response" ? "#9b8cff" : "#8796b0";
  g3.font = `600 ${11 * SCn()}px ${getVar("--sans")}`;
  g3.fillStyle = col; g3.textAlign = "center";
  g3.fillText(txt.toUpperCase(), NET.W / 2, (S.mode ? 104 : 66) * SCn());
  g3.fillStyle = "#4b5873"; g3.font = `${10 * SCn()}px ${getVar("--sans")}`;
  const notes = [];
  if (NET.sampled.edges) notes.push(`showing the ${NET.shownEdges.length.toLocaleString()} strongest of ${NET.sampled.totalEdges.toLocaleString()} connections`);
  if (NET.sampled.neurons) notes.push(`at most ${MAX_NEURONS_PER_LAYER} neurons per layer shown`);
  notes.push(NET.morph > 0.5 ? "drag: rotate · shift-drag: pan · wheel: zoom · double-click: reset" : "2D view · wheel: zoom · shift-drag: pan");
  g3.fillText(notes.join("  ·  "), NET.W / 2, NET.H - 14);
  g3.textAlign = "left";
}

// ----------------------------------------------------------------------------- inspector (right panel)
function fmtW(w) { return (w >= 0 ? "+" : "") + w.toFixed(3); }

function net3dInspect() {
  if (S.view !== "net") return;
  const m = NET.model;
  if (!m) { explain("Network", "No model loaded", P("No readable model file in felix/models.")); return; }
  const src = `<span class="tag code">model file</span>`;
  const n = NET.selected;
  if (n) {
    const L = m.sizes.length, li = NET.layerInfo;
    let html = src + P(`Layer ${n.l === 0 ? "0 (inputs)" : n.l === L - 1 ? `${n.l} (outputs)` : n.l} · index ${n.i}`);
    if (n.l > 0) {
      const info = li[n.l - 1];
      const bias = m.params[info.offset + info.nin * info.nout + n.i];
      const ins = [...Array(info.nin).keys()].map(i => ({ i, w: m.params[info.offset + n.i * info.nin + i] }))
        .sort((a, b) => Math.abs(b.w) - Math.abs(a.w));
      const lab = i => n.l - 1 === 0 ? (INPUT_LABELS[i] || `in ${i}`) : `L${n.l - 1}·N${i + 1}`;
      html += P(`Bias ${fmtW(bias)} · ${info.nin} incoming weights`) +
        P(`Strongest incoming: ${ins.slice(0, 6).map(x => `${esc(lab(x.i))} <b>${fmtW(x.w)}</b>`).join(", ")}`);
    }
    if (n.l < L - 1) {
      const info = li[n.l];
      const outs = [...Array(info.nout).keys()].map(j => ({ j, w: m.params[info.offset + j * info.nin + n.i] }))
        .sort((a, b) => Math.abs(b.w) - Math.abs(a.w));
      const lab = j => n.l + 1 === L - 1 ? (OUTPUT_LABELS[j] || `out ${j}`) : `L${n.l + 1}·N${j + 1}`;
      html += P(`Strongest outgoing: ${outs.slice(0, 6).map(x => `${esc(lab(x.j))} <b>${fmtW(x.w)}</b>`).join(", ")}`);
    }
    html += actLine(n);
    if (n.l === 0) html += `<span class="tag curated">curated summary</span>` + P(inputMeaning(n.i));
    else if (n.l < L - 1) html += `<span class="tag curated">curated summary</span>` + P("A hidden neuron: weighted sum of the layer before, plus bias, squashed by tanh to −1…1. Its role was not designed; it came out of training.");
    explain("Neuron", n.label, html);
    return;
  }
  if (NET.selectedLayer != null) {
    const l = NET.selectedLayer, L = m.sizes.length;
    let html = src + P(`${m.sizes[l]} neurons${l > 0 ? " · tanh activation" : ""}`);
    if (l > 0) {
      const info = NET.layerInfo[l - 1];
      html += P(`${info.weights.toLocaleString()} incoming weights · mean |w| ${info.meanAbs.toFixed(3)} · max |w| ${info.maxAbs.toFixed(3)} · ${(info.positive * 100).toFixed(0)} % positive`) +
        P(`Biases from ${fmtW(info.biasMin)} to ${fmtW(info.biasMax)}`);
    }
    if (NET.acts) {
      const a = NET.acts[l];
      const mean = a.reduce((s, v) => s + Math.abs(v), 0) / a.length;
      const sat = a.filter(v => Math.abs(v) > 0.95).length;
      html += P(`${actTag()} mean |activation| ${mean.toFixed(3)} · ${sat} of ${a.length} saturated (|a| > 0.95)`);
    } else html += P(`<span class="tag deco">no activity</span>No verified input to compute activations from.`);
    explain("Layer", l === 0 ? "Input layer" : l === L - 1 ? "Output layer" : `Hidden layer ${l}`, html);
    return;
  }
  // whole network
  const total = m.params.length;
  let html = src + P(`<b>${esc(m.path)}</b><br>Layers ${m.sizes.join(" → ")} · ${total.toLocaleString()} parameters (weights + biases) · ${m.activation}`) +
    P(`Saved ${new Date(m.mtime * 1000).toLocaleString()}`);
  html += NET.layerInfo.map(li => P(`Layer ${li.l} → ${li.l + 1}: ${li.weights} weights, mean |w| ${li.meanAbs.toFixed(3)}, max |w| ${li.maxAbs.toFixed(3)}`)).join("");
  if (NET.compare) html += compareHtml();
  html += P(`${actTag()}${activityText()}`);
  html += `<span class="tag curated">curated summary</span>` + P("Each dot is a neuron, each line a weight from the model file. Cyan lines push the next neuron up, magenta push it down. Click a neuron or a layer label to inspect it.");
  explain("Network", m.name, html);
}
function actTag() {
  return { verified: `<span class="tag real">live · verified</span>`, "replay-verified": `<span class="tag real">replay · verified</span>`,
           demo: `<span class="tag demo">demo data</span>`, response: `<span class="tag curated">response to live input</span>` }[NET.actsKind] || `<span class="tag deco">no activity</span>`;
}
function activityText() {
  return { verified: "Neuron colours are the live computation, verified against the agent's actions.",
           "replay-verified": "Neuron colours are recomputed from a recorded real episode and match the recorded actions.",
           demo: "Neuron colours are this model's computation on SYNTHETIC demo inputs, not the simulator.",
           response: "This model is not the one driving; colours show how it WOULD respond to the current real input." }[NET.actsKind] ||
    "No activity shown: start a drive through the relay, replay a recorded episode, or turn on demo data.";
}
function actLine(n) {
  if (!NET.acts) return P(`<span class="tag deco">no activity</span>No verified input right now.`);
  const v = NET.acts[n.l][n.i];
  return P(`${actTag()}Activation <b>${v.toFixed(4)}</b>`);
}
function inputMeaning(i) {
  return i <= 6 ? "Distance to the nearest wall along this ray (0 = touching, 1 = nothing within 6 cells)."
    : i <= 8 ? "Direction to the next waypoint, as a sine/cosine pair (from the simulator's route planner)."
    : i === 9 ? "How much of the route is left, relative to the start."
    : i === 10 ? "Forward speed relative to the maximum."
    : i <= 17 ? "How fast that ray is changing (negative = something getting closer)."
    : "Nearest moving wall in the robot's frame (seen, position, velocity).";
}
function compareHtml() {
  const A = NET.model, B = NET.compare;
  let html = `<span class="tag code">model files</span>` + P(`Compared with <b>${esc(B.name)}</b> (${esc(B.path)})`);
  NET.layerInfo.forEach(li => {
    let d2 = 0, changed = 0;
    for (let k = li.offset; k < li.offset + li.weights; k++) { const d = B.params[k] - A.params[k]; d2 += d * d; changed += Math.abs(d) > 0.01; }
    html += P(`Layer ${li.l}→${li.l + 1}: distance ${Math.sqrt(d2).toFixed(3)} · ${(changed / li.weights * 100).toFixed(0)} % of weights differ by more than 0.01`);
  });
  if (S.obs && S.obs.length === A.sizes[0] && showing()) {
    const oa = forward(A, S.obs).at(-1), ob = forward(B, S.obs).at(-1);
    html += P(`On the current ${S.mode === "demo" ? "DEMO" : S.mode === "replay" ? "replayed" : "live"} input: ${esc(A.name)} → [${oa.map(v => v.toFixed(2)).join(", ")}], ${esc(B.name)} → [${ob.map(v => v.toFixed(2)).join(", ")}]`);
  }
  html += P(NET.showDiff ? "Lines now show the weight difference (amber = larger in the compared model, violet = smaller)." : "Turn on “Show difference” to colour the lines by weight change.");
  return html;
}

// ----------------------------------------------------------------------------- controls
function renderNetControls() {
  const pick = document.getElementById("net-model"), cmp = document.getElementById("net-compare");
  const opts = S.models.map(m => `<option value="${esc(m.id)}">${esc(m.name)} · ${m.sizes.join("-")}</option>`).join("");
  pick.innerHTML = opts;
  if (NET.model) pick.value = NET.model.id;
  const same = S.models.filter(m => NET.model && m.id !== NET.model.id && m.sizes.join() === NET.model.sizes.join());
  cmp.innerHTML = `<option value="">Compare with… (same shape)</option>` + same.map(m => `<option value="${esc(m.id)}">${esc(m.name)}</option>`).join("");
  cmp.value = NET.compare ? NET.compare.id : "";
  document.getElementById("net-diff").disabled = !NET.compare;
  document.getElementById("net-diff").classList.toggle("on", NET.showDiff && !!NET.compare);
  document.getElementById("net-2d").classList.toggle("on", NET.morphTarget === 0);
  document.getElementById("net-3d").classList.toggle("on", NET.morphTarget === 1);
  document.getElementById("net-rotate").classList.toggle("on", NET.autoRotate);
}
async function loadModelById(id) {
  const r = await fetch("/api/model?id=" + encodeURIComponent(id));
  const m = await r.json();
  if (!r.ok) { explain("Network", "Cannot display this model", P(esc(m.error || "error"))); return null; }
  return m;
}
document.getElementById("net-model").onchange = async e => { const m = await loadModelById(e.target.value); if (m) net3dSetModel(m); };
document.getElementById("net-compare").onchange = async e => {
  NET.compare = e.target.value ? await loadModelById(e.target.value) : null;
  if (!NET.compare) NET.showDiff = false;
  renderNetControls(); net3dInspect();
};
document.getElementById("net-diff").onclick = () => { NET.showDiff = !NET.showDiff && !!NET.compare; renderNetControls(); net3dInspect(); };
document.getElementById("net-2d").onclick = () => { NET.morphTarget = 0; NET.cam.tx = 0; NET.cam.ty = 0; renderNetControls(); };
document.getElementById("net-3d").onclick = () => { NET.morphTarget = 1; NET.cam.yaw = -0.55; NET.cam.pitch = 0.32; renderNetControls(); };
document.getElementById("net-rotate").onclick = () => { NET.autoRotate = !NET.autoRotate; renderNetControls(); };
document.getElementById("net-reset").onclick = () => net3dResetView();
document.getElementById("net-system").onclick = () => setView("system");

window.addEventListener("felix:step", net3dOnStep);
window.addEventListener("felix:model", e => { if (!NET.model || NET.followSystem !== false) net3dSetModel(e.detail); });
window.addEventListener("felix:models", renderNetControls);
window.addEventListener("resize", () => { if (S.view === "net") net3dResize(); });
window.addEventListener("felix:view", e => { if (e.detail === "net") { net3dResize(); renderNetControls(); net3dInspect(); } });
document.getElementById("net-model").addEventListener("change", () => { NET.followSystem = false; });

let net3dLast = 0;
function net3dLoop(now) {
  const dt = Math.min(0.05, (now - (net3dLast || now)) / 1000); net3dLast = now;
  if (S.view === "net") {
    if (!showing() && NET.acts) { NET.acts = null; NET.actsKind = null; }
    net3dDraw(dt);
  }
  requestAnimationFrame(net3dLoop);
}
requestAnimationFrame(net3dLoop);
