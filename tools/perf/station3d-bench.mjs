// Time from a tap to a usable 3D station view, in the app as it is published (dist/ of `npm run build -- --release`).
//   node ~/perf-bench/serve.mjs dist 8150 &
//   node tools/perf/station3d-bench.mjs http://127.0.0.1:8150/ [runs] [--throttle] [--only bern,zurich] [--journey]
// Needs playwright-core (PW=path of its node_modules, default ~/perf-bench/node_modules) and Chrome for Testing.
// Each station gets a fresh browser context (cold HTTP cache). It taps a platform dot on the map, taps
// "3D view" in its card, and measures until the view has drawn its first frame with the model (`open`), then closes
// and opens it again (`again`: the same station, data and code in memory). --press taps as a finger does: pointerdown,
// then the click 100 ms later, timed from the pointerdown. --journey plans a trip from Bern and taps
// "3D view" of its first walk, 4 s after the trip shows (`journey`: the trip's stations are preloaded in the background
// 2.5 s after it shows) and at once (`journey-quick`). --reopen: A, A again and B in one page (see below).
import { createRequire } from 'node:module';
const require = createRequire((process.env.PW || process.env.HOME + '/perf-bench/node_modules') + '/');
const { chromium } = require('playwright-core');
import fs from 'node:fs';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import http from 'node:http';

const EXE = process.env.CHROME || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';
const args = process.argv.slice(2);
const url = args[0] || 'http://127.0.0.1:8150/';
const runs = Number(args[1]) || 3;
const throttle = args.includes('--throttle');
const only = args.includes('--only') ? args[args.indexOf('--only') + 1].split(',') : null;
const log = args.includes('-v') ? (...a) => console.error(new Date().toISOString().slice(14, 23), ...a) : () => {};
const jsonOut = args.includes('--json') ? args[args.indexOf('--json') + 1] : null;
const ALL = [
  { name: 'bern', uic: '8507000', ll: [7.4393, 46.9490] },
  { name: 'zurich', uic: '8503000', ll: [8.5398, 47.3780] },
  { name: 'wankdorf', uic: '8516161', ll: [7.4660, 46.9680] },
  { name: 'rail-small', uic: '8507003', ll: [7.5055, 46.9342] }, // Gümligen: a generated layout (stations3d/layouts/)
];
const STATIONS = ALL.filter((s) => !only || only.includes(s.name));

// External requests (three.js on unpkg, the base map) are replayed from the shared harness's recordings, through CDP
// (Playwright's own routing turns the HTTP cache off). Text goes through a small local server that gzips it, as the
// CDNs do (CDP cannot fulfil a request with a compressed body). The Kante engine is not reachable (no departures),
// except with --journey, which plans its trip with the live engine.
const CACHE = process.env.REPLAY_DIR || process.env.HOME + '/perf-bench/replay/';
const isText = (m) => m.status === 200 && /text|javascript|json|css/.test(m.headers['content-type'] || '');
const gz = http.createServer((req, res) => {
  const k = CACHE + req.url.slice(1).replace(/[^0-9a-f]/g, '');
  if (!fs.existsSync(k + '.json')) { res.writeHead(404); return res.end(); }
  const m = JSON.parse(fs.readFileSync(k + '.json'));
  const body = zlib.gzipSync(fs.readFileSync(k + '.bin'), { level: 6 });
  res.writeHead(200, { 'Content-Type': m.headers['content-type'], 'Content-Encoding': 'gzip', 'Content-Length': body.length, 'Cache-Control': 'max-age=86400', 'Access-Control-Allow-Origin': '*' });
  res.end(body);
}).listen(0, '127.0.0.1');
await new Promise((r) => gz.once('listening', r));
const GZ = 'http://127.0.0.1:' + gz.address().port + '/';
async function replay(cdp) {
  await cdp.send('Fetch.enable', { patterns: [{ urlPattern: 'https://*' }] });
  cdp.on('Fetch.requestPaused', async (e) => {
    const h = crypto.createHash('sha1').update(e.request.url).digest('hex'), k = CACHE + h;
    try {
      if (e.request.method === 'GET' && fs.existsSync(k + '.json')) {
        const m = JSON.parse(fs.readFileSync(k + '.json'));
        if (isText(m)) return await cdp.send('Fetch.continueRequest', { requestId: e.requestId, url: GZ + h });
        const hs = Object.entries(m.headers).filter(([n]) => !/^(content-encoding|content-length|transfer-encoding)$/i.test(n));
        await cdp.send('Fetch.fulfillRequest', { requestId: e.requestId, responseCode: m.status, responseHeaders: hs.map(([name, value]) => ({ name, value: String(value) })), body: fs.readFileSync(k + '.bin').toString('base64') });
      } else if (/kante/.test(e.request.url) && !args.includes('--journey')) await cdp.send('Fetch.failRequest', { requestId: e.requestId, errorReason: 'ConnectionRefused' });
      else await cdp.send('Fetch.continueRequest', { requestId: e.requestId });
    } catch {}
  });
}

const browser = await chromium.launch({ executablePath: EXE, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });

async function page0(ctx) {
  const page = await ctx.newPage();
  const errors = [];
  page.on('console', (m) => { if (m.text() === 'TAP 3D') log('--- tap 3D'); else if (m.text().startsWith('perf:')) log(m.text()); });
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
  const cdp = page.__cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  await replay(cdp);
  let bytes = 0;
  const urls = new Map();
  cdp.on('Network.requestWillBeSent', (e) => urls.set(e.requestId, [e.request.url, e.timestamp]));
  cdp.on('Network.loadingFinished', (e) => { bytes += e.encodedDataLength; const u = urls.get(e.requestId); if (u) log('  req', Math.round(e.encodedDataLength / 1024) + 'k', Math.round((e.timestamp - u[1]) * 1000) + 'ms', u[0].replace(/^https?:\/\/[^/]+\//, '').slice(0, 90)); });
  await page.goto(url, { waitUntil: 'load', timeout: 120000 });
  await page.waitForFunction(() => window.map && window.map.loaded && window.map.loaded() && window.map.isStyleLoaded(), null, { timeout: 120000, polling: 50 });
  // long tasks while the view opens
  await page.evaluate(() => { window.__lt = []; new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__lt.push([e.startTime, e.duration]); }).observe({ type: 'longtask', buffered: false }); });
  log('map ready');
  return { page, cdp, errors, bytes: () => bytes };
}

// the platform dot nearest the middle of the map, tapped; then "3D view" in its card
async function tapPlatform(page, s) {
  // a numbered platform of the station (its dot), put in the middle of the map at street level, tapped
  await page.evaluate((ll) => window.map.jumpTo({ center: ll, zoom: 17.2 }), s.ll);
  const ll = await page.waitForFunction((uic) => {
    const m = window.map; if (!m.getLayer('platform-dot') || !m.areTilesLoaded()) return null;
    const f = m.queryRenderedFeatures({ layers: ['platform-dot'] }).filter((f) => f.properties.id === uic && f.properties.ref)
      .sort((a, b) => String(a.properties.ref).localeCompare(String(b.properties.ref)))[0];
    return f ? f.geometry.coordinates : null;
  }, s.uic, { timeout: 60000, polling: 200 }).then((h) => h.jsonValue());
  await page.evaluate((ll) => window.map.jumpTo({ center: ll, zoom: 18 }), ll);
  await page.waitForTimeout(300);
  const r = await page.evaluate(() => { const r = window.map.getCanvas().getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; });
  log('tap', s.name, ll);
  await page.mouse.click(r.x, r.y);
  await page.waitForSelector('.pf-pop .pf-3d:not(.pf-retry)', { timeout: 30000, state: 'attached' });
  await page.waitForTimeout(1500); // a person reads the card first (what the map loads meanwhile is done)
}

// --throttle: a slower phone on a mobile network, only while the view opens (getting the map there stays fast)
async function slow(page, on) {
  if (!throttle) return;
  const cdp = page.__cdp;
  await cdp.send('Network.emulateNetworkConditions', on ? { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 } : { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: on ? 4 : 1 });
}
// tap → the view's first frame with the model in it; returns ms (and the long tasks in between)
async function open3d(page, sel) {
  await page.evaluate(() => { window.__lt.length = 0; });
  await slow(page, true);
  const t = await page.evaluate(([sel, press]) => new Promise((resolve, reject) => {
    const b = document.querySelector(sel); if (!b) return reject(new Error('no button ' + sel));
    const t0 = performance.now();
    const done = () => requestAnimationFrame(() => requestAnimationFrame(() => resolve({ ms: performance.now() - t0, t0, title: document.querySelector('.stv-title')?.textContent })));
    const tick = () => {
      const st = document.querySelector('.stv-state');
      if (st && st.classList.contains('stv-error')) return reject(new Error('error: ' + st.textContent));
      if (document.querySelector('.stv-canvas canvas') && st && st.hidden) return done();
      if (performance.now() - t0 > 90000) return reject(new Error('timeout')); setTimeout(tick, 5);
    };
    console.log('TAP 3D');
    // --press: a finger's tap, pointerdown and the click 100 ms later (timed from the pointerdown); else the click alone
    if (press) { b.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, pointerType: 'touch', isPrimary: true })); setTimeout(() => b.click(), 100); } else b.click();
    tick();
  }), [sel, args.includes('--press')]);
  await slow(page, false);
  const lt = await page.evaluate((t0) => window.__lt.filter(([s]) => s >= t0 - 1), t.t0);
  return { title: t.title, ms: Math.round(t.ms), longest: Math.round(Math.max(0, ...lt.map((x) => x[1]))), longSum: Math.round(lt.reduce((s, x) => s + x[1], 0)) };
}
const close3d = (page) => page.evaluate(() => new Promise((r) => { document.querySelector('.stv-state')?.closest('.stv, [class*=stv]'); history.back(); setTimeout(r, 400); }));

// a trip from beside Bern station to Thun; "3D view" of its walk to the train, tapped `wait` ms after it shows
async function journeyRun(ctx, wait) {
  const { page, errors } = await page0(ctx);
  await page.evaluate(() => { window.map.jumpTo({ center: [7.4372, 46.9483], zoom: 16 }); window.showDestinationJourney({ title: 'Thun', lngLat: [7.6297, 46.7548] }); });
  const sel = '.view3d';
  for (let i = 0; i < 120 && !(await page.$(sel)); i++) {
    const first = await page.$('.jrow');
    if (first && i % 10 === 5) await first.click().catch(() => {});
    await page.waitForTimeout(500);
  }
  await page.waitForSelector(sel, { timeout: 5000, state: 'attached' });
  await page.waitForTimeout(wait);
  const r = await open3d(page, sel);
  await page.close();
  return { station: wait > 3000 ? 'journey' : 'journey-quick', ...r, errors };
}

const newCtx = async () => {
  // no position: the view shows the station (with one, near it, it would also plan the way from there)
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.addInitScript(() => { try {
    localStorage.setItem('onboarding', 'done');
    localStorage.setItem('app-extensions', JSON.stringify({ v: 1, on: { 'station-3d': true } }));
  } catch {} });
  return ctx;
};
const prof = args.includes('--prof');
async function profiled(cdp, fn) {
  if (!prof) return fn();
  await cdp.send('Profiler.enable'); await cdp.send('Profiler.setSamplingInterval', { interval: 200 }); await cdp.send('Profiler.start');
  const r = await fn();
  const { profile } = await cdp.send('Profiler.stop');
  const self = new Map(), dt = new Map(), byId = new Map(profile.nodes.map((n) => [n.id, n]));
  profile.samples.forEach((id, i) => dt.set(id, (dt.get(id) || 0) + profile.timeDeltas[i]));
  for (const [id, t] of dt) { const f = byId.get(id).callFrame; const k = (f.functionName || '(anon)') + ' ' + f.url.replace(/^.*\//, '') + ':' + f.lineNumber; self.set(k, (self.get(k) || 0) + t); }
  console.log('--- self time (ms)'); for (const [k, t] of [...self].sort((a, b) => b[1] - a[1]).slice(0, 25)) console.log(String(Math.round(t / 1000)).padStart(6), k);
  fs.writeFileSync('/tmp/station3d.cpuprofile', JSON.stringify(profile));
  return r;
}

// Each station in a page of its own (code, three.js and data not yet loaded; the map at the station, which loads
// its x-ray as it does for anyone who zooms in there)
const all = [];
// --reopen: one page opens A, closes, opens A again, then B (default: Bern, then Zürich HB; --only a,b picks them):
// what a later opening costs once the code is there (`a`, `aAgain`, `b`: B's data is new, the code is not)
if (args.includes('--reopen')) {
  // (in the order given)
  const [A, B] = only ? only.map((n) => STATIONS.find((s) => s.name === n)) : [STATIONS[0], STATIONS[1]];
  if (!A || !B) { console.error('--reopen needs two stations: --only <a>,<b> of ' + ALL.map((s) => s.name).join(', ')); process.exit(2); }
  for (let i = 0; i < runs; i++) {
    const ctx = await newCtx();
    const { page, cdp, errors } = await page0(ctx);
    try {
      const sel = '.pf-pop .pf-3d:not(.pf-retry)';
      await tapPlatform(page, A); const a = await open3d(page, sel); await close3d(page);
      await tapPlatform(page, A); const aAgain = await profiled(cdp, () => open3d(page, sel)); await close3d(page);
      await tapPlatform(page, B); const b = await profiled(cdp, () => open3d(page, sel)); await close3d(page);
      const contexts = await page.evaluate(() => document.querySelectorAll('canvas').length);
      const r = { run: i, station: A.name + '>' + B.name, a: a.ms, aAgain: aAgain.ms, aAgainLongest: aAgain.longest, b: b.ms, bLongest: b.longest, canvases: contexts };
      all.push(r); console.log(JSON.stringify(r));
    } catch (e) { console.log('reopen FAILED', e.message.split('\n')[0]); }
    if (errors.length) console.log('page errors:', errors);
    await ctx.close();
  }
}
for (let i = 0; i < (args.includes('--reopen') ? 0 : runs); i++) {
  if (args.includes('--journey')) {
    for (const wait of [4000, 300]) { const ctx = await newCtx(); try { const r = await journeyRun(ctx, wait); all.push(r); console.log(JSON.stringify(r)); } catch (e) { console.log('journey FAILED', e.message.split('\n')[0]); } await ctx.close(); }
    continue;
  }
  for (const s of STATIONS) {
    const ctx = await newCtx();
    const { page, cdp, errors, bytes } = await page0(ctx);
    try {
      await tapPlatform(page, s);
      const b0 = bytes();
      const first = await profiled(cdp, () => open3d(page, '.pf-pop .pf-3d:not(.pf-retry)'));
      const kb = Math.round((bytes() - b0) / 1024);
      await close3d(page);
      await tapPlatform(page, s);
      const again = await open3d(page, '.pf-pop .pf-3d:not(.pf-retry)');
      await close3d(page);
      const r = { run: i, station: s.name, title: first.title, open: first.ms, longest: first.longest, longSum: first.longSum, kb, again: again.ms, againLongest: again.longest };
      all.push(r); console.log(JSON.stringify(r));
    } catch (e) { console.log(s.name, 'FAILED', e.message.split('\n')[0]); }
    if (errors.length) console.log('page errors:', errors);
    await ctx.close();
  }
}
const med = (a) => { const v = [...a].sort((x, y) => x - y); return v[Math.floor(v.length / 2)]; };
for (const s of [...new Set(all.map((r) => r.station))]) {
  const rs = all.filter((r) => r.station === s);
  console.log('MEDIAN', s, Object.fromEntries(['open', 'longest', 'longSum', 'kb', 'again', 'againLongest', 'ms', 'a', 'aAgain', 'aAgainLongest', 'b', 'bLongest'].filter((k) => rs[0][k] != null).map((k) => [k, med(rs.map((r) => r[k]))])));
}
if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
await browser.close();
gz.close();
