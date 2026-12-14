// A scripted session of the built app in a browser, with every request it sends written down: to show that a change
// leaves what the app asks the engine (and everyone else) as it was (stream H, docs/dach/app-identity.md).
//
//   node tools/dach/app-session.mjs run <dist> --engine http://127.0.0.1:8101 --out before.json [--clock 2026-12-10T10:00]
//                                      [--session swiss|abroad] [--query 'regions=ch,de,at'] [--shots <dir>] [--headed]
//   node tools/dach/app-session.mjs compare before.json after.json
//
// run: serves <dist> (a build: npm run build) on a port of this machine, opens it in Chromium with the engine given
// (?kante=, which the app follows only to this machine) and the clock set (?clock=, Swiss time: the reference
// engine's timetable ends 2026-12-12), and goes through the session's steps. Each request is kept with the step it
// was sent in: for the engine its call and its message (the bytes), for every other host its address.
// compare: the engine's calls step by step, each message read with the API's schema (src/gen) and compared field
// by field, but for the times that are "now" (the clock runs on: they differ by the seconds a step took) and the box
// the live vehicles are asked for (the view of a map that is moving); and the
// other hosts' addresses as sets (map tiles come in the order the map asks for them). Exit code 1 on a difference.
//
// Needs playwright-core and a Chromium: PLAYWRIGHT_DIR (a folder with it in its node_modules; default ~/dach-h/pw)
// and CHROMIUM (default: Playwright's own download, the newest in its folder). Never Microsoft Edge.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';

const args = process.argv.slice(2);
const opt = (name, dflt = null) => { const i = args.indexOf('--' + name); return i < 0 ? dflt : args[i + 1]; };
const has = (name) => args.includes('--' + name);

// ------------------------------------------------------------------ compare
if (args[0] === 'compare') {
  const { fromBinary, toJson } = await import('@bufbuild/protobuf');
  const pb = await import('../../src/gen/kante/v1/engine_pb.js');
  const schemas = Object.fromEntries(pb.Engine.methods.map((m) => [m.name, m.input]));
  const read = (file) => JSON.parse(fs.readFileSync(file, 'utf8'));
  const [a, b] = [read(args[1]), read(args[2])];
  /** A message as JSON, the times that are "now" left out. */
  const message = (r, clock) => {
    const bytes = Buffer.from(r.body, 'base64');
    let json;
    try { json = toJson(schemas[r.call], fromBinary(schemas[r.call], bytes.subarray(5))); } catch (e) { return { undecoded: r.body }; }
    const now = (v) => (typeof v === 'number' && Math.abs(v - clock) < 6 * 3600 ? '<now>' : v);
    for (const k of ['time', 't']) if (k in json) json[k] = now(json[k]);
    // (the vehicles are asked for the box the map shows at that moment, which a moving map changes from run to run)
    if (/Vehicles$/.test(r.call) && json.bbox) json.bbox = '<the view>';
    return json;
  };
  let diffs = 0;
  const say = (line) => { diffs++; console.log('  DIFF  ' + line); };
  const steps = [...new Set([...a.steps, ...b.steps].map((s) => s.name))];
  for (const name of steps) {
    const [sa, sb] = [a, b].map((x) => x.steps.find((s) => s.name === name));
    if (!sa || !sb) { say(name + ': the step is in one run only'); continue; }
    if (JSON.stringify(sa.saw) !== JSON.stringify(sb.saw)) say(name + ': what the page showed: ' + JSON.stringify(sa.saw) + ' / ' + JSON.stringify(sb.saw));
    // the engine's calls: each call's messages in order; those asked again by the clock (vehicles, due, the meta, a
    // trip's live times) as sets
    const TIMED = new Set(['Vehicles', 'StreamVehicles', 'Due', 'GetMeta', 'GetTrip', 'Match']);
    const calls = (s, clock) => {
      const by = {};
      for (const r of s.requests.filter((r) => r.engine)) (by[r.call] ||= []).push(JSON.stringify(message(r, clock)));
      for (const c of Object.keys(by)) if (TIMED.has(c)) by[c] = [...new Set(by[c])].sort();
      return by;
    };
    const [ca, cb] = [calls(sa, a.clock), calls(sb, b.clock)];
    for (const c of new Set([...Object.keys(ca), ...Object.keys(cb)])) {
      const [la, lb] = [ca[c] || [], cb[c] || []];
      if (JSON.stringify(la) === JSON.stringify(lb)) continue;
      say(name + ': ' + c + ' (' + la.length + ' / ' + lb.length + ')');
      for (const m of la.filter((m) => !lb.includes(m)).slice(0, 4)) console.log('        only before: ' + m.slice(0, 400));
      for (const m of lb.filter((m) => !la.includes(m)).slice(0, 4)) console.log('        only after:  ' + m.slice(0, 400));
    }
    // every other host: the addresses, as sets (the app's own files go by their content's hash: left out)
    const others = (s) => [...new Set(s.requests.filter((r) => !r.engine && !r.own).map((r) => r.url))].sort();
    const [oa, ob] = [others(sa), others(sb)];
    const onlyA = oa.filter((u) => !ob.includes(u)), onlyB = ob.filter((u) => !oa.includes(u));
    // (map tiles and ranges of a map font depend on when the map asked and what it had to letter: one in one run
    // only is said, not counted)
    const tile = (u) => /\/\d+\/\d+\/\d+(\.\w+)?(\?.*)?$/.test(u) || /\/fonts\/[^?]*\/\d+-\d+\.pbf(\?.*)?$/.test(u);
    for (const u of onlyA.filter((u) => !tile(u))) say(name + ': only before: ' + u);
    for (const u of onlyB.filter((u) => !tile(u))) say(name + ': only after:  ' + u);
    const tiles = onlyA.filter(tile).length + onlyB.filter(tile).length;
    const n = Object.values(ca).reduce((s, l) => s + l.length, 0);
    console.log('  ' + name + ': ' + n + ' engine messages in ' + Object.keys(ca).length + ' calls (' + Object.keys(ca).sort().join(', ') + '), ' + oa.length + ' other addresses' + (tiles ? ', ' + tiles + ' map tiles in one run only' : ''));
  }
  console.log(diffs ? '\n' + diffs + ' differences' : '\nThe same requests in both runs.');
  process.exit(diffs ? 1 : 0);
}

// ------------------------------------------------------------------ run
if (args[0] !== 'run' || !args[1]) { console.error('Usage: see the head of this file'); process.exit(2); }
const DIST = path.resolve(args[1]);
const ENGINE = (opt('engine', 'http://127.0.0.1:8101')).replace(/\/+$/, '');
const CLOCK = opt('clock', '2026-12-10T10:00');
const SESSION = opt('session', 'swiss');
const OUT = opt('out', 'session.json');
const SHOTS = opt('shots');
const require = createRequire((process.env.PLAYWRIGHT_DIR || path.join(os.homedir(), 'dach-h', 'pw')) + '/');
const { chromium } = require('playwright-core');
function chromiumPath() {
  if (process.env.CHROMIUM) return process.env.CHROMIUM;
  const dir = path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), '.cache'), 'ms-playwright');
  const newest = fs.readdirSync(dir).filter((d) => /^chromium-\d+$/.test(d)).sort((x, y) => Number(y.split('-')[1]) - Number(x.split('-')[1]))[0];
  for (const exe of ['chrome-win64/chrome.exe', 'chrome-win/chrome.exe', 'chrome-linux/chrome', 'chrome-linux64/chrome']) {
    if (fs.existsSync(path.join(dir, newest, exe))) return path.join(dir, newest, exe);
  }
  throw new Error('no Chromium under ' + dir + ': set CHROMIUM');
}

const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json',
  '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.wasm': 'application/wasm', '.webmanifest': 'application/manifest+json',
  '.bin': 'application/octet-stream', '.map': 'application/json', '.woff2': 'font/woff2', '.ico': 'image/x-icon' };
const server = http.createServer((req, res) => {
  const rel = decodeURIComponent(new URL(req.url, 'http://x').pathname).replace(/\/$/, '/index.html');
  const file = path.join(DIST, rel);
  if (!file.startsWith(DIST) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404).end(); return; }
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-cache' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((ok) => server.listen(Number(opt('port', 0)), '127.0.0.1', ok));
const SITE = 'http://127.0.0.1:' + server.address().port;

const browser = await chromium.launch({ executablePath: chromiumPath(), headless: !has('headed'),
  args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--enable-webgl'] });
const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2, locale: 'en-GB', serviceWorkers: 'block' });
const page = await ctx.newPage();
const steps = [];
let step = null;
const errors = [];
page.on('pageerror', (e) => errors.push(String(e)));
page.on('console', (m) => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) errors.push(m.text().slice(0, 300)); });
page.on('request', (r) => {
  if (!step) return;
  const url = r.url();
  if (url.startsWith('data:') || url.startsWith('blob:')) return;
  if (url.startsWith(ENGINE + '/kante.v1.Engine/')) {
    const body = r.postDataBuffer();
    step.requests.push({ engine: true, call: url.split('/').pop(), body: body ? body.toString('base64') : '' });
  } else if (url.startsWith(ENGINE + '/')) step.requests.push({ url: url.slice(ENGINE.length), tile: true });
  else if (url.startsWith(SITE)) step.requests.push({ own: true, url: url.slice(SITE.length) });
  else step.requests.push({ url });
});
/** No request under way for "quiet" ms (the engine's stream of vehicles and the map's tiles included). */
async function settled(quiet = 1500, max = 25000) {
  let pending = 0, last = Date.now();
  const on = () => { pending++; last = Date.now(); }, off = () => { pending = Math.max(0, pending - 1); last = Date.now(); };
  page.on('request', on); page.on('requestfinished', off); page.on('requestfailed', off);
  const t0 = Date.now();
  while (Date.now() - t0 < max && !(pending === 0 && Date.now() - last >= quiet)) await page.waitForTimeout(100);
  page.off('request', on); page.off('requestfinished', off); page.off('requestfailed', off);
}
async function run(name, fn) {
  step = { name, requests: [], saw: null };
  steps.push(step);
  try { step.saw = (await fn()) ?? null; } catch (e) { step.saw = { failed: String(e).slice(0, 300) }; }
  await settled();
  if (SHOTS) { fs.mkdirSync(SHOTS, { recursive: true }); await page.screenshot({ path: path.join(SHOTS, String(steps.length).padStart(2, '0') + '-' + name.replace(/[^\w]+/g, '-') + '.png') }); }
  console.log('  ' + name + ': ' + step.requests.filter((r) => r.engine).length + ' engine, ' + step.requests.filter((r) => !r.engine && !r.own).length + ' others; saw ' + JSON.stringify(step.saw).slice(0, 200));
}
const mapIdle = () => page.waitForFunction(() => window.map && window.map.loaded() && window.map.areTilesLoaded() && !window.map.isMoving(), null, { timeout: 60000, polling: 100 }).catch(() => {});
const jump = async (center, zoom) => { await page.evaluate(([c, z]) => window.map.jumpTo({ center: c, zoom: z, pitch: 0, bearing: 0 }), [center, zoom]); await mapIdle(); };
/** What a stop's card says: its name, its kind, how many departures. */
const board = async () => {
  await page.waitForFunction(() => { const b = document.querySelector('.pf-box'); return b && (b.querySelector('.pf-row') || !/Loading/.test(b.querySelector('.pf-note')?.textContent || '')); }, null, { timeout: 20000, polling: 100 });
  return page.evaluate(() => { const b = document.querySelector('.pf-box'); return { name: b.querySelector('.pf-name b')?.textContent, kind: b.querySelector('.pf-name small')?.textContent, rows: b.querySelectorAll('.pf-row').length, note: b.querySelector('.pf-note')?.textContent || '',
    first: b.querySelector('.pf-row .pf-to')?.textContent || '', places: [...b.querySelectorAll('.pf-row .pf-pl')].slice(0, 3).map((x) => x.textContent) }; });
};
const closeCard = async () => { await page.keyboard.press('Escape'); await page.evaluate(() => { if (document.querySelector('.pf-box')) history.back(); }); await page.waitForTimeout(400); };
const typeTo = async (text) => {
  await page.evaluate(() => { const q = document.getElementById('q'); q.focus(); });
  await page.fill('#q', text);
  await page.waitForFunction(() => document.querySelectorAll('#results li[role=option]').length > 0 && !/Searching/.test(document.getElementById('results').textContent || ''), null, { timeout: 15000, polling: 100 }).catch(() => {});
  await settled(1200, 8000);
  return page.evaluate(() => [...document.querySelectorAll('#results li[role=option] .title')].slice(0, 3).map((x) => x.textContent));
};
const journeyShown = async () => {
  await page.waitForFunction(() => /\d/.test(document.getElementById('jDep')?.textContent || '') || /No public|could not|isn't available|No route|no longer offered/.test(document.body.textContent || ''), null, { timeout: 40000, polling: 100 });
  await settled(2000, 30000);
  return page.evaluate(() => ({ dep: document.getElementById('jDep')?.textContent, arr: document.getElementById('jArr')?.textContent,
    lines: [...document.querySelectorAll('#journey .badge')].slice(0, 6).map((x) => x.textContent),
    said: /no longer offered/.test(document.body.textContent || '') ? 'no longer offered' : '' }));
};
const endTrip = async () => { await page.evaluate(() => document.getElementById('tripClose')?.click()); await page.waitForTimeout(600); await page.fill('#q', '').catch(() => {}); await page.evaluate(() => document.activeElement && document.activeElement.blur()); };
/** A finger's tap on the first element a selector finds: at its left, on its first line (a row's name, not the link under it). */
const tapEl = async (selector) => {
  const at = await page.evaluate((s) => { const r = document.querySelector(s)?.getBoundingClientRect(); return r && r.width ? { x: r.left + Math.min(14, r.width / 2), y: r.top + Math.min(12, r.height / 2) } : null; }, selector);
  if (!at) throw new Error('nothing at ' + selector);
  await page.touchscreen.tap(at.x, at.y);
};
/** A tap on what the map draws at a place: the first feature of these layers nearest to it. */
const tapFeature = async (pick) => {
  const at = await page.evaluate(pick);
  if (!at) throw new Error('nothing to tap');
  await page.mouse.click(at.x, at.y);
  return at.what;
};

// (intro=0: no introduction on this first visit)
const query = new URLSearchParams({ kante: ENGINE, clock: CLOCK, intro: '0' });
for (const [k, v] of new URLSearchParams(opt('query', '') || '')) query.set(k, v);
const home = SITE + '/?' + query;

const SESSIONS = {
  // Switzerland: what the app did before it knew other countries
  swiss: async () => {
    await run('first view', async () => { await page.goto(home); await mapIdle(); await settled(3000, 40000); return page.evaluate(() => ({ zoom: Math.round(window.map.getZoom() * 10) / 10, centre: window.map.getCenter().toArray().map((v) => Math.round(v * 1e3) / 1e3) })); });
    await run('board by the widget link', async () => { await page.evaluate(() => { location.hash = '#go=board&id=8507000'; }); return board(); });
    await run('close', closeCard);
    await run('platform dot at Zürich HB', async () => {
      await jump([8.5368, 47.3786], 17.4);
      await page.waitForFunction(() => window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length > 0, null, { timeout: 30000, polling: 100 });
      const what = await tapFeature(() => { const m = window.map, c = m.project(m.getCenter());
        const fs = m.queryRenderedFeatures({ layers: ['platform-dot'] }).filter((f) => f.properties.ref).map((f) => ({ f, p: m.project(f.geometry.coordinates) })).filter((x) => x.p.y > 150 && x.p.y < 760 && x.p.x > 20 && x.p.x < 370)
          .sort((a, b) => a.f.properties.ref.localeCompare(b.f.properties.ref, 'en', { numeric: true }) || a.p.dist(c) - b.p.dist(c));
        const r = m.getCanvas().getBoundingClientRect();
        return fs.length ? { x: r.left + fs[0].p.x, y: r.top + fs[0].p.y, what: fs[0].f.properties } : null; });
      return { tapped: what, ...(await board()) };
    });
    await run('close 2', closeCard);
    await run('a stop of the base map', async () => {
      await jump([7.4475, 46.9478], 15.6); // Bern, Zytglogge
      const what = await tapFeature(() => { const m = window.map, c = m.project(m.getCenter());
        const layers = m.getStyle().layers.filter((l) => l['source-layer'] === 'poi').map((l) => l.id);
        const fs = m.queryRenderedFeatures({ layers }).filter((f) => f.geometry.type === 'Point' && Number(f.properties.station_id) > 0).map((f) => ({ f, p: m.project(f.geometry.coordinates) }))
          .filter((x) => x.p.y > 200 && x.p.y < 700).sort((a, b) => a.p.dist(c) - b.p.dist(c));
        const r = m.getCanvas().getBoundingClientRect();
        return fs.length ? { x: r.left + fs[0].p.x, y: r.top + fs[0].p.y, what: { station_id: fs[0].f.properties.station_id, name: fs[0].f.properties.name } } : null; });
      return { tapped: what, ...(await board()) };
    });
    await run('close 3', closeCard);
    await run('search', async () => { await jump([7.4391, 46.9490], 14); return typeTo('Zürich HB'); });
    await run('trip to the station', async () => { await tapEl('#results li[role=option]:not(.on-map) .title'); return journeyShown(); });
    await run('end the trip', endTrip);
    await run('departures from a search row', async () => { await typeTo('Bern, Zytglogge'); await tapEl('#results .row-board'); return board(); });
    await run('close 4', async () => { await closeCard(); await page.fill('#q', '').catch(() => {}); });
    await run('a shared link', async () => {
      // (a link as the app writes it: #r=, to Zürich HB by the engine's id, from Bern)
      const at = Math.floor(Date.parse(CLOCK + ':00+01:00') / 1000).toString(36);
      await page.goto(SITE + '/?' + query + '#r=d' + at + '~~Bern~Train~Z%C3%BCrich+HB~Train~st:Parentch:1:sloid:3000~7.439129~46.948831~8.540212~47.378176');
      await mapIdle();
      return journeyShown();
    });
    await run('a station abroad in the Swiss timetable', async () => {
      // (Konstanz, which the Swiss timetable knows by its UIC number: a link to it, as the app writes it)
      await page.goto(home); await mapIdle();
      const at = Math.floor(Date.parse(CLOCK + ':00+01:00') / 1000).toString(36);
      await page.goto(SITE + '/?' + query + '#r=d' + at + '~~Z%C3%BCrich+HB~Train~Konstanz~Train,+Bus~st:Parent8014586~8.540212~47.378176~9.177315~47.658752');
      await mapIdle();
      return journeyShown();
    });
  },
};
if (!SESSIONS[SESSION]) { console.error('No session ' + SESSION); process.exit(2); }
console.log(SESSION + ' session of ' + DIST + ' against ' + ENGINE + ' at ' + CLOCK);
await SESSIONS[SESSION]();
step = null;
fs.writeFileSync(OUT, JSON.stringify({ dist: DIST, engine: ENGINE, clock: Math.floor(Date.parse(CLOCK + ':00+01:00') / 1000), session: SESSION, errors, steps }));
if (errors.length) console.log('page errors:\n  ' + [...new Set(errors)].slice(0, 12).join('\n  '));
await browser.close();
server.close();
