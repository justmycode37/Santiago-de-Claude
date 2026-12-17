// Shared Playwright, CDP throttling, replay cache, profiler, and stats helpers for tools/perf/.
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import os from 'node:os';
import zlib from 'node:zlib';

export const PHONE = { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true };
const DEFAULT_CHROME_EXE = [
  os.homedir(),
  'Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64',
  'Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
].join('/');
export const CHROME_EXE = process.env.CHROME || process.env.CHROMIUM || DEFAULT_CHROME_EXE;

export async function loadChromium() {
  if (process.env.PLAYWRIGHT_CORE) return (await import(process.env.PLAYWRIGHT_CORE)).chromium;
  const dir = process.env.PW || process.env.PLAYWRIGHT_DIR || `${os.homedir()}/perf-bench`;
  return createRequire(dir.replace(/\/?$/, '/'))('playwright-core').chromium;
}

export const sha1 = (s) => crypto.createHash('sha1').update(s).digest('hex');
export const wait = (ms) => new Promise((r) => setTimeout(r, ms));
export const r0 = (x) => (x == null ? null : Math.round(x));
export const pct = (a, p) => {
  const v = a.filter((x) => x != null && Number.isFinite(x)).sort((x, y) => x - y);
  return v.length ? v[Math.min(v.length - 1, Math.floor(v.length * p))] : null;
};
export const med = (a) => pct(a, 0.5);
export const medKeys = (rows, keys) =>
  Object.fromEntries(keys.filter((k) => rows[0]?.[k] != null).map((k) => [k, med(rows.map((r) => r[k]))]));

export function cli(argv = process.argv.slice(2)) {
  const has = (f) => argv.includes(f);
  const opt = (f, d) => (has(f) ? argv[argv.indexOf(f) + 1] : d);
  const opt2 = (f) => (has(f) ? argv.slice(argv.indexOf(f) + 1, argv.indexOf(f) + 3) : null);
  return { args: argv, has, opt, opt2 };
}

const spki = (pem) => {
  const der = new crypto.X509Certificate(fs.readFileSync(pem)).publicKey.export({ type: 'spki', format: 'der' });
  return crypto.createHash('sha256').update(der).digest('base64');
};

export async function launchChrome({ extraArgs = [], replay = null, fallbackExe = false, gpuArgs } = {}) {
  const chromium = await loadChromium();
  const defaultGpu = process.env.SWGL
    ? ['--use-angle=swiftshader', '--enable-unsafe-swiftshader']
    : ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'];
  const base = gpuArgs || defaultGpu;
  const rep = replay
    ? [
      `--host-resolver-rules=MAP *:443 127.0.0.1:${replay[0]}, EXCLUDE 127.0.0.1`,
      `--ignore-certificate-errors-spki-list=${spki(replay[1])}`,
    ]
    : [];
  const executablePath = fallbackExe && !fs.existsSync(CHROME_EXE) ? undefined : CHROME_EXE;
  return chromium.launch({ executablePath, args: [...base, ...rep, ...extraArgs] });
}

export async function throttle(cdp, on = true, { latency = 60, down = 9e6, up = 1.5e6, cpu = 4 } = {}) {
  const net = on
    ? { offline: false, latency, downloadThroughput: down / 8, uploadThroughput: up / 8 }
    : { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 };
  await cdp.send('Network.emulateNetworkConditions', net);
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: on ? cpu : 1 });
}

export async function openPhone(browser, { sw = 'block', colorScheme, geo, permissions, at, ext, connection } = {}) {
  const ctx = await browser.newContext({
    ...PHONE, serviceWorkers: sw,
    ...(colorScheme ? { colorScheme } : {}),
    ...(geo ? { geolocation: geo } : {}),
    ...(permissions ? { permissions } : {}),
  });
  await ctx.addInitScript(({ at, ext, connection }) => {
    try {
      localStorage.setItem('onboarding', 'done');
      if (at) localStorage.setItem('lastLocation', JSON.stringify(at));
      if (ext) localStorage.setItem('app-extensions', JSON.stringify({ v: 1, on: ext }));
    } catch {}
    if (connection) {
      Object.defineProperty(navigator, 'connection', {
        configurable: true, value: { ...connection, addEventListener() {} },
      });
    }
  }, { at: at || null, ext: ext || null, connection: connection || null });
  return ctx;
}

export async function openPage(
  browser,
  { route, routeOrigin, init, doThrottle = false, net, network = true, ...phoneOpts } = {},
) {
  const ctx = await openPhone(browser, phoneOpts);
  if (route) await ctx.route(routeOrigin ? (u) => !u.href.startsWith(routeOrigin) : () => true, route);
  if (init) await ctx.addInitScript(init[0], init[1]);
  const page = await ctx.newPage();
  const cdp = (page.__cdp = await ctx.newCDPSession(page));
  if (network) await cdp.send('Network.enable');
  if (doThrottle) await throttle(cdp, true, net);
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
  return { ctx, page, cdp, errors };
}

export function makeRouteReplay(cacheDir, { abortRe = null, nonGet = 'continue' } = {}) {
  const dir = cacheDir.replace(/\/?$/, '/');
  fs.mkdirSync(dir, { recursive: true });
  return async (route) => {
    const req = route.request();
    if (req.method() !== 'GET') return nonGet === 'abort' ? route.abort() : route.continue();
    if (abortRe?.test(req.url())) return route.abort();
    const k = dir + sha1(req.url());
    if (fs.existsSync(k + '.json')) {
      const m = JSON.parse(fs.readFileSync(k + '.json'));
      return route.fulfill({ status: m.status, headers: m.headers, body: fs.readFileSync(k + '.bin') });
    }
    try {
      const r = await route.fetch();
      const h = { ...r.headers() };
      for (const n of ['content-encoding', 'content-length', 'transfer-encoding']) delete h[n];
      const body = await r.body();
      fs.writeFileSync(k + '.bin', body);
      fs.writeFileSync(k + '.json', JSON.stringify({ url: req.url(), status: r.status(), headers: h }));
      return route.fulfill({ status: r.status(), headers: h, body });
    } catch {
      return route.abort();
    }
  };
}

export async function startGzReplay(cacheDir) {
  const dir = cacheDir.replace(/\/?$/, '/');
  const isText = (m) => m.status === 200 && /text|javascript|json|css/.test(m.headers['content-type'] || '');
  const server = http.createServer((req, res) => {
    const k = dir + req.url.slice(1).replace(/[^0-9a-f]/g, '');
    if (!fs.existsSync(k + '.json')) {
      res.writeHead(404);
      return res.end();
    }
    const m = JSON.parse(fs.readFileSync(k + '.json'));
    const body = zlib.gzipSync(fs.readFileSync(k + '.bin'), { level: 6 });
    res.writeHead(200, {
      'Content-Type': m.headers['content-type'], 'Content-Encoding': 'gzip',
      'Content-Length': body.length, 'Cache-Control': 'max-age=86400', 'Access-Control-Allow-Origin': '*',
    });
    res.end(body);
  }).listen(0, '127.0.0.1');
  await new Promise((r) => server.once('listening', r));
  const gzUrl = `http://127.0.0.1:${server.address().port}/`;
  async function attach(cdp, { blockKante = false } = {}) {
    await cdp.send('Fetch.enable', { patterns: [{ urlPattern: 'https://*' }] });
    cdp.on('Fetch.requestPaused', async (e) => {
      const h = sha1(e.request.url);
      const k = dir + h;
      try {
        if (e.request.method === 'GET' && fs.existsSync(k + '.json')) {
          const m = JSON.parse(fs.readFileSync(k + '.json'));
          if (isText(m)) {
            await cdp.send('Fetch.continueRequest', { requestId: e.requestId, url: gzUrl + h });
            return;
          }
          const hs = Object.entries(m.headers)
            .filter(([n]) => !/^(content-encoding|content-length|transfer-encoding)$/i.test(n))
            .map(([name, value]) => ({ name, value: String(value) }));
          await cdp.send('Fetch.fulfillRequest', {
            requestId: e.requestId, responseCode: m.status, responseHeaders: hs,
            body: fs.readFileSync(k + '.bin').toString('base64'),
          });
        } else if (blockKante && /kante/.test(e.request.url)) {
          await cdp.send('Fetch.failRequest', { requestId: e.requestId, errorReason: 'ConnectionRefused' });
        } else {
          await cdp.send('Fetch.continueRequest', { requestId: e.requestId });
        }
      } catch {}
    });
  }
  return { attach, close: () => server.close() };
}

export function printProfile(name, profile, { outFile, showTotal = false } = {}) {
  if (outFile) fs.writeFileSync(outFile, JSON.stringify(profile));
  const byId = new Map(profile.nodes.map((n) => [n.id, n]));
  const parent = new Map();
  const self = new Map();
  const total = new Map();
  for (const n of profile.nodes) {
    for (const c of n.children || []) parent.set(c, n.id);
  }
  const key = (n) => {
    const fn = n.callFrame.functionName || '(anon)';
    return `${fn} ${n.callFrame.url.replace(/^.*\//, '')}:${n.callFrame.lineNumber}`;
  };
  profile.samples.forEach((id, i) => {
    const dt = profile.timeDeltas[i] / 1000;
    const sk = key(byId.get(id));
    self.set(sk, (self.get(sk) || 0) + dt);
    if (!showTotal) return;
    const seen = new Set();
    for (let x = id; x != null; x = parent.get(x)) {
      const k = key(byId.get(x));
      if (!seen.has(k)) {
        seen.add(k);
        total.set(k, (total.get(k) || 0) + dt);
      }
    }
  });
  const top = (m, n) =>
    [...m]
      .filter(([k]) => !showTotal || !/^\((idle|program|root|garbage collector)\)/.test(k))
      .sort((a, b) => b[1] - a[1])
      .slice(0, n);
  console.log(`--- ${name}: self ms`);
  for (const [k, t] of top(self, 25)) console.log(String(Math.round(t)).padStart(7), k);
  if (showTotal) {
    console.log(`--- ${name}: total ms`);
    for (const [k, t] of top(total, 40)) console.log(String(Math.round(t)).padStart(7), k);
  }
}

export function waitMap(page, { style = false, tiles = false, layers = false, timeout = 120000, polling = 50 } = {}) {
  return page.waitForFunction(({ style, tiles, layers }) => {
    const m = window.map;
    if (!m || typeof m.loaded !== 'function' || !m.loaded()) return false;
    if (style && (typeof m.isStyleLoaded !== 'function' || !m.isStyleLoaded())) return false;
    if (layers && m.getStyle().layers.length <= 5) return false;
    return !tiles || m.areTilesLoaded();
  }, { style, tiles, layers }, { timeout, polling });
}
