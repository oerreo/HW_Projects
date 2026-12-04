// Checks of docs/viewer/dec_player.html (run from docs/viewer/tools, no arguments; Node >= 22).
//  1. static: no external reference (URL, <link>, src=, @import, url(), fetch, XHR) in the HTML (the SVG
//     namespace string of createElementNS is the one URL allowed); the embedded JSON parses; the page
//     script passes "node --check"
//  2. headless Chrome (CDP over Node's WebSocket, page loaded from file://, Chrome profile and screenshots in
//     a private temporary directory under $TMPDIR): for every scene and every cycle step, the cycle counter,
//     the highlighted read cell and write cell of the base-matrix grid, the scoreboard pending bars, the Q ring
//     live / deferred cells, the write text (hard-change count) and the decision event agree with the
//     embedded trace; step lists of the three step modes; keyboard (arrows, Home, End, space) and play; no
//     page errors; no horizontal overflow at 400 px and 1300 px in light and dark.
// Chrome binary: environment CHROME (default google-chrome). Output on stdout; the screenshot directory is
// printed and kept (remove it after looking).
import { readFileSync, writeFileSync, mkdtempSync, existsSync, rmSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import path from "node:path";

const here = path.dirname(new URL(import.meta.url).pathname);
const htmlPath = path.join(here, "..", "dec_player.html");
const work = mkdtempSync(path.join(process.env.TMPDIR || tmpdir(), "v-"));
let checks = 0, bad = 0;
const cmp = (ok, msg) => { checks++; if (!ok) { bad++; if (bad < 30) console.log("FAIL " + msg); } };

// ---------------- static ----------------
const html = readFileSync(htmlPath, "utf8");
const NSU = '"http://www.w3.org/2000/svg"';
cmp(html.split(NSU).length - 1 === 1, "SVG namespace string once");
const html2 = html.split(NSU).join('""');
for (const re of [/https?:\/\//i, /<link\b/i, /\bsrc\s*=/i, /@import/i, /\bfetch\s*\(/, /XMLHttpRequest/, /\burl\s*\(/i])
  cmp(!re.test(html2), "external reference " + re);
const m = html.match(/const DATA = ([\s\S]*?);\nconst SCH/);
cmp(!!m, "embedded DATA found");
const data = JSON.parse(m[1].replace(/<\\\//g, "</"));
const script = html.slice(html.indexOf("<script>") + 8, html.lastIndexOf("</script>"));
writeFileSync(path.join(work, "page.js"), script);
const nc = spawnSync(process.execPath, ["--check", "page.js"], { cwd: work, encoding: "utf8" });
cmp(nc.status === 0, "node --check page.js: " + nc.stderr);
console.log(`STATIC checks ${checks} mismatches ${bad}; HTML ${html.length} chars`);

const S = {}; data.schema.steps.forEach((f, i) => { S[f] = i; });
const W = {}; data.schema.writes.forEach((f, i) => { W[f] = i; });
const hexbit = (h, i) => { const d = h.length - 1 - (i >> 2); return d < 0 ? 0 : (parseInt(h[d], 16) >> (i & 3)) & 1; };
const popMask = (h, n, f) => { let c = 0; for (let i = 0; i < n; i++) if (f(i)) c++; return c; };

// ---------------- headless Chrome ----------------
const profile = path.join(work, "prof");
const chrome = spawn(process.env.CHROME || "google-chrome", ["--headless=new", "--disable-gpu", "--no-first-run",
  "--no-default-browser-check", "--remote-debugging-port=0", "--user-data-dir=" + profile,
  "--window-size=1300,1000", "about:blank"], { stdio: "ignore" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function main() {
  const portFile = path.join(profile, "DevToolsActivePort");
  for (let i = 0; i < 600 && !existsSync(portFile); i++) await sleep(100);
  const port = readFileSync(portFile, "utf8").split("\n")[0];
  const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener("open", r));
  let id = 0;
  const pending = new Map(), errors = [];
  ws.addEventListener("message", (e) => {
    const q = JSON.parse(e.data);
    if (q.id && pending.has(q.id)) { pending.get(q.id)(q); pending.delete(q.id); }
    if (q.method === "Runtime.exceptionThrown") errors.push(q.params.exceptionDetails.text + " " + (q.params.exceptionDetails.exception?.description || ""));
    if (q.method === "Runtime.consoleAPICalled" && q.params.type === "error") errors.push("console.error " + JSON.stringify(q.params.args));
    if (q.method === "Log.entryAdded" && q.params.entry.level === "error") errors.push("log " + q.params.entry.text);
  });
  const send = (method, params = {}) => new Promise((r) => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
  const ev = async (expr) => {
    const r = await send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true });
    if (r.result?.exceptionDetails) throw new Error("eval: " + JSON.stringify(r.result.exceptionDetails));
    return r.result.result.value;
  };
  await send("Runtime.enable"); await send("Log.enable"); await send("Page.enable");
  await send("Page.navigate", { url: "file://" + path.resolve(htmlPath) });
  await sleep(1500);
  await ev(`window.__t = {
    sel(id, v) { const s = document.getElementById(id); s.value = v; s.dispatchEvent(new Event('change')); },
    pos(p) { const s = document.getElementById('scrub'); s.value = p; s.dispatchEvent(new Event('input')); },
    key(k) { document.dispatchEvent(new KeyboardEvent('keydown', { key: k, code: k === ' ' ? 'Space' : k, bubbles: true })); },
    dd(name) { const d = Array.from(document.querySelectorAll('#detail dt')).find(x => x.textContent === name); return d ? d.nextElementSibling.textContent : null; },
    cells(fill) { return Array.from(document.querySelectorAll('#bm rect')).filter(r => r.getAttribute('fill') === fill && r.querySelector('title')).map(r => r.querySelector('title').textContent.split(',').slice(0, 2).join(',')); },
    state() {
      return {
        pos: document.getElementById('pos').textContent,
        rd: this.cells('var(--rd)'), wr: this.cells('var(--wr)'),
        pend: Array.from(document.querySelectorAll('#bm rect')).filter(r => !r.querySelector('title') && r.getAttribute('visibility') === 'visible').length,
        live: Array.from(document.querySelectorAll('#qr rect')).filter(r => r.getAttribute('fill') === 'var(--live)').length,
        def: Array.from(document.querySelectorAll('#qr rect')).filter(r => r.getAttribute('fill') === 'var(--def)').length,
        wtext: this.dd('이 cycle 쓰기'), evt: this.dd('사건'), max: +document.getElementById('scrub').max,
      };
    },
  }; true`);
  cmp((await ev(`document.title`)) === "LDPC Decoder Player", "title");
  cmp((await ev(`document.getElementById('scene').options.length`)) === data.scenes.length, "scene options");
  for (let k = 0; k < data.scenes.length; k++) {
    const sc = data.scenes[k], N = sc.steps.length, NB = sc.code.NB, QD = sc.hdr.QD;
    await ev(`__t.sel('scene', ${k}); __t.sel('smode', 'cyc'); true`);
    let nact = 0;
    for (let i = 0; i < N; i++) {
      const st = sc.steps[i], c = st[S.c], w = sc.writes[c];
      if (st[S.go] || w) nact++;
      const r = await ev(`__t.pos(${i}); __t.state()`);
      cmp(r.max === N - 1, `${sc.id} scrub max`);
      cmp(r.pos === `cycle ${c}  (step ${i + 1} / ${N})`, `${sc.id} ${i} counter ${r.pos}`);
      const wantRd = st[S.go] ? [`layer ${st[S.r]}, 열 ${st[S.col]}`] : [];
      cmp(JSON.stringify(r.rd) === JSON.stringify(wantRd), `${sc.id} cycle ${c} read cell ${r.rd} want ${wantRd}`);
      const wantWr = w ? [`layer ${w[W.r]}, 열 ${w[W.col]}`] : [];
      cmp(JSON.stringify(r.wr) === JSON.stringify(wantWr), `${sc.id} cycle ${c} write cell ${r.wr} want ${wantWr}`);
      cmp(r.pend === popMask(st[S.sb], NB, (b) => hexbit(st[S.sb], b)), `${sc.id} cycle ${c} pending bars ${r.pend}`);
      cmp(r.def === popMask(st[S.qdef], QD, (b) => hexbit(st[S.qdef], b)) &&
          r.live === popMask(st[S.qlive], QD, (b) => hexbit(st[S.qlive], b) && !hexbit(st[S.qdef], b)),
          `${sc.id} cycle ${c} Q ring live ${r.live} def ${r.def}`);
      if (w) cmp(r.wtext.includes(`hard 변화 ${w[W.ndlt]} lane`), `${sc.id} cycle ${c} write text ${r.wtext}`);
      const d = sc.iters.find((x) => x.dec === c);
      cmp(!!d === r.evt.includes("ET 판정"), `${sc.id} cycle ${c} decision event ${r.evt}`);
      if (d) cmp(r.evt.includes(d.stop ? "정지" : (sc.cws[d.k].dec === c ? "상한 도달" : "계속")), `${sc.id} cycle ${c} verdict ${r.evt}`);
    }
    await ev(`__t.sel('smode', 'act'); true`);
    cmp((await ev(`+document.getElementById('scrub').max`)) === nact - 1, `${sc.id} act steps ${nact}`);
    await ev(`__t.sel('smode', 'bnd'); true`);
    const nb = await ev(`+document.getElementById('scrub').max + 1`);
    cmp(nb >= sc.iters.length * 2 && nb < 100, `${sc.id} boundary steps ${nb}`);
    console.log(`${sc.id}: ${N} cycle steps, ${nact} read/write steps, ${nb} boundary steps`);
  }
  // keyboard and play
  await ev(`__t.sel('scene', 0); __t.sel('smode', 'cyc'); __t.pos(10); true`);
  const N0 = data.scenes[0].steps.length, c0 = data.scenes[0].c0;
  const posTxt = (i) => `cycle ${data.scenes[0].steps[i][S.c]}  (step ${i + 1} / ${N0})`;
  cmp((await ev(`__t.key('ArrowRight'); document.getElementById('pos').textContent`)) === posTxt(11), "ArrowRight");
  cmp((await ev(`__t.key('ArrowLeft'); __t.key('ArrowLeft'); document.getElementById('pos').textContent`)) === posTxt(9), "ArrowLeft");
  cmp((await ev(`__t.key('End'); document.getElementById('pos').textContent`)) === posTxt(N0 - 1), "End");
  cmp((await ev(`__t.key('Home'); document.getElementById('pos').textContent`)) === posTxt(0), "Home");
  await ev(`__t.sel('speed', '30'); __t.key(' '); true`);
  await sleep(1000);
  const played = await ev(`__t.key(' '); +document.getElementById('scrub').value`);
  cmp(played > 10 && played < 60, `play 1 s at 30 step/s reached step ${played}`);
  cmp(c0 > 0, "window start");

  // layout and themes
  const views = [["wide-light", 1300, "light"], ["wide-dark", 1300, "dark"], ["w400-light", 400, "light"], ["w400-dark", 400, "dark"]];
  for (const [name, wd, theme] of views) {
    await send("Emulation.setDeviceMetricsOverride", { width: wd, height: 900, deviceScaleFactor: 1, mobile: wd < 600 });
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: theme }] });
    for (const [k, p] of [[0, 850], [1, 150]]) {
      await ev(`__t.sel('scene', ${k}); __t.sel('smode', 'cyc'); __t.pos(${p}); true`);
      await sleep(150);
      const o = await ev(`({ sw: document.documentElement.scrollWidth, cw: document.documentElement.clientWidth, bg: getComputedStyle(document.body).backgroundColor, fg: getComputedStyle(document.body).color })`);
      cmp(o.sw <= o.cw, `${name} scene ${k} horizontal overflow ${o.sw} > ${o.cw}`);
      const shot = await send("Page.captureScreenshot", { format: "png", captureBeyondViewport: true });
      writeFileSync(path.join(work, `${name}-s${k}.png`), Buffer.from(shot.result.data, "base64"));
      console.log(`screenshot ${name} scene ${k}: body bg ${o.bg} fg ${o.fg}`);
    }
  }
  cmp(errors.length === 0, "page errors: " + errors.join(" | "));
  console.log(`RENDER+STATIC checks ${checks} mismatches ${bad}; screenshots in ${work}`);
  ws.close();
}

main().catch((e) => { console.log("ERROR " + e.stack); bad++; }).finally(async () => {
  chrome.kill("SIGTERM");
  await sleep(500);
  try { rmSync(profile, { recursive: true, force: true }); } catch (e) { /* best effort */ }
  process.exit(bad ? 1 : 0);
});
