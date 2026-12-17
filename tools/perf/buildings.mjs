// 3D buildings benchmark (src/app/buildings.ts): tilted load, turn frame times, triangles, idle, shots, --ride.
//   node tools/perf/buildings.mjs <url> [--out <dir>] [--fast] [--save-data] [--off] [--again]
//     [--theme light|dark|both] [--zoom 16.5] [--place <name>] [--journey "From|To"]
//   node tools/perf/buildings.mjs <url> --ride [--fast] [--save-data] [--kmh 100]
import fs from 'node:fs';
import path from 'node:path';
import { cli, launchChrome, med, openPage, pct, throttle, waitMap } from './pw.mjs';

const { args, has, opt } = cli();
const url = args[0];
const out = opt('--out', 'buildings-shots');
const zoom = Number(opt('--zoom', 16.5));
const themes = opt('--theme', 'both') === 'both' ? ['light', 'dark'] : [opt('--theme')];
const jArg = opt('--journey', '') ?? '';
const JOURNEY = (/^[^-]/.test(jArg) ? jArg : 'Zürich HB|Lausanne').split('|');
const PLACES = [
  { name: 'zurich-hb', at: [8.5403, 47.3779], bearing: 20 },
  { name: 'stadelhofen', at: [8.5486, 47.3664], bearing: -30 },
  { name: 'oerlikon', at: [8.5446, 47.4115], bearing: 60 },
  { name: 'bellevue', at: [8.5452, 47.3672], bearing: 180 },
  { name: 'lausanne-cite', at: [6.6355, 46.5235], bearing: 20 },
];
const RIDE = [[8.5170, 47.3851], [8.5403, 47.3779], [8.5486, 47.3664], [8.5614, 47.3505]];

fs.mkdirSync(out, { recursive: true });
const browser = await launchChrome({
  gpuArgs: ['--enable-gpu', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'],
});

async function open(at, theme) {
  const { ctx, page, cdp, errors } = await openPage(browser, {
    sw: 'allow', colorScheme: theme, at, connection: { effectiveType: '4g', saveData: has('--save-data') },
  });
  const s = {
    ctx, page, cdp, errors, counting: false, seen: new Set(),
    got: { bytes: 0, cells: 0, empty: 0, draco: 0, tilesets: 0, turn: 0, again: 0 },
  };
  ctx.on('requestfinished', async (r) => {
    const u = r.url();
    if (!s.counting || s.seen.has(u)) return;
    const ours = /3d\.geo\.admin\.ch/.test(u);
    const draco = /draco-decoder/.test(u);
    if (!ours && !draco) return;
    const res = await r.response().catch(() => null);
    const sz = await r.sizes().catch(() => null);
    if (!res || !sz || res.fromServiceWorker()) return;
    s.seen.add(u);
    const b = sz.responseBodySize + sz.responseHeadersSize;
    if (s.counting !== true) {
      s.got[s.counting] += b;
      return;
    }
    s.got.bytes += b;
    if (draco) s.got.draco += b;
    else if (/tileset\.json$/.test(u)) s.got.tilesets += b;
    else if (res.status() === 200) s.got.cells++;
    else s.got.empty++;
  });
  await page.goto(url, { waitUntil: 'commit' });
  await waitMap(page, { style: true, tiles: true, timeout: 90000, polling: 100 });
  return s;
}

async function jumpFlat(page, at, z, bearing) {
  await page.evaluate(({ at, z, bearing }) => new Promise((done) => {
    map.once('idle', done);
    setTimeout(done, 30000);
    map.jumpTo({ center: at, zoom: z, bearing, pitch: 0 });
  }), { at, z, bearing });
  await page.waitForTimeout(2500);
}

const easeSettled = (page, ease, { tiles = false, allowOff = false, tickMs = 50, timeout = 60000 } = {}) =>
  page.evaluate(({ ease, tiles, allowOff, tickMs, timeout }) => new Promise((done) => {
    const t0 = performance.now();
    if (ease.offsetY) ease = { ...ease, offset: [0, map.getContainer().clientHeight * ease.offsetY] };
    map.easeTo(ease);
    const tick = () => {
      const b = window.buildings3d;
      const off = allowOff && document.querySelector('[data-setting="buildings3d"]')?.checked === false;
      const ready = !map.isMoving() && b && (off || b.cells() > 0) && b.settled();
      if (ready && (!tiles || map.areTilesLoaded())) return done(Math.round(performance.now() - t0));
      setTimeout(tick, tickMs);
    };
    setTimeout(tick, 450);
    setTimeout(() => done(-1), timeout);
  }), { ease, tiles, allowOff, tickMs, timeout });

async function planJourney(page, [from, to]) {
  const pick = async (sel, text) => {
    await page.click(sel);
    await page.fill(sel, '');
    await page.keyboard.type(text, { delay: 60 });
    await page.waitForTimeout(2500);
    await page.locator('#results li[role=option]:not(.on-map)').first().tap();
  };
  await page.evaluate(() => {
    if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click();
  });
  await pick('#qFrom', from);
  await page.waitForTimeout(800);
  await pick('#q', to);
  await page.waitForFunction(
    () => /\d/.test(document.getElementById('jDep')?.textContent || ''), null, { polling: 100, timeout: 45000 },
  );
  await page.waitForTimeout(1500);
  await page.locator('ol.journeys li').first().tap();
  await page.waitForTimeout(2500);
}

const ownStats = (page) => page.evaluate(() => ({
  render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs,
  frames: buildings3d.frames, maskFrames: buildings3d.maskFrames ?? 0,
}));

async function run(place, theme) {
  const s = await open(place.at, theme);
  const { ctx, page, cdp, got, errors } = s;
  if (has('--journey')) await planJourney(page, JOURNEY);
  await jumpFlat(page, place.at, zoom, place.bearing);
  if (has('--off')) {
    await page.evaluate(() => {
      const b = document.querySelector('[data-setting="buildings3d"]');
      if (b.checked) b.click();
    });
  }
  if (!has('--fast')) await throttle(cdp, true);
  s.counting = true;
  const tiltMs = await easeSettled(
    page, { pitch: 60, duration: 400 }, { tiles: true, allowOff: true, tickMs: 25, timeout: 90000 },
  );
  await page.waitForTimeout(800);
  const { gpu, drawn, tilted } = await page.evaluate(() => {
    const g = map.getCanvas().getContext('webgl2');
    const x = g.getExtension('WEBGL_debug_renderer_info');
    const was = { feet: buildings3d.basesMs, route: buildings3d.routeMs };
    buildings3d.basesMs = buildings3d.routeMs = 0;
    const impl = map.getLayer('buildings')?.implementation;
    window.worstCall = { prerender: 0, render: 0 };
    if (impl && !impl.timed) {
      for (const k of ['prerender', 'render']) {
        const f = impl[k];
        impl[k] = function (...a) {
          const t = performance.now();
          try {
            return f.apply(this, a);
          } finally {
            worstCall[k] = Math.max(worstCall[k], performance.now() - t);
          }
        };
      }
      impl.timed = true;
    }
    return {
      gpu: x ? g.getParameter(x.UNMASKED_RENDERER_WEBGL) : '?',
      drawn: {
        cells: buildings3d.cells(), ready: buildings3d.ready(), empty: buildings3d.empty(),
        triangles: buildings3d.triangles, gpuKB: Math.round(buildings3d.gpuBytes() / 1024),
      },
      tilted: was,
    };
  });
  s.counting = 'turn';
  const own0 = await ownStats(page);
  const { frames, tris, crossed } = await page.evaluate(() => new Promise((done) => {
    const times = [];
    const tris = [];
    const crossed = [];
    let last = performance.now();
    const step = (t) => {
      times.push(t - last);
      tris.push(buildings3d.triangles);
      crossed.push(buildings3d.crossed ?? 0);
      last = t;
      if (map.isMoving()) requestAnimationFrame(step);
      else done({ frames: times.slice(1), tris: tris.slice(1), crossed: crossed.slice(1) });
    };
    map.easeTo({ bearing: map.getBearing() + 40, duration: 3000, easing: (x) => x });
    requestAnimationFrame((t) => {
      last = t;
      requestAnimationFrame(step);
    });
  }));
  const own1 = await ownStats(page);
  const per = (k) => Math.round(((own1[k] - own0[k]) / Math.max(1, frames.length)) * 100) / 100;
  const ms1 = (x) => Math.round((x ?? 0) * 10) / 10;
  const worstCall = await page.evaluate(() => ({
    ...window.worstCall, feet: buildings3d.basesMs, route: buildings3d.routeMs,
  }));
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 });
  await page.waitForFunction(
    () => !map.isMoving() && buildings3d.settled() && map.areTilesLoaded(), null, { timeout: 60000, polling: 100 },
  ).catch(() => {});
  await page.waitForTimeout(1000);
  const shot = path.join(out, `${place.name}-${theme}.png`);
  await page.screenshot({ path: shot });
  const idle = await page.evaluate(() => new Promise((done) => {
    const t0 = performance.now();
    map.once('idle', () => {
      const ms = Math.round(performance.now() - t0);
      let renders = 0;
      const count = () => renders++;
      map.on('render', count);
      setTimeout(() => {
        map.off('render', count);
        done({ ms, rendersAfter: renders });
      }, 3000);
    });
    setTimeout(() => done({ ms: -1, rendersAfter: -1 }), 5000);
    map.triggerRepaint();
  }));
  const datasets = await page.evaluate(() => buildings3d.datasets?.());
  let againKB;
  if (has('--again')) {
    s.counting = 'again';
    s.seen.clear();
    await page.reload({ waitUntil: 'commit' });
    await waitMap(page, { style: true, timeout: 90000, polling: 100 });
    await jumpFlat(page, place.at, zoom, place.bearing);
    await easeSettled(page, { pitch: 60, duration: 400 });
    againKB = Math.round(got.again / 1024);
  }
  await ctx.close();
  return {
    place: place.name, theme, tiltMs, KB: Math.round(got.bytes / 1024),
    cellKB: Math.round((got.bytes - got.draco - got.tilesets) / 1024),
    dracoKB: Math.round(got.draco / 1024), cellsFetched: got.cells, emptyCells: got.empty,
    turnKB: Math.round(got.turn / 1024),
    turnTriangles: { atRest: drawn.triangles, min: tris.length ? Math.min(...tris) : 0, median: med(tris) ?? 0 },
    againKB, ...drawn, datasets, frames: frames.length,
    frameMs: { median: Math.round(med(frames) ?? 0), p90: Math.round(pct(frames, 0.9) ?? 0), max: Math.round(Math.max(0, ...frames)) },
    ownMsPerFrame: { render: per('render'), mask: per('mask'), pick: per('pick') },
    worstCallMs: {
      prerender: ms1(worstCall.prerender), render: ms1(worstCall.render),
      feet: ms1(worstCall.feet), route: ms1(worstCall.route),
      feetTilting: ms1(tilted.feet), routeTilting: ms1(tilted.route),
    },
    mask: { frames: `${own1.maskFrames - own0.maskFrames} of ${own1.frames - own0.frames}`, crossedMedian: med(crossed) ?? 0 },
    idle, idleOk: idle.ms >= 0 && idle.ms <= 2000 && idle.rendersAfter === 0, shot, gpu, errors,
  };
}

async function ride(theme) {
  const kmh = Number(opt('--kmh', 100));
  const view = { zoom: 15.6, pitch: 45 };
  const rad = Math.PI / 180;
  const [a, b] = RIDE;
  const s = await open(a, theme);
  const { ctx, page, cdp, got } = s;
  const startBearing = Math.atan2((b[0] - a[0]) * Math.cos(a[1] * rad), b[1] - a[1]) / rad;
  await jumpFlat(page, a, view.zoom, startBearing);
  if (!has('--fast')) await throttle(cdp, true);
  await page.evaluate(() => { window.buildings3d.ride = true; });
  await easeSettled(page, { center: a, pitch: view.pitch, offsetY: 0.2, duration: 400 }, { tiles: true });
  s.counting = true;
  const t0 = Date.now();
  const r = await page.evaluate(({ path, kmh, view }) => new Promise((done) => {
    const R = 6371000;
    const rad = Math.PI / 180;
    const dist = (u, v) => R * Math.hypot((v[0] - u[0]) * rad * Math.cos(u[1] * rad), (v[1] - u[1]) * rad);
    const legs = [];
    let total = 0;
    for (let i = 0; i < path.length - 1; i++) {
      const [u, v] = [path[i], path[i + 1]];
      const d = dist(u, v);
      const bearing = Math.atan2((v[0] - u[0]) * Math.cos(u[1] * rad), v[1] - u[1]) / rad;
      legs.push({ a: u, b: v, d, from: total, bearing });
      total += d;
    }
    const at = (pos) => {
      const l = legs.find((x) => pos <= x.from + x.d) ?? legs.at(-1);
      const f = Math.min(1, (pos - l.from) / l.d);
      return { center: [l.a[0] + (l.b[0] - l.a[0]) * f, l.a[1] + (l.b[1] - l.a[1]) * f], bearing: l.bearing };
    };
    const el = map.getContainer();
    const oy = el.clientHeight * 0.2;
    const start = performance.now();
    let aim = null;
    let glides = 0;
    let cells = 0;
    let drawn = 0;
    let looks = 0;
    const timer = setInterval(() => {
      const pos = ((performance.now() - start) / 1000) * kmh / 3.6;
      if (pos >= total) {
        clearInterval(timer);
        done({ km: total / 1000, glides, cells: Math.round(cells / looks), drawn: Math.round(drawn / looks) });
        return;
      }
      looks++;
      cells += buildings3d.cells();
      drawn += buildings3d.ready();
      const { center, bearing } = at(pos);
      const gliding = map.isMoving() && aim;
      const p = map.project(gliding ? aim.center : center);
      const q = gliding ? map.project(center) : { x: el.clientWidth / 2, y: el.clientHeight / 2 + oy };
      const b0 = gliding ? aim.bearing : map.getBearing();
      if (Math.hypot(p.x - q.x, p.y - q.y) <= 4 && Math.abs(((bearing - b0 + 540) % 360) - 180) < 5) return;
      aim = { center, bearing };
      glides++;
      map.easeTo({
        center, zoom: view.zoom, pitch: view.pitch, bearing, offset: [0, oy],
        padding: { top: 0, bottom: 0, left: 0, right: 0 }, duration: 900, easing: (t) => t * (2 - t),
      });
    }, 250);
  }), { path: RIDE, kmh, view });
  await page.waitForTimeout(4000);
  const shot = path.join(out, `ride-${theme}.png`);
  await page.screenshot({ path: shot });
  await ctx.close();
  const cellMB = (got.bytes - got.draco - got.tilesets) / 1e6;
  return {
    ride: `${r.km.toFixed(2)} km at ${kmh} km/h`, s: Math.round((Date.now() - t0) / 1000),
    MBperKm: Math.round((cellMB / r.km) * 100) / 100, MBperHour: Math.round((cellMB / r.km) * kmh),
    cellsFetched: got.cells, emptyCells: got.empty, glides: r.glides,
    cellsWanted: r.cells, cellsDrawn: r.drawn, shot, errors: s.errors,
  };
}

if (has('--ride')) {
  for (const theme of themes.slice(0, 1)) console.log(JSON.stringify(await ride(theme)));
} else {
  const targets = PLACES.filter((p) => !has('--place') || p.name === opt('--place'));
  for (const theme of themes) {
    for (const place of targets) console.log(JSON.stringify(await run(place, theme)));
  }
}
await browser.close();
