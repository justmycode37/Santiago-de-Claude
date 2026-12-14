// A scripted session of the built app in a browser, with every request it sends written down: to show that a change
// leaves what the app asks the engine (and everyone else) as it was (stream H, docs/dach/app-identity.md).
//
//   node tools/dach/app-session.mjs run <dist> --engine http://127.0.0.1:8101 --out before.json [--clock 2026-12-10T10:00]
//                                      [--session swiss|stored] [--from <an earlier dist>] [--query 'regions=ch,de,at']
//                                      [--shots <dir>] [--headed] [--real]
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
// The session "stored" is about what the browser and links hold from earlier builds (goal 2): it plans a trip with
// the build of --from (when given), reloads the page under <dist> (the entry of the history, the search history and
// the tab's storage are the earlier build's), then puts what the earlier builds kept (tools/dach/stored-forms.json,
// made by their code) into the browser and opens it and every kind of link. It says for each step which station the
// trip was asked to, and ends with exit code 1 when one is not the one expected.
//
// --real (session abroad): the engine has the countries themselves, not tools/dach/world-dach.mjs's stand-ins: a trip
// to a station abroad starts with trains of the Swiss feed, whose coach order and station board are asked for as
// ever (a trip id without a feed's prefix is the Swiss feed's: engine.proto), and München Hbf has platforms.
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
/** The build being served (the session "stored" starts with an earlier one). */
let root = DIST;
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
  const file = path.join(root, rel);
  if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404).end(); return; }
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-cache' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((ok) => server.listen(Number(opt('port', 0)), '127.0.0.1', ok));
const SITE = 'http://127.0.0.1:' + server.address().port;

const browser = await chromium.launch({ executablePath: chromiumPath(), headless: !has('headed'),
  args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--enable-webgl'] });
const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2, locale: 'en-GB', serviceWorkers: 'block' });
// (the session "stored" plans from where you are: in Bern, by the station)
if (SESSION === 'stored' || SESSION === 'abroad') { await ctx.grantPermissions(['geolocation']); await ctx.setGeolocation({ latitude: 46.9488, longitude: 7.4391, accuracy: 10 }); }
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
const tapFeature = async (pick, arg) => {
  const at = await page.evaluate(pick, arg);
  if (!at) throw new Error('nothing to tap');
  await page.mouse.click(at.x, at.y);
  return at.what;
};

// (intro=0: no introduction on this first visit)
const query = new URLSearchParams({ kante: ENGINE, clock: CLOCK, intro: '0' });
for (const [k, v] of new URLSearchParams(opt('query', '') || '')) query.set(k, v);
const home = SITE + '/?' + query;

/** The stations the trips of a step were asked to (Plan's to.id; '' by position alone), in order. */
async function askedTo(s) {
  const { fromBinary } = await import('@bufbuild/protobuf');
  const pb = await import('../../src/gen/kante/v1/engine_pb.js');
  return s.requests.filter((r) => r.engine && r.call === 'Plan').map((r) => fromBinary(pb.PlanRequestSchema, Buffer.from(r.body, 'base64').subarray(5)).to?.id ?? '');
}
let wrong = 0;
/** A step that plans a trip: the ids it must ask the engine to, in order (asked again and again by the clock: once). */
async function plans(name, want, fn) {
  await run(name, fn);
  const s = steps[steps.length - 1];
  const got = [...new Set(await askedTo(s))];
  const ok = JSON.stringify(got) === JSON.stringify(want) && !s.saw?.failed;
  if (!ok) wrong++;
  s.asked = got;
  console.log('    ' + (ok ? 'ok  ' : 'FAIL') + '  asked to ' + JSON.stringify(got) + (ok ? '' : ', not ' + JSON.stringify(want)));
}

/** The hosts a step asked besides the engine and the site itself, and those of them that are Swiss services a
 *  station abroad has no business with (the base map's own tiles and fonts are the map's, not the station's). */
const SWISS_SERVICES = /(^|\.)(transport\.opendata\.ch|opentransportdata\.swiss|sbb\.ch|api3\.geo\.admin\.ch|search\.ch|bernmobil\.ch|blt\.ch|bvb\.ch|sob\.ch|tpg\.ch|t-l\.ch)$/;
let swissAsked = 0;
/** A step about a station abroad: it may ask no Swiss service. swissTrain: the trip is the Swiss timetable's (Konstanz
 *  by a Swiss train): the Swiss services may be asked for the train where it is boarded in Switzerland (a station
 *  board by a Swiss number, the trip's coach order), and for nothing at the station abroad. */
async function abroad(name, fn, swissTrain = false) {
  await run(name, fn);
  const s = steps[steps.length - 1];
  const others = s.requests.filter((r) => r.url && !r.own && !r.tile && /^https?:/.test(r.url)).map((r) => new URL(r.url));
  const hosts = [...new Set(others.map((u) => u.hostname))];
  s.hosts = hosts;
  // (… and the Swiss fare between two stations with Swiss numbers: Basel Bad Bf is one, in Germany)
  const swissNo = (v) => /^85\d{5}$/.test(v || '');
  const swissTrip = (u) => has('real') && (swissNo(u.searchParams.get('id')) || (u.pathname.endsWith('/formation') && !/^[a-z][\w-]*:/.test(u.searchParams.get('id') || '')));
  const allowed = (u) => u.hostname === 'transport.opendata.ch' && (swissTrip(u) || (swissTrain && (swissNo(u.searchParams.get('id')) || u.pathname.endsWith('/formation')
    || (u.pathname.endsWith('/connections') && swissNo(u.searchParams.get('from')) && swissNo(u.searchParams.get('to'))) || u.pathname.endsWith('/fare'))));
  const swiss = [...new Set(others.filter((u) => SWISS_SERVICES.test(u.hostname) && !allowed(u)).map((u) => u.hostname + u.pathname + u.search.slice(0, 40)))];
  if (swiss.length || s.saw?.failed) { swissAsked++; console.log('    FAIL  ' + (swiss.length ? 'asked ' + swiss.join(', ') : 'the step failed')); }
  else console.log('    ok    no Swiss service asked (' + (hosts.join(', ') || 'no other host') + ')');
}
/** What the journey's sheet says of its stops: its lines of text. */
const journeyLines = () => page.evaluate(() => (document.getElementById('journey')?.innerText || '').split('\n').map((x) => x.trim()).filter(Boolean).slice(0, 60));
/** The platform dots on the screen: how many, and their names. */
const dotsShown = async () => {
  await page.waitForFunction(() => window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length > 0, null, { timeout: 30000, polling: 100 });
  await settled(1200, 10000);
  return page.evaluate(() => { const fs = window.map.queryRenderedFeatures({ layers: ['platform-dot'] }); const seen = new Map(); for (const f of fs) seen.set(f.properties.id + ' ' + (f.properties.i ?? '-'), f.properties.ref); return { dots: seen.size, refs: [...seen.values()].sort((a, b) => a.localeCompare(b, 'en', { numeric: true })).slice(0, 20) }; });
};
/** A tap on the platform dot nearest the middle of the map (labelled: one with a name, else one without). */
const tapDot = (labelled) => tapFeature(([want]) => { const m = window.map, c = m.project(m.getCenter());
  const fs = m.queryRenderedFeatures({ layers: ['platform-dot'] }).filter((f) => !!f.properties.ref === want).map((f) => ({ f, p: m.project(f.geometry.coordinates) })).filter((x) => x.p.y > 150 && x.p.y < 760 && x.p.x > 20 && x.p.x < 370).sort((a, b) => a.p.dist(c) - b.p.dist(c));
  const r = m.getCanvas().getBoundingClientRect();
  return fs.length ? { x: r.left + fs[0].p.x, y: r.top + fs[0].p.y, what: fs[0].f.properties } : null; }, [labelled]);

/** Where the platform dot nearest the middle of the map is. */
const nearestDot = () => page.evaluate(() => { const m = window.map, c = m.project(m.getCenter());
  const fs = m.queryRenderedFeatures({ layers: ['platform-dot'] }).map((f) => ({ at: f.geometry.coordinates, d: m.project(f.geometry.coordinates).dist(c) })).sort((a, b) => a.d - b.d);
  if (!fs.length) throw new Error('no platform on the map'); return fs[0].at; });

/** The platform dots the map has been given around the view, by where they are from: the Swiss file's, and (t) the
 *  engine's tiles'. */
const dotsBySource = async () => {
  await page.waitForFunction(() => window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length > 0, null, { timeout: 30000, polling: 100 });
  // (tiles, if the view asks for any, have the time to come: a view the file draws asks for none)
  await page.waitForFunction(() => { const s = window.PLATFORM_STATS(); return s.listed && s.tiles.tiles > 0; }, null, { timeout: 4000, polling: 100 }).catch(() => {});
  await settled(1500, 10000);
  return page.evaluate(() => {
    const b = window.map.getBounds(), seen = new Map();
    for (const f of window.map.querySourceFeatures('platforms')) {
      const [x, y] = f.geometry.coordinates;
      if (x < b.getWest() || x > b.getEast() || y < b.getSouth() || y > b.getNorth()) continue;
      seen.set([f.properties.t ? 't' : 'f', f.properties.id, f.properties.i ?? '-'].join(' '), [f.properties.ref, x.toFixed(5), y.toFixed(5)].join(' '));
    }
    const of = (k) => [...seen].filter(([key]) => key.startsWith(k + ' ')).map(([key, v]) => key.slice(2) + ' ' + v).sort();
    const file = of('f'), tiles = of('t'), stop = (s) => s.split(' ')[0];
    const stats = window.PLATFORM_STATS();
    return { listed: stats.listed, tilesLoaded: stats.tiles.tiles, tilesAsked: stats.tiles.requests, file, tiles, inBoth: [...new Set(tiles.map(stop))].filter((id) => file.some((s) => stop(s) === id)) };
  });
};

const SESSIONS = {
  // Where the engine lists platform tiles, a Swiss stop is still the file's (docs/dach/tiles.md: the file has what
  // the tiles lack), and the tiles are for the stations the file has not: a view the file draws asks for none. Run
  // against tools/dach/mock-engine.mjs with a set that has stream T's tile of Chur (tools/fixtures), with and
  // without --query platforms=file: the file's dots must be the same in both runs.
  sources: async () => {
    await run('first view', async () => { await page.goto(home); await mapIdle(); await settled(3000, 40000); return null; });
    for (const [name, at] of [['Chur', [9.5289, 46.8535]], ['Zürich HB', [8.5392, 47.3781]]]) {
      await run(name + ': the platforms on the map', async () => { await jump(at, 17.3); return dotsBySource(); });
      const saw = steps[steps.length - 1].saw || {};
      // (a view the file draws asks for no tile at all)
      const ok = saw.file?.length > 0 && !saw.inBoth?.length && saw.tilesAsked === 0;
      if (!ok) swissAsked++;
      console.log('    ' + (ok ? 'ok   ' : 'FAIL ') + ` ${saw.file?.length} dots of the file, ${saw.tiles?.length} of the tiles (${saw.tilesAsked} tiles asked for), stops drawn from both: ${JSON.stringify(saw.inBoth)}`);
    }
    await run('Chur: track 11 tapped', async () => { await jump([9.5289, 46.8535], 17.6); await dotsBySource();
      const tapped = await tapFeature(() => { const m = window.map, c = m.project(m.getCenter());
        const fs = m.queryRenderedFeatures({ layers: ['platform-dot'] }).filter((f) => f.properties.ref === '11' && String(f.properties.id) === '8509000').map((f) => ({ f, p: m.project(f.geometry.coordinates) })).sort((a, b) => a.p.dist(c) - b.p.dist(c));
        const r = m.getCanvas().getBoundingClientRect();
        return fs.length ? { x: r.left + fs[0].p.x, y: r.top + fs[0].p.y, what: fs[0].f.properties } : null; });
      return { tapped, ...(await board()) }; });
    await run('close', closeCard);
    // the file does not come (it is asked for once): the Swiss stops are the tiles' then, one dot per track
    if (/platforms=file/.test(opt('query', '') || '')) return; // (the tiles left alone: nothing to draw then, as ever)
    await page.route(/platforms[^/]*\.bin/, (r) => r.abort());
    await run('without the file: Chur from the tiles', async () => { await page.goto(home); await mapIdle(); await jump([9.5289, 46.8535], 17.3); return dotsBySource(); });
    const saw = steps[steps.length - 1].saw || {};
    const chur = (saw.tiles || []).filter((s) => s.startsWith('8509000 ')).map((s) => s.split(' ')[2]);
    const ok = saw.file?.length === 0 && chur.length > 0 && new Set(chur).size === chur.length;
    if (!ok) swissAsked++;
    console.log('    ' + (ok ? 'ok   ' : 'FAIL ') + ` ${saw.file?.length} dots of the file, ${saw.tiles?.length} of the tiles; Chur's tracks: ${chur.join(' ')}`);
    await page.unroute(/platforms[^/]*\.bin/);
  },
  // Stations outside Switzerland, in every view (goal 4): Konstanz as the reference engine has it, and Berlin, München
  // and Wien as tools/dach/world-dach.mjs makes them (run against tools/dach/mock-engine.mjs --world)
  abroad: async () => {
    await run('first view', async () => { await page.goto(home); await mapIdle(); await settled(3000, 40000); return null; });
    const part = opt('part'); // (--part trips: the trips alone)
    // (--part unreached, against an engine of Switzerland alone: a stop of the map where the engine's regions do
    // not reach is not asked for; the page says there are no departures known)
    if (part === 'unreached') {
      await run('Berlin Hbf: tapped where the engine does not reach', async () => {
        await jump([13.3694, 52.5251], 15.2);
        await settled(1500, 20000);
        const what = await tapFeature(() => { const m = window.map, c = m.project(m.getCenter());
          const layers = m.getStyle().layers.filter((l) => l['source-layer'] === 'poi' && l.id.startsWith('out_')).map((l) => l.id);
          const fs = m.queryRenderedFeatures({ layers }).filter((f) => f.geometry.type === 'Point' && f.properties.class === 'railway' && f.properties.name).map((f) => ({ f, p: m.project(f.geometry.coordinates) }))
            .filter((x) => x.p.y > 150 && x.p.y < 760 && x.p.x > 20 && x.p.x < 370).sort((a, b) => a.p.dist(c) - b.p.dist(c));
          const r = m.getCanvas().getBoundingClientRect();
          return fs.length ? { x: r.left + fs[0].p.x, y: r.top + fs[0].p.y, what: fs[0].f.properties.name } : null; });
        await page.waitForTimeout(1500);
        return { tapped: what, said: await page.evaluate(() => [...document.querySelectorAll('[role=status], .toast, #toast')].map((e) => e.textContent.trim()).filter(Boolean)[0] || ''), card: await page.evaluate(() => !!document.querySelector('.pf-box')) };
      });
      const s = steps[steps.length - 1], engine = s.requests.filter((r) => r.engine && !/Vehicles|GetMeta/.test(r.call)).map((r) => r.call);
      // (the map draws its outside source only where the engine's regions reach: then there is no stop to tap at all)
      const none = /nothing to tap/.test(s.saw?.failed || '');
      const ok = !engine.length && (none || (/No departures known/.test(s.saw?.said || '') && !s.saw?.card));
      if (!ok) swissAsked++;
      console.log('    ' + (ok ? 'ok    nothing asked of the engine' + (none ? ': the map draws no stop there' : ', and the page says so') : 'FAIL  asked ' + JSON.stringify(engine) + ', said ' + JSON.stringify(s.saw)));
      return;
    }
    for (const [name, text] of part === 'trips' || part === 'taps' ? [] : [['Konstanz', 'Konstanz'], ['Basel Bad Bf', 'Basel Bad Bf'], ['München Hbf', 'München Hbf'], ['Berlin Hbf', 'Berlin Hbf'], ['Wien Hbf', 'Wien Hbf']]) {
      await abroad(name + ': found', () => typeTo(text));
      await abroad(name + ': departures from the search row', async () => { await tapEl('#results .row-board'); return board(); });
      await run('close', async () => { await closeCard(); await page.fill('#q', '').catch(() => {}); });
    }
    if (part !== 'trips' && part !== 'taps') {
      await abroad('Wien Hbf: by the widget link', async () => { await page.evaluate(() => { location.hash = '#go=board&id=' + encodeURIComponent('st:at:49:1349'); }); return board(); });
      await run('close', closeCard);
    }
    // (--part no-tiles: an engine that lists no platform tiles draws no platforms abroad)
    if (part !== 'trips' && part !== 'no-tiles' && part !== 'taps') {
      await abroad('Berlin Hbf: its platforms on the map', async () => { await jump([13.369402, 52.525084], 17.6); return dotsShown(); });
      await abroad('Berlin Hbf: a platform tapped', async () => ({ tapped: await tapDot(true), ...(await board()) }));
      await run('close', closeCard);
      await abroad('München Hbf: the station on the map', async () => { await jump([11.558339, 48.140229], 17.6); return dotsShown(); });
      // (the mock's München is a station of one dot without a name; a real timetable's has its tracks, which may lie
      //  at the screen's edge: the map goes to the nearest one, and that one is tapped)
      await abroad('München Hbf: the station tapped', async () => ({ tapped: await tapDot(false).catch(async () => { await jump(await nearestDot(), 17.6); await dotsShown(); return tapDot(true); }), ...(await board()) }));
      await run('close', closeCard);
    }
    for (const text of part === 'taps' ? [] : ['München Hbf', 'Berlin Hbf', 'Wien Hbf', 'Konstanz', 'Basel Bad Bf']) {
      await abroad(text + ': a trip there', async () => { await jump([7.4391, 46.9490], 14); await typeTo(text); await tapEl('#results li[role=option]:not(.on-map) .title'); return journeyShown(); });
      // the journey's own sheet: the one without a change where there is one (its last stop is the station)
      await abroad(text + ': the journey\'s details', async () => {
        await page.evaluate(() => { const rows = [...document.querySelectorAll('#jBody .jrow')]; (rows.find((r) => /Direct/.test(r.textContent)) || rows[0])?.click(); });
        await page.waitForFunction(() => !document.querySelector('#jBody .jrow'), null, { timeout: 15000, polling: 100 });
        await settled(2500, 30000);
        await page.evaluate(() => { document.getElementById('jHandle')?.click(); });
        await page.waitForTimeout(800);
        return { lines: await journeyLines() };
      }, text === 'Konstanz' || text === 'Basel Bad Bf');
      await run('end the trip', endTrip);
    }
    // a stop of the map beyond the border, which has a name and no id (goal 5): tapped, it is the engine's station
    for (const [where, at] of part === 'trips' ? [] : [['Konstanz', [9.1773, 47.6588]], ['Berlin Hbf', [13.3694, 52.5251]], ['München Hbf', [11.5583, 48.1402]], ['Wien Hbf', [16.3759, 48.1855]]]) {
      await abroad(where + ': its symbol on the map tapped', async () => {
        await jump(at, 15.2);
        await settled(1500, 20000);
        const what = await tapFeature(() => { const m = window.map, c = m.project(m.getCenter());
          const layers = m.getStyle().layers.filter((l) => l['source-layer'] === 'poi' && l.id.startsWith('out_')).map((l) => l.id);
          const fs = m.queryRenderedFeatures({ layers }).filter((f) => f.geometry.type === 'Point' && f.properties.class === 'railway' && f.properties.name && !(Number(f.properties.station_id) > 0))
            .map((f) => ({ f, p: m.project(f.geometry.coordinates) })).filter((x) => x.p.y > 150 && x.p.y < 760 && x.p.x > 20 && x.p.x < 370).sort((a, b) => a.p.dist(c) - b.p.dist(c));
          const r = m.getCanvas().getBoundingClientRect();
          return fs.length ? { x: r.left + fs[0].p.x, y: r.top + fs[0].p.y, what: { name: fs[0].f.properties.name, class: fs[0].f.properties.class, subclass: fs[0].f.properties.subclass, layer: fs[0].f.layer.id } } : null; });
        return { tapped: what, ...(await board()) };
      });
      await run('close', closeCard);
    }
    // a walk to a boarding point abroad: you stand near the station, the engine's trip is boarded there
    for (const [where, here, to] of part === 'taps' ? [] : [['Berlin Hbf', [13.3665, 52.5272], 'Wien Hbf'], ['München Hbf', [11.5560, 48.1412], 'Berlin Hbf']]) {
      await abroad('from near ' + where + ': a trip', async () => {
        await ctx.setGeolocation({ latitude: here[1], longitude: here[0], accuracy: 10 });
        await page.goto(SITE + '/?' + query + '&from=' + encodeURIComponent(where)); await mapIdle(); await settled(2500, 30000);
        await typeTo(to); await tapEl('#results li[role=option]:not(.on-map) .title'); return journeyShown();
      });
      await abroad('from near ' + where + ': the walk to it', async () => {
        await page.evaluate(() => { const rows = [...document.querySelectorAll('#jBody .jrow')]; (rows.find((r) => /Direct/.test(r.textContent)) || rows[0])?.click(); });
        await page.waitForFunction(() => !document.querySelector('#jBody .jrow'), null, { timeout: 15000, polling: 100 });
        await settled(2500, 30000);
        await page.evaluate(() => { document.getElementById('jHandle')?.click(); });
        await page.waitForTimeout(800);
        return { lines: await journeyLines() };
      });
      await run('end the trip', endTrip);
    }
  },

  // What earlier builds kept, opened by this one
  stored: async () => {
    const kept = JSON.parse(fs.readFileSync(new URL('./stored-forms.json', import.meta.url), 'utf8'));
    const form = (name, commit, what) => kept.forms.find((f) => f.form === name && (!commit || f.commit === commit) && (!what || f.what === what)).value;
    const ZURICH = 'st:Parentch:1:sloid:3000', KONSTANZ = 'st:Parent8014586', KONSTANZ_BUS = 'st:Parentch:1:sloid:1101535';
    const link = async (hash) => { await page.goto(SITE + '/?' + query); await mapIdle(); await page.goto(SITE + '/?' + query + hash); await mapIdle(); return journeyShown(); };
    // ---- a trip planned with the earlier build, reloaded under this one
    if (opt('from')) root = path.resolve(opt('from'));
    await run('first view', async () => { await page.goto(home); await mapIdle(); await settled(3000, 40000); });
    await run('search', async () => { await jump([7.4391, 46.9490], 14); return typeTo('Zürich HB'); });
    await plans('a trip to the station', [ZURICH], async () => { await tapEl('#results li[role=option]:not(.on-map) .title'); return journeyShown(); });
    root = DIST;
    await plans('the page loaded again, under this build', [ZURICH], async () => { await page.reload(); await mapIdle(); return journeyShown(); });
    await run('end the trip', endTrip);
    await run('the search remembers it', async () => {
      await page.evaluate(() => document.getElementById('q').focus());
      await page.waitForFunction(() => document.querySelectorAll('#results li.hist').length > 0, null, { timeout: 8000, polling: 100 });
      return page.evaluate(() => [...document.querySelectorAll('#results li.hist .title')].slice(0, 3).map((x) => x.textContent));
    });
    await plans('the remembered station, tapped', [ZURICH], async () => { await tapEl('#results li.hist .hist-main .title'); return journeyShown(); });
    await run('end the trip 2', endTrip);
    // ---- what the earlier builds kept (their own code wrote it), put into this browser
    await run('the earlier builds\' storage', async () => {
      await page.evaluate((v) => { for (const [k, x] of Object.entries(v)) localStorage.setItem(k, x); },
        { 'search-history-v1': form('search-history-v1', '373e7a21'), 'saved-places-v1': form('saved-places-v1', 'ce0e2d22'), 'saved-journeys-v1': form('saved-journeys-v1') });
      await page.goto(home); await mapIdle();
      await page.evaluate(() => document.getElementById('q').focus());
      await page.waitForFunction(() => document.querySelectorAll('#results li.hist').length > 0, null, { timeout: 8000, polling: 100 });
      return page.evaluate(() => ({ heads: [...document.querySelectorAll('#results .hist-head, #results li:not(.hist)')].map((x) => x.textContent.trim().slice(0, 40)).slice(0, 6),
        rows: [...document.querySelectorAll('#results li.hist .title')].map((x) => x.textContent) }));
    });
    await plans('a saved journey, tapped', [ZURICH], async () => { await tapEl('#results li.hist .hist-main .title'); return journeyShown(); });
    const trip = JSON.parse(form('search-history-v1', '373e7a21')).items.find((e) => e.k === 'j' && e.to.title === 'Konstanz');
    await plans('a recent trip by the app icon\'s shortcut', [KONSTANZ], () => link('#go=recent&id=' + trip.id));
    await plans('Work by its shortcut', [ZURICH], () => link('#go=work'));
    // ---- every kind of link (the same trips; '#s=' needs the engine that kept the journey: tools/test_stored_forms.mts
    //      reads its record)
    await plans('the first kind of link (#journey=) to a Swiss station', [ZURICH], () => link(form('#journey=', '3c712103', 'to a Swiss station')));
    await plans('#journey= to an address', [''], () => link(form('#journey=', '3c712103', 'to an address')));
    await plans('the first #r= to a station abroad', [KONSTANZ], () => link(form('#r=', '8510459e', 'to a station abroad the Swiss timetable has by number')));
    await plans('#r= of the build before to a stop abroad', [KONSTANZ_BUS], () => link(form('#r=', 'cc27700a', 'to a stop abroad with a Swiss id')));
    await plans('#r= to a place', [''], () => link(form('#r=', 'cc27700a', 'to a place')));
    // ---- a station kept under an id this engine does not have: the trip goes to the place
    const at = Math.floor(Date.parse(CLOCK + ':00+01:00') / 1000).toString(36);
    // (asked by the id, then by the position; the page then offers the trip's journeys as for any link whose
    // connection is not among them)
    await plans('a station this engine does not know by the id kept', ['st:de:08335:6554', ''],
      () => link('#r=d' + at + '~~Z%C3%BCrich+HB~Train~Konstanz~Train~st:de:08335:6554~8.540212~47.378176~9.177315~47.658752'));
  },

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
if (wrong) { console.log(wrong + ' steps asked for another station than expected'); process.exitCode = 1; }
if (swissAsked) { console.log(swissAsked + ' steps about a station abroad failed or asked a Swiss service'); process.exitCode = 1; }
