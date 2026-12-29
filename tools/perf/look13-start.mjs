// How the page starts, the old look and the new one (?look=13) in turns, on one release build: first picture, usable, first departures, map, houses, a real
// vehicle, with the bytes and requests until each. Runs on macOS too, where phone-map.mjs cannot. See docs/look-13.md, "How it starts".
//   node apps/web/scripts/build.mts --release --no-config
//   node tools/perf/look13-start.mjs [--dist apps/web/dist] [--looks old,13] [--sizes phone,desktop] [--runs 5] [--cold] [--json out.json] [--shots dir] [--requests] [--trace]
//   node tools/perf/look13-start.mjs table out.json [other.json …]
// A round is one phone (a new profile) for each look: `cold`, a visit in between that is not counted, then `warm`, with all that the browser and the service
// worker kept (`--cold`: only the first). The network is a proxy on this computer that every connection goes through, the workers' too; Chrome slows the page's own thread only.
// The servers' answers are recorded once (REPLAY_DIR) and replayed, the engine's with the time it took. `--max-load 14`: waits while the computer is busier.
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http2 from 'node:http2';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';
import {
  CHROME_EXE,
  ENGINE,
  cacheRead,
  cacheWrite,
  cli,
  kb,
  loadChromium,
  med,
  sha1,
  stripHeaders,
  wait,
} from './pw.mjs';
const SITE = 'justmycode37.github.io',
  BASE = '/Santiago-de-Claude/',
  CLOCK = Date.parse('2026-12-23T10:00+01:00'),
  BERN = [7.4391, 46.949],
  THINK_MS = 20;
const CACHE = (process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay-look13`).replace(/\/?$/, '/');
const SIZES = {
  phone: {
    view: { viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true },
    cpu: 4,
    rtt: 60,
    rate: 10e6,
  },
  desktop: { view: { viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 }, cpu: 1, rtt: 20, rate: 50e6 },
};
const HOSTS = [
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
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.webp': 'image/webp',
  '.avif': 'image/avif',
  '.wasm': 'application/wasm',
  '.webmanifest': 'application/manifest+json',
};
const MARKS = ['picture', 'frame', 'usable', 'departures', 'map', 'houses'];

// ---- In the page ----------------------------------------------------------------------------------------------------
function probe({ clock, look }) {
  sessionStorage.getItem('clock') ?? sessionStorage.setItem('clock', String(clock - Date.now()));
  localStorage.setItem('onboarding', 'done');
  localStorage.setItem('look', look);
  if (!localStorage.getItem('lastLocation')) localStorage.setItem('lastLocation', '[7.4391,46.949]');
  performance.setResourceTimingBufferSize(5000);
  const B = (window.__b = { at: {}, blocked: 0, shift: 0 }),
    now = () => Math.round(performance.now());
  new PerformanceObserver((l) =>
    l.getEntries().forEach((e) => {
      if (e.name === 'first-contentful-paint') B.at.picture = Math.round(e.startTime);
    }),
  ).observe({ type: 'paint', buffered: true });
  new PerformanceObserver((l) => l.getEntries().forEach((e) => (B.at.largest = Math.round(e.startTime)))).observe({
    type: 'largest-contentful-paint',
    buffered: true,
  });
  new PerformanceObserver((l) => l.getEntries().forEach((e) => (B.blocked += Math.max(0, e.duration - 50)))).observe({
    type: 'longtask',
    buffered: true,
  });
  new PerformanceObserver((l) => l.getEntries().forEach((e) => (B.shift += e.value))).observe({
    type: 'layout-shift',
    buffered: true,
  });
  const tests = {
    frame: () => (look === '13' ? !!document.querySelector('.look-strip') : B.at.picture != null), // (the new look's first picture may be a lone button of the page)
    usable: () => {
      const el =
        look === '13'
          ? document.documentElement.hasAttribute('data-shell') && document.querySelector('.look-strip')
          : document.documentElement.hasAttribute('data-started') && document.querySelector('#q');
      if (!el) return false;
      const r = el.getBoundingClientRect(),
        hit = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
      return !!hit && (el.contains(hit) || hit.contains(el));
    },
    departures: () => !!document.querySelector(look === '13' ? '.look-dep' : '.home-line'),
    map: () => {
      const m = window.map;
      return (
        !!m?.loaded &&
        !!m.style?.tileManagers &&
        Object.keys(m.style.tileManagers).length > 0 &&
        m.loaded() &&
        m.areTilesLoaded()
      );
    },
    houses: () => (window.buildings3d?.cells?.() ?? 0) > 0,
  };
  const step = () => {
    for (const [k, test] of Object.entries(tests))
      if (B.at[k] == null)
        try {
          if (test()) B.at[k] = now();
        } catch {}
    requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}

// ---- The servers, and the network before them -----------------------------------------------------------------------
const gz = new Map(),
  zipped = (key, body) => gz.get(key) ?? gz.set(key, zlib.gzipSync(body, { level: 9 })).get(key);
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
const message = (b) => (b.length >= 5 && b[0] === 0 && b.readUInt32BE(1) === b.length - 5 ? b.subarray(5) : b);
/** How far apart two requests are that differ in their times and places only, else Infinity. */
function apart(a, b) {
  if (a.equals(b)) return 0;
  const x = fieldsOf(a),
    y = fieldsOf(b);
  if (!x || !y || x.length !== y.length) return a.length === b.length ? 1e6 : Infinity;
  return x.reduce(
    (sum, [key, v], i) =>
      key !== y[i][0]
        ? Infinity
        : typeof v !== 'number'
          ? sum + apart(v, y[i][1])
          : sum + Math.min(1e5, Math.abs(v - y[i][1])),
    0,
  );
}
const posts = new Map();
function recorded(method, url, body) {
  const base = CACHE + sha1(`${method} ${url} ${sha1(body)}`),
    own = cacheRead(base);
  if (own || method !== 'POST') return own && { ...own, base };
  let best = null,
    least = Infinity;
  for (const p of posts.get(url) ?? []) {
    const d = apart(message(p.body), message(body));
    if (d < least) [least, best] = [d, p];
  }
  return best && least < Infinity ? { ...cacheRead(best.base), base: best.base } : null;
}
const keepPost = (url, base, body64) =>
  (posts.get(url) ?? posts.set(url, []).get(url)).push({ base, body: Buffer.from(body64, 'base64') });
async function record(method, url, headers, body) {
  const base = CACHE + sha1(`${method} ${url} ${sha1(body)}`),
    t0 = performance.now(),
    send = Object.fromEntries(
      Object.entries(headers).filter(([k]) => /^(content-type|accept|connect-|access-control-|x-)/.test(k)),
    );
  try {
    const r = await fetch(url, {
        method,
        headers: send,
        ...(method === 'POST' && { body }),
        signal: AbortSignal.timeout(20000),
      }),
      got = Buffer.from(await r.arrayBuffer());
    if (r.status >= 500 || r.status === 429) return;
    cacheWrite(
      base,
      {
        url,
        method,
        ms: Math.round(performance.now() - t0),
        status: r.status,
        headers: stripHeaders(Object.fromEntries(r.headers), ['connection']),
        zip: r.headers.has('content-encoding'),
        ...(method === 'POST' && { body64: body.toString('base64') }),
      },
      got,
    );
    if (method === 'POST') keepPost(url, base, body.toString('base64'));
  } catch (e) {
    console.error('not recorded:', url.slice(0, 120), String(e.message));
  }
}
const N = { rtt: 60, rate: 10e6, given: 0, log: [], off: false, sockets: new Set() };
/** All connections share one line: what comes down waits in turn for its share, 4 kB at a time. */
const line = (() => {
  const queues = new Map();
  let running = false,
    credit = 0,
    last = 0;
  const run = () => {
    const now = performance.now();
    credit = Math.min((N.rate / 8 / 1000) * 6, credit + ((now - last) * N.rate) / 8000);
    last = now;
    while (credit > 0 && queues.size)
      for (const [s, q] of [...queues]) {
        if (credit <= 0) break;
        const chunk = q.parts[0],
          piece = chunk.subarray(0, 4096);
        piece.length === chunk.length ? q.parts.shift() : (q.parts[0] = chunk.subarray(4096));
        credit -= piece.length;
        q.size -= piece.length;
        setTimeout(() => {
          if (!s.destroyed) (N.given += piece.length), s.write(piece);
        }, N.rtt / 2);
        if (q.size < 1 << 17) q.from.resume();
        if (!q.parts.length) queues.delete(s);
      }
    queues.size ? setTimeout(run, 1) : (running = false);
  };
  return (s, from, chunk) => {
    const q = queues.get(s) ?? queues.set(s, { parts: [], size: 0, from }).get(s);
    q.parts.push(chunk);
    if ((q.size += chunk.length) > 1 << 18) from.pause();
    if (!running) (running = true), (last = performance.now()), (credit = 0), setTimeout(run, 0);
  };
})();
async function servers(dir) {
  const key = `${dir}/key.pem`,
    cert = `${dir}/cert.pem`,
    ports = [];
  execFileSync(
    'openssl',
    [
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
      `subjectAltName=${HOSTS.map((h) => 'DNS:' + h).join(',')}`,
    ],
    { stdio: 'pipe' },
  );
  const tls = { key: fs.readFileSync(key), cert: fs.readFileSync(cert) };
  const serve = async (req, res) => {
    const host = req.headers[':authority'],
      url = `https://${host}${req.url}`,
      method = req.method,
      entry = { at: Date.now(), url, method, bytes: 0 },
      chunks = [];
    if (/\.(googleapis|google|gstatic|gvt1)\.com$/.test(host)) return res.writeHead(404).end();
    N.log.push(entry);
    for await (const c of req) chunks.push(c);
    const body = Buffer.concat(chunks),
      end = (status, headers, b) => {
        Object.assign(entry, { status, bytes: b.length });
        if (res.stream.destroyed) return;
        res.writeHead(status, { ...headers, 'content-length': b.length });
        res.end(method === 'HEAD' ? undefined : b);
      };
    if (host === SITE) {
      // as GitHub Pages answers
      const file = path.join(
        DIST,
        decodeURIComponent(new URL(url).pathname.replace(BASE, '/')).replace(/\/$/, '/index.html'),
      );
      if (!file.startsWith(DIST) || !fs.existsSync(file) || !fs.statSync(file).isFile())
        return end(404, {}, Buffer.from('not found'));
      const raw = fs.readFileSync(file),
        type = TYPES[path.extname(file)] || 'application/octet-stream',
        etag = `"${sha1(raw).slice(0, 16)}"`,
        head = { 'content-type': type, 'cache-control': 'max-age=600', etag, 'access-control-allow-origin': '*' };
      if (req.headers['if-none-match'] === etag) return end(304, head, Buffer.alloc(0));
      await wait(5);
      return /^(text|application\/(javascript|json|manifest))|svg/.test(type)
        ? end(200, { ...head, 'content-encoding': 'gzip', vary: 'accept-encoding' }, zipped(file, raw))
        : end(200, head, raw);
    }
    let m = recorded(method, url, body);
    if (!m) {
      entry.miss = true;
      await record(
        method,
        url,
        Object.fromEntries(Object.entries(req.headers).filter(([k]) => !k.startsWith(':'))),
        body,
      );
      if (!(m = recorded(method, url, body))) return end(504, { 'access-control-allow-origin': '*' }, Buffer.alloc(0));
    } else await wait(method === 'POST' ? m.ms : THINK_MS);
    const raw = fs.readFileSync(m.base + '.bin'),
      h = {
        ...Object.fromEntries(
          Object.entries(m.headers).filter(
            ([k]) => !/^(age|alt-svc|set-cookie|date|expires|keep-alive|via|x-)/.test(k),
          ),
        ),
        'access-control-allow-origin': '*',
      };
    return m.zip && raw.length > 256
      ? end(m.status, { ...h, 'content-encoding': 'gzip' }, zipped(m.base, raw))
      : end(m.status, h, raw);
  };
  for (const _ of HOSTS) {
    const inner = http2
      .createSecureServer(
        { ...tls, settings: { maxConcurrentStreams: 128, initialWindowSize: 1 << 20 } },
        (q, r) => void serve(q, r).catch(() => r.stream.destroy()),
      )
      .on('sessionError', () => {});
    await new Promise((r) => inner.listen(0, '127.0.0.1', r));
    const outer = net.createServer((s) => {
      if (N.off) return s.destroy();
      const up = net.connect(inner.address().port, '127.0.0.1');
      let opens = N.rtt; // (its first bytes also wait for the connection itself, which is there at once on this computer)
      N.sockets.add(s);
      s.on('data', (c) => (setTimeout(() => !up.destroyed && up.write(c), N.rtt / 2 + opens), (opens = opens && 0)));
      up.on('data', (c) => line(s, up, c));
      for (const [a, b] of [
        [s, up],
        [up, s],
      ])
        a.on('close', () => (N.sockets.delete(s), setTimeout(() => b.destroy(), N.rtt * 2))), a.on('error', () => {});
    });
    await new Promise((r) => outer.listen(0, '127.0.0.1', r));
    ports.push(outer.address().port);
  }
  const spki = crypto
    .createHash('sha256')
    .update(new crypto.X509Certificate(tls.cert).publicKey.export({ type: 'spki', format: 'der' }))
    .digest('base64');
  return [
    `--host-resolver-rules=${HOSTS.map((h, i) => `MAP ${h}:${(h === ENGINE.hostname && ENGINE.port) || 443} 127.0.0.1:${ports[i]}`).join(',')},MAP *:443 127.0.0.1:${ports.at(-1)},EXCLUDE 127.0.0.1`,
    `--ignore-certificate-errors-spki-list=${spki}`,
  ];
}

// ---- A visit ----------------------------------------------------------------------------------------------------------
async function script(cdp, ctx) {
  // the page's own scripts until the first picture, from Chrome's trace
  const events = [];
  cdp.on('Tracing.dataCollected', (e) => events.push(...e.value));
  await cdp.send('Tracing.start', {
    transferMode: 'ReportEvents',
    traceConfig: { includedCategories: ['devtools.timeline', 'loading', 'v8', 'blink.user_timing'] },
  });
  return async () => {
    const done = new Promise((r) => cdp.once('Tracing.tracingComplete', r));
    await cdp.send('Tracing.end');
    await done;
    const fcp = events.filter((e) => e.name === 'firstContentfulPaint').at(-1),
      start = events.filter((e) => e.name === 'navigationStart' && e.pid === fcp?.pid && e.ts < fcp.ts).at(-1);
    if (!fcp) return null;
    let sum = 0,
      until = 0;
    for (const e of events
      .filter(
        (e) =>
          e.pid === fcp.pid &&
          e.tid === fcp.tid &&
          e.ph === 'X' &&
          e.ts > (start?.ts ?? 0) &&
          e.ts < fcp.ts &&
          /^(EvaluateScript|v8\.compile|v8\.evaluateModule|v8\.compileModule|FunctionCall|RunMicrotasks|TimerFire|EventDispatch)$/.test(
            e.name,
          ),
      )
      .sort((a, b) => a.ts - b.ts)) {
      const end = Math.min(fcp.ts, e.ts + (e.dur ?? 0));
      if (end > until) (sum += end - Math.max(until, e.ts)), (until = end);
    }
    return Math.round(sum / 1000);
  };
}
async function visit({ profile, look, size, name, args, shots, id, trace, map }) {
  const s = SIZES[size],
    from = N.log.length,
    given = N.given,
    bytesAt = [],
    errors = [];
  const ctx = await (await loadChromium()).launchPersistentContext(profile, {
    executablePath: CHROME_EXE,
    headless: true,
    ...s.view,
    serviceWorkers: 'allow',
    permissions: ['geolocation'],
    geolocation: { longitude: BERN[0], latitude: BERN[1], accuracy: 12 },
    locale: 'en-GB',
    args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist', ...args],
  });
  try {
    const page = ctx.pages()[0] ?? (await ctx.newPage()),
      cdp = await ctx.newCDPSession(page);
    // (the graphics process has started and drawn, as a running phone's has)
    await page.evaluate(async () => {
      const c = document.body.appendChild(document.createElement('canvas')),
        gl = c.getContext('webgl2');
      for (let i = 0; i < 10; i++)
        gl.clearColor(i / 10, 0, 0, 1), gl.clear(gl.COLOR_BUFFER_BIT), await new Promise(requestAnimationFrame);
      c.remove();
    });
    Object.assign(N, { rtt: s.rtt, rate: s.rate });
    await ctx.addInitScript(probe, { clock: CLOCK, look });
    page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: s.cpu });
    const ends = trace ? await script(cdp, ctx) : null,
      sample = setInterval(() => bytesAt.push([Date.now(), N.given - given]), 5);
    if (shots) fs.mkdirSync(`${shots}/${size}-${look}-${name}`, { recursive: true });
    if (shots) {
      let frames = 0;
      cdp.on(
        'Page.screencastFrame',
        (f) => (
          frames++ < 150 &&
            fs.writeFileSync(
              `${shots}/${size}-${look}-${name}/${String(Math.round(f.metadata.timestamp * 1000 - t0)).padStart(5, '0')}.jpg`,
              Buffer.from(f.data, 'base64'),
            ),
          cdp.send('Page.screencastFrameAck', { sessionId: f.sessionId }).catch(() => {})
        ),
      );
      await cdp.send('Page.startScreencast', { format: 'jpeg', quality: 70, maxWidth: 390, maxHeight: 844 });
    }
    const t0 = Date.now();
    await page.goto(`https://${SITE}${BASE}`, { waitUntil: 'commit', timeout: 60000 });
    const want = ['picture', 'usable', 'departures', 'map'];
    await page
      .waitForFunction((w) => window.__b && w.every((k) => window.__b.at[k] != null), want, {
        timeout: 20000,
        polling: 100,
      })
      .catch(async () => errors.push('not all came: ' + JSON.stringify(await page.evaluate(() => window.__b.at))));
    await wait(1500);
    const B = await page.evaluate(() => ({ ...window.__b, origin: performance.timeOrigin })),
      out = {
        id,
        size,
        look,
        visit: name,
        ...B.at,
        blocked: Math.round(B.blocked),
        shift: Math.round(B.shift * 1000) / 1000,
      };
    if (ends) out.script = await ends();
    for (const k of MARKS)
      if (B.at[k] != null) {
        const t = B.origin + B.at[k];
        out[`${k} kB`] = kb([...bytesAt].reverse().find(([at]) => at <= t)?.[1] ?? 0);
        out[`${k} requests`] = N.log.slice(from).filter((e) => e.at <= t).length;
      }
    if (shots)
      await cdp.send('Page.stopScreencast'), await page.screenshot({ path: `${shots}/${size}-${look}-${name}.png` });
    if (map && look === '13') {
      // to the map, and near: how long until houses stand and a vehicle has its own shape
      const near = await page.evaluate(async () => {
        const t = performance.now(),
          until = async (test, ms = 12000) => {
            while (performance.now() - t < ms) {
              if (test()) return Math.round(performance.now() - t);
              await new Promise(requestAnimationFrame);
            }
            return null;
          };
        document.querySelectorAll('.look-tab')[1].click();
        const houses = await until(() => (window.buildings3d?.cells() ?? 0) > 0 && !window.map.isMoving());
        window.map.jumpTo({ center: [7.4391, 46.9486], zoom: 17.8 });
        const vehicle = await until(() => (window.models3d?.whole ?? 0) + (window.models3d?.simple ?? 0) > 0);
        return { 'tap to houses': houses, 'tap to vehicle': vehicle };
      });
      Object.assign(out, near);
      if (shots) await page.screenshot({ path: `${shots}/${size}-${look}-${name}-near.png` });
    }
    // What the service worker keeps comes ten seconds after the page (KEEP_AFTER_MS)
    if (name === 'cold' && !coldOnly) {
      await page.waitForLoadState('load').catch(() => {});
      await wait(11500);
    }
    clearInterval(sample);
    const log = N.log.slice(from);
    out.total = kb(N.given - given);
    out['all requests'] = log.length;
    return {
      out,
      errors,
      misses: log.filter((e) => e.miss).length,
      log: log.map((e) => [Math.round(e.at - B.origin), kb(e.bytes), e.status, e.method, e.url]),
    };
  } finally {
    await ctx.close();
  }
}

// ---- All of them --------------------------------------------------------------------------------------------------------
const SHOWN = [
  'picture',
  'frame',
  'usable',
  'departures',
  'map',
  'houses',
  'tap to houses',
  'tap to vehicle',
  'script',
  'blocked',
  'shift',
  'picture kB',
  'usable kB',
  'departures kB',
  'map kB',
  'houses kB',
  'picture requests',
  'usable requests',
  'departures requests',
  'map requests',
  'total',
  'all requests',
];
function table(rows) {
  for (const size of new Set(rows.map((r) => r.size))) {
    const t = {};
    for (const v of ['cold', 'warm'])
      for (const look of new Set(rows.map((r) => r.look))) {
        const of = rows.filter((r) => r.size === size && r.look === look && r.visit === v);
        for (const k of SHOWN)
          if (of.some((r) => r[k] != null)) (t[k] ??= {})[`${v} ${look} (${of.length})`] = med(of.map((r) => r[k]));
      }
    console.log(size);
    console.table(t);
  }
}
const { args, has, opt } = cli(),
  coldOnly = has('--cold'),
  DIST = path.resolve(opt('--dist', 'apps/web/dist'));
if (args[0] === 'table') table(args.slice(1).flatMap((f) => JSON.parse(fs.readFileSync(f, 'utf8'))));
else {
  const dir = fs.mkdtempSync(`${os.tmpdir()}/look13-start-`),
    runs = Number(opt('--runs', 5)),
    looks = opt('--looks', 'old,13').split(','),
    rows = [],
    most = Number(opt('--max-load', 14)),
    shots = opt('--shots');
  fs.mkdirSync(CACHE, { recursive: true });
  for (const f of fs.readdirSync(CACHE))
    if (f.endsWith('.json')) {
      const m = JSON.parse(fs.readFileSync(CACHE + f, 'utf8'));
      if (m.body64 != null) keepPost(m.url, CACHE + f.slice(0, -5), m.body64);
    }
  const chrome = await servers(dir);
  for (const size of opt('--sizes', 'phone,desktop').split(','))
    for (let id = 0; id < runs; id++)
      for (const look of id % 2 ? [...looks].reverse() : looks)
        for (let tries = 0; tries < 4; tries++) {
          for (let n = 0; os.loadavg()[0] > most && n < 40; n++) await wait(15000);
          const profile = fs.mkdtempSync(`${dir}/profile-`),
            done = [],
            visits = coldOnly ? ['cold'] : ['cold', 'between', 'warm'];
          try {
            for (const name of visits)
              done.push(
                await visit({
                  profile,
                  look,
                  size,
                  name,
                  args: chrome,
                  shots,
                  id,
                  trace: has('--trace'),
                  map: has('--near') && name !== 'between',
                }),
              );
          } catch (e) {
            console.error(String(e.message).split('\n')[0]);
          }
          fs.rmSync(profile, { recursive: true, force: true });
          const missed = done.reduce((n, d) => n + d.misses, 0);
          if (done.some((d) => d.errors.length))
            console.error(
              size,
              look,
              done.map((d) => d.errors.join(' | ')),
            );
          if (done.length < visits.length || missed) {
            console.error(size, look, id, `again: ${missed} answers recorded`);
            continue;
          }
          rows.push(...done.map((d) => ({ ...d.out, load: Math.round(os.loadavg()[0]) })));
          if (has('--requests') && !id)
            for (const [i, d] of done.entries())
              if (i !== 1)
                console.log(`\n${size} ${look} ${d.out.visit}`),
                  d.log.forEach((l) =>
                    console.log(
                      l
                        .map((x, j) => (j < 3 ? String(x).padStart(6) : x))
                        .join(' ')
                        .slice(0, 190),
                    ),
                  );
          console.error(
            size,
            look,
            id,
            done
              .filter((_, i) => i !== 1)
              .map((d) => `${d.out.visit} ${MARKS.map((k) => d.out[k] ?? '–').join(' ')}`)
              .join(' · '),
            `load ${Math.round(os.loadavg()[0])}`,
          );
          break;
        }
  table(rows);
  if (opt('--json')) fs.writeFileSync(opt('--json'), JSON.stringify(rows, null, 1));
  fs.rmSync(dir, { recursive: true, force: true });
  process.exit(0);
}
