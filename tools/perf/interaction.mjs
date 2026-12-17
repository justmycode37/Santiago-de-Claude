// Interaction benchmark: search, journey, map pan/zoom/tilt, boards, place sheets, and follow-trip.
//   node tools/perf/interaction.mjs <url> [runs] [--only search,journey,map,board,place,follow]
//     [--live] [--fast] [--throttle] [--key ms] [--prof] [--json out.json]
import fs from 'node:fs';
import os from 'node:os';
import { cli, launchChrome, med, openPage, pct, printProfile, r0, sha1, wait, waitMap } from './pw.mjs';

const { args, has, opt } = cli();
const url = args[0] || 'http://127.0.0.1:8130/';
const runs = Number(args[1]) || 3;
const live = has('--live');
const fast = has('--fast');
const throttle = has('--throttle');
const prof = has('--prof');
const only = opt('--only', 'search,journey,map').split(',');
const jsonOut = opt('--json');
const KEY_MS = Number(opt('--key', 90));
const CACHE = (process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay-interaction/`).replace(/\/?$/, '/');
const QUERIES = process.env.QUERIES
  ? process.env.QUERIES.split(',')
  : ['Bern', 'Zürich HB', 'Kramgasse 49', 'restaurant', 'Migros', 'Wankdorf', 'apotheke', 'Bümpliz Nord'];
const JOURNEYS = [
  ['Bern', 'Zürich HB'], ['Bern Bahnhof', 'Bern Wankdorf'], ['Bern Zytglogge', 'Bern Brunnadern'], ['Bern', 'Lausanne'],
];
const BOARDS = [
  ['Bern Bahnhof', [7.4391, 46.9490]], ['Bern Bahnhof bus', [7.4383, 46.9474]],
  ['Bern Zytglogge', [7.4475, 46.9479]], ['Bern Wankdorf Bahnhof', [7.4660, 46.9677]],
];
const FOLLOW_FROM = [7.4475, 46.9479];
const FOLLOW_TO = 'Bern Brunnadern';
const FIXES = 60;
const FIX_M = 8;
const FOLLOW_CLOCK = '2026-12-08T17:30';
const METRICS = ['ScriptDuration', 'TaskDuration', 'LayoutDuration', 'RecalcStyleDuration'];

fs.mkdirSync(CACHE, { recursive: true });
const index = new Map();
for (const f of fs.readdirSync(CACHE)) {
  if (!f.endsWith('.json')) continue;
  const m = JSON.parse(fs.readFileSync(CACHE + f));
  if (m.body64) index.set(m.url, [...(index.get(m.url) || []), { key: f.slice(0, -5), body: Buffer.from(m.body64, 'base64') }]);
}
const TIMED = /\/(Plan|PlanWalk|Vehicles|Due|GetTrip)$/;
function nearest(u, body) {
  let best = null;
  let bestD = Infinity;
  for (const c of index.get(u) || []) {
    if (c.body.length !== body.length) continue;
    let d = 0;
    for (let i = 0; i < body.length; i++) if (c.body[i] !== body[i]) d++;
    if (d < bestD) {
      bestD = d;
      best = c.key;
    }
  }
  return bestD <= 12 ? best : null;
}

async function replay(route) {
  const req = route.request();
  const u = req.url();
  if (/StreamVehicles/.test(u) || req.method() === 'OPTIONS') return route.continue();
  const body = req.postDataBuffer() || Buffer.alloc(0);
  let k = sha1(`${req.method()} ${u} ${sha1(body)}`);
  if (!fs.existsSync(CACHE + k + '.json') && req.method() === 'POST' && TIMED.test(u)) k = nearest(u, body) || k;
  if (fs.existsSync(CACHE + k + '.json')) {
    const m = JSON.parse(fs.readFileSync(CACHE + k + '.json'));
    if (!fast) await wait(m.ms);
    const op = m.failed
      ? route.abort()
      : route.fulfill({ status: m.status, headers: m.headers, body: fs.readFileSync(CACHE + k + '.bin') });
    return op.catch(() => {});
  }
  const t0 = Date.now();
  const postMeta = req.method() === 'POST' ? { body64: body.toString('base64') } : {};
  const save = (meta, bin) => {
    fs.writeFileSync(CACHE + k + '.bin', bin);
    fs.writeFileSync(CACHE + k + '.json', JSON.stringify({ url: u, method: req.method(), ms: Date.now() - t0, ...postMeta, ...meta }));
  };
  try {
    const r = await route.fetch({ timeout: 8000 });
    const b = await r.body();
    const h = { ...r.headers() };
    for (const n of ['content-encoding', 'content-length', 'transfer-encoding']) delete h[n];
    save({ status: r.status(), headers: h }, b);
    if (req.method() === 'POST') index.set(u, [...(index.get(u) || []), { key: k, body }]);
    return route.fulfill({ status: r.status(), headers: h, body: b }).catch(() => {});
  } catch {
    save({ failed: true }, '');
    return route.abort().catch(() => {});
  }
}

function probe() {
  const P = (window.__perf = { long: [], events: [], frames: [], mut: [], framing: false });
  performance.setResourceTimingBufferSize(100000);
  addEventListener('keydown', () => { P.keyAt = performance.now(); }, true);
  addEventListener('touchstart', () => { P.tap = performance.now(); }, true);
  addEventListener('pointerdown', () => { P.tap = performance.now(); }, true);
  addEventListener('unhandledrejection', (e) => console.log('UNHANDLED', String(e.reason?.stack || e.reason).slice(0, 300)));
  try {
    new PerformanceObserver((l) => {
      for (const e of l.getEntries()) P.long.push([e.startTime, e.duration]);
    }).observe({ type: 'longtask', buffered: true });
  } catch {}
  try {
    new PerformanceObserver((l) => {
      for (const e of l.getEntries()) P.events.push([e.startTime, e.duration, e.name]);
    }).observe({ type: 'event', durationThreshold: 16, buffered: true });
  } catch {}
  let last = 0;
  const tick = (t) => {
    if (P.framing) {
      if (last) P.frames.push(t - last);
      last = t;
    } else {
      last = 0;
    }
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
  addEventListener('DOMContentLoaded', () => {
    const list = document.getElementById('results');
    if (list) {
      new MutationObserver(() => P.mut.push([
        performance.now(), list.querySelectorAll('li[role=option]:not(.on-map)').length,
        list.classList.contains('open'), /Searching/.test(list.textContent || ''),
      ])).observe(list, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
    }
  });
}

async function metrics(page) {
  const { metrics: m } = await page.__cdp.send('Performance.getMetrics');
  return Object.fromEntries(m.filter((x) => METRICS.includes(x.name)).map((x) => [x.name, x.value * 1000]));
}
const since = (a, b) => Object.fromEntries(METRICS.map((k) => [k.replace('Duration', ''), b[k] - a[k]]));

async function newPage(browser) {
  const geoOpts = only.includes('follow')
    ? { geo: { latitude: FOLLOW_FROM[1], longitude: FOLLOW_FROM[0], accuracy: 8 }, permissions: ['geolocation'] }
    : {};
  const { ctx, page, cdp, errors } = await openPage(browser, {
    ...geoOpts, ...(live ? {} : { route: replay, routeOrigin: 'http://127.0.0.1' }), init: [probe], network: false,
  });
  page.__reqs = [];
  const service = (u) => (/Engine\/Search$/.test(u) ? 'engine' : /SearchServer/.test(u) ? 'swisstopo' : /photon/.test(u) ? 'photon' : null);
  page.on('request', (r) => {
    const sv = service(r.url());
    if (sv) page.__reqs.push({ r, sv, t0: Date.now(), body: r.postDataBuffer() });
  });
  const done = (r) => {
    const x = page.__reqs.find((q) => q.r === r);
    if (x) x.t1 = Date.now();
  };
  page.on('requestfinished', done);
  page.on('requestfailed', done);
  if (process.env.DEBUG) {
    page.on('requestfailed', (r) => console.log('  failed:', r.method(), r.url().slice(0, 120), r.failure()?.errorText));
    await page.addInitScript(() => { window.__debug = true; });
    page.on('console', (m) => console.log('  page:', m.text().slice(0, 400)));
  }
  if (throttle) await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  const at = only.includes('follow') ? `${url.includes('?') ? '&' : '?'}clock=${FOLLOW_CLOCK}` : '';
  await page.goto(url + at, { waitUntil: 'load', timeout: 120000 });
  await waitMap(page, { style: true, polling: 100 });
  await page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout: 60000, polling: 100 }).catch(() => {});
  await page.waitForTimeout(1500);
  return { ctx, page, errors };
}

async function typeSearch(page, field, text) {
  const sel = field === 'from' ? '#qFrom' : '#q';
  await page.click(sel);
  await page.fill(sel, '');
  await page.waitForTimeout(300);
  const tStart = await page.evaluate(() => performance.now());
  const wall0 = Date.now();
  const nReq = page.__reqs.length;
  for (const ch of text.slice(0, -1)) {
    await page.keyboard.type(ch);
    await page.waitForTimeout(KEY_MS);
  }
  await page.keyboard.type(text.slice(-1));
  const tKey = await page.evaluate(() => (window.__perf.lastKey = window.__perf.keyAt));
  await page.waitForFunction(() => {
    const P = window.__perf;
    const m = P.mut.at(-1);
    const now = performance.now();
    return (m && m[0] >= P.lastKey && now - m[0] > 1500 && !m[3]) || now - P.lastKey > 8000;
  }, null, { polling: 50, timeout: 20000 });
  const res = await page.evaluate(([tStart, tKey]) => {
    const P = window.__perf;
    const after = P.mut.filter(([t]) => t >= tKey);
    const first = after.find(([, rows, open, busy]) => rows > 0 && open && !busy);
    const lastM = after.at(-1);
    return {
      first: first ? first[0] - tKey : null, final: lastM ? lastM[0] - tKey : null, rows: lastM ? lastM[1] : 0,
      long: P.long.filter(([t]) => t >= tStart).map(([, d]) => d),
      maxEvent: P.events.filter(([t]) => t >= tStart && t <= tKey + 3000).reduce((m, [, d]) => Math.max(m, d), 0),
      keyWall: performance.timeOrigin + tKey,
    };
  }, [tStart, tKey]);
  const reqs = page.__reqs.slice(nReq).filter((x) => x.t0 >= wall0);
  const count = (sv) => reqs.filter((x) => x.sv === sv).length;
  const utf = Buffer.from(text);
  const q = Buffer.concat([Buffer.from([0x0a, utf.length]), utf]);
  const own = reqs.find((x) => x.sv === 'engine' && x.body?.indexOf(q) >= 0 && x.t1);
  return {
    ...res, engine: own ? Math.max(0, own.t1 - res.keyWall) : null,
    nEngine: count('engine'), nSwisstopo: count('swisstopo'), nPhoton: count('photon'),
  };
}
const pickFirst = (page) => page.locator('#results li[role=option]:not(.on-map)').first().locator('.title').first().tap();

async function searchPhase(page) {
  const out = [];
  for (const q of QUERIES) out.push({ q, ...(await typeSearch(page, 'to', q)) });
  out.push({ q: `${QUERIES[0]} (again)`, ...(await typeSearch(page, 'to', QUERIES[0])) });
  await page.fill('#q', '');
  await page.evaluate(() => document.activeElement?.blur());
  return out;
}

async function journeyPhase(page) {
  const out = [];
  for (const [a, b] of JOURNEYS) {
    await page.evaluate(() => {
      if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click();
    });
    await typeSearch(page, 'from', a);
    await pickFirst(page);
    await page.waitForTimeout(800);
    await typeSearch(page, 'to', b);
    await page.evaluate(() => {
      const P = window.__perf;
      const src = window.map.getSource('route');
      P.routeSets = [];
      if (src && !src.__wrapped) {
        const set = src.setData.bind(src);
        src.setData = (d) => {
          P.routeSets.push(performance.now());
          return set(d);
        };
        src.__wrapped = true;
      }
    });
    const t0 = await page.evaluate(() => performance.now());
    await pickFirst(page);
    const shown = await page.waitForFunction(
      () => /\d/.test(document.getElementById('jDep').textContent || '')
        || /No public|could not|isn't available/.test(document.body.textContent || ''),
      null, { polling: 16, timeout: 30000 },
    ).then(() => page.evaluate(() => performance.now())).catch(() => null);
    await page.waitForFunction(
      () => performance.now() - Math.max(window.__perf.routeSets.at(-1) || 0, window.__perf.lastShown || 0) > 1500,
      null, { polling: 100, timeout: 30000 },
    ).catch(() => {});
    const r = await page.evaluate(([t0, shown]) => {
      const P = window.__perf;
      if (P.tap > t0) t0 = P.tap;
      const s = P.routeSets.filter((t) => t >= t0);
      const plan = performance.getEntriesByType('resource').find((e) => /Engine\/Plan$/.test(e.name) && e.startTime >= t0);
      return {
        shown: shown == null ? null : shown - t0, refined: s.length ? s.at(-1) - t0 : null, draws: s.length,
        long: P.long.filter(([t]) => t >= t0).map(([, d]) => d),
        ask: plan ? plan.startTime - t0 : null, answer: plan ? plan.responseEnd - t0 : null,
      };
    }, [t0, shown]);
    out.push({ trip: `${a} → ${b}`, ...r });
    await page.evaluate(() => document.getElementById('tripClose').click());
    await page.waitForTimeout(800);
  }
  return out;
}

async function mapPhase(page) {
  const out = {};
  await page.evaluate(() => window.map.jumpTo({ center: [7.4391, 46.9490], zoom: 15, pitch: 0, bearing: 0 }));
  await page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout: 30000, polling: 100 }).catch(() => {});
  await page.waitForTimeout(3000);
  const moves = [
    ['pan', [[0.012, 0], [0, 0.008], [-0.012, 0], [0, -0.008]], 1200, 'pan'],
    ['zoom', [13, 16, 14, 15].map((z) => ({ zoom: z })), 1200, 'ease'],
    ['tilt', [{ pitch: 60, bearing: 0 }, { pitch: 60, bearing: 90 }, { pitch: 60, bearing: 180 }, { pitch: 0, bearing: 0 }], 1500, 'ease'],
    ['idle', null, 4000, 'idle'],
  ];
  for (const [name, steps, dur, kind] of moves) {
    const t0 = await page.evaluate(() => {
      const P = window.__perf;
      P.frames = [];
      P.framing = true;
      return performance.now();
    });
    await page.evaluate(async ([steps, dur, kind]) => {
      if (kind === 'idle') return new Promise((ok) => setTimeout(ok, dur));
      for (const s of steps) {
        const opt = kind === 'pan' ? { center: [window.map.getCenter().lng + s[0], window.map.getCenter().lat + s[1]] } : s;
        await new Promise((ok) => {
          window.map.once('moveend', ok);
          window.map.easeTo({ ...opt, duration: dur });
        });
      }
    }, [steps, dur, kind]);
    const r = await page.evaluate((t0) => {
      const P = window.__perf;
      P.framing = false;
      return { frames: P.frames.slice(), long: P.long.filter(([t]) => t >= t0).map(([, d]) => d), ms: performance.now() - t0 };
    }, t0);
    const f = r.frames;
    out[name] = {
      p50: r0(pct(f, 0.5) * 10) / 10, p95: r0(pct(f, 0.95) * 10) / 10, max: r0(Math.max(...f)),
      jank: f.filter((x) => x > 33).length, frames: f.length, fps: r0(f.length / (r.ms / 1000)),
      long: r.long.length, tbt: Math.round(r.long.reduce((s, d) => s + Math.max(0, d - 50), 0)),
    };
  }
  return out;
}

async function boardPhase(page) {
  const out = [];
  let tapped = 0;
  await page.__cdp.send('Performance.enable');
  for (const [name, center] of BOARDS) {
    await page.evaluate((c) => window.map.jumpTo({ center: c, zoom: 18.2, pitch: 0, bearing: 0 }), center);
    await page.waitForFunction(
      () => window.map.getLayer('platform-dot') && window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length > 0,
      null, { timeout: 30000, polling: 100 },
    );
    await page.waitForFunction(() => window.map.areTilesLoaded(), null, { timeout: 30000, polling: 100 }).catch(() => {});
    await page.waitForTimeout(500);
    const [dot, other] = await page.evaluate(() => {
      const m = window.map;
      const c = m.getContainer();
      const mid = [c.clientWidth / 2, c.clientHeight / 2];
      const dots = m.queryRenderedFeatures({ layers: ['platform-dot'] })
        .map((f) => {
          const p = m.project(f.geometry.coordinates);
          return { x: p.x, y: p.y, d: Math.hypot(p.x - mid[0], p.y - mid[1]), id: f.properties.id, i: f.properties.i, ref: f.properties.ref };
        })
        .filter((p) => p.x > 30 && p.x < c.clientWidth - 30 && p.y > 200 && p.y < c.clientHeight - 60)
        .sort((a, b) => a.d - b.d);
      return [dots[0], dots.find((p) => p.id === dots[0].id && p.i !== dots[0].i && p.y > dots[0].y + 30) || null];
    });
    for (const [pass, at] of [['', dot], [' (again)', dot], [` → ${other?.ref}`, other]]) {
      if (!at) continue;
      const t0 = await page.evaluate(() => {
        const P = window.__perf;
        P.popAt = P.rowsAt = 0;
        return performance.now();
      });
      await page.waitForTimeout(Math.max(0, tapped + 600 - Date.now()));
      const m0 = await metrics(page);
      const box = await page.evaluate(() => {
        const r = window.map.getContainer().getBoundingClientRect();
        return [r.left, r.top];
      });
      await page.touchscreen.tap(box[0] + at.x, box[1] + at.y);
      tapped = Date.now();
      await page.waitForFunction(() => {
        const P = window.__perf;
        const pop = document.querySelector('.pf-pop');
        if (!pop) return false;
        if (!P.popAt) P.popAt = performance.now();
        const note = pop.querySelector('.pf-note');
        if (note && !/Loading/.test(note.textContent)) {
          P.rowsAt = performance.now();
          return true;
        }
        return false;
      }, null, { polling: 'raf', timeout: 20000 }).catch(() => {});
      await page.waitForTimeout(300);
      const m1 = await metrics(page);
      const r = await page.evaluate((t0) => {
        const P = window.__perf;
        const tap = P.tap > t0 ? P.tap : t0;
        const dep = performance.getEntriesByType('resource').filter((e) => /Engine\/Departures$/.test(e.name) && e.startTime >= tap);
        return {
          card: P.popAt ? P.popAt - tap : null, rows: P.rowsAt ? P.rowsAt - tap : null,
          n: document.querySelectorAll('.pf-pop .pf-list li').length, asks: dep.length,
          answer: dep.length ? Math.max(...dep.map((e) => e.responseEnd)) - tap : null,
          long: P.long.filter(([t]) => t >= tap).map(([, d]) => d),
          maxEvent: P.events.filter(([t]) => t >= tap - 5).reduce((m, [, d]) => Math.max(m, d), 0),
        };
      }, t0);
      if (await page.evaluate(() => window.map.getPitch() > 0)) throw new Error(`${name}${pass}: the tap tilted the map`);
      out.push({ stop: `${name} ${dot.ref || ''}`.trim() + pass, ...r, ...since(m0, m1) });
    }
  }
  return out;
}

async function followPhase(page) {
  const ctx = page.context();
  await page.__cdp.send('Performance.enable');
  await page.evaluate((c) => {
    window.map.jumpTo({ center: c, zoom: 15 });
    if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click();
  }, FOLLOW_FROM);
  await typeSearch(page, 'to', FOLLOW_TO);
  await page.evaluate(() => {
    const P = window.__perf;
    const m = window.map;
    P.sets = {};
    P.eases = 0;
    P.domMut = 0;
    P.domBy = {};
    for (const id of Object.keys(m.getStyle().sources)) {
      const src = m.getSource(id);
      if (src?.setData && !src.__wrapped) {
        const set = src.setData.bind(src);
        src.setData = (d, ...a) => {
          P.sets[id] = (P.sets[id] || 0) + 1;
          if (id === 'route') P.routeData = d;
          return set(d, ...a);
        };
        src.__wrapped = true;
      }
    }
    const ease = m.easeTo.bind(m);
    m.easeTo = (...a) => {
      P.eases++;
      return ease(...a);
    };
    const name = (el) => {
      if (!el?.closest) el = el?.parentElement;
      if (!el) return '?';
      const up = el.closest('[id]');
      const cls = String(el.className?.baseVal ?? el.className).split(' ')[0];
      return (el.id ? '#' + el.id : '.' + cls) + (up && up !== el ? ' in #' + up.id : '');
    };
    new MutationObserver((l) => {
      P.domMut += l.length;
      for (const x of l) {
        const k = name(x.target);
        P.domBy[k] = (P.domBy[k] || 0) + 1;
      }
    }).observe(document.body, { childList: true, subtree: true, characterData: true });
  });
  await pickFirst(page);
  await page.waitForFunction(() => /\d/.test(document.getElementById('jDep').textContent || ''), null, { polling: 50, timeout: 30000 });
  await page.waitForTimeout(3000);
  if (!(await page.locator('.pill-btn.start').count())) {
    await page.locator('ol.journeys li').first().tap();
    await page.waitForTimeout(2000);
  }
  await page.locator('.pill-btn.start').first().tap();
  await page.waitForTimeout(3000);
  const path = await page.evaluate(() =>
    (window.__perf.routeData?.features || [])
      .filter((f) => f.geometry.type === 'LineString' && (f.properties.kind === 'walk' || f.properties.kind === 'ride') && !f.properties.done)
      .sort((a, b) => a.properties.step - b.properties.step)
      .flatMap((f) => f.geometry.coordinates),
  );
  const R = 6371000;
  const rad = Math.PI / 180;
  const dist = (a, b) => R * Math.hypot((b[0] - a[0]) * rad * Math.cos(a[1] * rad), (b[1] - a[1]) * rad);
  const fixes = [];
  for (let k = 0, at = 0, next = 0; k < path.length - 1 && fixes.length < FIXES; k++) {
    const d = dist(path[k], path[k + 1]);
    while (next <= at + d && fixes.length < FIXES) {
      const f = d ? (next - at) / d : 0;
      fixes.push([path[k][0] + (path[k + 1][0] - path[k][0]) * f, path[k][1] + (path[k + 1][1] - path[k][1]) * f]);
      next += FIX_M;
    }
    at += d;
  }
  await page.__cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  const out = {};
  const runsFollow = [
    ['fixes', async () => {
      for (const [lng, lat] of fixes) {
        await ctx.setGeolocation({ latitude: lat, longitude: lng, accuracy: 6 });
        await page.waitForTimeout(1000);
      }
    }],
    ['no fixes', () => page.waitForTimeout(20000)],
  ];
  for (const [name, run] of runsFollow) {
    const t0 = await page.evaluate(() => {
      const P = window.__perf;
      P.sets = {};
      P.eases = 0;
      P.domMut = 0;
      P.domBy = {};
      P.frames = [];
      P.framing = true;
      return performance.now();
    });
    if (prof) {
      await page.__cdp.send('Profiler.stop');
      await page.__cdp.send('Profiler.start');
    }
    const m0 = await metrics(page);
    await run();
    const m1 = await metrics(page);
    if (prof) {
      const pn = `follow-${name.replace(' ', '-')}`;
      printProfile(pn, (await page.__cdp.send('Profiler.stop')).profile, { outFile: `/tmp/interaction-${pn}.cpuprofile`, showTotal: true });
      await page.__cdp.send('Profiler.start');
    }
    const r = await page.evaluate((t0) => {
      const P = window.__perf;
      P.framing = false;
      return {
        ms: performance.now() - t0, long: P.long.filter(([t]) => t >= t0).map(([, d]) => d),
        sets: { ...P.sets }, eases: P.eases, dom: P.domMut,
        domBy: Object.entries(P.domBy).sort((a, b) => b[1] - a[1]).slice(0, 12), frames: P.frames.slice(),
      };
    }, t0);
    const perSec = Object.fromEntries(Object.entries(since(m0, m1)).map(([k, v]) => [`${k}/s`, v / (r.ms / 1000)]));
    out[name] = {
      n: name === 'fixes' ? fixes.length : 20, ...perSec, long: r.long, maxLong: Math.max(0, ...r.long),
      sets: r.sets, eases: r.eases, dom: r.dom, domBy: r.domBy, p95frame: pct(r.frames, 0.95),
      jank: r.frames.filter((x) => x > 33).length, fps: r.frames.length / (r.ms / 1000),
    };
  }
  await page.__cdp.send('Emulation.setCPUThrottlingRate', { rate: throttle ? 4 : 1 });
  out.state = await page.evaluate(() => document.getElementById('jPill')?.textContent.replace(/\s+/g, ' ').slice(0, 120));
  return out;
}

async function placePhase(page) {
  const out = [];
  await page.__cdp.send('Performance.enable');
  await page.evaluate(() => window.map.jumpTo({ center: [7.4475, 46.9479], zoom: 15 }));
  const cardReady = () => {
    const s = document.querySelector('.psheet.open.card');
    return s && !s.querySelector('.ps-loading');
  };
  const time = async (label, act, done) => {
    const t0 = await page.evaluate(() => {
      window.__perf.tap = 0;
      return performance.now();
    });
    const m0 = await metrics(page);
    await act();
    const at = await page.waitForFunction(done, null, { polling: 'raf', timeout: 20000 })
      .then(() => page.evaluate(() => performance.now())).catch(() => null);
    await page.waitForTimeout(500);
    const m1 = await metrics(page);
    const r = await page.evaluate(([t0, at]) => {
      const P = window.__perf;
      const from = P.tap > t0 ? P.tap : t0;
      return {
        shown: at == null ? null : at - from, long: P.long.filter(([t]) => t >= from).map(([, d]) => d),
        maxEvent: P.events.filter(([t]) => t >= from - 5).reduce((m, [, d]) => Math.max(m, d), 0),
      };
    }, [t0, at]);
    out.push({ what: label, ...r, ...since(m0, m1) });
  };
  await typeSearch(page, 'to', 'Migros');
  await time(
    'list (Migros + Enter)', () => page.keyboard.press('Enter'),
    () => document.querySelectorAll('.psheet.open .ps-row').length > 0,
  );
  await page.waitForTimeout(1500);
  const pin = await page.evaluate(() => {
    const sheet = document.querySelector('.psheet').getBoundingClientRect().top;
    const form = document.getElementById('q').getBoundingClientRect().bottom;
    const rs = [...document.querySelectorAll('.place-pin')]
      .map((el) => el.getBoundingClientRect())
      .filter((r) => r.width && r.top > form + 10 && r.bottom < sheet - 10 && r.left > 0 && r.right < innerWidth);
    return rs.length ? { x: rs[0].left + rs[0].width / 2, y: rs[0].top + rs[0].height / 2 } : null;
  });
  await time('card (a pin of the list)', () => page.touchscreen.tap(pin.x, pin.y), cardReady);
  await page.waitForTimeout(1500);
  await page.evaluate(() => document.querySelector('.psheet button[aria-label="Back to the list"]').click());
  await page.waitForFunction(
    () => !document.querySelector('.psheet.card') && document.querySelectorAll('.psheet .ps-row').length > 1,
    null, { timeout: 10000 },
  );
  await page.waitForTimeout(600);
  await time('card (a row of the list)', () => page.locator('.psheet .ps-row-btn').nth(1).tap(), cardReady);
  await page.waitForTimeout(1500);
  await page.evaluate(() => document.querySelector('.psheet button[aria-label="Close"]').click());
  await page.waitForTimeout(600);
  await typeSearch(page, 'to', 'Einstein-Haus');
  await time(
    'card (Einstein-Haus: its search row)', () => page.locator('#results li[role=option]:not(.on-map)').first().tap(), cardReady,
  );
  return out;
}

const browser = await launchChrome();
const all = [];
const PHASES = [
  ['search', searchPhase], ['journey', journeyPhase], ['map', mapPhase],
  ['board', boardPhase], ['place', placePhase], ['follow', followPhase],
];
for (let i = 0; i < runs; i++) {
  const { ctx, page, errors } = await newPage(browser);
  const res = { run: i };
  try {
    for (const [name, fn] of PHASES) {
      if (!only.includes(name)) continue;
      if (prof) {
        await page.__cdp.send('Profiler.enable');
        await page.__cdp.send('Profiler.setSamplingInterval', { interval: 500 });
        await page.__cdp.send('Profiler.start');
      }
      res[name] = await fn(page);
      if (prof) {
        printProfile(name, (await page.__cdp.send('Profiler.stop')).profile, {
          outFile: `/tmp/interaction-${name}.cpuprofile`, showTotal: true,
        });
      }
    }
  } catch (e) {
    errors.push(`bench: ${String(e).split('\n')[0]}`);
  }
  res.errors = errors;
  all.push(res);
  console.log(JSON.stringify(res, (k, v) => (k === 'long' ? (Array.isArray(v) ? v.length : v) : typeof v === 'number' ? Math.round(v) : v)));
  await ctx.close();
}
await browser.close();

function printTable(phase, header, labelW, keyField, cols) {
  if (!only.includes(phase)) return;
  console.log(header);
  const first = all[0]?.[phase];
  const keys = keyField === 'follow'
    ? ['fixes', 'no fixes']
    : Array.isArray(first) ? first.map((x) => x[keyField]) : Object.keys(first || {});
  for (const k of keys) {
    const xs = all.map((r) => (Array.isArray(r[phase]) ? r[phase].find((x) => x[keyField] === k) : r[phase]?.[k])).filter(Boolean);
    const label = keyField === 'follow' ? `${k} (${xs[0]?.n})` : k;
    console.log('  ' + label.padEnd(labelW), ...cols.map(([w, fn]) => String(fn(xs)).padStart(w)));
  }
}
const M = (fn) => (xs) => r0(med(xs.map(fn)));
const R = (fn) => (xs) => med(xs.map(fn));
const searchHdr = `SEARCH (ms after the last key, a key every ${KEY_MS} ms; median)`
  + '  first  engine   final  rows  maxEvent  long   requests: engine swisstopo photon';
printTable('search', searchHdr, 24, 'q', [
  [29, M((x) => x.first)], [7, M((x) => x.engine)], [7, M((x) => x.final)], [5, R((x) => x.rows)], [9, M((x) => x.maxEvent)],
  [5, R((x) => x.long.length)], [17, R((x) => x.nEngine)], [9, R((x) => x.nSwisstopo)], [6, R((x) => x.nPhoton)],
]);
if (only.includes('search')) {
  const sum = (k) => all.reduce((n, r) => n + (r.search || []).reduce((m, s) => m + s[k], 0), 0) / all.length;
  const flat = (k) => r0(med(all.flatMap((r) => (r.search || []).map((s) => s[k]))));
  console.log(
    '  ALL median first', flat('first'), ' engine', flat('engine'), ' final', flat('final'),
    ' requests per run: engine', sum('nEngine'), 'swisstopo', sum('nSwisstopo'), 'photon', sum('nPhoton'),
  );
}
printTable('journey', 'JOURNEY (ms after the tap)                       shown  refined  draws  long  maxLong   ask  answer', 44, 'trip', [
  [6, M((x) => x.shown)], [8, M((x) => x.refined)], [6, R((x) => x.draws)], [5, R((x) => x.long.length)],
  [8, M((x) => Math.max(0, ...x.long))], [5, M((x) => x.ask)], [7, M((x) => x.answer)],
]);
printTable('map', 'MAP (frame ms)        p50    p95    max  jank>33  fps  long  tbt', 16, null, [
  [6, R((x) => x.p50)], [6, R((x) => x.p95)], [6, R((x) => x.max)], [8, R((x) => x.jank)],
  [5, R((x) => x.fps)], [5, R((x) => x.long)], [5, R((x) => x.tbt)],
]);
printTable('board', 'BOARD (ms after the tap)                card   rows  n  asks  answer  long  maxEvent  script  layout+style', 36, 'stop', [
  [6, M((x) => x.card)], [6, M((x) => x.rows)], [2, M((x) => x.n)], [5, M((x) => x.asks)], [7, M((x) => x.answer)],
  [5, M((x) => x.long.length)], [9, M((x) => x.maxEvent)], [7, M((x) => x.Script)], [13, M((x) => x.Layout + x.RecalcStyle)],
]);
printTable('place', 'PLACE SHEET (ms after the tap / Enter)          shown  long  maxEvent  script  layout+style', 44, 'what', [
  [6, M((x) => x.shown)], [5, M((x) => x.long.length)], [9, M((x) => x.maxEvent)],
  [7, M((x) => x.Script)], [13, M((x) => x.Layout + x.RecalcStyle)],
]);
if (only.includes('follow')) {
  const followHdr = 'FOLLOW (4x CPU; per second)   script  task  layout+style  long  maxLong  easeTo  setData  dom  p95frame  jank  fps';
  const fmtSets = (xs) => {
    const s = xs[0] ? Object.keys(xs[0].sets).map((id) => `${id}:${med(xs.map((x) => x.sets[id] || 0))}`).join(' ') : '';
    return `  ${s}`.padEnd(9);
  };
  printTable('follow', followHdr, 28, 'follow', [
    [6, M((x) => x['Script/s'])], [5, M((x) => x['Task/s'])], [13, M((x) => x['Layout/s'] + x['RecalcStyle/s'])],
    [5, M((x) => x.long.length)], [8, M((x) => x.maxLong)], [7, M((x) => x.eases)], [9, fmtSets],
    [5, M((x) => x.dom)], [9, M((x) => x.p95frame)], [5, M((x) => x.jank)], [4, M((x) => x.fps)],
  ]);
  console.log('  pill:', all.map((r) => r.follow?.state).join(' | '));
}
console.log('errors:', [...new Set(all.flatMap((r) => r.errors))].slice(0, 10));
if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
