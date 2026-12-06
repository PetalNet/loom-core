// perf.mjs <label> <mode>: one measured load of the app on 127.0.0.1:8790 in
// Janet's signed-in profile (CDP 9280). mode cold: HTTP cache off; warm:
// cache on. Measures: ms to loom-app-ready, then opens the first chat and the
// ms until the chat pane stops changing; with PAGE=1 also opens Beeper
// Updates and scrolls to the top of its history. Chrome's cumulative
// ScriptDuration/TaskDuration (CPU seconds on the page's main thread) are
// read at each milestone. Prints one JSON line.
const [label, mode] = process.argv.slice(2);
const origin = "http://127.0.0.1:8790";
const page = (await (await fetch(`http://127.0.0.1:9280/json/list`)).json()).find((p) => p.type === "page");
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((r) => (ws.onopen = r));
let id = 0; const pend = new Map();
ws.onmessage = ({ data }) => { const m = JSON.parse(data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m); pend.delete(m.id); } };
const send = (method, params = {}) => new Promise((r) => { const i = ++id; pend.set(i, (m) => r(m.result)); ws.send(JSON.stringify({ id: i, method, params })); });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const ev = async (e) => (await send("Runtime.evaluate", { expression: e, returnByValue: true })).result?.value;
const cpu = async () => { const { metrics } = await send("Performance.getMetrics"); const g = (n) => metrics.find((m) => m.name === n).value; return { script: +g("ScriptDuration").toFixed(3), task: +g("TaskDuration").toFixed(3) }; };
const click = async (x, y) => { for (const type of ["mouseMoved", "mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1 }); };
// Wait until the clip stops changing for `quiet` ms; return ms (from t0) of the last change.
const settle = async (clip, t0, quiet = 1500, max = 30000) => {
  let last = null, changed = Date.now();
  while (Date.now() - t0 < max) {
    const { data } = await send("Page.captureScreenshot", { format: "jpeg", quality: 40, clip: { ...clip, scale: 0.5 } });
    if (data !== last) { last = data; changed = Date.now(); }
    else if (Date.now() - changed >= quiet) break;
    await sleep(50);
  }
  return changed - t0;
};
await send("Page.enable"); await send("Network.enable"); await send("Performance.enable");
await send("Network.setCacheDisabled", { cacheDisabled: mode === "cold" });
const add = await send("Page.addScriptToEvaluateOnNewDocument", { source: `
  window.__ready = 0; addEventListener("loom-app-ready", () => (window.__ready = performance.now()));` });
await send("Page.navigate", { url: "about:blank" }); await sleep(3000);
const out = { label, mode };
let t0 = Date.now();
await send("Page.navigate", { url: origin + "/" });
for (;;) { const r = await ev("window.__ready"); if (r) { out.ready = Math.round(r); break; } if (Date.now() - t0 > 90000) { out.ready = null; break; } await sleep(50); }
out.cpuReady = await cpu();
await sleep(3000); // let the inbox finish its first sync before opening a chat
const pane = { x: 385, y: 0, width: 1055, height: 843 };
const c0 = await cpu(); t0 = Date.now(); await click(200, 47);
out.chat = await settle(pane, t0, 1500, 15000);
const c1 = await cpu(); out.cpuChat = { script: +(c1.script - c0.script).toFixed(3), task: +(c1.task - c0.task).toFixed(3) };
if (process.env.PAGE) {
  await click(200, 119); t0 = Date.now();
  out.chat2 = await settle(pane, t0);
  // Scroll up hard until history stops growing: each wheel burst asks the
  // core to paginate back.
  const before = await cpu(); t0 = Date.now();
  for (let i = 0; i < 12; i++) await send("Input.dispatchMouseEvent", { type: "mouseWheel", x: 900, y: 400, deltaX: 0, deltaY: -3000 });
  out.page = await settle(pane, t0, 2500, 45000);
  const after = await cpu();
  out.pageCpu = { script: +(after.script - before.script).toFixed(3), task: +(after.task - before.task).toFixed(3) };
}
await send("Page.removeScriptToEvaluateOnNewDocument", { identifier: add.identifier });
console.log(JSON.stringify(out));
ws.close();
