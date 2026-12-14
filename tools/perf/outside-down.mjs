// What the page does when the host of the base map outside Switzerland is down (docs/dach/app-map.md): the Swiss
// map must draw as if nothing were wrong. Loads the page in headless Chromium with that host refused, answering 503,
// or taking every request and never answering, in Bern and on the border (Konstanz), and checks each time that
// swisstopo's map is drawn, that the map comes to rest (the page waits for that before it starts the rest), that no
// script fails, and how often the dead host was asked. Then the host comes back, and the map beyond must too.
//
//   node tools/perf/outside-down.mjs <url> [--regions ch,de,at]
//
// Needs playwright-core and Chromium (PLAYWRIGHT_DIR, CHROMIUM: as tools/perf/map-load.mjs). Exit code 1 if a check fails.
// swisstopo's own hosts are asked for real (a few dozen tiles in all).
import { createRequire } from 'node:module';

const require = createRequire((process.env.PLAYWRIGHT_DIR || process.env.HOME + '/perf-bench') + '/');
const { chromium } = require('playwright-core');
const EXE = process.env.CHROMIUM || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';
const args = process.argv.slice(2);
const url = args[0];
const regions = args.includes('--regions') ? args[args.indexOf('--regions') + 1] : 'ch,de,at';
const HOST = 'tiles.openfreemap.org';
const PLACES = { Bern: [7.4474, 46.948], Konstanz: [9.1771, 47.6588] };

let failed = 0;
const check = (ok, what) => { if (!ok) failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const browser = await chromium.launch({ executablePath: EXE, args: ['--enable-gpu', '--ignore-gpu-blocklist'] });

/** The page at a place with the host in a state ('refused', 503, 'silent', or 'up'): what it came to. */
async function visit(place, state, then) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.addInitScript(([at, regions]) => {
    try { localStorage.setItem('onboarding', 'done'); localStorage.setItem('lastLocation', JSON.stringify(at)); localStorage.setItem('mapRegionsTrial', regions); } catch {}
  }, [PLACES[place], regions]);
  let now = state, asked = 0;
  const held = [];
  await ctx.route((u) => u.hostname === HOST, (route) => {
    asked++;
    if (now === 'up') return route.continue();
    if (now === 'refused') return route.abort('connectionrefused');
    if (now === 'silent') { held.push(route); return undefined; } // (never answered)
    return route.fulfill({ status: now, body: 'down' });
  });
  const page = await ctx.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 160)));
  const t0 = Date.now();
  await page.goto(url, { waitUntil: 'commit', timeout: 60000 });
  /** The map at rest (every tile in or failed), within `ms`; then what is drawn. */
  const rest = (ms) => page.evaluate((ms) => new Promise((done) => {
    const t0 = performance.now();
    const tick = () => {
      const m = window.map;
      const styled = m && typeof m.isStyleLoaded === 'function' && m.isStyleLoaded() && m.getStyle().layers.length > 5;
      if (styled && m.areTilesLoaded() && m.loaded()) return done(true);
      if (performance.now() - t0 > ms) return done(false);
      setTimeout(tick, 50);
    };
    tick();
  }), ms);
  const drawn = () => page.evaluate(() => {
    const m = window.map, all = m.queryRenderedFeatures();
    const swiss = all.filter((f) => /^(base|relief)/.test(f.source)).length, outside = all.filter((f) => f.source === 'outside').length;
    return { swiss, outside, layers: m.getStyle().layers.length, platforms: performance.getEntriesByName('platforms-ready').length > 0 };
  });
  const rested = await rest(30000);
  const ms = Date.now() - t0;
  await page.waitForTimeout(1500);
  const seen = await drawn();
  const out = { place, state, rested, ms, asked, errors, ...seen };
  if (then) Object.assign(out, await then({ page, rest, drawn, set: (s) => { now = s; for (const r of held.splice(0)) r.abort('connectionrefused').catch(() => {}); }, asked: () => asked }));
  await ctx.close();
  return out;
}

console.log(`Regions ${regions}; the host ${HOST} down in three ways.`);
for (const state of ['refused', 503, 'silent']) {
  const bern = await visit('Bern', state);
  console.log(`Bern, host ${state}: ${JSON.stringify(bern)}`);
  check(bern.rested && bern.swiss > 100 && bern.errors.length === 0, `Bern draws and comes to rest (${bern.ms} ms, ${bern.swiss} features of swisstopo's drawn)`);
  check(bern.asked === 0, `Bern never asks the outside host (${bern.asked} requests)`);
  const border = await visit('Konstanz', state, state !== 503 ? null : async ({ page, rest, drawn, set, asked }) => {
    // the host comes back: once the wait after a failure is over, a move of the map brings the map beyond
    const before = asked();
    set('up');
    await page.waitForTimeout(16000);
    await page.evaluate(() => window.map.panBy([40, 0], { animate: false }));
    await page.waitForTimeout(500);
    await page.evaluate(() => window.map.setZoom(window.map.getZoom() - 1.2));
    const rested = await rest(30000);
    await page.waitForTimeout(1500);
    return { back: { rested, asked: asked() - before, ...(await drawn()) } };
  });
  console.log(`Konstanz, host ${state}: ${JSON.stringify(border)}`);
  check(border.swiss > 100 && border.errors.length === 0, `Konstanz: swisstopo's side is drawn (${border.swiss} features), no script fails`);
  check(border.rested, `Konstanz: the map comes to rest (${border.ms} ms), so the page goes on to the rest`);
  check(border.outside === 0 && border.layers > 150, `… with the outside layers in the style and nothing in them (${border.layers} layers)`);
  check(border.asked <= 4, `… and the dead host asked ${border.asked} times, not once a tile`);
  if (border.back) check(border.back.rested && border.back.outside > 20, `the host is back: the map beyond the border is drawn (${border.back.outside} features, ${border.back.asked} requests)`);
}
await browser.close();
console.log(failed ? `${failed} FAILED` : 'all ok');
process.exit(failed ? 1 : 0);
