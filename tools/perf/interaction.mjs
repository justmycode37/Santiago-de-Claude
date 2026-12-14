// Interaction benchmark: how quickly the page answers once it is open. Types searches, plans journeys and pans,
// zooms and tilts the map in headless Chromium, and measures keystroke → results, choosing a destination → the
// journey shown, frame times, long tasks and event (input) durations.
//
//   node tools/perf/interaction.mjs <url> [runs] [--only search,journey,map] [--live] [--fast] [--throttle] [--json out.json]
//                                             [--regions ch,de,at] [--map-at <lng,lat>]
//
// The page's requests to other sites (the Kante engine, swisstopo, Photon, the routers) are recorded the first time
// with how long each took, and replayed after that with the same delay, so runs compare like with like (--fast: no
// delay, the page's own time only; --live: real requests, nothing recorded). A request whose body carries the time
// (a journey's Plan) is matched to the recorded one of the same address and length that differs in the fewest bytes.
// A request with no answer within 8 s is recorded as a failure after as long.
// The vehicles' live stream and the map's tiles (requested from the map's workers) always go to the network.
// Needs playwright-core: PLAYWRIGHT_DIR (default ~/perf-bench) is where its node_modules is. REPLAY_DIR: the recordings.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import crypto from 'node:crypto';

const require = createRequire((process.env.PLAYWRIGHT_DIR || process.env.HOME + '/perf-bench') + '/');
const { chromium } = require('playwright-core');
const EXE = process.env.CHROME || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';
const args = process.argv.slice(2);
const url = args[0] || 'http://127.0.0.1:8130/';
const runs = Number(args[1]) || 3;
const live = args.includes('--live'), fast = args.includes('--fast'), throttle = args.includes('--throttle');
const only = args.includes('--only') ? args[args.indexOf('--only') + 1].split(',') : ['search', 'journey', 'map'];
const jsonOut = args.includes('--json') ? args[args.indexOf('--json') + 1] : null;
// --regions: the regions the app covers are these instead of the engine's (src/map-regions.ts TRIAL_KEY);
// --map-at: where the map test pans, zooms and tilts instead of Bern (a place in the covered regions)
const regions = args.includes('--regions') ? args[args.indexOf('--regions') + 1] : null;
const mapAt = args.includes('--map-at') ? args[args.indexOf('--map-at') + 1].split(',').map(Number) : [7.4391, 46.9490];
const CACHE = process.env.REPLAY_DIR || process.env.HOME + '/perf-bench/replay-interaction/';
fs.mkdirSync(CACHE, { recursive: true });

// ---- record / replay of the requests to other sites
const sha = (s) => crypto.createHash('sha1').update(s).digest('hex');
const index = new Map(); // url → [{ key, body }] (for the nearest-body match)
for (const f of fs.readdirSync(CACHE)) if (f.endsWith('.json')) {
  const m = JSON.parse(fs.readFileSync(CACHE + f)); if (!m.body64) continue;
  const list = index.get(m.url) || []; list.push({ key: f.slice(0, -5), body: Buffer.from(m.body64, 'base64') }); index.set(m.url, list);
}
const TIMED = /\/(Plan|PlanWalk|Vehicles|Due|GetTrip)$/; // (a board's Departures carries no time: matched exactly)
function nearest(u, body) {
  let best = null, bestD = Infinity;
  for (const c of index.get(u) || []) {
    if (c.body.length !== body.length) continue;
    let d = 0; for (let i = 0; i < body.length; i++) if (c.body[i] !== body[i]) d++;
    if (d < bestD) { bestD = d; best = c.key; }
  }
  return bestD <= 12 ? best : null;
}
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
async function replay(route) {
  const req = route.request(), u = req.url();
  if (/StreamVehicles/.test(u) || req.method() === 'OPTIONS') return route.continue();
  const body = req.postDataBuffer() || Buffer.alloc(0);
  let k = sha(req.method() + ' ' + u + ' ' + sha(body));
  if (!fs.existsSync(CACHE + k + '.json') && req.method() === 'POST' && TIMED.test(u)) k = nearest(u, body) || k;
  if (fs.existsSync(CACHE + k + '.json')) {
    const m = JSON.parse(fs.readFileSync(CACHE + k + '.json'));
    if (!fast) await wait(m.ms);
    if (m.failed) return route.abort().catch(() => {});
    return route.fulfill({ status: m.status, headers: m.headers, body: fs.readFileSync(CACHE + k + '.bin') }).catch(() => {});
  }
  const t0 = Date.now();
  try {
    const r = await route.fetch({ timeout: 8000 }); const b = await r.body(); const ms = Date.now() - t0;
    const h = { ...r.headers() }; delete h['content-encoding']; delete h['content-length']; delete h['transfer-encoding'];
    fs.writeFileSync(CACHE + k + '.bin', b);
    fs.writeFileSync(CACHE + k + '.json', JSON.stringify({ url: u, method: req.method(), status: r.status(), headers: h, ms, ...(req.method() === 'POST' ? { body64: body.toString('base64') } : {}) }));
    if (req.method() === 'POST') { const list = index.get(u) || []; list.push({ key: k, body }); index.set(u, list); }
    return route.fulfill({ status: r.status(), headers: h, body: b }).catch(() => {});
  } catch (e) {
    // (no answer within 8 s: the page has given up long before; replayed as a failure after as long)
    fs.writeFileSync(CACHE + k + '.bin', '');
    fs.writeFileSync(CACHE + k + ".json", JSON.stringify({ url: u, method: req.method(), failed: true, ms: Date.now() - t0, ...(req.method() === "POST" ? { body64: body.toString("base64") } : {}) }));
    return route.abort().catch(() => {});
  }
}

// ---- in the page: long tasks, event durations, frames, and the results list's changes
function probe() {
  const P = (window.__perf = { long: [], events: [], frames: [], mut: [], framing: false });
  performance.setResourceTimingBufferSize(100000);
  addEventListener('keydown', () => { P.keyAt = performance.now(); }, true);
  addEventListener('touchstart', () => { P.tap = performance.now(); }, true);
  addEventListener('pointerdown', () => { P.tap = performance.now(); }, true);
  addEventListener('unhandledrejection', (e) => console.log('UNHANDLED', String(e.reason && e.reason.stack || e.reason).slice(0, 300)));
  try { new PerformanceObserver((l) => { for (const e of l.getEntries()) P.long.push([e.startTime, e.duration]); }).observe({ type: 'longtask', buffered: true }); } catch {}
  try { new PerformanceObserver((l) => { for (const e of l.getEntries()) P.events.push([e.startTime, e.duration, e.name]); }).observe({ type: 'event', durationThreshold: 16, buffered: true }); } catch {}
  let last = 0;
  const tick = (t) => { if (P.framing) { if (last) P.frames.push(t - last); last = t; } else last = 0; requestAnimationFrame(tick); };
  requestAnimationFrame(tick);
  addEventListener('DOMContentLoaded', () => {
    const list = document.getElementById('results');
    if (!list) return;
    new MutationObserver(() => {
      const rows = list.querySelectorAll('li[role=option]:not(.on-map)').length;
      P.mut.push([performance.now(), rows, list.classList.contains('open'), /Searching/.test(list.textContent || '')]);
    }).observe(list, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
  });
}

const med = (a) => { const v = a.filter((x) => x != null && Number.isFinite(x)).sort((x, y) => x - y); return v.length ? v[Math.floor(v.length / 2)] : null; };
const pct = (a, p) => { const v = [...a].sort((x, y) => x - y); return v.length ? v[Math.min(v.length - 1, Math.floor(v.length * p))] : null; };
const r0 = (x) => (x == null ? null : Math.round(x));
const longIn = (P, t0, t1) => P.long.filter(([s]) => s >= t0 && s <= t1);
const blocking = (ls) => Math.round(ls.reduce((s, [, d]) => s + Math.max(0, d - 50), 0));

// --key <ms>: the time between two keys (90: a quick typist; 200: one at an ordinary pace)
const KEY_MS = args.includes('--key') ? Number(args[args.indexOf('--key') + 1]) : 90;
const QUERIES = process.env.QUERIES ? process.env.QUERIES.split(',') : ['Bern', 'Zürich HB', 'Kramgasse 49', 'restaurant', 'Migros', 'Wankdorf', 'apotheke', 'Bümpliz Nord'];
const JOURNEYS = [['Bern', 'Zürich HB'], ['Bern Bahnhof', 'Bern Wankdorf'], ['Bern Zytglogge', 'Bern Brunnadern'], ['Bern', 'Lausanne']];

async function newPage(browser) {
  // (following a journey needs your position: given, at its start, only when that phase runs)
  const geo = only.includes('follow') ? { geolocation: { latitude: FOLLOW_FROM[1], longitude: FOLLOW_FROM[0], accuracy: 8 }, permissions: ['geolocation'] } : {};
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block', ...geo });
  if (!live) await ctx.route((u) => !u.href.startsWith('http://127.0.0.1'), replay);
  await ctx.addInitScript((regions) => { try { localStorage.setItem('onboarding', 'done'); if (regions) localStorage.setItem('mapRegionsTrial', regions); } catch {} }, regions);
  await ctx.addInitScript(probe);
  const page = await ctx.newPage();
  const errors = [];
  // the search requests, by service: when each was sent and when its answer was in (wall clock, ms)
  page.__reqs = [];
  const service = (u) => (/Engine\/Search$/.test(u) ? 'engine' : /SearchServer/.test(u) ? 'swisstopo' : /photon/.test(u) ? 'photon' : null);
  page.on('request', (r) => { const sv = service(r.url()); if (sv) page.__reqs.push({ r, sv, t0: Date.now(), body: r.postDataBuffer() }); });
  const done = (r) => { const x = page.__reqs.find((q) => q.r === r); if (x) x.t1 = Date.now(); };
  page.on('requestfinished', done); page.on('requestfailed', done);
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
  if (process.env.DEBUG) { page.on('requestfailed', (r) => console.log('  failed:', r.method(), r.url().slice(0, 120), r.failure()?.errorText)); await page.addInitScript(() => { window.__debug = true; }); page.on('console', (m) => console.log('  page:', m.text().slice(0, 400))); }
  const cdp = await ctx.newCDPSession(page);
  page.__cdp = cdp;
  if (throttle) await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  // (following a journey: at a fixed time of day, the page's simulated clock, so it runs by day at any hour and the
  // recordings fit every run)
  const at = only.includes('follow') ? (url.includes('?') ? '&' : '?') + 'clock=' + FOLLOW_CLOCK : '';
  await page.goto(url + at, { waitUntil: 'load', timeout: 120000 });
  await page.waitForFunction(() => window.map && window.map.loaded && window.map.isStyleLoaded(), null, { timeout: 120000, polling: 100 });
  await page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout: 60000, polling: 100 }).catch(() => {});
  await page.waitForTimeout(1500);
  return { ctx, page, errors };
}

// Type `text` into a field (one key every KEY_MS), and wait for the list to settle.
async function typeSearch(page, field, text) {
  const sel = field === 'from' ? '#qFrom' : '#q';
  await page.click(sel);
  await page.fill(sel, '');
  await page.waitForTimeout(300);
  const tStart = await page.evaluate(() => performance.now());
  const wall0 = Date.now(), nReq = page.__reqs.length;
  for (const ch of text.slice(0, -1)) { await page.keyboard.type(ch); await page.waitForTimeout(KEY_MS); }
  await page.keyboard.type(text.slice(-1));
  // (the key's own time: a list that answers at once may be drawn before playwright is back)
  const tKey = await page.evaluate(() => { const P = window.__perf; return P.lastKey = P.keyAt; });
  // settled: the list has rows and has not changed for 1.5 s (or 8 s have gone by)
  await page.waitForFunction(() => {
    const P = window.__perf, m = P.mut[P.mut.length - 1];
    const now = performance.now();
    return (m && m[0] >= P.lastKey && now - m[0] > 1500 && !m[3]) || now - P.lastKey > 8000;
  }, null, { polling: 50, timeout: 20000 });
  const res = await page.evaluate(([tStart, tKey]) => {
    const P = window.__perf;
    const after = P.mut.filter(([t]) => t >= tKey);
    // the first list with rows (not "Searching…") after the last key, and the last change
    const first = after.find(([, rows, open, busy]) => rows > 0 && open && !busy);
    const lastM = after[after.length - 1];
    const ev = P.events.filter(([t]) => t >= tStart && t <= tKey + 3000);
    if (window.__debug) console.log(JSON.stringify([document.getElementById('q').value, document.activeElement.id, document.hasFocus()]), Math.round(tKey - tStart), JSON.stringify(P.mut.filter(([t]) => t >= tStart).map((m) => [Math.round(m[0] - tKey), ...m.slice(1)])), document.getElementById('results').textContent.slice(0, 200), JSON.stringify(performance.getEntriesByType('resource').filter((e) => e.startTime > tStart && !/vectortiles|\.pbf/.test(e.name)).map((e) => [e.name.slice(0, 70), Math.round(e.startTime - tKey), Math.round(e.duration)])));
    return { first: first ? first[0] - tKey : null, final: lastM ? lastM[0] - tKey : null, rows: lastM ? lastM[1] : 0,
      long: P.long.filter(([t]) => t >= tStart).map(([, d]) => d), maxEvent: ev.reduce((m, [, d]) => Math.max(m, d), 0),
      keyWall: performance.timeOrigin + tKey };
  }, [tStart, tKey]);
  // requests per service while typing this text; when the engine's answer for the whole text was in (its `q` field:
  // tag 1, the length, the text)
  const reqs = page.__reqs.slice(nReq).filter((x) => x.t0 >= wall0);
  const count = (sv) => reqs.filter((x) => x.sv === sv).length;
  const utf = Buffer.from(text), q = Buffer.concat([Buffer.from([0x0a, utf.length]), utf]);
  const own = reqs.find((x) => x.sv === 'engine' && x.body && x.body.indexOf(q) >= 0 && x.t1);
  return { ...res, engine: own ? Math.max(0, own.t1 - res.keyWall) : null, nEngine: count('engine'), nSwisstopo: count('swisstopo'), nPhoton: count('photon') };
}

async function pickFirst(page) {
  // (on its name, as a finger picks a row: a stop's grey line under it has Departures, its board)
  const row = page.locator('#results li[role=option]:not(.on-map)').first();
  await row.locator('.title').first().tap();
}

async function searchPhase(page) {
  const out = [];
  for (const q of QUERIES) {
    const r = await typeSearch(page, 'to', q);
    out.push({ q, ...r });
  }
  // the same again: what a second time costs (cached answers on the page's side, if any)
  const again = await typeSearch(page, 'to', QUERIES[0]);
  out.push({ q: QUERIES[0] + ' (again)', ...again });
  await page.fill('#q', ''); await page.evaluate(() => document.activeElement && document.activeElement.blur());
  return out;
}

async function journeyPhase(page) {
  const out = [];
  for (const [a, b] of JOURNEYS) {
    await page.evaluate(() => { if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click(); });
    await typeSearch(page, 'from', a);
    await pickFirst(page);
    await page.waitForTimeout(800);
    await typeSearch(page, 'to', b);
    // from the tap on the destination to the journey on the map (its times in the pill), and to the walks and
    // rides refined (nothing more changes on the route for 1.5 s)
    await page.evaluate(() => {
      const P = window.__perf; P.routeSets = [];
      const src = window.map.getSource('route');
      if (src && !src.__wrapped) { const set = src.setData.bind(src); src.setData = (d) => { P.routeSets.push(performance.now()); return set(d); }; src.__wrapped = true; }
    });
    const t0 = await page.evaluate(() => performance.now());
    await pickFirst(page);
    const shown = await page.waitForFunction(() => /\d/.test(document.getElementById('jDep').textContent || '') || /No public|could not|isn't available/.test(document.body.textContent || ''), null, { polling: 16, timeout: 30000 })
      .then(() => page.evaluate(() => performance.now())).catch(() => null);
    await page.waitForFunction(() => { const s = window.__perf.routeSets; const l = s.length ? s[s.length - 1] : 0; return performance.now() - Math.max(l, window.__perf.lastShown || 0) > 1500; }, null, { polling: 100, timeout: 30000 }).catch(() => {});
    const r = await page.evaluate(([t0, shown]) => {
      const P = window.__perf;
      if (P.tap > t0) t0 = P.tap; // (from the tap itself, not from asking playwright for it)
      const s = P.routeSets.filter((t) => t >= t0);
      const long = P.long.filter(([t]) => t >= t0).map(([, d]) => d);
      // the engine's Plan: when it was asked and when its answer was in, after the tap
      const plan = performance.getEntriesByType('resource').filter((e) => /Engine\/Plan$/.test(e.name) && e.startTime >= t0)[0];
      return { shown: shown == null ? null : shown - t0, refined: s.length ? s[s.length - 1] - t0 : null, draws: s.length, long,
        ask: plan ? plan.startTime - t0 : null, answer: plan ? plan.responseEnd - t0 : null };
    }, [t0, shown]);
    out.push({ trip: `${a} → ${b}`, ...r });
    // back to the map
    await page.evaluate(() => document.getElementById('tripClose').click());
    await page.waitForTimeout(800);
  }
  return out;
}

// Pans, zooms and a tilt over Bern (zoom 15, where the live vehicles and places show), with frame times
async function mapPhase(page) {
  const out = {};
  await page.evaluate((c) => { window.map.jumpTo({ center: c, zoom: 15, pitch: 0, bearing: 0 }); }, mapAt);
  await page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout: 30000, polling: 100 }).catch(() => {});
  await page.waitForTimeout(3000); // the vehicles come in
  const moves = {
    pan: () => { const m = window.map; const c = m.getCenter(); const ps = [[0.012, 0], [0, 0.008], [-0.012, 0], [0, -0.008]];
      return ps.reduce((p, [dx, dy]) => p.then(() => new Promise((ok) => { const k = m.getCenter(); m.once('moveend', ok); m.easeTo({ center: [k.lng + dx, k.lat + dy], duration: 1200 }); })), Promise.resolve()).then(() => c); },
    zoom: () => { const m = window.map; const zs = [13, 16, 14, 15];
      return zs.reduce((p, z) => p.then(() => new Promise((ok) => { m.once('moveend', ok); m.easeTo({ zoom: z, duration: 1200 }); })), Promise.resolve()); },
    tilt: () => { const m = window.map; const steps = [{ pitch: 60, bearing: 0 }, { pitch: 60, bearing: 90 }, { pitch: 60, bearing: 180 }, { pitch: 0, bearing: 0 }];
      return steps.reduce((p, s) => p.then(() => new Promise((ok) => { m.once('moveend', ok); m.easeTo({ ...s, duration: 1500 }); })), Promise.resolve()); },
    idle: () => new Promise((ok) => setTimeout(ok, 4000)),
  };
  for (const [name, fn] of Object.entries(moves)) {
    const t0 = await page.evaluate(() => { const P = window.__perf; P.frames = []; P.framing = true; return performance.now(); });
    await page.evaluate(`(${fn.toString()})().then(() => null)`); // (not the map event: serializing it would be timed)
    const r = await page.evaluate((t0) => {
      const P = window.__perf; P.framing = false;
      const long = P.long.filter(([t]) => t >= t0).map(([, d]) => d);
      return { frames: P.frames.slice(), long, ms: performance.now() - t0 };
    }, t0);
    const f = r.frames;
    out[name] = { p50: r0(pct(f, 0.5) * 10) / 10, p95: r0(pct(f, 0.95) * 10) / 10, max: r0(Math.max(...f)), jank: f.filter((x) => x > 33).length, frames: f.length,
      fps: r0(f.length / (r.ms / 1000)), long: r.long.length, tbt: blocking(r.long.map((d) => [0, d])) };
  }
  return out;
}

// ---- a stop's departures: tap a platform / stop edge dot (zoom 18) → its card, and its rows
const BOARDS = [['Bern Bahnhof', [7.4391, 46.9490]], ['Bern Bahnhof bus', [7.4383, 46.9474]], ['Bern Zytglogge', [7.4475, 46.9479]], ['Bern Wankdorf Bahnhof', [7.4660, 46.9677]]];
// where the page's time went between two moments (CDP Performance metrics, ms)
const METRICS = ['ScriptDuration', 'TaskDuration', 'LayoutDuration', 'RecalcStyleDuration'];
async function metrics(page) {
  const { metrics: m } = await page.__cdp.send('Performance.getMetrics');
  return Object.fromEntries(m.filter((x) => METRICS.includes(x.name)).map((x) => [x.name, x.value * 1000]));
}
const since = (a, b) => Object.fromEntries(METRICS.map((k) => [k.replace('Duration', ''), b[k] - a[k]]));
// tap a point of the map (page coordinates of the map's own)
async function tapMap(page, x, y) {
  const box = await page.evaluate(() => { const r = window.map.getContainer().getBoundingClientRect(); return [r.left, r.top]; });
  await page.touchscreen.tap(box[0] + x, box[1] + y);
}
// Two taps on the map closer together than this are a double tap, which tilts the map (follow-cam.ts, and the
// browser's own dblclick): a quick stop's re-tap came within it and measured the tilt, not the board
const RETAP_MS = 600;
async function boardPhase(page) {
  const out = [];
  let tapped = 0;
  await page.__cdp.send('Performance.enable');
  for (const [name, center] of BOARDS) {
    await page.evaluate((c) => window.map.jumpTo({ center: c, zoom: 18.2, pitch: 0, bearing: 0 }), center);
    await page.waitForFunction(() => window.map.getLayer('platform-dot') && window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length > 0, null, { timeout: 30000, polling: 100 });
    await page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout: 30000, polling: 100 }).catch(() => {});
    await page.waitForTimeout(500);
    // the dot nearest the middle of the map, and the next nearest of the same stop (another platform or edge)
    const [dot, other] = await page.evaluate(() => {
      const m = window.map, c = m.getContainer(), mid = [c.clientWidth / 2, c.clientHeight / 2];
      const dots = m.queryRenderedFeatures({ layers: ['platform-dot'] }).map((f) => {
        const p = m.project(f.geometry.coordinates);
        return { x: p.x, y: p.y, d: Math.hypot(p.x - mid[0], p.y - mid[1]), id: f.properties.id, i: f.properties.i, ref: f.properties.ref };
      }).filter((p) => p.x > 30 && p.x < c.clientWidth - 30 && p.y > 200 && p.y < c.clientHeight - 60).sort((a, b) => a.d - b.d);
      const first = dots[0];
      // (below it: the card of the first stands above its dot)
      return [first, dots.find((p) => p.id === first.id && p.i !== first.i && p.y > first.y + 30) || null];
    });
    // the first tap, the same dot again (its card is drawn anew), and another edge of the same stop
    for (const [pass, at] of [['', dot], [' (again)', dot], [` → ${other && other.ref}`, other]]) {
      if (!at) continue;
      const t0 = await page.evaluate(() => { const P = window.__perf; P.popAt = P.rowsAt = 0; return performance.now(); });
      await page.waitForTimeout(Math.max(0, tapped + RETAP_MS - Date.now()));
      const m0 = await metrics(page);
      await tapMap(page, at.x, at.y);
      tapped = Date.now();
      await page.waitForFunction(() => {
        const P = window.__perf, pop = document.querySelector('.pf-pop');
        if (!pop) return false;
        if (!P.popAt) P.popAt = performance.now();
        const note = pop.querySelector('.pf-note');
        if (note && !/Loading/.test(note.textContent)) { P.rowsAt = performance.now(); return true; }
        return false;
      }, null, { polling: 'raf', timeout: 20000 }).catch(() => {});
      await page.waitForTimeout(300);
      const m1 = await metrics(page);
      const r = await page.evaluate((t0) => {
        const P = window.__perf, tap = P.tap > t0 ? P.tap : t0;
        const dep = performance.getEntriesByType('resource').filter((e) => /Engine\/Departures$/.test(e.name) && e.startTime >= tap);
        return { card: P.popAt ? P.popAt - tap : null, rows: P.rowsAt ? P.rowsAt - tap : null, n: document.querySelectorAll('.pf-pop .pf-list li').length,
          asks: dep.length, answer: dep.length ? Math.max(...dep.map((e) => e.responseEnd)) - tap : null,
          long: P.long.filter(([t]) => t >= tap).map(([, d]) => d), maxEvent: P.events.filter(([t]) => t >= tap - 5).reduce((m, [, d]) => Math.max(m, d), 0) };
      }, t0);
      if (await page.evaluate(() => window.map.getPitch() > 0)) throw new Error(`${name}${pass}: the tap tilted the map`);
      out.push({ stop: `${name} ${dot.ref || ''}`.trim() + pass, ...r, ...since(m0, m1) });
    }
  }
  return out;
}

// ---- following a journey: Start, then a GPS fix every second along the way (60 fixes), at 4× CPU slowdown; then
// 20 s without fixes (the live updates only). What each costs the page's thread, and what it redraws.
const FOLLOW_FROM = [7.4475, 46.9479], FOLLOW_TO = 'Bern Brunnadern', FIXES = 60, FIX_M = 8, FOLLOW_CLOCK = '2026-12-08T17:30';
async function followPhase(page) {
  const ctx = page.context();
  await page.__cdp.send('Performance.enable');
  await page.evaluate((c) => window.map.jumpTo({ center: c, zoom: 15 }), FOLLOW_FROM);
  await page.evaluate(() => { if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click(); });
  await typeSearch(page, 'to', FOLLOW_TO);
  await page.evaluate(() => {
    const P = window.__perf; P.sets = {}; P.eases = 0;
    const m = window.map;
    for (const id of Object.keys(m.getStyle().sources)) {
      const src = m.getSource(id);
      if (src && src.setData && !src.__wrapped) { const set = src.setData.bind(src); src.setData = (d, ...a) => { P.sets[id] = (P.sets[id] || 0) + 1; if (id === 'route') P.routeData = d; return set(d, ...a); }; src.__wrapped = true; }
    }
    const ease = m.easeTo.bind(m); m.easeTo = (...a) => { P.eases++; return ease(...a); };
    P.domMut = 0;
    // (by the element changed: its id, or its class, and the nearest parent with an id)
    P.domBy = {};
    const name = (el) => { if (!el || !el.closest) el = el && el.parentElement; if (!el) return '?'; const up = el.closest('[id]'); return (el.id ? '#' + el.id : '.' + String(el.className && el.className.baseVal != null ? el.className.baseVal : el.className).split(' ')[0]) + (up && up !== el ? ' in #' + up.id : ''); };
    new MutationObserver((l) => { P.domMut += l.length; for (const m of l) { const k = name(m.target); P.domBy[k] = (P.domBy[k] || 0) + 1; } }).observe(document.body, { childList: true, subtree: true, characterData: true });
  });
  await pickFirst(page);
  await page.waitForFunction(() => /\d/.test(document.getElementById('jDep').textContent || ''), null, { polling: 50, timeout: 30000 });
  await page.waitForTimeout(3000);
  // (several ways to go: the first of the list)
  if (!(await page.locator('.pill-btn.start').count())) { await page.locator('ol.journeys li').first().tap(); await page.waitForTimeout(2000); }
  if (process.env.DEBUG) console.log('before Start', await page.evaluate(() => [document.getElementById('jDep').textContent, document.querySelectorAll('.pill-btn.start').length, [...document.querySelectorAll('.pill-btn')].map((b) => b.className + ':' + b.textContent.trim() + ':' + JSON.stringify(b.getBoundingClientRect())).join(' | '), document.body.className]));
  await page.locator('.pill-btn.start').first().tap();
  await page.waitForTimeout(3000);
  // the way, as drawn: the walks and rides in the order of their steps
  const path = await page.evaluate(() => {
    const fc = window.__perf.routeData;
    const lines = (fc ? fc.features : []).filter((f) => f.geometry.type === 'LineString' && (f.properties.kind === 'walk' || f.properties.kind === 'ride') && !f.properties.done)
      .sort((a, b) => a.properties.step - b.properties.step);
    return lines.flatMap((f) => f.geometry.coordinates);
  });
  // points FIX_M apart along it
  const R = 6371000, rad = Math.PI / 180;
  const dist = (a, b) => R * Math.hypot((b[0] - a[0]) * rad * Math.cos(a[1] * rad), (b[1] - a[1]) * rad);
  const fixes = [];
  for (let k = 0, at = 0, next = 0; k < path.length - 1 && fixes.length < FIXES; k++) {
    const d = dist(path[k], path[k + 1]);
    while (next <= at + d && fixes.length < FIXES) { const f = d ? (next - at) / d : 0; fixes.push([path[k][0] + (path[k + 1][0] - path[k][0]) * f, path[k][1] + (path[k + 1][1] - path[k][1]) * f]); next += FIX_M; }
    at += d;
  }
  await page.__cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  const out = {};
  for (const [name, run] of [
    ['fixes', async () => { for (const [lng, lat] of fixes) { await ctx.setGeolocation({ latitude: lat, longitude: lng, accuracy: 6 }); await page.waitForTimeout(1000); } }],
    ['no fixes', async () => { await page.waitForTimeout(20000); }],
  ]) {
    const t0 = await page.evaluate(() => { const P = window.__perf; P.sets = {}; P.eases = 0; P.domMut = 0; P.domBy = {}; P.frames = []; P.framing = true; return performance.now(); });
    // --prof: this part on its own
    if (prof) { await page.__cdp.send('Profiler.stop'); await page.__cdp.send('Profiler.start'); }
    const m0 = await metrics(page);
    await run();
    const m1 = await metrics(page);
    if (prof) { report('follow-' + name.replace(' ', '-'), (await page.__cdp.send('Profiler.stop')).profile); await page.__cdp.send('Profiler.start'); }
    const r = await page.evaluate((t0) => {
      const P = window.__perf; P.framing = false;
      const long = P.long.filter(([t]) => t >= t0).map(([, d]) => d);
      return { ms: performance.now() - t0, long, sets: { ...P.sets }, eases: P.eases, dom: P.domMut, domBy: Object.entries(P.domBy).sort((a, b) => b[1] - a[1]).slice(0, 12), frames: P.frames.slice() };
    }, t0);
    const n = name === 'fixes' ? fixes.length : 20;
    const per = since(m0, m1);
    out[name] = { n, ...Object.fromEntries(Object.entries(per).map(([k, v]) => [k + '/s', v / (r.ms / 1000)])), long: r.long, maxLong: Math.max(0, ...r.long),
      sets: r.sets, eases: r.eases, dom: r.dom, domBy: r.domBy, p95frame: pct(r.frames, 0.95), jank: r.frames.filter((x) => x > 33).length, fps: r.frames.length / (r.ms / 1000) };
  }
  await page.__cdp.send('Emulation.setCPUThrottlingRate', { rate: throttle ? 4 : 1 });
  out.state = await page.evaluate(() => document.getElementById('jPill')?.textContent.replace(/\s+/g, ' ').slice(0, 120));
  return out;
}

// ---- the place sheet: "Migros" + Enter → its list; a pin of it → its card; a place + Enter → its card
const PLACE_ONE = 'Einstein-Haus';
async function placePhase(page) {
  const out = [];
  await page.__cdp.send('Performance.enable');
  await page.evaluate(() => window.map.jumpTo({ center: [7.4475, 46.9479], zoom: 15 }));
  const time = async (label, act, done) => {
    const t0 = await page.evaluate(() => { window.__perf.tap = 0; return performance.now(); });
    const m0 = await metrics(page);
    await act();
    const at = await page.waitForFunction(done, null, { polling: 'raf', timeout: 20000 }).then(() => page.evaluate(() => performance.now())).catch(() => null);
    await page.waitForTimeout(500);
    const m1 = await metrics(page);
    const r = await page.evaluate(([t0, at]) => {
      const P = window.__perf, from = P.tap > t0 ? P.tap : t0;
      return { shown: at == null ? null : at - from, long: P.long.filter(([t]) => t >= from).map(([, d]) => d), maxEvent: P.events.filter(([t]) => t >= from - 5).reduce((m, [, d]) => Math.max(m, d), 0) };
    }, [t0, at]);
    out.push({ what: label, ...r, ...since(m0, m1) });
    if (process.env.DEBUG) console.log(label, await page.evaluate(() => [document.querySelector('.psheet')?.className, document.querySelectorAll('.psheet .ps-row').length, document.querySelectorAll('.place-pin').length, document.querySelector('.psheet')?.textContent.slice(0, 120), document.getElementById('q').value]));
  };
  await typeSearch(page, 'to', 'Migros');
  await time('list (Migros + Enter)', () => page.keyboard.press('Enter'), () => document.querySelectorAll('.psheet.open .ps-row').length > 0);
  await page.waitForTimeout(1500);
  // a pin in the part of the map the sheet and the search card leave free
  const pin = await page.evaluate(() => {
    const sheet = document.querySelector('.psheet').getBoundingClientRect().top, form = document.getElementById('q').getBoundingClientRect().bottom;
    const rs = [...document.querySelectorAll('.place-pin')].map((el) => el.getBoundingClientRect()).filter((r) => r.width && r.top > form + 10 && r.bottom < sheet - 10 && r.left > 0 && r.right < innerWidth);
    return rs.length ? { x: rs[0].left + rs[0].width / 2, y: rs[0].top + rs[0].height / 2 } : null;
  });
  await time('card (a pin of the list)', () => page.touchscreen.tap(pin.x, pin.y), () => { const s = document.querySelector('.psheet.open.card'); return s && !s.querySelector('.ps-loading'); });
  await page.waitForTimeout(1500);
  await page.evaluate(() => document.querySelector('.psheet button[aria-label="Back to the list"]').click());
  await page.waitForFunction(() => !document.querySelector('.psheet.card') && document.querySelectorAll('.psheet .ps-row').length > 1, null, { timeout: 10000 });
  await page.waitForTimeout(600);
  await time('card (a row of the list)', () => page.locator('.psheet .ps-row-btn').nth(1).tap(),
    () => { const s = document.querySelector('.psheet.open.card'); return s && !s.querySelector('.ps-loading'); });
  await page.waitForTimeout(1500);
  // a place found by its name: its row in the search list
  await page.evaluate(() => document.querySelector('.psheet button[aria-label="Close"]').click());
  await page.waitForTimeout(600);
  await typeSearch(page, 'to', PLACE_ONE);
  await time(`card (${PLACE_ONE}: its search row)`, () => page.locator('#results li[role=option]:not(.on-map)').first().tap(),
    () => { const s = document.querySelector('.psheet.open.card'); return s && !s.querySelector('.ps-loading'); });
  return out;
}

// --prof: the functions that took the most time (self, and with what they call) in each phase
const prof = args.includes('--prof');
function report(name, profile) {
  fs.writeFileSync(`/tmp/interaction-${name}.cpuprofile`, JSON.stringify(profile));
  const byId = new Map(profile.nodes.map((n) => [n.id, n])), parent = new Map();
  for (const n of profile.nodes) for (const c of n.children || []) parent.set(c, n.id);
  const self = new Map(), total = new Map();
  const key = (n) => `${n.callFrame.functionName || '(anon)'} ${n.callFrame.url.replace(/^.*\//, '')}:${n.callFrame.lineNumber}`;
  profile.samples.forEach((id, i) => {
    const dt = profile.timeDeltas[i] / 1000;
    self.set(key(byId.get(id)), (self.get(key(byId.get(id))) || 0) + dt);
    const seen = new Set();
    for (let x = id; x != null; x = parent.get(x)) { const k = key(byId.get(x)); if (!seen.has(k)) { seen.add(k); total.set(k, (total.get(k) || 0) + dt); } }
  });
  const top = (m, n) => [...m].filter(([k]) => !/^\((idle|program|root|garbage collector)\)/.test(k)).sort((a, b) => b[1] - a[1]).slice(0, n);
  console.log(`--- ${name}: self ms`); for (const [k, t] of top(self, 25)) console.log(String(Math.round(t)).padStart(7), k);
  console.log(`--- ${name}: total ms`); for (const [k, t] of top(total, 40)) console.log(String(Math.round(t)).padStart(7), k);
}

const browser = await chromium.launch({ executablePath: EXE, args: process.env.SWGL ? ['--use-angle=swiftshader', '--enable-unsafe-swiftshader'] : ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });
const all = [];
for (let i = 0; i < runs; i++) {
  const { ctx, page, errors } = await newPage(browser);
  const res = { run: i };
  try {
    for (const [name, fn] of [['search', searchPhase], ['journey', journeyPhase], ['map', mapPhase], ['board', boardPhase], ['place', placePhase], ['follow', followPhase]]) {
      if (!only.includes(name)) continue;
      if (prof) { await page.__cdp.send('Profiler.enable'); await page.__cdp.send('Profiler.setSamplingInterval', { interval: 500 }); await page.__cdp.send('Profiler.start'); }
      res[name] = await fn(page);
      if (prof) report(name, (await page.__cdp.send('Profiler.stop')).profile);
    }
  } catch (e) { errors.push('bench: ' + String(e).split('\n')[0]); }
  res.errors = errors;
  all.push(res);
  console.log(JSON.stringify(res, (k, v) => (k === 'long' ? (Array.isArray(v) ? v.length : v) : typeof v === 'number' ? Math.round(v) : v)));
  await ctx.close();
}
await browser.close();

// ---- medians over the runs
if (only.includes('search')) {
  console.log(`SEARCH (ms after the last key, a key every ${KEY_MS} ms; median)  first  engine   final  rows  maxEvent  long   requests: engine swisstopo photon`);
  for (const q of all[0].search?.map((s) => s.q) || []) {
    const xs = all.map((r) => r.search?.find((s) => s.q === q)).filter(Boolean);
    console.log('  ' + q.padEnd(24), String(r0(med(xs.map((x) => x.first)))).padStart(29), String(r0(med(xs.map((x) => x.engine)))).padStart(7), String(r0(med(xs.map((x) => x.final)))).padStart(7),
      String(med(xs.map((x) => x.rows))).padStart(5), String(r0(med(xs.map((x) => x.maxEvent)))).padStart(9), String(med(xs.map((x) => x.long.length))).padStart(5),
      String(med(xs.map((x) => x.nEngine))).padStart(17), String(med(xs.map((x) => x.nSwisstopo))).padStart(9), String(med(xs.map((x) => x.nPhoton))).padStart(6));
  }
  const firsts = all.flatMap((r) => (r.search || []).map((s) => s.first));
  const sum = (k) => all.reduce((n, r) => n + (r.search || []).reduce((m, s) => m + s[k], 0), 0) / all.length;
  console.log('  ALL median first', r0(med(firsts)), ' engine', r0(med(all.flatMap((r) => (r.search || []).map((s) => s.engine)))),
    ' final', r0(med(all.flatMap((r) => (r.search || []).map((s) => s.final)))), ' requests per run: engine', sum('nEngine'), 'swisstopo', sum('nSwisstopo'), 'photon', sum('nPhoton'));
}
if (only.includes('journey')) {
  console.log('JOURNEY (ms after the tap)                       shown  refined  draws  long  maxLong   ask  answer');
  for (const t of all[0].journey?.map((s) => s.trip) || []) {
    const xs = all.map((r) => r.journey?.find((s) => s.trip === t)).filter(Boolean);
    console.log('  ' + t.padEnd(44), String(r0(med(xs.map((x) => x.shown)))).padStart(6), String(r0(med(xs.map((x) => x.refined)))).padStart(8),
      String(med(xs.map((x) => x.draws))).padStart(6), String(med(xs.map((x) => x.long.length))).padStart(5), String(r0(med(xs.map((x) => Math.max(0, ...x.long))))).padStart(8),
      String(r0(med(xs.map((x) => x.ask)))).padStart(5), String(r0(med(xs.map((x) => x.answer)))).padStart(7));
  }
}
if (only.includes('map')) {
  console.log('MAP (frame ms)        p50    p95    max  jank>33  fps  long  tbt');
  for (const k of Object.keys(all[0].map || {})) {
    const xs = all.map((r) => r.map?.[k]).filter(Boolean);
    const m = (f) => med(xs.map((x) => x[f]));
    console.log('  ' + k.padEnd(16), String(m('p50')).padStart(6), String(m('p95')).padStart(6), String(m('max')).padStart(6), String(m('jank')).padStart(8), String(m('fps')).padStart(5), String(m('long')).padStart(5), String(m('tbt')).padStart(5));
  }
}
if (only.includes('board')) {
  console.log('BOARD (ms after the tap)                card   rows  n  asks  answer  long  maxEvent  script  layout+style');
  for (const k of all[0].board?.map((b) => b.stop) || []) {
    const xs = all.map((r) => r.board?.find((b) => b.stop === k)).filter(Boolean), m = (f) => r0(med(xs.map(f)));
    console.log('  ' + k.padEnd(36), String(m((x) => x.card)).padStart(6), String(m((x) => x.rows)).padStart(6), String(m((x) => x.n)).padStart(2), String(m((x) => x.asks)).padStart(5),
      String(m((x) => x.answer)).padStart(7), String(m((x) => x.long.length)).padStart(5), String(m((x) => x.maxEvent)).padStart(9), String(m((x) => x.Script)).padStart(7), String(m((x) => x.Layout + x.RecalcStyle)).padStart(13));
  }
}
if (only.includes('place')) {
  console.log('PLACE SHEET (ms after the tap / Enter)          shown  long  maxEvent  script  layout+style');
  for (const k of all[0].place?.map((b) => b.what) || []) {
    const xs = all.map((r) => r.place?.find((b) => b.what === k)).filter(Boolean), m = (f) => r0(med(xs.map(f)));
    console.log('  ' + k.padEnd(44), String(m((x) => x.shown)).padStart(6), String(m((x) => x.long.length)).padStart(5), String(m((x) => x.maxEvent)).padStart(9), String(m((x) => x.Script)).padStart(7), String(m((x) => x.Layout + x.RecalcStyle)).padStart(13));
  }
}
if (only.includes('follow')) {
  console.log('FOLLOW (4x CPU; per second)   script  task  layout+style  long  maxLong  easeTo  setData  dom  p95frame  jank  fps');
  for (const k of ['fixes', 'no fixes']) {
    const xs = all.map((r) => r.follow?.[k]).filter(Boolean), m = (f) => r0(med(xs.map(f)));
    const sets = xs[0] ? Object.keys(xs[0].sets).map((id) => `${id}:${med(xs.map((x) => x.sets[id] || 0))}`).join(' ') : '';
    console.log('  ' + `${k} (${xs[0]?.n})`.padEnd(28), String(m((x) => x['Script/s'])).padStart(6), String(m((x) => x['Task/s'])).padStart(5), String(m((x) => x['Layout/s'] + x['RecalcStyle/s'])).padStart(13),
      String(m((x) => x.long.length)).padStart(5), String(m((x) => x.maxLong)).padStart(8), String(m((x) => x.eases)).padStart(7), ('  ' + sets).padEnd(9), String(m((x) => x.dom)).padStart(5),
      String(m((x) => x.p95frame)).padStart(9), String(m((x) => x.jank)).padStart(5), String(m((x) => x.fps)).padStart(4));
  }
  console.log('  pill:', all.map((r) => r.follow?.state).join(' | '));
}
console.log('errors:', [...new Set(all.flatMap((r) => r.errors))].slice(0, 10));
if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
