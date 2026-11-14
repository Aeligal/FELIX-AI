// F.E.L.I.X. Neural Explorer - read-only source inspector.
// Shows the real file from disk (served by GET /api/source, which only serves FELIX source files).
// There are no editing controls and the server has no write endpoint.
"use strict";

const SRC = { stack: [], pos: -1, cur: null, symbol: null };
const KEYWORDS = {
  cpp: "alignas auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for friend if inline int long namespace new noexcept nullptr operator override private protected public return short signed sizeof static static_cast struct switch template this throw true try typedef typename unsigned using virtual void volatile while size_t std vector string int64_t uint32_t uint64_t",
  gd: "and as assert await break breakpoint class class_name const continue elif else enum extends false for func if in is match not null or pass preload return self signal static super true var void while yield bool int float String Array Dictionary Vector2 Rect2 PackedFloat32Array",
  sh: "if then else elif fi for while do done case esac in function return local export set echo exit shift until",
};
const KW = Object.fromEntries(Object.entries(KEYWORDS).map(([k, v]) => [k, new Set(v.split(" "))]));
const langOf = l => (l === "h" || l === "hpp" || l === "cc" || l === "cpp" || l === "c") ? "cpp" : l === "gd" ? "gd" : l === "sh" || l === "bash" ? "sh" : "cpp";

function highlightLines(text, lang) {
  const L = langOf(lang), kw = KW[L];
  const lineComment = L === "cpp" ? "//" : "#";
  let inBlock = false;
  return text.split("\n").map(line => {
    let out = "", i = 0;
    while (i < line.length) {
      if (inBlock) {
        const end = line.indexOf("*/", i);
        const stop = end < 0 ? line.length : end + 2;
        out += `<span class="tk-c">${esc(line.slice(i, stop))}</span>`; i = stop;
        if (end >= 0) inBlock = false;
        continue;
      }
      const rest = line.slice(i);
      if (L === "cpp" && rest.startsWith("/*")) { inBlock = true; continue; }
      if (rest.startsWith(lineComment)) { out += `<span class="tk-c">${esc(rest)}</span>`; break; }
      if (L === "cpp" && /^\s*#/.test(line) && i === line.search(/#/)) { out += `<span class="tk-p">${esc(rest)}</span>`; break; }
      const ch = line[i];
      if (ch === '"' || ch === "'") {
        let j = i + 1;
        while (j < line.length && line[j] !== ch) j += line[j] === "\\" ? 2 : 1;
        out += `<span class="tk-s">${esc(line.slice(i, j + 1))}</span>`; i = j + 1; continue;
      }
      let m = /^(0x[0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?f?)/.exec(rest);
      if (m && !/[A-Za-z_]/.test(line[i - 1] || "")) { out += `<span class="tk-n">${m[0]}</span>`; i += m[0].length; continue; }
      m = /^[A-Za-z_]\w*/.exec(rest);
      if (m) {
        const w = m[0], after = line.slice(i + w.length);
        const cls = kw.has(w) ? "tk-k" : /^\s*\(/.test(after) ? "tk-f" : /^[A-Z]/.test(w) ? "tk-t" : "";
        out += cls ? `<span class="${cls}">${w}</span>` : w; i += w.length; continue;
      }
      out += esc(ch); i++;
    }
    return out;
  });
}

async function openSource(path, line, symbol) {
  const panel = document.getElementById("source");
  panel.classList.add("open");
  document.getElementById("src-code").innerHTML = `<div class="src-loading">Loading ${esc(path)}…</div>`;
  let info;
  try {
    const r = await fetch("/api/source?path=" + encodeURIComponent(path));
    info = await r.json();
    if (!r.ok) throw new Error(info.error || "unavailable");
  } catch (e) {
    document.getElementById("src-code").innerHTML = `<div class="src-loading">Cannot show ${esc(path)}: ${esc(e.message)}</div>`;
    return;
  }
  // navigation history (back / forward)
  SRC.stack = SRC.stack.slice(0, SRC.pos + 1);
  SRC.stack.push({ path, line });
  SRC.pos = SRC.stack.length - 1;
  renderSource(info, line, symbol);
}

function renderSource(info, line, symbol) {
  if (symbol && !line) {   // links name a function, not a line, so they keep working when the code changes
    const want = symbol.replace(/\(\)$/, "");
    const hit = info.symbols.find(x => x.label === symbol || x.name === symbol || x.name === want || x.label.replace(/\(\)$/, "").endsWith("::" + want) || x.label.replace(/\(\)$/, "") === want);
    if (hit) { line = hit.line; symbol = hit.label; } else symbol = null;
  }
  SRC.cur = info; SRC.symbol = symbol || null;
  document.getElementById("src-path").textContent = info.path;
  const area = (AREAS[info.area] || {}).title || info.area;
  document.getElementById("src-meta").innerHTML =
    `${info.lines} lines · ${esc(info.lang)} · ${esc(area)} · file modified ${new Date(info.mtime * 1000).toLocaleString()}` +
    (info.truncated ? " · <b>truncated for display</b>" : "");
  const lines = highlightLines(info.text, info.lang);
  const gutter = String(lines.length).length;
  document.getElementById("src-code").innerHTML =
    `<table class="code"><tbody>${lines.map((h, k) =>
      `<tr id="L${k + 1}"><td class="ln" style="min-width:${gutter + 1}ch">${k + 1}</td><td class="tx">${h || " "}</td></tr>`).join("")}</tbody></table>`;
  // left column: explanation (curated), header comment (code), runtime (live), symbols, references
  const live = runtimeNote(info);
  const curated = AREAS[info.area] ? `<div class="src-box"><span class="tag curated">generated explanation</span>${esc(AREAS[info.area].text[0])}</div>` : "";
  const runtime = live ? `<div class="src-box"><span class="tag real">live runtime</span>${esc(live)}</div>` : "";
  const sym = info.symbols.map(s =>
    `<div class="src-item sym ${symbol && s.label === symbol ? "sel" : ""}" data-line="${s.line}" data-sym="${esc(s.label)}"><span class="kind k-${esc(s.kind)}">${esc(s.kind[0])}</span>${esc(s.label)}<i>${s.line}</i></div>`).join("");
  document.getElementById("src-side").innerHTML = curated + runtime +
    `<h4>Symbols (${info.symbols.length})</h4><div class="src-list">${sym || '<div class="src-empty">none found</div>'}</div>` +
    `<h4 id="src-refs-title">References out</h4><div class="src-list" id="src-refs-out"></div>` +
    `<h4>Referenced by</h4><div class="src-list" id="src-refs-in"></div>` +
    `<div class="src-foot">References from ${esc(info.references_from)}. INFERRED = matched by name by Graphify.</div>`;
  renderRefs();
  document.getElementById("src-back").disabled = SRC.pos <= 0;
  document.getElementById("src-fwd").disabled = SRC.pos >= SRC.stack.length - 1;
  if (line) jumpTo(line); else document.getElementById("src-code").scrollTop = 0;
}

function renderRefs() {
  const info = SRC.cur, sym = SRC.symbol;
  const near = r => !sym || r.from === sym || r.label === sym;
  const out = info.refs_out.filter(near), inn = info.refs_in.filter(near);
  const row = (r, dir) => `<div class="src-item ref" data-file="${esc(r.file)}" data-line="${dir === "out" ? (r.target_line || "") : (r.line || "")}" data-here="${dir === "out" ? (r.line || "") : ""}">
      <span class="rel">${esc(r.relation || "")}</span>${esc(r.label || "")}${r.confidence === "INFERRED" ? '<span class="inf">inferred</span>' : ""}
      <i>${esc(r.file.split("/").pop())}${dir === "out" ? (r.target_line ? ":" + r.target_line : "") : (r.line ? ":" + r.line : "")}${dir === "out" && r.line ? ` · from line ${r.line}` : ""}</i></div>`;
  document.getElementById("src-refs-title").textContent = sym ? `References out of ${sym}` : "References out";
  document.getElementById("src-refs-out").innerHTML = out.slice(0, 120).map(r => row(r, "out")).join("") || '<div class="src-empty">none</div>';
  document.getElementById("src-refs-in").innerHTML = inn.slice(0, 120).map(r => row(r, "in")).join("") || '<div class="src-empty">none</div>';
}

function jumpTo(line) {
  const box = document.getElementById("src-code");
  box.querySelectorAll("tr.hl").forEach(t => t.classList.remove("hl"));
  const tr = document.getElementById("L" + line);
  if (!tr) return;
  tr.classList.add("hl");
  box.scrollTop = tr.offsetTop - box.clientHeight * 0.3;
}

function runtimeNote(info) {
  if (!S.driveLive && !(S.trainingLive)) return "";
  const name = info.name;
  if (S.driveLive && FILE_ROLES.observe.includes(name)) return "Runs on every step of the current live drive (observation and link).";
  if (S.driveLive && FILE_ROLES.decide.includes(name)) return "Computes the action on every step of the current live drive.";
  if (S.trainingLive && FILE_ROLES.learn.includes(name)) return `Running now in the training process (${(S.training && S.training.log) || ""}).`;
  return "";
}

document.getElementById("src-side").addEventListener("click", e => {
  const s = e.target.closest(".sym");
  if (s) { SRC.symbol = SRC.symbol === s.dataset.sym ? null : s.dataset.sym; renderSource(SRC.cur, +s.dataset.line, SRC.symbol); return; }
  const r = e.target.closest(".ref");
  if (r) {
    if (e.altKey && r.dataset.here) return jumpTo(+r.dataset.here);
    openSource(r.dataset.file, +r.dataset.line || null);
  }
});
document.getElementById("src-close").onclick = () => document.getElementById("source").classList.remove("open");
document.getElementById("src-back").onclick = () => navSource(-1);
document.getElementById("src-fwd").onclick = () => navSource(1);
async function navSource(d) {
  const to = SRC.pos + d;
  if (to < 0 || to >= SRC.stack.length) return;
  SRC.pos = to;
  const { path, line } = SRC.stack[to];
  const r = await fetch("/api/source?path=" + encodeURIComponent(path));
  if (r.ok) renderSource(await r.json(), line);
}
document.addEventListener("keydown", e => { if (e.key === "Escape") document.getElementById("source").classList.remove("open"); });
// any element with data-src="path[:line]" opens the inspector (used in explanations)
document.addEventListener("click", e => {
  const a = e.target.closest("[data-src]");
  if (!a) return;
  e.preventDefault();
  const [p, l] = a.dataset.src.split(":");
  openSource(p, l ? +l : null, a.dataset.sym || null);
});
