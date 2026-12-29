// The new look's map against the old one, on this computer (macOS too, where phone-map.mjs cannot run): how long until the map stands, houses included,
// how long frames take while the camera goes over Bern and Zürich, and the memory. See docs/look-13.md.
//   node tools/perf/look13.mjs <url> [--looks old,13] [--sizes phone,desktop] [--runs 2] [--cpu 4] [--smooth 1] [--json out.json]
// `frame`: from one picture on the screen to the next. `whole`: what one picture costs with the graphics chip waited for, without the screen's beat.
// `--smooth 1` has the graphics chip soften every edge (antialiasing), whatever the screen; `--smooth 0` never.
// The old look is measured tilted as well: that is the like of the new one. The processor is slowed (`--cpu`) on the phone's size only.
import fs from 'node:fs';
import { cli, launchChrome, med, pct, r0, r1, wait } from './pw.mjs';
const { args, opt } = cli(),
  url = args[0] ?? 'http://127.0.0.1:8000/',
  list = (s) => s.split(',');
const SIZES = {
  phone: { viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true },
  desktop: { viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 },
};
const WAYS = {
  bern: [
    [7.4391, 46.949],
    [7.4515, 46.9478],
  ],
  zurich: [
    [8.5402, 47.3779],
    [8.5445, 47.3685],
  ],
};
const runs = Number(opt('--runs', 2)),
  cpu = Number(opt('--cpu', 4)),
  rows = [];
const stands = () =>
  map.loaded() &&
  map.areTilesLoaded() &&
  (map.getPitch() < 4 || (window.buildings3d?.cells() > 0 && window.buildings3d.settled()));
async function visit(ctx, look, size, first) {
  const page = await ctx.newPage(),
    cdp = await ctx.newCDPSession(page);
  if (size === 'phone') await cdp.send('Emulation.setCPUThrottlingRate', { rate: cpu });
  await page.goto(`${url}?look=${look}`, { waitUntil: 'commit' });
  await page.waitForFunction(() => window.map?.loaded?.() && map.getStyle().layers.length > 5, null, {
    polling: 30,
    timeout: 60000,
  });
  const out = { map: await page.evaluate(() => performance.now()) };
  if (look === '13')
    await page.waitForFunction(() => document.documentElement.hasAttribute('data-shell')),
      await page.evaluate(() => document.querySelectorAll('.look-tab')[1].click());
  else await page.evaluate(() => map.jumpTo({ pitch: 45 }));
  await page.waitForFunction(stands, null, { polling: 30, timeout: 60000 }).catch(() => (out.late = true));
  out.houses = await page.evaluate(() => performance.now());
  if (!first) {
    for (const [name, way] of Object.entries(WAYS)) {
      await page.evaluate((c) => map.jumpTo({ center: c, zoom: 16, pitch: 45 }), way[0]);
      await wait(400);
      await page.waitForFunction(stands, null, { polling: 50, timeout: 30000 }).catch(() => {});
      const { frames, whole } = await page.evaluate(async (to) => {
        const frames = [],
          next = () => new Promise((r) => requestAnimationFrame(r)),
          from = map.getCenter();
        let end = false,
          last = await next();
        map.once('moveend', () => (end = true));
        map.easeTo({ center: to, bearing: 40, duration: 4000, easing: (t) => t });
        while (!end) {
          const t = await next();
          frames.push(t - last);
          last = t;
        }
        const gl = map.painter.context.gl,
          px = new Uint8Array(4),
          whole = [];
        for (let i = 0; i < 40; i++) {
          map.jumpTo({ center: [to[0] + ((from.lng - to[0]) * i) / 200, to[1] + ((from.lat - to[1]) * i) / 200] });
          const t = performance.now();
          map.redraw();
          gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
          whole.push(performance.now() - t);
        }
        return { frames, whole };
      }, way[1]);
      Object.assign(out, {
        [`${name} frame`]: r1(med(frames)),
        [`${name} frame 95`]: r1(pct(frames, 0.95)),
        [`${name} over 33`]: frames.filter((x) => x > 33).length,
        [`${name} whole`]: r1(med(whole)),
        [`${name} whole 95`]: r1(pct(whole, 0.95)),
      });
    }
    await cdp.send('HeapProfiler.collectGarbage');
    out.heapMB = r0((await cdp.send('Runtime.getHeapUsage')).usedSize / 1e6);
    out.housesMB = await page.evaluate(() => Math.round((window.buildings3d?.gpuBytes() ?? 0) / 1e6));
    [out.triangles, out['tree triangles']] = await page.evaluate(() => [
      window.buildings3d?.triangles,
      window.trees3d?.triangles ?? 0,
    ]);
  }
  await page.close();
  return out;
}
const browser = await launchChrome({ extraArgs: ['--enable-precise-memory-info'] });
for (const size of list(opt('--sizes', 'phone,desktop')))
  for (let run = 0; run < runs; run++)
    for (const look of list(opt('--looks', 'old,13'))) {
      const ctx = await browser.newContext({ ...SIZES[size], serviceWorkers: 'block' });
      await ctx.addInitScript(() => {
        localStorage.setItem('onboarding', 'done');
        localStorage.setItem('lastLocation', '[7.4391,46.949]');
      });
      if (opt('--smooth'))
        await ctx.addInitScript((antialias) => {
          const get = HTMLCanvasElement.prototype.getContext;
          HTMLCanvasElement.prototype.getContext = function (kind, attrs) {
            return get.call(this, kind, kind === 'webgl2' ? { ...attrs, antialias } : attrs);
          };
        }, opt('--smooth') === '1');
      const first = await visit(ctx, look, size, true),
        again = await visit(ctx, look, size, false);
      rows.push({
        size,
        look,
        'first map': r0(first.map),
        'first houses': r0(first.houses),
        'again map': r0(again.map),
        'again houses': r0(again.houses),
        ...Object.fromEntries(Object.entries(again).filter(([k]) => k !== 'map' && k !== 'houses')),
      });
      await ctx.close();
    }
await browser.close();
const table = {};
for (const size of new Set(rows.map((r) => r.size)))
  for (const look of new Set(rows.map((r) => r.look))) {
    const of = rows.filter((r) => r.size === size && r.look === look);
    for (const k of Object.keys(of[0]).filter((k) => typeof of[0][k] === 'number'))
      (table[k] ??= {})[`${size} ${look}`] = med(of.map((r) => r[k]));
  }
console.table(table);
if (opt('--json')) fs.writeFileSync(opt('--json'), JSON.stringify(rows, null, 1));
