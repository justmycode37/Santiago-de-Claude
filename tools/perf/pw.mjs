// Shared Playwright, CDP throttling, replay cache, profiler, and stats helpers for tools/perf/.
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import os from 'node:os';
import zlib from 'node:zlib';

export const PHONE = { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true };
export const CHROME_EXE =
  process.env.CHROME ||
  process.env.CHROMIUM ||
  `${os.homedir()}/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing`;
export const loadChromium = async () =>
  process.env.PLAYWRIGHT_CORE
    ? (await import(process.env.PLAYWRIGHT_CORE)).chromium
    : createRequire(
        (process.env.PW || process.env.PLAYWRIGHT_DIR || `${os.homedir()}/perf-bench`).replace(/\/?$/, '/'),
      )('playwright-core').chromium;
/** The server's address, as the page has it. */
export const ENGINE = new URL(
  JSON.parse(fs.readFileSync(new URL('../../shared/server.json', import.meta.url), 'utf8')).engine,
);
export const sha1 = (s) => crypto.createHash('sha1').update(s).digest('hex');
export const wait = (ms) => new Promise((r) => setTimeout(r, ms));
export const sum = (a) => a.reduce((s, x) => s + x, 0);
export const r0 = (x) => (x == null ? null : Math.round(x));
export const r1 = (x) => Math.round((x ?? 0) * 10) / 10;
export const kb = (b) => Math.round(b / 1024);
export const errLine = (e) => String(e?.message ?? e).split('\n')[0];
export const pct = (a, p, v = a.filter((x) => x != null && Number.isFinite(x)).sort((x, y) => x - y)) =>
  v.length ? v[Math.min(v.length - 1, Math.floor(v.length * p))] : null;
export const med = (a) => pct(a, 0.5);
export const medKeys = (rows, keys) =>
  Object.fromEntries(keys.filter((k) => rows[0]?.[k] != null).map((k) => [k, med(rows.map((r) => r[k]))]));
export const printMedians = (rows, keys, { by, json = false } = {}, fmt = (m) => (json ? JSON.stringify(m) : m)) => {
  if (!by) return console.log('MEDIAN', fmt(medKeys(rows, keys)));
  for (const g of new Set(rows.map((r) => r[by])))
    console.log(
      'MEDIAN',
      g,
      fmt(
        medKeys(
          rows.filter((r) => r[by] === g),
          keys,
        ),
      ),
    );
};
export const distM = (a, b, r = Math.PI / 180) =>
  6371000 * Math.hypot((b[0] - a[0]) * r * Math.cos(a[1] * r), (b[1] - a[1]) * r);
export const logIf = (on) => (on ? (...a) => console.error(new Date().toISOString().slice(14, 23), ...a) : () => {});
export const stripHeaders = (headers, extra = []) =>
  Object.fromEntries(
    Object.entries(headers).filter(
      ([k]) => !['content-encoding', 'content-length', 'transfer-encoding', ...extra].includes(k.toLowerCase()),
    ),
  );
export const cacheRead = (base) =>
  fs.existsSync(base + '.json') ? JSON.parse(fs.readFileSync(base + '.json', 'utf8')) : null;
export const cacheWrite = (base, meta, bin) => {
  fs.writeFileSync(base + '.bin', bin);
  fs.writeFileSync(base + '.json', JSON.stringify(meta));
};
export function recorded(cache, method, url, body) {
  const base = cache + sha1(`${method} ${url} ${sha1(body)}`);
  const hit = cacheRead(base);
  return hit && { ...hit, base };
}
export const cli = (argv = process.argv.slice(2), has = (f) => argv.includes(f)) => ({
  args: argv,
  has,
  opt: (f, d) => (has(f) ? argv[argv.indexOf(f) + 1] : d),
  opt2: (f) => (has(f) ? argv.slice(argv.indexOf(f) + 1, argv.indexOf(f) + 3) : null),
});
export async function runCmd(cmds, script, [cmd, ...rest] = process.argv.slice(2)) {
  if (cmds[cmd]) return cmds[cmd](rest);
  console.error(`usage: node ${script} <${Object.keys(cmds).join('|')}> [args...]`);
  process.exit(2);
}
const spki = (pem) =>
  crypto
    .createHash('sha256')
    .update(new crypto.X509Certificate(fs.readFileSync(pem)).publicKey.export({ type: 'spki', format: 'der' }))
    .digest('base64');
export async function launchChrome({ extraArgs = [], replay = null, fallbackExe = false, gpuArgs } = {}) {
  const base =
    gpuArgs ||
    (process.env.SWGL
      ? ['--use-angle=swiftshader', '--enable-unsafe-swiftshader']
      : ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist']);
  const rep = replay
    ? [
        `--host-resolver-rules=MAP *:443 127.0.0.1:${replay[0]}, MAP ${ENGINE.host} 127.0.0.1:${replay[0]}, EXCLUDE 127.0.0.1`,
        `--ignore-certificate-errors-spki-list=${spki(replay[1])}`,
      ]
    : [];
  return (await loadChromium()).launch({
    executablePath: fallbackExe && !fs.existsSync(CHROME_EXE) ? undefined : CHROME_EXE,
    args: [...base, ...rep, ...extraArgs],
  });
}
export async function runBrowser(opts, fn) {
  const browser = await launchChrome(opts);
  try {
    return await fn(browser);
  } finally {
    await browser.close();
  }
}
export async function throttle(cdp, on = true, { latency = 60, down = 9e6, up = 1.5e6, cpu = 4 } = {}) {
  await cdp.send('Network.emulateNetworkConditions', {
    offline: false,
    latency: on ? latency : 0,
    downloadThroughput: on ? down / 8 : -1,
    uploadThroughput: on ? up / 8 : -1,
  });
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: on ? cpu : 1 });
}
export async function openPhone(
  browser,
  { sw = 'block', colorScheme, geo, permissions, at = null, ext = null, connection = null } = {},
) {
  const ctx = await browser.newContext({
    ...PHONE,
    serviceWorkers: sw,
    ...(colorScheme && { colorScheme }),
    ...(geo && { geolocation: geo }),
    ...(permissions && { permissions }),
  });
  await ctx.addInitScript(
    ({ at, ext, connection }) => {
      try {
        localStorage.setItem('onboarding', 'done');
        if (at) localStorage.setItem('lastLocation', JSON.stringify(at));
        if (ext) localStorage.setItem('app-extensions', JSON.stringify({ v: 1, on: ext }));
      } catch {}
      if (connection)
        Object.defineProperty(navigator, 'connection', {
          configurable: true,
          value: { ...connection, addEventListener() {} },
        });
    },
    { at, ext, connection },
  );
  return ctx;
}
// Installed in the benchmark document. Keep only local method names and timings.
export function measureEngine() {
  const calls = (window.__engineCalls = []);
  window.Worker = class extends window.Worker {
    #pending = new Map();
    constructor(...args) {
      super(...args);
      this.addEventListener('message', ({ data }) => {
        if (data?.type !== 'answer') return;
        const call = this.#pending.get(data.id);
        if (call) call.responseEnd = performance.now();
        this.#pending.delete(data.id);
      });
    }
    postMessage(data, ...args) {
      if (data?.type === 'ask' && typeof data.method === 'string') {
        const call = { method: data.method.replace(/^Cached/, ''), startTime: performance.now(), responseEnd: null };
        calls.push(call);
        this.#pending.set(data.id, call);
      } else if (data?.type === 'abort') this.#pending.delete(data.id);
      super.postMessage(data, ...args);
    }
  };
}

export async function openPage(
  browser,
  {
    ctx: givenCtx,
    route,
    routeOrigin,
    init,
    doThrottle = false,
    net,
    network = true,
    longTasks,
    beforeGoto,
    goto,
    waitUntil = 'load',
    mapWait,
    ...phoneOpts
  } = {},
) {
  const ctx = givenCtx || (await openPhone(browser, phoneOpts));
  if (route) await ctx.route(routeOrigin ? (u) => !u.href.startsWith(routeOrigin) : () => true, route);
  if (longTasks)
    await ctx.addInitScript((buffered) => {
      window.__lt = [];
      new PerformanceObserver((l) =>
        l.getEntries().forEach((e) => window.__lt.push([e.startTime, e.duration])),
      ).observe({ type: 'longtask', buffered });
    }, longTasks === 'buffered');
  if (init) await ctx.addInitScript(init[0], init[1]);
  const page = await ctx.newPage(),
    cdp = (page.__cdp = await ctx.newCDPSession(page)),
    errors = [];
  if (network) await cdp.send('Network.enable');
  if (doThrottle) await throttle(cdp, true, net);
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
  if (beforeGoto) await beforeGoto({ ctx, page, cdp, errors });
  if (goto) await page.goto(goto, { waitUntil, timeout: 120000 });
  if (mapWait) await waitMap(page, mapWait === true ? {} : mapWait);
  return { ctx, page, cdp, errors };
}
export async function withPage(browser, opts, fn) {
  const p = await openPage(browser, opts);
  try {
    return await fn(p);
  } finally {
    await p.ctx.close();
  }
}
export function trackNet(cdp, onFinish, urls = new Map()) {
  cdp.on('Network.requestWillBeSent', (e) => urls.set(e.requestId, [e.request.url, e.timestamp]));
  cdp.on(
    'Network.loadingFinished',
    (e) =>
      urls.has(e.requestId) &&
      onFinish(urls.get(e.requestId)[0], e.encodedDataLength, (e.timestamp - urls.get(e.requestId)[1]) * 1000),
  );
}
export async function reqInfo(r) {
  const [res, sz] = await Promise.all([r.response().catch(() => null), r.sizes().catch(() => null)]);
  const bytes = sz ? sz.responseBodySize + sz.responseHeadersSize : 0;
  return { res, sz, bytes, zero: !!sz && bytes === 0, sw: !!res?.fromServiceWorker() };
}
export function makeRouteReplay(
  cacheDir,
  { abortRe = null, nonGet = 'continue' } = {},
  dir = cacheDir.replace(/\/?$/, '/'),
) {
  fs.mkdirSync(dir, { recursive: true });
  return async (route) => {
    const req = route.request(),
      u = req.url(),
      k = dir + sha1(u);
    if (req.method() !== 'GET') return nonGet === 'abort' ? route.abort() : route.continue();
    if (abortRe?.test(u)) return route.abort();
    const m = cacheRead(k);
    if (m) return route.fulfill({ status: m.status, headers: m.headers, body: fs.readFileSync(k + '.bin') });
    try {
      const r = await route.fetch(),
        h = stripHeaders(r.headers()),
        body = await r.body();
      cacheWrite(k, { url: u, status: r.status(), headers: h }, body);
      return route.fulfill({ status: r.status(), headers: h, body });
    } catch {
      return route.abort();
    }
  };
}
export async function startGzReplay(cacheDir, dir = cacheDir.replace(/\/?$/, '/')) {
  const isText = (m) => m.status === 200 && /text|javascript|json|css/.test(m.headers['content-type'] || '');
  const server = http
    .createServer((req, res) => {
      const k = dir + req.url.slice(1).replace(/[^0-9a-f]/g, ''),
        m = cacheRead(k);
      if (!m) return res.writeHead(404).end();
      const body = zlib.gzipSync(fs.readFileSync(k + '.bin'), { level: 6 });
      res
        .writeHead(200, {
          'Content-Type': m.headers['content-type'],
          'Content-Encoding': 'gzip',
          'Content-Length': body.length,
          'Cache-Control': 'max-age=86400',
          'Access-Control-Allow-Origin': '*',
        })
        .end(body);
    })
    .listen(0, '127.0.0.1');
  await new Promise((r) => server.once('listening', r));
  const gzUrl = `http://127.0.0.1:${server.address().port}/`;
  return {
    close: () => server.close(),
    async attach(cdp, { blockKante = false } = {}) {
      await cdp.send('Fetch.enable', { patterns: [{ urlPattern: 'https://*' }] });
      cdp.on('Fetch.requestPaused', async ({ requestId, request: { url, method } }) => {
        const h = sha1(url),
          k = dir + h,
          m = method === 'GET' ? cacheRead(k) : null;
        try {
          if (m && isText(m)) await cdp.send('Fetch.continueRequest', { requestId, url: gzUrl + h });
          else if (m)
            await cdp.send('Fetch.fulfillRequest', {
              requestId,
              responseCode: m.status,
              body: fs.readFileSync(k + '.bin').toString('base64'),
              responseHeaders: Object.entries(stripHeaders(m.headers)).map(([name, value]) => ({
                name,
                value: String(value),
              })),
            });
          else if (blockKante && url.startsWith(ENGINE.origin))
            await cdp.send('Fetch.failRequest', { requestId, errorReason: 'ConnectionRefused' });
          else await cdp.send('Fetch.continueRequest', { requestId });
        } catch {}
      });
    },
  };
}
export function printProfile(name, profile, { outFile, showTotal = false } = {}) {
  if (outFile) fs.writeFileSync(outFile, JSON.stringify(profile));
  const byId = new Map(profile.nodes.map((n) => [n.id, n])),
    parent = new Map(),
    self = new Map(),
    total = new Map();
  for (const n of profile.nodes) for (const c of n.children || []) parent.set(c, n.id);
  const key = (n) =>
    `${n.callFrame.functionName || '(anon)'} ${n.callFrame.url.replace(/^.*\//, '')}:${n.callFrame.lineNumber}`;
  profile.samples.forEach((id, i) => {
    const dt = profile.timeDeltas[i] / 1000,
      sk = key(byId.get(id));
    self.set(sk, (self.get(sk) || 0) + dt);
    if (!showTotal) return;
    for (let x = id, seen = new Set(); x != null; x = parent.get(x)) {
      const k = key(byId.get(x));
      if (!seen.has(k) && seen.add(k)) total.set(k, (total.get(k) || 0) + dt);
    }
  });
  const dump = (label, m, n) => {
    console.log(`--- ${name}: ${label} ms`);
    for (const [k, t] of [...m]
      .filter(([k]) => !showTotal || !/^\((idle|program|root|garbage collector)\)/.test(k))
      .sort((a, b) => b[1] - a[1])
      .slice(0, n)) {
      console.log(String(Math.round(t)).padStart(7), k);
    }
  };
  dump('self', self, 25);
  if (showTotal) dump('total', total, 40);
}
export async function withProfile(cdp, on, name, { interval = 200, ...opts }, fn) {
  if (!on) return fn();
  await cdp.send('Profiler.enable');
  await cdp.send('Profiler.setSamplingInterval', { interval });
  await cdp.send('Profiler.start');
  const r = await fn();
  printProfile(name, (await cdp.send('Profiler.stop')).profile, opts);
  return r;
}
export const jump = (page, o) => page.evaluate((x) => window.map.jumpTo(x), o);
export const waitMap = (page, { style = false, tiles = false, layers = false, timeout = 120000, polling = 50 } = {}) =>
  page.waitForFunction(
    ({ style, tiles, layers }) => {
      const m = window.map;
      return (
        !!m &&
        typeof m.loaded === 'function' &&
        m.loaded() &&
        (!style || (typeof m.isStyleLoaded === 'function' && m.isStyleLoaded())) &&
        (!layers || m.getStyle().layers.length > 5) &&
        (!tiles || m.areTilesLoaded())
      );
    },
    { style, tiles, layers },
    { timeout, polling },
  );
export const waitTiles = (page, timeout = 60000) =>
  page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout, polling: 100 }).catch(() => {});
export async function timeWait(page, setup, pred, { arg, delay = 0, polling = 20, timeout = 60000 } = {}) {
  const t0 = await page.evaluate(setup, arg);
  if (delay) await page.waitForTimeout(delay);
  return page
    .waitForFunction(pred, arg, { polling, timeout })
    .then(() => page.evaluate((t) => Math.round(performance.now() - t), t0))
    .catch(() => -1);
}
export async function planBernThun(page, sel) {
  await page.evaluate(() => {
    window.map.jumpTo({ center: [7.4372, 46.9483], zoom: 16 });
    window.showDestinationJourney({ title: 'Thun', lngLat: [7.6297, 46.7548] });
  });
  for (let i = 0; i < 120 && !(await page.$(sel)); i++) {
    if (i % 10 === 5) await (await page.$('.jrow'))?.click().catch(() => {});
    await page.waitForTimeout(500);
  }
  await page.waitForSelector(sel, { timeout: 5000, state: 'attached' });
}
export const rafStats = (frames, ms) => ({
  p50: r1(pct(frames, 0.5)),
  p90: r0(pct(frames, 0.9)) ?? 0,
  p95: r1(pct(frames, 0.95)),
  max: r0(Math.max(0, ...frames)),
  jank: frames.filter((x) => x > 33).length,
  frames: frames.length,
  fps: ms ? r0(frames.length / (ms / 1000)) : 0,
});
