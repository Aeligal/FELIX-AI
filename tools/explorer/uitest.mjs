// Browser test for the Neural Explorer (optional; needs Node 22+ and Google Chrome, no packages).
// Opens the page in headless Chrome over the DevTools protocol, walks through the views,
// fails on any JavaScript error, and saves screenshots.
//   node tools/explorer/uitest.mjs http://127.0.0.1:8765/ /tmp/shots [scenario]
// Scenarios: offline (default) | demo | live | bignet
import { spawn } from "node:child_process";
import { mkdirSync, writeFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [url = "http://127.0.0.1:8765/", outDir = "shots", scenario = "offline"] = process.argv.slice(2);
mkdirSync(outDir, { recursive: true });
const CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const port = 9400 + Math.floor(Math.random() * 400);
const chrome = spawn(CHROME, ["--headless=new", `--remote-debugging-port=${port}`, "--window-size=1920,1080", "--hide-scrollbars",
  `--user-data-dir=${mkdtempSync(join(tmpdir(), "felix-ui-"))}`, "about:blank"], { stdio: "ignore" });
const sleep = ms => new Promise(r => setTimeout(r, ms));

let ws, id = 0;
const pending = new Map(), errors = [], logs = [];
async function connect() {
  for (let k = 0; k < 50; k++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
      const page = list.find(t => t.type === "page");
      if (page) { ws = new WebSocket(page.webSocketDebuggerUrl); await new Promise(r => ws.onopen = r); break; }
    } catch { }
    await sleep(200);
  }
  ws.onmessage = m => {
    const msg = JSON.parse(m.data);
    if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
    if (msg.method === "Runtime.exceptionThrown") errors.push(msg.params.exceptionDetails.exception?.description || msg.params.exceptionDetails.text);
    if (msg.method === "Runtime.consoleAPICalled" && msg.params.type === "error") errors.push(msg.params.args.map(a => a.value ?? a.description).join(" "));
    if (msg.method === "Log.entryAdded" && msg.params.entry.level === "error" && !/favicon/.test(msg.params.entry.url || "")) errors.push(msg.params.entry.text + " " + (msg.params.entry.url || ""));
  };
}
const send = (method, params = {}) => new Promise(r => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
async function evaluate(expr) {
  const r = await send("Runtime.evaluate", { expression: expr, awaitPromise: true, returnByValue: true });
  if (r.result.exceptionDetails) throw new Error(`${expr}: ${r.result.exceptionDetails.exception?.description}`);
  return r.result.result.value;
}
async function shot(name) {
  const r = await send("Page.captureScreenshot", { format: "png" });
  writeFileSync(join(outDir, name + ".png"), Buffer.from(r.result.data, "base64"));
}
const checks = [];
const check = (name, ok, extra = "") => { checks.push([name, !!ok]); console.log(`${ok ? "PASS" : "FAIL"} ${name}${extra ? " · " + extra : ""}`); };

try {
  await connect();
  await send("Runtime.enable"); await send("Log.enable"); await send("Page.enable");
  await send("Page.navigate", { url });
  await sleep(3500);
  check("page loaded models", await evaluate("S.models.length > 0"));
  check("system view drawn", await evaluate("neurons.length > 0 && files.length > 0"));
  if (scenario === "offline") {
    check("offline: no live data shown", await evaluate("!showing() && !S.hidden"));
    check("offline: banner visible", await evaluate("document.getElementById('banner').classList.contains('show') || S.trainingLive"));
    check("offline: no drive metric tiles", await evaluate("!document.getElementById('metrics').textContent.includes('Episode · step')"));
  }
  await shot("1-system");
  await evaluate("setView('net')"); await sleep(1500);
  check("3D view has the real topology", await evaluate("NET.model && NET.neurons.length === NET.model.sizes.reduce((a,b)=>a+Math.min(b,512),0)"));
  check("3D edges match weight count (or sampled)", await evaluate("NET.sampled.edges || NET.shownEdges.length === NET.sampled.totalEdges"));
  await shot("2-net3d");
  await evaluate("NET.selected = NET.neurons[NET.neurons.length - 1]; net3dInspect()"); await sleep(300);
  check("neuron inspector shows weights", await evaluate("document.getElementById('explain-body').textContent.includes('Strongest incoming')"));
  await evaluate("document.getElementById('net-2d').click()"); await sleep(1500);
  check("2D toggle", await evaluate("NET.morph < 0.1"));
  await shot("3-net2d");
  await evaluate("document.getElementById('net-3d').click(); NET.selected = null; NET.selectedLayer = 1; net3dInspect()"); await sleep(600);
  check("layer inspector", await evaluate("document.getElementById('explain-title').textContent.startsWith('Hidden layer')"));
  await evaluate("setView('evidence')"); await sleep(2500);
  check("evidence: system card filled", await evaluate("document.getElementById('ev-sys-stats').textContent.length > 20"));
  check("evidence: training card filled", await evaluate("document.getElementById('ev-train-stats').textContent.length > 10"));
  await shot("4-evidence");
  await evaluate("setView('system'); openSource('felix/src/mlp.cpp', null, 'Mlp::forward()')"); await sleep(1500);
  check("source inspector opens real file", await evaluate("document.getElementById('src-path').textContent === 'felix/src/mlp.cpp' && document.querySelectorAll('#src-code tr').length > 50"));
  check("source jumps to the function", await evaluate("!!document.querySelector('#src-code tr.hl') && document.querySelector('#src-code tr.hl').textContent.includes('forward')"));
  check("source panel is read-only", await evaluate("!document.querySelector('#source [contenteditable], #source textarea, #source input')"));
  await shot("5-source");
  await evaluate("document.getElementById('src-close').click()"); await sleep(400);
  if (scenario === "demo" || scenario === "offline") {
    await evaluate("startDemo()"); await sleep(2000);
    check("demo: labelled DEMO", await evaluate("document.getElementById('mode-badge').textContent.startsWith('DEMO') && document.getElementById('chip-mode-t').textContent === 'DEMO DATA'"));
    check("demo: never marked live or verified", await evaluate("!S.driveLive && S.modelVerified !== true"));
    check("demo: tiles say DEMO", await evaluate("[...document.querySelectorAll('.metric.demo')].length > 0 && !document.querySelector('.metric.drive')"));
    await shot("6-demo-system");
    await evaluate("setView('net')"); await sleep(1500);
    check("demo: 3D activity labelled demo", await evaluate("NET.actsKind === 'demo'"));
    await shot("7-demo-net");
    await evaluate("stopDemo(); setView('system')"); await sleep(500);
    check("demo off: data cleared", await evaluate("!showing() && S.obs === null"));
  }
  if (scenario === "live") {
    await sleep(2500);
    check("live: drive shown", await evaluate("S.driveLive"));
    check("live: model verified", await evaluate("S.modelVerified === true && S.verify.steps > 0"));
    check("live: hidden activations drawn", await evaluate("!!S.hidden"));
    await shot("6-live-system");
    await evaluate("setView('net')"); await sleep(1500);
    check("live: 3D signals from verified data", await evaluate("NET.actsKind === 'verified' && NET.pulses.length > 0"));
    await shot("7-live-net");
    await evaluate("setView('evidence')"); await sleep(2500);
    check("live: trace rows", await evaluate("document.querySelectorAll('#ev-trace tr').length > 1"));
    check("live: verification card", await evaluate("document.getElementById('ev-verify').textContent.includes('verified')"));
    await shot("8-live-evidence");
  }
  if (scenario === "bignet") {
    await evaluate("setView('net')");
    const big = await evaluate("S.models.find(m => m.group !== 'models' && m.params_count > 50000)?.id");
    check("big model listed", !!big);
    await evaluate(`loadModelById(${JSON.stringify(big)}).then(net3dSetModel)`); await sleep(1500);
    const fps = await evaluate("new Promise(r => { let n = 0; const t0 = performance.now(); (function f(){ n++; if (performance.now() - t0 < 2000) requestAnimationFrame(f); else r(n / 2); })(); })");
    check("big model sampled for display", await evaluate("NET.sampled.edges && NET.shownEdges.length <= 6000"), `${await evaluate("NET.sampled.totalEdges")} weights`);
    check("big model renders smoothly", fps > 20, `${fps.toFixed(0)} frames/s (headless)`);
    await shot("bignet");
  }
  await evaluate("startTour()"); await sleep(800);
  check("tour opens", await evaluate("document.getElementById('tour').classList.contains('on')"));
  await evaluate("tourMove(1)"); await sleep(900);
  await shot("9-tour");
  await evaluate("stopTour()");
  await evaluate("togglePresent(true)"); await sleep(800);
  await shot("10-present");
} catch (e) {
  errors.push(String(e));
}
check("no JavaScript errors", errors.length === 0, errors.slice(0, 5).join(" | "));
chrome.kill();
process.exit(checks.every(c => c[1]) ? 0 : 1);
