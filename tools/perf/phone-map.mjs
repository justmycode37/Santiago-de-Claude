// How long the map takes on a phone: opening it (map and satellite), changing to satellite, and drawing a planned route,
// on a first visit and on later ones. See docs/map-performance.md for what is measured and how.
//   node tools/perf/phone-map.mjs [--dist apps/web/dist] [--runs 4] [--net 4g,train,fast] [--view map,satellite] [--route zurich|thun|wankdorf]
//     [--visits first,again,nextday] [--switch] [--cpu 4] [--json out.json] [--requests] [--shots dir] [--trace dir]
//   node tools/perf/phone-map.mjs compare a.json b.json
// The first run of a kind records the servers' answers (REPLAY_DIR) and repeats itself until none is missing. DEBUG=1 names those that were.
// Linux only (network namespaces). Needs playwright-core (PLAYWRIGHT_DIR) and its Chromium (CHROME).
import { execFileSync, fork, spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http2 from 'node:http2';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import {
  cacheRead,
  cacheWrite,
  CHROME_EXE,
  ENGINE,
  cli,
  kb,
  loadChromium,
  med,
  PHONE,
  sha1,
  stripHeaders,
  wait,
} from './pw.mjs';

const SELF = fileURLToPath(import.meta.url),
  SITE = 'justmycode37.github.io',
  BASE = '/Santiago-de-Claude/',
  CLOCK = '2026-12-23T10:00+01:00';
const CACHE = (process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay-phone-map`).replace(/\/?$/, '/');
// One-way delay in ms (so half the round trip) and rate, given to the kernel: every connection pays them, workers' too.
const NETS = { fast: [5, '100mbit'], '4g': [25, '30mbit'], train: [60, '4mbit'] };
const BERN = [7.4391, 46.949];
const ROUTES = {
  zurich: ['Zürich HB', [8.5402, 47.3779]],
  thun: ['Thun', [7.6297, 46.7548]],
  wankdorf: ['Bern Wankdorf', [7.466, 46.9677]],
};
const LANES = (process.env.LANES || '0-3;4-7').split(';'); // the processors each browser runs on; one browser a lane
const GET_THINK_MS = 20; // what a tile server takes itself (measured: 15 to 70 ms with the connection open)
const KINDS = [
  [/\/Engine\//, 'engine'],
  [/^wmts\./, 'photo'],
  [/mapterhorn/, 'terrain'],
  [/^3d\.geo/, 'buildings'],
  [/\.pbf$/, 'vector'],
  [/\/(styles|tiles)\//, 'style'],
  [/stations3d/, 'station models'],
  [/\/map-places\/|\/ski\/|\/mtb\//, 'add-ons'],
  [/\/three-|station-view|station3d-solid/, '3D view'],
  [/platforms/, 'platforms'],
];
const kindOf = (u) => (/\/fonts\//.test(u) ? 'fonts' : (KINDS.find(([re]) => re.test(u))?.[1] ?? 'app'));
const list = (s) => s.split(',').filter(Boolean);

// ---- In the page ----------------------------------------------------------------------------------------------------
function probe({ view, clock }) {
  // (not with ?clock=: an address that asks for something turns off what the app fetches ahead)
  sessionStorage.getItem('clock') ?? sessionStorage.setItem('clock', String(clock - Date.now()));
  localStorage.setItem('onboarding', 'done');
  localStorage.setItem('mapView', view);
  if (!localStorage.getItem('lastLocation')) localStorage.setItem('lastLocation', '[7.4391,46.949]');
  const now = () => Math.round(performance.now()),
    B = (window.__bench = { at: {}, long: [], sets: [], route: null });
  const once = (k, o = B.at) => (o[k] ??= now());
  performance.setResourceTimingBufferSize(20000);
  new PerformanceObserver((l) => l.getEntries().forEach((e) => B.long.push([e.startTime, e.duration]))).observe({
    type: 'longtask',
    buffered: true,
  });
  // Seen: on the screen, whoever drew it. The kept picture of the map at a start, the journey's line before MapLibre has it.
  new PerformanceObserver((l) =>
    l
      .getEntries()
      .forEach((e) => (B.at.seen = Math.round(Math.min(B.at.seen ?? Infinity, e.renderTime || e.loadTime)))),
  ).observe({ type: 'element', buffered: true });
  const LINES = ['route-ride', 'route-ride-tunnel', 'route-walk', 'route-walk-tunnel', 'route-walk-approx'];
  const groundOf = (m) => (m.getSource('swissimage_wmts') ? 'swissimage_wmts' : 'base_v1.0.0');
  const drawnTiles = (m, id = groundOf(m), t = m.style?.tileManagers?.[id]) =>
    t ? t.getRenderableIds().filter((x) => t.getTileByID(x)?.hasData()).length : 0;
  const full = (m) => m.isStyleLoaded() && m.loaded() && m.areTilesLoaded();
  const timer = setInterval(() => {
    const m = window.map;
    if (!m || typeof m.on !== 'function') return;
    clearInterval(timer);
    once('map');
    m.on('render', () => {
      const R = B.route,
        src = m.getSource('route');
      if (!B.at.full && m.getStyle?.() && m.getSource(groundOf(m))) {
        once('style');
        if (drawnTiles(m)) once('firstTile'), once('seen');
        if (drawnTiles(m) && full(m)) once('full');
      }
      if (B.sw && !B.sw.full && m.getSource('swissimage_wmts') && drawnTiles(m)) {
        once('firstTile', B.sw);
        if (full(m) && !document.querySelector('.satellite-cover')) once('full', B.sw);
      }
      if (src && !src.__seen) {
        const set = src.setData.bind(src);
        src.__seen = true;
        src.setData = (d, ...a) => (
          B.route && d.features?.length && (B.route.sets.push(now()), delete B.route.at.full), set(d, ...a)
        );
      }
      if (!R?.sets.length) return;
      if (
        !R.at.line &&
        m.isSourceLoaded('route') &&
        LINES.some((l) => m.getLayer(l)) &&
        m.queryRenderedFeatures({ layers: LINES.filter((l) => m.getLayer(l)) }).length
      )
        once('line', R.at), once('seen', R.at);
      if (m.isMoving()) delete R.at.full;
      else if (R.at.line && (R.at.moved || now() - R.sets[0] > 150) && full(m))
        // (no move at all: the camera was there before the answer)
        once('full', R.at), once('drawn', R.at);
    });
    m.on('moveend', () => B.route?.sets.length && (B.route.at.moved = now()));
  }, 4);
  window.__plan = ([title, lngLat]) => {
    B.route = { t0: now(), at: {}, sets: [] };
    new MutationObserver(
      (all) =>
        all.some((m) => [...m.addedNodes].some((n) => n.className === 'quick-line')) &&
        requestAnimationFrame(() => scheduler.postTask(() => once('seen', B.route.at), { priority: 'user-blocking' })),
    ).observe(document.querySelector('#map .maplibregl-canvas-container'), { childList: true });
    window.showDestinationJourney({ title, lngLat });
  };
  window.__switch = () => {
    B.sw = { t0: now() };
    document.querySelector('#viewPick button[data-view="satellite"]').click();
  };
}
const quiet = (page, what, ms) =>
  page.waitForFunction(
    ([what, ms]) => {
      const B = window.__bench,
        o = what === 'open' ? B?.at : what === 'switch' ? B?.sw : B?.route?.at;
      return o?.full && performance.now() - o.full > ms;
    },
    [what, ms],
    { timeout: 60000, polling: 100 },
  );

// ---- The servers, in the namespace ----------------------------------------------------------------------------------
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.webp': 'image/webp',
  '.wasm': 'application/wasm',
  '.webmanifest': 'application/manifest+json',
};
const gz = new Map();
const zipped = (key, body) => gz.get(key) ?? gz.set(key, zlib.gzipSync(body, { level: 6 })).get(key);
/** The fields of a protobuf message, `null` if it is not one: [number and type, value (varint) or bytes]. */
function fieldsOf(b) {
  const out = [],
    varint = () => {
      let v = 0,
        m = 1,
        c;
      do {
        if (at >= b.length) return NaN;
        v += ((c = b[at++]) & 127) * m;
        m *= 128;
      } while (c > 127);
      return v;
    };
  let at = 0;
  while (at < b.length) {
    const key = varint(),
      type = key % 8,
      size = type === 0 ? 0 : type === 1 ? 8 : type === 5 ? 4 : type === 2 ? varint() : NaN,
      value = type === 0 ? varint() : b.subarray(at, (at += size));
    if (Number.isNaN(size) || Number.isNaN(value) || key < 8 || at > b.length) return null;
    out.push([key, value]);
  }
  return out;
}
/** A gRPC-web body without the five bytes before its one message. */
const message = (b) => (b.length >= 5 && b[0] === 0 && b.readUInt32BE(1) === b.length - 5 ? b.subarray(5) : b);
/** How many seconds lie between two requests that differ in nothing but their times (`uint32`s since 1970), else Infinity. */
function timeApart(a, b) {
  if (a.equals(b)) return 0;
  const x = fieldsOf(a),
    y = fieldsOf(b);
  if (!x || !y || x.length !== y.length) return Infinity;
  return x.reduce((sum, [key, v], i) => {
    const [other, w] = y[i];
    if (key !== other) return Infinity;
    if (typeof v !== 'number') return sum + timeApart(v, w);
    return v === w ? sum : v > 1e9 && w > 1e9 ? sum + Math.abs(v - w) : Infinity;
  }, 0);
}
/** The recorded answer to a request, or (POST) to one that differs only in its time. */
function recorded(method, url, body) {
  const base = CACHE + sha1(`${method} ${url} ${sha1(body)}`),
    own = cacheRead(base);
  if (own || method !== 'POST') return own && { ...own, base };
  let best = null,
    least = Infinity;
  for (const f of fs.existsSync(CACHE + sha1(url))
    ? fs
        .readFileSync(CACHE + sha1(url), 'utf8')
        .trim()
        .split('\n')
    : []) {
    const m = cacheRead(CACHE + f),
      b = m && Buffer.from(m.body64, 'base64');
    const d = b ? timeApart(message(b), message(body)) : Infinity;
    if (d < least) [least, best] = [d, { ...m, base: CACHE + f }];
  }
  return best;
}
/** Run by the parent, which has the network: asks the real server and keeps its answer. */
async function record({ method, url, headers, body64 }) {
  const body = Buffer.from(body64, 'base64'),
    base = CACHE + sha1(`${method} ${url} ${sha1(body)}`);
  if (cacheRead(base)) return;
  const t0 = performance.now(),
    send = Object.fromEntries(
      Object.entries(headers).filter(([k]) => /^(content-type|accept|origin|connect-|access-control-|x-)/.test(k)),
    );
  try {
    const r = await fetch(url, {
        method,
        headers: send,
        ...(method === 'POST' && { body }),
        signal: AbortSignal.timeout(20000),
      }),
      ms = Math.round(performance.now() - t0);
    const got = Buffer.from(await r.arrayBuffer());
    if (r.status >= 500 || r.status === 429) return;
    cacheWrite(
      base,
      {
        url,
        method,
        ms,
        status: r.status,
        headers: stripHeaders(Object.fromEntries(r.headers), ['connection']),
        zip: r.headers.has('content-encoding'),
        ...(method === 'POST' && { body64 }),
      },
      got,
    );
    if (method === 'POST') fs.appendFileSync(CACHE + sha1(url), path.basename(base) + '\n');
  } catch (e) {
    console.error('not recorded:', url.slice(0, 120), String(e.message));
  }
}
function startServers({ dist, ask, dir }) {
  const log = [],
    openssl = (...a) => execFileSync('openssl', a, { stdio: 'pipe' }),
    key = `${dir}/key.pem`,
    cert = `${dir}/cert.pem`;
  const hosts = [
    SITE,
    'vectortiles.geo.admin.ch',
    'wmts.geo.admin.ch',
    '3d.geo.admin.ch',
    'api3.geo.admin.ch',
    'tiles.mapterhorn.com',
    ENGINE.hostname,
    'photon.komoot.io',
    'other.invalid',
  ];
  openssl(
    'req',
    '-x509',
    '-newkey',
    'ec',
    '-pkeyopt',
    'ec_paramgen_curve:prime256v1',
    '-nodes',
    '-keyout',
    key,
    '-out',
    cert,
    '-days',
    '2',
    '-subj',
    '/CN=bench',
    '-addext',
    `subjectAltName=${hosts.map((h) => 'DNS:' + h).join(',')}`,
  );
  const serve = async (req, res) => {
    const host = req.headers[':authority'],
      url = `https://${host}${req.url}`,
      method = req.method,
      entry = { at: Date.now(), url, method, bytes: 0 };
    if (/\.(googleapis|google|gvt1)\.com$/.test(host)) return res.writeHead(404).end(); // Chrome's own (updates, autofill)
    const chunks = [];
    log.push(entry);
    for await (const c of req) chunks.push(c);
    const end = (status, headers, body) => {
      Object.assign(entry, { status, bytes: body.length });
      if (res.stream.destroyed) return;
      res.on('finish', () => (entry.done = Date.now()));
      res.writeHead(status, { ...headers, 'content-length': body.length });
      res.end(method === 'HEAD' ? undefined : body);
    };
    const any = { 'access-control-allow-origin': '*' },
      body = Buffer.concat(chunks);
    if (host === SITE) {
      // as GitHub Pages answers
      const file = path.join(
        dist,
        decodeURIComponent(new URL(url).pathname.replace(BASE, '/')).replace(/\/$/, '/index.html'),
      );
      if (!file.startsWith(dist) || !fs.existsSync(file) || !fs.statSync(file).isFile())
        return end(404, {}, Buffer.from('not found'));
      const raw = fs.readFileSync(file),
        type = TYPES[path.extname(file)] || 'application/octet-stream',
        etag = `"${sha1(raw).slice(0, 16)}"`;
      const head = { 'content-type': type, 'cache-control': 'max-age=600', etag, 'access-control-allow-origin': '*' };
      if (req.headers['if-none-match'] === etag) return end(304, head, Buffer.alloc(0));
      await wait(5);
      return /^(text|application\/(javascript|json|manifest))|svg/.test(type)
        ? end(200, { ...head, 'content-encoding': 'gzip', vary: 'accept-encoding' }, zipped(file, raw))
        : end(200, head, raw);
    }
    let m = recorded(method, url, body);
    if (!m) {
      entry.miss = true;
      await ask({
        method,
        url,
        headers: Object.fromEntries(Object.entries(req.headers).filter(([k]) => !k.startsWith(':'))),
        body64: body.toString('base64'),
      });
      m = recorded(method, url, body);
      if (!m) return end(504, any, Buffer.alloc(0));
    } else await wait(method === 'POST' ? m.ms : GET_THINK_MS);
    const raw = fs.readFileSync(m.base + '.bin'),
      h = {
        ...Object.fromEntries(
          Object.entries(m.headers).filter(
            ([k]) => !/^(age|alt-svc|set-cookie|date|expires|keep-alive|via|x-)/.test(k),
          ),
        ),
        'access-control-allow-origin': m.headers['access-control-allow-origin'] ?? '*',
      };
    return m.zip && raw.length > 256
      ? end(m.status, { ...h, 'content-encoding': 'gzip' }, zipped(m.base, raw))
      : end(m.status, h, raw);
  };
  const tls = { key: fs.readFileSync(key), cert: fs.readFileSync(cert) };
  // An address a host: on one address Chrome would put all hosts on one connection, which the real ones are not.
  hosts.forEach((h, i) =>
    http2
      .createSecureServer(
        { ...tls, settings: { maxConcurrentStreams: 128, initialWindowSize: 1 << 20 } },
        (q, r) => void serve(q, r).catch(() => r.stream.destroy()),
      )
      .on('sessionError', () => {})
      .listen(Number((h === ENGINE.hostname && ENGINE.port) || 443), `127.0.1.${i + 1}`),
  );
  const spki = crypto
    .createHash('sha256')
    .update(new crypto.X509Certificate(tls.cert).publicKey.export({ type: 'spki', format: 'der' }))
    .digest('base64');
  return {
    log,
    args: [
      `--host-resolver-rules=${hosts.map((h, i) => `MAP ${h} 127.0.1.${i + 1}`).join(',')},MAP * 127.0.1.${hosts.length}`,
      `--ignore-certificate-errors-spki-list=${spki}`,
    ],
  };
}

// ---- One lane: a namespace, its shaped network, one browser at a time ---------------------------------------------------
async function lane(cfg) {
  const { net, cpus, cpu, dist, shots } = cfg,
    dir = fs.mkdtempSync(`${os.tmpdir()}/phone-map-`),
    [delay, rate] = NETS[net];
  const sh = (c, ...a) => execFileSync(c, a, { stdio: 'inherit' });
  sh('ip', 'link', 'set', 'lo', 'mtu', '1500', 'up');
  sh('tc', 'qdisc', 'add', 'dev', 'lo', 'root', 'netem', 'delay', `${delay}ms`, 'rate', rate, 'limit', '2000');
  const waiting = new Map();
  let asks = 0;
  const ask = (r) => new Promise((ok) => (waiting.set(++asks, ok), process.send({ ask: asks, r })));
  const servers = startServers({ dist, ask, dir }),
    exe = `${dir}/chrome`;
  fs.writeFileSync(exe, `#!/bin/sh\nexec taskset -c ${cpus} "${CHROME_EXE}" "$@"\n`, { mode: 0o755 });
  // Slower processors: busy loops that share the browser's. Chrome's own throttling slows only the page's main thread, not the workers that read the tiles.
  const [a, b = a] = cpus.split('-').map(Number),
    burners = [];
  for (let c = a; c <= b; c++)
    for (let i = 1; i < cpu; i++)
      burners.push(spawn('taskset', ['-c', String(c), 'sh', '-c', 'while :; do :; done'], { stdio: 'ignore' }));
  const slow = (on) => burners.forEach((p) => p.kill(on ? 'SIGCONT' : 'SIGSTOP'));
  slow(false);
  const chromium = await loadChromium();
  const usage = (from, until) => {
    const out = { requests: 0, kB: 0, by: {} };
    for (const e of servers.log)
      if (e.at >= from && e.at <= until) {
        const k = kindOf(e.url.replace(/^https:\/\//, '')),
          o = (out.by[k] ??= [0, 0]);
        [out.requests, out.kB, o[0], o[1]] = [
          out.requests + 1,
          out.kB + e.bytes / 1024,
          o[0] + 1,
          o[1] + e.bytes / 1024,
        ];
      }
    out.kB = Math.round(out.kB);
    for (const o of Object.values(out.by)) o[1] = Math.round(o[1]);
    return out;
  };
  async function visit({ profile, visit: name, view, route, doSwitch, id }) {
    if (name === 'nextday') fs.rmSync(`${profile}/Default/Cache`, { recursive: true, force: true }); // the browser's own cache has run out; the service worker's stays
    const from = servers.log.length;
    const ctx = await chromium.launchPersistentContext(profile, {
      executablePath: exe,
      headless: true,
      ...PHONE,
      serviceWorkers: 'allow',
      permissions: ['geolocation'],
      geolocation: { longitude: BERN[0], latitude: BERN[1], accuracy: 15 },
      args: [
        '--use-angle=vulkan',
        '--enable-features=Vulkan',
        '--enable-gpu',
        '--ignore-gpu-blocklist',
        ...servers.args,
        ...(cfg.trace
          ? [
              '--trace-startup=devtools.timeline,blink.user_timing,loading,disabled-by-default-v8.cpu_profiler',
              `--trace-startup-file=${cfg.trace}/${id}-${view}-${name}.json`,
              '--trace-startup-duration=60',
              '--trace-startup-format=json',
            ]
          : []),
      ],
    });
    const errors = [],
      out = [];
    try {
      const page = ctx.pages()[0] ?? (await ctx.newPage());
      // The browser is running, as a phone's mostly is: its graphics process has started and drawn. Cold, this computer's driver takes a second at
      // the slowed speed to do so, and nothing is painted before.
      await page.evaluate(async () => {
        const c = document.body.appendChild(document.createElement('canvas')),
          gl = c.getContext('webgl2');
        for (let i = 0; i < 10; i++)
          gl.clearColor(i / 10, 0, 0, 1), gl.clear(gl.COLOR_BUFFER_BIT), await new Promise(requestAnimationFrame);
        c.remove();
      });
      await ctx.addInitScript(probe, { view, clock: Date.parse(CLOCK) });
      const shot = (k) => shots && page.screenshot({ path: `${shots}/${id}-${name}-${k}.png` });
      if (process.env.DEBUG) page.on('console', (m) => m.text().startsWith('bench') && console.error(m.text()));
      page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
      slow(true);
      await page.goto(`https://${SITE}${BASE}`, { waitUntil: 'commit', timeout: 60000 });
      await quiet(page, 'open', 1500);
      const read = () =>
        page.evaluate(() => ({
          ...window.__bench,
          origin: performance.timeOrigin,
          page: Math.round(performance.getEntriesByType('navigation')[0].responseStart),
        }));
      const busy = (B, a, b) =>
        Math.round(B.long.filter(([t]) => t >= a && t <= b).reduce((s, [, d]) => s + d - 50, 0));
      const B = await read(),
        row = (what, o) => out.push({ what, view: doSwitch ? 'satellite' : view, visit: name, net, id, ...o });
      row('open', {
        view,
        page: B.page,
        ...B.at,
        blocked: busy(B, 0, B.at.full),
        ...usage(B.origin, B.origin + B.at.full),
      });
      await shot('open');
      if (doSwitch) {
        await page.evaluate(() => window.__switch());
        await quiet(page, 'switch', 500);
        const { sw, origin } = await read();
        row('switch', {
          firstTile: sw.firstTile - sw.t0,
          full: sw.full - sw.t0,
          ...usage(origin + sw.t0, origin + sw.full),
        });
      }
      if (route) {
        await wait(2500); // someone looks for a place first: what the app fetches after its start is under way or done
        await page.evaluate((r) => window.__plan(r), ROUTES[route]);
        await quiet(page, 'route', 1500);
        const B2 = await read(),
          { t0, at, sets } = B2.route;
        const plan = await page.evaluate(
          (t0) =>
            performance
              .getEntriesByType('resource')
              .filter((e) => /Engine\/Plan$/.test(e.name) && e.startTime >= t0)
              .map((e) => [e.startTime, e.responseEnd])[0],
          t0,
        );
        const from0 = B2.origin + t0,
          rel = (t) => (t == null ? null : Math.round(t - t0));
        row('route', {
          route,
          asked: rel(plan?.[0]),
          answered: rel(plan?.[1]),
          given: rel(sets[0]),
          seen: rel(at.seen),
          line: rel(at.line),
          moved: rel(at.moved ?? sets[0]),
          drawn: rel(at.drawn),
          full: rel(at.full),
          draws: sets.length,
          blocked: busy(B2, t0, at.full),
          ...usage(from0, B2.origin + at.full),
        });
        await shot('route');
      }
      await wait(1000); // what the service worker still writes
      const log = servers.log.slice(from),
        start = B.origin;
      return {
        rows: out,
        errors,
        misses: log.filter((e) => e.miss).length,
        missed: log.filter((e) => e.miss).map((e) => `${e.method} ${e.url.slice(8, 110)} ${e.status}`),
        failed: log.filter((e) => e.status >= 500).map((e) => e.url),
        requests:
          cfg.requests &&
          log.map((e) => [
            Math.round(e.at - start),
            e.done ? Math.round(e.done - start) : -1,
            kb(e.bytes),
            e.status,
            kindOf(e.url.replace(/^https:\/\//, '')),
            e.url,
          ]),
      };
    } finally {
      slow(false);
      await ctx.close();
    }
  }
  const stop = () => {
    burners.forEach((p) => p.kill('SIGKILL'));
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
    process.exit(0);
  };
  process.on('disconnect', stop); // the parent was stopped: no busy loops are left behind
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(sig, stop);
  process.on('message', async (m) => {
    if (m.asked) return (waiting.get(m.asked)?.(), void waiting.delete(m.asked));
    if (m.end) return stop();
    // A session is one phone: its first visit, then the later ones with what the ones before kept.
    for (let tries = 0; ; tries++) {
      const profile = fs.mkdtempSync(`${dir}/profile-`),
        done = [];
      try {
        for (const name of m.visits) done.push(await visit({ ...m, profile, visit: name }));
      } catch (e) {
        done.push({ rows: [], errors: [String(e.message).split('\n')[0]], misses: 0, failed: [], broken: true });
      }
      fs.rmSync(profile, { recursive: true, force: true });
      const bad = done.some((d) => d.misses || d.broken);
      if (bad && tries < 5) {
        if (process.env.DEBUG)
          process.send({
            note: done
              .flatMap((d) => d.missed ?? [])
              .slice(0, 8)
              .join('\n'),
          });
        process.send({
          note: `${net} ${m.view} #${m.id}: again (${done.map((d) => (d.broken ? d.errors[0] : `${d.misses} answers recorded`)).join(', ')})`,
        });
        continue;
      }
      return process.send({ session: done, bad });
    }
  });
  process.send({ ready: true });
}

// ---- The parent ---------------------------------------------------------------------------------------------------------
const COLUMNS = {
  open: ['page', 'seen', 'firstTile', 'full', 'blocked', 'requests', 'kB'],
  switch: ['firstTile', 'full', 'requests', 'kB'],
  route: ['answered', 'seen', 'line', 'moved', 'drawn', 'full', 'draws', 'blocked', 'requests', 'kB'],
};
const groups = (rows) => Map.groupBy(rows, (r) => [r.what, r.net, r.view, r.visit].join(' '));
function table(rows) {
  for (const what of Object.keys(COLUMNS)) {
    const mine = rows.filter((r) => r.what === what);
    if (!mine.length) continue;
    console.log(
      `\n${what} (ms, median [lowest-highest])`.padEnd(38) +
        ' n  ' +
        COLUMNS[what].map((c) => c.padStart(c === 'full' ? 20 : 10)).join(''),
    );
    for (const [k, g] of groups(mine))
      console.log(
        k.padEnd(37) +
          String(g.length).padStart(2) +
          '  ' +
          COLUMNS[what]
            .map((c) => {
              const v = g.map((r) => r[c]).filter(Number.isFinite),
                m = Math.round(med(v));
              return c === 'full' ? `${m} [${Math.min(...v)}-${Math.max(...v)}]`.padStart(20) : String(m).padStart(10);
            })
            .join(''),
      );
  }
}
function compare([a, b]) {
  const [x, y] = [a, b].map((f) => groups(JSON.parse(fs.readFileSync(f, 'utf8')).rows));
  for (const [k, g] of x)
    if (y.has(k))
      for (const c of COLUMNS[k.split(' ')[0]].filter((c) => /seen|line|drawn|full|firstTile|requests|kB/.test(c))) {
        const p = med(g.map((r) => r[c])),
          q = med(y.get(k).map((r) => r[c]));
        console.log(
          k.padEnd(34),
          c.padEnd(10),
          String(p).padStart(7),
          '->',
          String(q).padStart(7),
          `${q > p ? '+' : ''}${Math.round((q / p - 1) * 100)}%`,
        );
      }
}
async function main(argv) {
  if (argv[0] === 'compare') return compare(argv.slice(1));
  if (os.platform() !== 'linux') throw new Error('phone-map needs Linux (network namespaces)');
  if (!fs.existsSync(CHROME_EXE)) throw new Error('set CHROME to a Chromium or Chrome');
  const { has, opt } = cli(argv),
    runs = Number(opt('--runs', 4)),
    nets = list(opt('--net', '4g')),
    views = list(opt('--view', 'map,satellite'));
  const route = opt('--route', 'zurich'),
    visits = list(opt('--visits', 'first,again,nextday')),
    shots = opt('--shots'),
    rows = [],
    sessions = [];
  const cfg = {
    dist: path.resolve(opt('--dist', 'apps/web/dist')),
    cpu: Number(opt('--cpu', 4)),
    requests: has('--requests'),
    shots: shots && path.resolve(shots),
    trace: opt('--trace') && path.resolve(opt('--trace')),
  };
  for (const n of nets) if (!NETS[n]) throw new Error(`--net: ${Object.keys(NETS)}`);
  for (const d of [CACHE, cfg.shots, cfg.trace]) if (d) fs.mkdirSync(d, { recursive: true });
  const jobs = [];
  for (let id = 0; id < runs; id++)
    for (const view of views) jobs.push({ id, view, visits, route: route === 'none' ? null : route });
  if (has('--switch'))
    for (let id = 0; id < runs; id++) jobs.push({ id, view: 'map', visits, route: null, doSwitch: true });
  for (const net of nets) {
    const queue = [...jobs];
    await Promise.all(
      LANES.slice(0, Math.max(1, jobs.length)).map(
        (cpus) =>
          new Promise((ok, no) => {
            const child = fork(SELF, ['--lane', JSON.stringify({ ...cfg, net, cpus })], {
              execPath: 'unshare',
              execArgv: ['-Urn', process.execPath],
            });
            const next = () => (queue.length ? child.send(queue.shift()) : child.send({ end: true }));
            child.on('message', async (m) => {
              if (m.ready) next();
              if (m.note) console.error(m.note);
              if (m.ask) await record(m.r), child.send({ asked: m.ask });
              if (!m.session) return;
              for (const v of m.session) {
                if (v.errors.length || v.failed.length) console.error('page errors:', v.errors, v.failed.slice(0, 3));
                if (!m.bad) rows.push(...v.rows);
              }
              if (m.bad) console.error('a session is left out: its answers were not all recorded');
              sessions.push(m.session);
              next();
            });
            child.on('exit', (code) => (code ? no(new Error('a lane ended early')) : ok()));
          }),
      ),
    );
  }
  table(rows);
  if (has('--requests'))
    for (const s of sessions.slice(0, 1))
      for (const v of s) {
        console.log(`\n${v.rows[0]?.visit}: from, to (ms since the page's start), kB, status, kind`);
        for (const r of v.requests)
          console.log(
            r
              .map((x, i) => (i < 4 ? String(x).padStart(6) : x))
              .join(' ')
              .slice(0, 170),
          );
      }
  if (opt('--json'))
    fs.writeFileSync(
      opt('--json'),
      JSON.stringify({ cfg, clock: CLOCK, nets: Object.fromEntries(nets.map((n) => [n, NETS[n]])), rows, sessions }),
    );
}
const argv = process.argv.slice(2);
await (argv[0] === '--lane' ? lane(JSON.parse(argv[1])) : main(argv));
