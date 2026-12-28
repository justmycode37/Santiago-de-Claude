// Interaction benchmark: search, journey, map pan/zoom/tilt, boards, place sheets, and follow-trip.
//   node tools/perf/interaction.mjs <url> [runs] [--only search,journey,map,board,place,follow]
//     [--live] [--fast] [--throttle] [--key ms] [--prof] [--json out.json]
import fs from 'node:fs';
import os from 'node:os';
import {
  cacheRead,
  cacheWrite,
  cli,
  distM,
  errLine,
  jump,
  med,
  pct,
  printProfile,
  r0,
  rafStats,
  runBrowser,
  sha1,
  stripHeaders,
  sum,
  wait,
  waitTiles,
  withPage,
  withProfile,
} from './pw.mjs';

const { args, has, opt } = cli(),
  url = args[0] || 'http://127.0.0.1:8130/',
  runs = Number(args[1]) || 3;
const live = has('--live'),
  fast = has('--fast'),
  throttle = has('--throttle'),
  prof = has('--prof');
const only = opt('--only', 'search,journey,map').split(','),
  jsonOut = opt('--json'),
  KEY_MS = Number(opt('--key', 90));
const CACHE = (process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay-interaction/`).replace(/\/?$/, '/');
const QUERIES = process.env.QUERIES
  ? process.env.QUERIES.split(',')
  : ['Bern', 'Zürich HB', 'Kramgasse 49', 'restaurant', 'Migros', 'Wankdorf', 'apotheke', 'Bümpliz Nord'];
const JOURNEYS = [
  ['Bern', 'Zürich HB'],
  ['Bern Bahnhof', 'Bern Wankdorf'],
  ['Bern Zytglogge', 'Bern Brunnadern'],
  ['Bern', 'Lausanne'],
];
const BOARDS = [
  ['Bern Bahnhof', [7.4391, 46.949]],
  ['Bern Bahnhof bus', [7.4383, 46.9474]],
  ['Bern Zytglogge', [7.4475, 46.9479]],
  ['Bern Wankdorf Bahnhof', [7.466, 46.9677]],
];
const FOLLOW_FROM = [7.4475, 46.9479],
  FOLLOW_TO = 'Bern Brunnadern',
  FIXES = 60,
  FIX_M = 8,
  FOLLOW_CLOCK = '2026-12-08T17:30';
const METRICS = ['ScriptDuration', 'TaskDuration', 'LayoutDuration', 'RecalcStyleDuration'];

fs.mkdirSync(CACHE, { recursive: true });
const index = new Map(),
  TIMED = /\/(Plan|PlanWalk|Vehicles|Due|GetTrip)$/,
  addIdx = (u, item) => index.set(u, [...(index.get(u) || []), item]);
for (const f of fs.readdirSync(CACHE))
  if (f.endsWith('.json')) {
    const m = JSON.parse(fs.readFileSync(CACHE + f));
    if (m.body64) addIdx(m.url, { key: f.slice(0, -5), body: Buffer.from(m.body64, 'base64') });
  }
function nearest(u, body) {
  let best = null,
    bestD = Infinity;
  for (const c of index.get(u) || [])
    if (c.body.length === body.length) {
      let d = 0;
      for (let i = 0; i < body.length; i++) if (c.body[i] !== body[i]) d++;
      if (d < bestD) [bestD, best] = [d, c.key];
    }
  return bestD <= 12 ? best : null;
}
async function replay(route) {
  const req = route.request(),
    u = req.url();
  if (/StreamVehicles/.test(u) || req.method() === 'OPTIONS') return route.continue();
  const body = req.postDataBuffer() || Buffer.alloc(0);
  let k = sha1(`${req.method()} ${u} ${sha1(body)}`);
  if (!cacheRead(CACHE + k) && req.method() === 'POST' && TIMED.test(u)) k = nearest(u, body) || k;
  const hit = cacheRead(CACHE + k);
  if (hit) {
    if (!fast) await wait(hit.ms);
    return (
      hit.failed
        ? route.abort()
        : route.fulfill({ status: hit.status, headers: hit.headers, body: fs.readFileSync(CACHE + k + '.bin') })
    ).catch(() => {});
  }
  const t0 = Date.now(),
    postMeta = req.method() === 'POST' ? { body64: body.toString('base64') } : {};
  const save = (meta, bin) =>
    cacheWrite(CACHE + k, { url: u, method: req.method(), ms: Date.now() - t0, ...postMeta, ...meta }, bin);
  try {
    const r = await route.fetch({ timeout: 8000 }),
      b = await r.body(),
      h = stripHeaders(r.headers());
    save({ status: r.status(), headers: h }, b);
    if (req.method() === 'POST') addIdx(u, { key: k, body });
    return route.fulfill({ status: r.status(), headers: h, body: b }).catch(() => {});
  } catch {
    save({ failed: true }, '');
    return route.abort().catch(() => {});
  }
}
function probe() {
  const P = (window.__perf = {
    long: [],
    events: [],
    frames: [],
    mut: [],
    framing: false,
    lt: (t0) => P.long.filter(([t]) => t >= t0).map(([, d]) => d),
    ev: (a, b = Infinity) => P.events.filter(([t]) => t >= a && t <= b).reduce((m, [, d]) => Math.max(m, d), 0),
  });
  performance.setResourceTimingBufferSize(100000);
  addEventListener('keydown', () => (P.keyAt = performance.now()), true);
  for (const ev of ['touchstart', 'pointerdown']) addEventListener(ev, () => (P.tap = performance.now()), true);
  addEventListener('unhandledrejection', (e) =>
    console.log('UNHANDLED', String(e.reason?.stack || e.reason).slice(0, 300)),
  );
  for (const [type, opts, fn] of [
    ['longtask', {}, (e) => P.long.push([e.startTime, e.duration])],
    ['event', { durationThreshold: 16 }, (e) => P.events.push([e.startTime, e.duration, e.name])],
  ]) {
    try {
      new PerformanceObserver((l) => l.getEntries().forEach(fn)).observe({ type, buffered: true, ...opts });
    } catch {}
  }
  let last = 0;
  const tick = (t) => {
    if (P.framing && last) P.frames.push(t - last);
    last = P.framing ? t : 0;
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
  addEventListener('DOMContentLoaded', () => {
    const list = document.getElementById('results');
    if (list)
      new MutationObserver(() =>
        P.mut.push([
          performance.now(),
          list.querySelectorAll('li[role=option]:not(.on-map)').length,
          list.classList.contains('open'),
          /Searching/.test(list.textContent || ''),
        ]),
      ).observe(list, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
  });
}
const evalNow = (page) => page.evaluate(() => performance.now());
const waitNow = (page, fn, opts) =>
  page
    .waitForFunction(fn, null, opts)
    .then(() => evalNow(page))
    .catch(() => null);
const openPlan = (page) =>
  page.evaluate(() => !document.body.classList.contains('plan-open') && document.getElementById('tripBtn').click());
const metrics = async (page) =>
  Object.fromEntries(
    (await page.__cdp.send('Performance.getMetrics')).metrics
      .filter((x) => METRICS.includes(x.name))
      .map((x) => [x.name, x.value * 1000]),
  );
const timedMetrics = async (page, fn) => {
  const m0 = await metrics(page),
    val = await fn(),
    m1 = await metrics(page);
  return [val, Object.fromEntries(METRICS.map((k) => [k.replace('Duration', ''), m1[k] - m0[k]]))];
};
async function runWithPage(browser, fn) {
  const geoOpts = only.includes('follow')
    ? { geo: { latitude: FOLLOW_FROM[1], longitude: FOLLOW_FROM[0], accuracy: 8 }, permissions: ['geolocation'] }
    : {};
  const goto = url + (only.includes('follow') ? `${url.includes('?') ? '&' : '?'}clock=${FOLLOW_CLOCK}` : '');
  return withPage(
    browser,
    {
      ...geoOpts,
      ...(live ? {} : { route: replay, routeOrigin: 'http://127.0.0.1' }),
      init: [probe],
      network: false,
      goto,
      mapWait: { style: true },
      beforeGoto: async ({ page, cdp }) => {
        page.__reqs = [];
        const service = (u) =>
          /Engine\/Search$/.test(u)
            ? 'engine'
            : /SearchServer/.test(u)
              ? 'swisstopo'
              : /photon/.test(u)
                ? 'photon'
                : null;
        page.on(
          'request',
          (r) =>
            service(r.url()) && page.__reqs.push({ r, sv: service(r.url()), t0: Date.now(), body: r.postDataBuffer() }),
        );
        const done = (r) => {
          const x = page.__reqs.find((q) => q.r === r);
          if (x) x.t1 = Date.now();
        };
        for (const ev of ['requestfinished', 'requestfailed']) page.on(ev, done);
        if (process.env.DEBUG) {
          page.on('requestfailed', (r) =>
            console.log('  failed:', r.method(), r.url().slice(0, 120), r.failure()?.errorText),
          );
          await page.addInitScript(() => (window.__debug = true));
          page.on('console', (m) => console.log('  page:', m.text().slice(0, 400)));
        }
        if (throttle) await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
        if (only.some((x) => ['board', 'follow', 'place'].includes(x))) await cdp.send('Performance.enable');
      },
    },
    async ({ page, errors }) => {
      await waitTiles(page);
      await page.waitForTimeout(1500);
      return fn(page, errors);
    },
  );
}
async function typeSearch(page, field, text) {
  const sel = field === 'from' ? '#qFrom' : '#q';
  await page.click(sel);
  await page.fill(sel, '');
  await page.waitForTimeout(300);
  const tStart = await evalNow(page),
    wall0 = Date.now(),
    nReq = page.__reqs.length;
  for (const ch of text.slice(0, -1)) {
    await page.keyboard.type(ch);
    await page.waitForTimeout(KEY_MS);
  }
  await page.keyboard.type(text.slice(-1));
  const tKey = await page.evaluate(() => (window.__perf.lastKey = window.__perf.keyAt));
  await page.waitForFunction(
    () => {
      const P = window.__perf,
        m = P.mut.at(-1),
        now = performance.now();
      return (m && m[0] >= P.lastKey && now - m[0] > 1500 && !m[3]) || now - P.lastKey > 8000;
    },
    null,
    { polling: 50, timeout: 20000 },
  );
  const res = await page.evaluate(
    ([tStart, tKey]) => {
      const P = window.__perf,
        after = P.mut.filter(([t]) => t >= tKey);
      const first = after.find(([, rows, open, busy]) => rows > 0 && open && !busy),
        lastM = after.at(-1);
      return {
        first: first ? first[0] - tKey : null,
        final: lastM ? lastM[0] - tKey : null,
        rows: lastM ? lastM[1] : 0,
        long: P.lt(tStart),
        maxEvent: P.ev(tStart, tKey + 3000),
        keyWall: performance.timeOrigin + tKey,
      };
    },
    [tStart, tKey],
  );
  const reqs = page.__reqs.slice(nReq).filter((x) => x.t0 >= wall0),
    count = (sv) => reqs.filter((x) => x.sv === sv).length;
  const utf = Buffer.from(text),
    q = Buffer.concat([Buffer.from([0x0a, utf.length]), utf]);
  const own = reqs.find((x) => x.sv === 'engine' && x.body?.indexOf(q) >= 0 && x.t1);
  return {
    ...res,
    engine: own ? Math.max(0, own.t1 - res.keyWall) : null,
    nEngine: count('engine'),
    nSwisstopo: count('swisstopo'),
    nPhoton: count('photon'),
  };
}
const pickFirst = (page) =>
  page.locator('#results li[role=option]:not(.on-map)').first().locator('.title').first().tap();
async function searchPhase(page) {
  const out = [];
  for (const [label, q] of [...QUERIES.map((x) => [x, x]), [`${QUERIES[0]} (again)`, QUERIES[0]]])
    out.push({ q: label, ...(await typeSearch(page, 'to', q)) });
  await page.fill('#q', '');
  await page.evaluate(() => document.activeElement?.blur());
  return out;
}
async function journeyPhase(page) {
  const out = [];
  for (const [a, b] of JOURNEYS) {
    await openPlan(page);
    await typeSearch(page, 'from', a);
    await pickFirst(page);
    await page.waitForTimeout(800);
    await typeSearch(page, 'to', b);
    const t0 = await page.evaluate(() => {
      const P = window.__perf,
        src = window.map.getSource('route');
      P.routeSets = [];
      if (src && !src.__wrapped) {
        const set = src.setData.bind(src);
        src.setData = (d) => {
          P.routeSets.push(performance.now());
          return set(d);
        };
        src.__wrapped = true;
      }
      return performance.now();
    });
    await pickFirst(page);
    const shown = await waitNow(
      page,
      () =>
        /\d/.test(document.getElementById('jDep').textContent || '') ||
        /No public|could not|isn't available/.test(document.body.textContent || ''),
      { polling: 16, timeout: 30000 },
    );
    await page
      .waitForFunction(
        () => performance.now() - Math.max(window.__perf.routeSets.at(-1) || 0, window.__perf.lastShown || 0) > 1500,
        null,
        { polling: 100, timeout: 30000 },
      )
      .catch(() => {});
    const r = await page.evaluate(
      ([t0, shown]) => {
        const P = window.__perf,
          t = P.tap > t0 ? P.tap : t0,
          s = P.routeSets.filter((x) => x >= t);
        const plan = performance
          .getEntriesByType('resource')
          .find((e) => /Engine\/Plan$/.test(e.name) && e.startTime >= t);
        return {
          shown: shown == null ? null : shown - t,
          refined: s.length ? s.at(-1) - t : null,
          draws: s.length,
          long: P.lt(t),
          ask: plan ? plan.startTime - t : null,
          answer: plan ? plan.responseEnd - t : null,
        };
      },
      [t0, shown],
    );
    out.push({ trip: `${a} → ${b}`, ...r });
    await page.evaluate(() => document.getElementById('tripClose').click());
    await page.waitForTimeout(800);
  }
  return out;
}
async function mapPhase(page) {
  const out = {};
  await jump(page, { center: [7.4391, 46.949], zoom: 15, pitch: 0, bearing: 0 });
  await waitTiles(page, 30000);
  await page.waitForTimeout(3000);
  const moves = [
    [
      'pan',
      [
        [0.012, 0],
        [0, 0.008],
        [-0.012, 0],
        [0, -0.008],
      ],
      1200,
      'pan',
    ],
    ['zoom', [13, 16, 14, 15].map((z) => ({ zoom: z })), 1200, 'ease'],
    [
      'tilt',
      [
        { pitch: 60, bearing: 0 },
        { pitch: 60, bearing: 90 },
        { pitch: 60, bearing: 180 },
        { pitch: 0, bearing: 0 },
      ],
      1500,
      'ease',
    ],
    ['idle', null, 4000, 'idle'],
  ];
  for (const [name, steps, dur, kind] of moves) {
    const r = await page.evaluate(
      async ([steps, dur, kind]) => {
        const P = window.__perf,
          t0 = performance.now();
        Object.assign(P, { frames: [], framing: true });
        if (kind === 'idle') await new Promise((ok) => setTimeout(ok, dur));
        else
          for (const s of steps) {
            const o =
              kind === 'pan' ? { center: [window.map.getCenter().lng + s[0], window.map.getCenter().lat + s[1]] } : s;
            await new Promise((ok) => {
              window.map.once('moveend', ok);
              window.map.easeTo({ ...o, duration: dur });
            });
          }
        P.framing = false;
        return { frames: P.frames.slice(), long: P.lt(t0), ms: performance.now() - t0 };
      },
      [steps, dur, kind],
    );
    const { p50, p95, max, jank, frames, fps } = rafStats(r.frames, r.ms);
    out[name] = {
      p50,
      p95,
      max,
      jank,
      frames,
      fps,
      long: r.long.length,
      tbt: Math.round(sum(r.long.map((d) => Math.max(0, d - 50)))),
    };
  }
  return out;
}
async function boardPhase(page) {
  const out = [];
  let tapped = 0;
  for (const [name, center] of BOARDS) {
    await jump(page, { center, zoom: 18.2, pitch: 0, bearing: 0 });
    await page.waitForFunction(
      () =>
        window.map.getLayer('platform-dot') &&
        window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length > 0,
      null,
      { timeout: 30000, polling: 100 },
    );
    await waitTiles(page, 30000);
    await page.waitForTimeout(500);
    const [dot, other] = await page.evaluate(() => {
      const m = window.map,
        c = m.getContainer(),
        mid = [c.clientWidth / 2, c.clientHeight / 2];
      const dots = m
        .queryRenderedFeatures({ layers: ['platform-dot'] })
        .map((f) => {
          const p = m.project(f.geometry.coordinates);
          return {
            x: p.x,
            y: p.y,
            d: Math.hypot(p.x - mid[0], p.y - mid[1]),
            id: f.properties.id,
            i: f.properties.i,
            ref: f.properties.ref,
          };
        })
        .filter((p) => p.x > 30 && p.x < c.clientWidth - 30 && p.y > 200 && p.y < c.clientHeight - 60)
        .sort((a, b) => a.d - b.d);
      return [dots[0], dots.find((p) => p.id === dots[0].id && p.i !== dots[0].i && p.y > dots[0].y + 30) || null];
    });
    for (const [pass, at] of [
      ['', dot],
      [' (again)', dot],
      [` → ${other?.ref}`, other],
    ]) {
      if (!at) continue;
      await page.waitForTimeout(Math.max(0, tapped + 600 - Date.now()));
      const [t0, box] = await page.evaluate(() => {
        window.__perf.popAt = window.__perf.rowsAt = 0;
        const r = window.map.getContainer().getBoundingClientRect();
        return [performance.now(), [r.left, r.top]];
      });
      const [, dm] = await timedMetrics(page, async () => {
        await page.touchscreen.tap(box[0] + at.x, box[1] + at.y);
        tapped = Date.now();
        await page
          .waitForFunction(
            () => {
              const P = window.__perf,
                pop = document.querySelector('.pf-pop');
              if (!pop) return false;
              P.popAt ||= performance.now();
              const note = pop.querySelector('.pf-note');
              return !note || /Loading/.test(note.textContent) ? false : Boolean((P.rowsAt = performance.now()));
            },
            null,
            { polling: 'raf', timeout: 20000 },
          )
          .catch(() => {});
        await page.waitForTimeout(300);
      });
      const { tilted, ...stats } = await page.evaluate((t0) => {
        const P = window.__perf,
          tap = P.tap > t0 ? P.tap : t0;
        const dep = performance
          .getEntriesByType('resource')
          .filter((e) => /Engine\/Departures$/.test(e.name) && e.startTime >= tap);
        return {
          tilted: window.map.getPitch() > 0,
          card: P.popAt ? P.popAt - tap : null,
          rows: P.rowsAt ? P.rowsAt - tap : null,
          n: document.querySelectorAll('.pf-pop .pf-list li').length,
          asks: dep.length,
          answer: dep.length ? Math.max(...dep.map((e) => e.responseEnd)) - tap : null,
          long: P.lt(tap),
          maxEvent: P.ev(tap - 5),
        };
      }, t0);
      if (tilted) throw new Error(`${name}${pass}: the tap tilted the map`);
      out.push({ stop: `${name} ${dot.ref || ''}`.trim() + pass, ...stats, ...dm });
    }
  }
  return out;
}
async function followPhase(page) {
  const ctx = page.context();
  await jump(page, { center: FOLLOW_FROM, zoom: 15 });
  await openPlan(page);
  await typeSearch(page, 'to', FOLLOW_TO);
  await page.evaluate(() => {
    const P = window.__perf,
      m = window.map;
    Object.assign(P, { sets: {}, eases: 0, domMut: 0, domBy: {} });
    for (const id of Object.keys(m.getStyle().sources)) {
      const src = m.getSource(id);
      if (!src?.setData || src.__wrapped) continue;
      const set = src.setData.bind(src);
      src.setData = (d, ...a) => {
        P.sets[id] = (P.sets[id] || 0) + 1;
        if (id === 'route') P.routeData = d;
        return set(d, ...a);
      };
      src.__wrapped = true;
    }
    const ease = m.easeTo.bind(m);
    m.easeTo = (...a) => {
      P.eases++;
      return ease(...a);
    };
    const name = (el) => {
      el = el?.closest ? el : el?.parentElement;
      if (!el) return '?';
      const up = el.closest('[id]'),
        cls = String(el.className?.baseVal ?? el.className).split(' ')[0];
      return (el.id ? '#' + el.id : '.' + cls) + (up && up !== el ? ' in #' + up.id : '');
    };
    new MutationObserver((l) => {
      P.domMut += l.length;
      for (const x of l) P.domBy[name(x.target)] = (P.domBy[name(x.target)] || 0) + 1;
    }).observe(document.body, { childList: true, subtree: true, characterData: true });
  });
  await pickFirst(page);
  await page.waitForFunction(() => /\d/.test(document.getElementById('jDep').textContent || ''), null, {
    polling: 50,
    timeout: 30000,
  });
  await page.waitForTimeout(3000);
  if (!(await page.locator('.pill-btn.start').count())) {
    await page.locator('ol.journeys li').first().tap();
    await page.waitForTimeout(2000);
  }
  await page.locator('.pill-btn.start').first().tap();
  await page.waitForTimeout(3000);
  const path = await page.evaluate(() =>
    (window.__perf.routeData?.features || [])
      .filter(
        (f) =>
          f.geometry.type === 'LineString' &&
          (f.properties.kind === 'walk' || f.properties.kind === 'ride') &&
          !f.properties.done,
      )
      .sort((a, b) => a.properties.step - b.properties.step)
      .flatMap((f) => f.geometry.coordinates),
  );
  const fixes = [];
  for (let k = 0, at = 0, next = 0; k < path.length - 1 && fixes.length < FIXES; k++) {
    const d = distM(path[k], path[k + 1]);
    while (next <= at + d && fixes.length < FIXES) {
      const f = d ? (next - at) / d : 0;
      fixes.push([path[k][0] + (path[k + 1][0] - path[k][0]) * f, path[k][1] + (path[k + 1][1] - path[k][1]) * f]);
      next += FIX_M;
    }
    at += d;
  }
  const swapProf = async (pn) => {
    if (!prof) return;
    const { profile } = await page.__cdp.send('Profiler.stop');
    if (pn) printProfile(pn, profile, { outFile: `/tmp/interaction-${pn}.cpuprofile`, showTotal: true });
    await page.__cdp.send('Profiler.start');
  };
  await page.__cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  const out = {};
  for (const [name, run] of [
    [
      'fixes',
      async () => {
        for (const [lng, lat] of fixes) {
          await ctx.setGeolocation({ latitude: lat, longitude: lng, accuracy: 6 });
          await page.waitForTimeout(1000);
        }
      },
    ],
    ['no fixes', () => page.waitForTimeout(20000)],
  ]) {
    const t0 = await page.evaluate(() => {
      Object.assign(window.__perf, { sets: {}, eases: 0, domMut: 0, domBy: {}, frames: [], framing: true });
      return performance.now();
    });
    await swapProf();
    const [, dm] = await timedMetrics(page, run);
    await swapProf(`follow-${name.replace(' ', '-')}`);
    const r = await page.evaluate((t0) => {
      const P = window.__perf;
      P.framing = false;
      return {
        ms: performance.now() - t0,
        long: P.lt(t0),
        sets: { ...P.sets },
        eases: P.eases,
        dom: P.domMut,
        domBy: Object.entries(P.domBy)
          .sort((a, b) => b[1] - a[1])
          .slice(0, 12),
        frames: P.frames.slice(),
      };
    }, t0);
    const perSec = Object.fromEntries(Object.entries(dm).map(([k, v]) => [`${k}/s`, v / (r.ms / 1000)]));
    out[name] = {
      n: name === 'fixes' ? fixes.length : 20,
      ...perSec,
      long: r.long,
      maxLong: Math.max(0, ...r.long),
      sets: r.sets,
      eases: r.eases,
      dom: r.dom,
      domBy: r.domBy,
      p95frame: pct(r.frames, 0.95),
      jank: r.frames.filter((x) => x > 33).length,
      fps: r.frames.length / (r.ms / 1000),
    };
  }
  await page.__cdp.send('Emulation.setCPUThrottlingRate', { rate: throttle ? 4 : 1 });
  out.state = await page.evaluate(() =>
    document.getElementById('jPill')?.textContent.replace(/\s+/g, ' ').slice(0, 120),
  );
  return out;
}
async function placePhase(page) {
  const out = [];
  await jump(page, { center: [7.4475, 46.9479], zoom: 15 });
  const cardReady = () =>
    Boolean(document.querySelector('.psheet.open.card') && !document.querySelector('.psheet.open.card .ps-loading'));
  const clickSheet = (label) =>
    page.evaluate((l) => document.querySelector(`.psheet button[aria-label="${l}"]`).click(), label);
  const time = async (label, act, done) => {
    const t0 = await page.evaluate(() => {
      window.__perf.tap = 0;
      return performance.now();
    });
    const [at, dm] = await timedMetrics(page, async () => {
      await act();
      const got = await waitNow(page, done, { polling: 'raf', timeout: 20000 });
      await page.waitForTimeout(500);
      return got;
    });
    const r = await page.evaluate(
      ([t0, at]) => {
        const P = window.__perf,
          from = P.tap > t0 ? P.tap : t0;
        return { shown: at == null ? null : at - from, long: P.lt(from), maxEvent: P.ev(from - 5) };
      },
      [t0, at],
    );
    out.push({ what: label, ...r, ...dm });
  };
  await typeSearch(page, 'to', 'Migros');
  await time(
    'list (Migros + Enter)',
    () => page.keyboard.press('Enter'),
    () => document.querySelectorAll('.psheet.open .ps-row').length > 0,
  );
  await page.waitForTimeout(1500);
  const pin = await page.evaluate(() => {
    const sheet = document.querySelector('.psheet').getBoundingClientRect().top,
      form = document.getElementById('q').getBoundingClientRect().bottom;
    const rs = [...document.querySelectorAll('.place-pin')]
      .map((el) => el.getBoundingClientRect())
      .filter((r) => r.width && r.top > form + 10 && r.bottom < sheet - 10 && r.left > 0 && r.right < innerWidth);
    return rs.length ? { x: rs[0].left + rs[0].width / 2, y: rs[0].top + rs[0].height / 2 } : null;
  });
  await time('card (a pin of the list)', () => page.touchscreen.tap(pin.x, pin.y), cardReady);
  await page.waitForTimeout(1500);
  await clickSheet('Back to the list');
  await page.waitForFunction(
    () => !document.querySelector('.psheet.card') && document.querySelectorAll('.psheet .ps-row').length > 1,
    null,
    { timeout: 10000 },
  );
  await page.waitForTimeout(600);
  await time('card (a row of the list)', () => page.locator('.psheet .ps-row-btn').nth(1).tap(), cardReady);
  await page.waitForTimeout(1500);
  await clickSheet('Close');
  await page.waitForTimeout(600);
  await typeSearch(page, 'to', 'Einstein-Haus');
  await time(
    'card (Einstein-Haus: its search row)',
    () => page.locator('#results li[role=option]:not(.on-map)').first().tap(),
    cardReady,
  );
  return out;
}
const all = [],
  PHASES = [
    ['search', searchPhase],
    ['journey', journeyPhase],
    ['map', mapPhase],
    ['board', boardPhase],
    ['place', placePhase],
    ['follow', followPhase],
  ];
await runBrowser({}, async (browser) => {
  for (let i = 0; i < runs; i++)
    await runWithPage(browser, async (page, errors) => {
      const res = { run: i };
      try {
        for (const [name, fn] of PHASES)
          if (only.includes(name)) {
            res[name] = await withProfile(
              page.__cdp,
              prof,
              name,
              { interval: 500, outFile: `/tmp/interaction-${name}.cpuprofile`, showTotal: true },
              () => fn(page),
            );
          }
      } catch (e) {
        errors.push(`bench: ${errLine(e)}`);
      }
      res.errors = errors;
      all.push(res);
      console.log(
        JSON.stringify(res, (k, v) =>
          k === 'long' ? (Array.isArray(v) ? v.length : v) : typeof v === 'number' ? Math.round(v) : v,
        ),
      );
    });
});
const M = (fn) => (xs) => r0(med(xs.map(fn))),
  R = (fn) => (xs) => med(xs.map(fn));
const col = (c) => {
  if (Array.isArray(c)) return c;
  const [expr, spec] = c.split(':'),
    raw = spec.endsWith('r');
  return [Number(raw ? spec.slice(0, -1) : spec), (raw ? R : M)((x) => (expr === 'long#' ? x.long.length : x[expr]))];
};
const fmtSets = (xs) =>
  `  ${
    xs[0]
      ? Object.keys(xs[0].sets)
          .map((id) => `${id}:${med(xs.map((x) => x.sets[id] || 0))}`)
          .join(' ')
      : ''
  }`.padEnd(9);
const TABLES = [
  [
    'search',
    `SEARCH (ms after the last key, a key every ${KEY_MS} ms; median)  first  engine   final  rows  maxEvent  long   requests: engine swisstopo photon`,
    24,
    'q',
    [
      'first:29',
      'engine:7',
      'final:7',
      'rows:5r',
      'maxEvent:9',
      'long#:5r',
      'nEngine:17r',
      'nSwisstopo:9r',
      'nPhoton:6r',
    ],
  ],
  [
    'journey',
    'JOURNEY (ms after the tap)                       shown  refined  draws  long  maxLong   ask  answer',
    44,
    'trip',
    ['shown:6', 'refined:8', 'draws:6r', 'long#:5r', [8, M((x) => Math.max(0, ...x.long))], 'ask:5', 'answer:7'],
  ],
  [
    'map',
    'MAP (frame ms)        p50    p95    max  jank>33  fps  long  tbt',
    16,
    null,
    ['p50:6r', 'p95:6r', 'max:6r', 'jank:8r', 'fps:5r', 'long:5r', 'tbt:5r'],
  ],
  [
    'board',
    'BOARD (ms after the tap)                card   rows  n  asks  answer  long  maxEvent  script  layout+style',
    36,
    'stop',
    [
      'card:6',
      'rows:6',
      'n:2',
      'asks:5',
      'answer:7',
      'long#:5',
      'maxEvent:9',
      'Script:7',
      [13, M((x) => x.Layout + x.RecalcStyle)],
    ],
  ],
  [
    'place',
    'PLACE SHEET (ms after the tap / Enter)          shown  long  maxEvent  script  layout+style',
    44,
    'what',
    ['shown:6', 'long#:5', 'maxEvent:9', 'Script:7', [13, M((x) => x.Layout + x.RecalcStyle)]],
  ],
  [
    'follow',
    'FOLLOW (4x CPU; per second)   script  task  layout+style  long  maxLong  easeTo  setData  dom  p95frame  jank  fps',
    28,
    'follow',
    [
      'Script/s:6',
      'Task/s:5',
      [13, M((x) => x['Layout/s'] + x['RecalcStyle/s'])],
      'long#:5',
      'maxLong:8',
      'eases:7',
      [9, fmtSets],
      'dom:5',
      'p95frame:9',
      'jank:5',
      'fps:4',
    ],
  ],
];
for (const [phase, header, labelW, keyField, rawCols] of TABLES) {
  if (!only.includes(phase)) continue;
  console.log(header);
  const cols = rawCols.map(col),
    first = all[0]?.[phase];
  const keys =
    keyField === 'follow'
      ? ['fixes', 'no fixes']
      : Array.isArray(first)
        ? first.map((x) => x[keyField])
        : Object.keys(first || {});
  for (const k of keys) {
    const xs = all
      .map((r) => (Array.isArray(r[phase]) ? r[phase].find((x) => x[keyField] === k) : r[phase]?.[k]))
      .filter(Boolean);
    console.log(
      '  ' + (keyField === 'follow' ? `${k} (${xs[0]?.n})` : k).padEnd(labelW),
      ...cols.map(([w, fn]) => String(fn(xs)).padStart(w)),
    );
  }
  if (phase === 'search') {
    const avg = (k) => sum(all.map((r) => sum((r.search || []).map((s) => s[k])))) / all.length;
    const flat = (k) => r0(med(all.flatMap((r) => (r.search || []).map((s) => s[k]))));
    console.log(
      '  ALL median first',
      flat('first'),
      ' engine',
      flat('engine'),
      ' final',
      flat('final'),
      ' requests per run: engine',
      avg('nEngine'),
      'swisstopo',
      avg('nSwisstopo'),
      'photon',
      avg('nPhoton'),
    );
  }
  if (phase === 'follow') console.log('  pill:', all.map((r) => r.follow?.state).join(' | '));
}
console.log('errors:', [...new Set(all.flatMap((r) => r.errors))].slice(0, 10));
if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
