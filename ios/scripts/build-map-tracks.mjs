// How the web app's map goes with the fingers, frame by frame: what MapHand and MapGlide (Santiago/Map/Model) are held against.
//
//   CHROME=<chrome or chromium> node ios/scripts/build-map-tracks.mjs     (after `npm ci`)
//       writes SantiagoTests/Fixtures/map-tracks.json; without CHROME the newest one Playwright has installed
//
// The page is the web's own map (src/app/map.ts, with its limits and its rule for twisting) on MapLibre GL JS as it is installed, on a phone's screen.
// Touches are made up here and given to it as the browser would, and the clock is ours: each frame is drawn when it is due and the camera written down.
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { homedir, tmpdir } from "node:os";
import { dirname, extname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const chrome = process.env.CHROME ?? (() => {
  const at = [join(homedir(), "AppData/Local/ms-playwright"), join(homedir(), "Library/Caches/ms-playwright"), join(homedir(), ".cache/ms-playwright")].find(existsSync);
  const all = at ? readdirSync(at).filter((d) => /^chromium-\d/.test(d)).sort().reverse() : [];
  return all.flatMap((d) => ["chrome-win64/chrome.exe", "chrome-win/chrome.exe", "chrome-linux/chrome", "chrome-mac/Chromium.app/Contents/MacOS/Chromium"].map((f) => join(at, d, f))).find(existsSync);
})();
if (!chrome) throw new Error("no Chrome: say where one is with CHROME=…");

/** Runs in the page. */
async function page() {
  const { map, setNow } = await import("/map.js");
  await new Promise((ok) => (map.loaded() ? ok() : map.once("load", ok)));
  const canvas = map.getCanvas(), FRAME = 1000 / 60, BERN = [7.4474, 46.948], round = (v, n) => Number(v.toFixed(n));
  window.requestAnimationFrame = () => 0; // (only the frames below)
  let now = 1000, down = [];
  const camera = () => { const c = map.getCenter(); return [round(c.lng, 8), round(c.lat, 8), round(map.getZoom(), 6), round(map.getBearing(), 5), round(map.getPitch(), 5)]; };
  function touch(kind, at, list) {
    const box = canvas.getBoundingClientRect(), was = down;
    down = list;
    const all = list.map(([identifier, x, y]) => new Touch({ identifier, target: canvas, clientX: box.left + x, clientY: box.top + y }));
    const e = new TouchEvent(`touch${kind}`, { bubbles: true, cancelable: true, touches: all, targetTouches: all,
      changedTouches: kind === "end" ? was.filter((w) => !list.some((l) => l[0] === w[0])).map(([identifier, x, y]) => new Touch({ identifier, target: canvas, clientX: box.left + x, clientY: box.top + y })) : all });
    Object.defineProperty(e, "timeStamp", { value: at });
    canvas.dispatchEvent(e);
  }
  // Fingers from place to place: `ways` has for each finger [id, comes at, [x, y], …[after ms, x, y]] and goes evenly between them; one sample every 8 ms.
  function fingers(...ways) {
    const out = [], ends = ways.map((w) => w.slice(3).reduce((t, s) => t + s[0], w[1])), last = Math.max(...ends);
    const at = (w, t) => {
      let from = w[1], [x, y] = w[2];
      for (const [d, nx, ny] of w.slice(3)) { if (t <= from + d) { const k = d ? (t - from) / d : 1; return [x + (nx - x) * k, y + (ny - y) * k]; } [from, x, y] = [from + d, nx, ny]; }
      return [x, y];
    };
    let there = [];
    const marks = [...new Set([...ways.map((w) => w[1]), ...ends, ...Array.from({ length: Math.floor(last / 8) }, (_, k) => k * 8 + 3)])].sort((a, b) => a - b);
    for (const t of marks) {
      const on = ways.filter((w, i) => t >= w[1] && t < ends[i]), list = on.map((w) => [w[0], ...at(w, t).map((v) => round(v, 3))]);
      const came = on.some((w) => !there.includes(w[0])), went = there.some((id) => !on.some((w) => w[0] === id));
      if (went) out.push([t, "end", list.filter((l) => there.includes(l[0]))]);
      if (came) out.push([t, "start", list]);
      if (!came && !went && list.length) out.push([t, "move", list]);
      there = on.map((w) => w[0]);
    }
    return out;
  }
  const flat = { center: BERN, zoom: 15, bearing: 0, pitch: 0, padding: { top: 0, bottom: 0, left: 0, right: 0 } };
  const sheet = { top: 60, bottom: 280, left: 0, right: 0 }, tilted = { ...flat, bearing: 30, pitch: 45 };
  const SCENES = {
    "a fling": [flat, fingers([1, 0, [300, 600], [120, 180, 300]])],
    "a slow drag": [flat, fingers([1, 0, [200, 400], [400, 260, 440]])],
    "a drag that stops first": [flat, fingers([1, 0, [300, 600], [100, 200, 400], [220, 200, 400]])],
    "a touch that trembles": [flat, fingers([1, 0, [200, 400], [80, 201.5, 401]])],
    "a pinch in": [flat, fingers([1, 0, [100, 300], [160, 170, 390]], [2, 0, [300, 560], [160, 230, 470]])],
    "a pinch out": [flat, fingers([1, 0, [180, 400], [150, 80, 260]], [2, 0, [230, 460], [150, 330, 600]])],
    "a pinch, one finger first": [flat, fingers([1, 0, [180, 400], [150, 90, 280]], [2, 24, [230, 460], [90, 320, 580]])],
    "a slow pinch": [flat, fingers([1, 0, [180, 400], [600, 120, 330]], [2, 0, [230, 460], [600, 300, 540]])],
    "a twist": [flat, fingers([1, 0, [100, 440], [90, 140, 330], [90, 230, 300]], [2, 0, [300, 440], [90, 260, 550], [90, 170, 580]])],
    "a twist too small": [flat, fingers([1, 0, [100, 440], [150, 104, 412]], [2, 0, [300, 440], [150, 296, 468]])],
    "a pinch that turns a little": [flat, fingers([1, 0, [180, 440], [100, 110, 425], [100, 90, 330]], [2, 0, [230, 440], [100, 300, 455], [100, 320, 550]])],
    "two fingers drag": [flat, fingers([1, 0, [120, 500], [150, 150, 300]], [2, 0, [260, 520], [150, 290, 320]])],
    "a second finger on the way": [flat, fingers([1, 0, [200, 600], [80, 200, 520], [160, 200, 400]], [2, 80, [300, 500], [160, 330, 260]])],
    "a third finger": [flat, fingers([1, 0, [120, 500], [200, 100, 380]], [2, 0, [260, 520], [200, 300, 600]], [3, 60, [200, 300], [100, 220, 340]])],
    "a tap with two fingers": [flat, fingers([1, 0, [150, 400], [70, 151, 400]], [2, 12, [260, 480], [50, 260, 481]])],
    "a tap, then a drag": [flat, [...fingers([1, 0, [200, 400], [60, 200, 400]]), ...fingers([2, 0, [204, 402], [250, 204, 560]]).map(([t, k, l]) => [t + 200, k, l])]],
    "a finger stops the fling": [flat, [...fingers([1, 0, [300, 600], [120, 180, 300]]), ...fingers([2, 0, [200, 400], [90, 200, 400]]).map(([t, k, l]) => [t + 260, k, l])]],
    "a fling of the tilted map": [tilted, fingers([1, 0, [300, 600], [120, 180, 300]])],
    "a pinch on the tilted map": [tilted, fingers([1, 0, [100, 300], [160, 60, 230]], [2, 0, [300, 560], [160, 330, 640]])],
    "a pinch over the sheet": [{ ...flat, padding: sheet }, fingers([1, 0, [180, 300], [150, 80, 160]], [2, 0, [230, 360], [150, 330, 500]])],
    "two fingers tilt": [{ ...flat, tilts: true }, fingers([1, 0, [120, 500], [200, 122, 400]], [2, 0, [280, 510], [200, 283, 408]])],
    "two fingers tilt it back": [{ ...tilted, tilts: true }, fingers([1, 0, [120, 400], [150, 122, 520]], [2, 0, [280, 410], [150, 283, 530]])],
    "one finger too late to tilt": [{ ...flat, tilts: true }, fingers([1, 0, [120, 500], [240, 122, 400]], [2, 0, [280, 510], [130, 280, 510], [110, 280, 440]])],
    "to the edge": [{ ...flat, center: [4.72, 48.4], zoom: 9 }, fingers([1, 0, [80, 600], [120, 330, 240]])],
    "out as far as it goes": [{ ...flat, zoom: 7.4 }, fingers([1, 0, [40, 100], [160, 180, 400]], [2, 0, [360, 780], [160, 230, 470]])],
    "north again": [{ ...tilted, bearing: 200 }, [], (m) => m.easeTo({ bearing: 0, pitch: 0, duration: 500 })],
    "over there, nearer": [flat, [], (m) => m.easeTo({ center: [7.452, 46.951], zoom: 16.2, padding: sheet, duration: 600 })],
    "nearer round a place": [flat, [], (m) => m.easeTo({ zoom: 16, around: [7.45, 46.95], duration: 350 })],
    "a flight": [flat, [], (m) => m.flyTo({ center: [7.5886, 47.5476], zoom: 14, bearing: 0, pitch: 0, speed: 1.4 })],
    "a short flight": [{ ...tilted, padding: sheet }, [], (m) => m.flyTo({ center: [7.451, 46.9495], zoom: 18.5, bearing: 0, pitch: 0, padding: { ...sheet, bottom: 420 }, duration: 700 })],
    "a flight on the spot": [flat, [], (m) => m.flyTo({ center: BERN, zoom: 17, duration: 700 })],
    "all of a way": [flat, [], (m) => m.fitBounds([[7.43, 46.94], [8.55, 47.38]], { padding: { top: 90, bottom: 320, left: 40, right: 40 }, maxZoom: 16, duration: 700 })],
    "a finger stops the flight": [flat, fingers([1, 200, [200, 400], [80, 200, 400]]), (m) => m.flyTo({ center: [7.5886, 47.5476], zoom: 14, duration: 900 })],
  };
  const tracks = [];
  for (const [name, [start, touches, go]] of Object.entries(SCENES)) {
    now += 5000;
    setNow(now);
    const { tilts, ...from } = start, edges = map.setPadding(from.padding) && from.padding;
    map.touchPitch[tilts ? "enable" : "disable"]();
    map.jumpTo(from);
    map.redraw();
    const t0 = now, frames = [], last = touches.at(-1)?.[0] ?? 0, before = camera();
    go?.(map);
    let k = 0, still = 0;
    for (let n = 1; still < 3 && n < 400; n++) {
      const at = n * FRAME;
      while (k < touches.length && touches[k][0] <= at) { setNow(t0 + touches[k][0]); touch(touches[k][1], t0 + touches[k][0], touches[k][2]); k++; }
      setNow(now = t0 + at);
      map.redraw();
      frames.push(camera());
      if (at > last + 40 && !map.isMoving() && k === touches.length) still++;
    }
    const p = map.getPadding();
    tracks.push({ name, tilts: !!tilts, edges: [edges.top, edges.left, edges.bottom, edges.right], ends: [p.top, p.left, p.bottom, p.right], start: before, touches, frames });
    await new Promise((ok) => setTimeout(ok, 0)); // (a handler that has fired forgets it then)
  }
  return { width: canvas.clientWidth, height: canvas.clientHeight, frame: FRAME, tracks };
}

const code = await build({ stdin: { contents: `export { map } from "./src/app/map.ts"; export { setNow } from "maplibre-gl";`, resolveDir: root }, bundle: true, write: false, format: "esm", external: ["maplibre-gl"], logLevel: "error" });
const html = `<!doctype html><html><meta name="viewport" content="width=402"><style>:root{--page-bg:#fff}body{margin:0}#map{position:absolute;left:0;top:0;width:402px;height:874px}canvas{position:absolute;left:0;top:0}</style>
<script type="importmap">{"imports":{"maplibre-gl":"/gl/maplibre-gl.mjs"}}</script><div id="map"></div>
<script type="module">const say = (d) => fetch("/done", { method: "POST", body: JSON.stringify(d) });
addEventListener("error", (e) => say({ error: e.message })); addEventListener("unhandledrejection", (e) => say({ error: String(e.reason?.stack ?? e.reason) }));
(${page})().then(say, (e) => say({ error: String(e?.stack ?? e) }));</script></html>`;
const types = { ".mjs": "text/javascript", ".js": "text/javascript", ".css": "text/css" };
let browser;
const answer = await new Promise((ok, no) => {
  const server = createServer((q, a) => {
    const path = new URL(q.url, "http://x").pathname;
    if (process.env.DEBUG) console.error(q.method, path);
    if (path === "/done") { let s = ""; q.on("data", (d) => (s += d)).on("end", () => (a.end(), server.close(), server.closeAllConnections?.(), ok(JSON.parse(s)))); return; }
    if (path === "/") return a.writeHead(200, { "content-type": "text/html" }).end(html);
    if (path === "/map.js") return a.writeHead(200, { "content-type": "text/javascript" }).end(code.outputFiles[0].contents);
    const file = join(root, "node_modules/maplibre-gl/dist", path.replace(/^\/gl\//, ""));
    existsSync(file) && path.startsWith("/gl/") && !path.includes("..") ? a.writeHead(200, { "content-type": types[extname(file)] ?? "text/plain" }).end(readFileSync(file)) : a.writeHead(404).end();
  }).listen(0, "127.0.0.1", () => {
    browser = spawn(chrome, ["--headless=new", "--no-first-run", "--no-sandbox", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--touch-events=enabled", `--user-data-dir=${mkdtempSync(join(tmpdir(), "tracks-"))}`, "--window-size=900,1100", `http://127.0.0.1:${server.address().port}/`], { stdio: "ignore" });
    browser.on("error", no);
  });
  setTimeout(() => no(new Error("no answer from the page")), 25000).unref();
}).finally(() => browser?.kill());
if (answer.error) throw new Error(answer.error);
writeFileSync(join(root, "ios/SantiagoTests/Fixtures/map-tracks.json"), JSON.stringify(answer).replaceAll('{"name"', '\n{"name"') + "\n");
for (const t of answer.tracks) console.log(`${t.name}: ${t.frames.length} frames, ${t.start} → ${t.frames.at(-1)}`);
process.exit(0);
