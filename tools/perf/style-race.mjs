// A call on the map's style before MapLibre has loaded it ("Style is not done loading"): does the page make one?
// MapLibre loads a style that is set whole in the next frame; what the app adds to the style or sets over it in
// between fails (docs/dach/app-map.md). This opens the page tilted on the border (Konstanz) again and again, with the
// outside base map's host slowed (a delay that grows from run to run) and, with --frame, every frame made long, tilts
// at a moment that differs from run to run, and records every call that finds the style not loaded (also those the
// app catches) and every console message that names it, with the stack of the call.
//
//   node tools/perf/style-race.mjs <url> [runs=20] [--link] [--frame 400] [--cpu 4] [--at lng,lat] [--regions ch,de,at]
//     --link    the regions in the address: the page starts as for a link (add-ons at once, the case that failed)
//     --frame   every animation frame this many ms later
//
// Needs playwright-core and Chromium (PLAYWRIGHT_DIR, CHROMIUM: as tools/perf/map-load.mjs). Exit code 1 if a call
// or a message was recorded. The tile hosts are asked for real (a few dozen tiles a run).
import { createRequire } from 'node:module';

const require = createRequire((process.env.PLAYWRIGHT_DIR || process.env.HOME + '/perf-bench') + '/');
const { chromium } = require('playwright-core');
const EXE = process.env.CHROMIUM || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';
const args = process.argv.slice(2);
const opt = (f, d) => (args.includes(f) ? args[args.indexOf(f) + 1] : d);
const url = args[0], runs = +(args[1] && !args[1].startsWith('--') ? args[1] : 20);
const [lng, lat] = opt('--at', '9.1750,47.6600').split(',').map(Number);
const regions = opt('--regions', 'ch,de,at'), cpu = +opt('--cpu', 4), frame = +opt('--frame', 0), link = args.includes('--link');
const HOST = 'tiles.openfreemap.org';

const browser = await chromium.launch({ executablePath: EXE, args: ['--enable-gpu', '--ignore-gpu-blocklist'] });
let seen = 0;
for (let i = 0; i < runs; i++) {
  const delay = 200 + Math.round((3800 * i) / Math.max(1, runs - 1)), when = ['map', 'style', 'idle', 'never'][i % 4];
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.addInitScript(({ lng, lat, regions, when, link, frame }) => {
    if (frame) {
      const raf = window.requestAnimationFrame.bind(window), live = new Set(); let n = 0;
      window.requestAnimationFrame = (cb) => { const id = ++n; live.add(id); raf(() => setTimeout(() => { if (live.delete(id)) cb(performance.now()); }, frame)); return id; };
      window.cancelAnimationFrame = (id) => { live.delete(id); };
    }
    try {
      localStorage.setItem('onboarding', 'done'); localStorage.setItem('lastLocation', JSON.stringify([lng, lat]));
      if (regions && !link) localStorage.setItem('mapRegionsTrial', regions);
    } catch { /* no storage */ }
    const notes = (window.__notes = []);
    const stack = (from, to) => (new Error().stack || '').split('\n').slice(from, to).join('\n');
    const note = (kind, a) => {
      const text = a.map((x) => (x && x.stack) || String(x)).join(' ');
      if (/not done loading|style diff/i.test(text)) notes.push({ kind, t: Math.round(performance.now()), text: text.slice(0, 1500), from: stack(3, 10) });
    };
    for (const k of ['warn', 'error']) { const was = console[k]; console[k] = (...a) => { note(k, a); was.apply(console, a); }; }
    addEventListener('error', (e) => note('uncaught', [e.error || e.message]));
    addEventListener('unhandledrejection', (e) => note('rejection', [e.reason]));
    // the map: window.map is the page's element of that id until the app's map takes the name
    const theMap = () => (window.map && typeof window.map.jumpTo === 'function' ? window.map : null);
    const watch = setInterval(() => {
      const m = theMap();
      if (!m || !m.style) return;
      clearInterval(watch);
      const P = Object.getPrototypeOf(m.style), was = P._checkLoaded;
      P._checkLoaded = function () {
        if (!this._loaded) notes.push({ kind: 'call', t: Math.round(performance.now()), text: 'a call on a style that is not loaded', from: stack(2, 10) });
        return was.call(this);
      };
    }, 1);
    const tilt = () => { window.map.jumpTo({ zoom: 16.3, pitch: 60, bearing: 20 }); window.__tilted = Math.round(performance.now()); };
    if (when !== 'never') {
      const wait = setInterval(() => {
        const m = theMap();
        if (!m) return;
        if (when === 'map') { clearInterval(wait); tilt(); }
        else if (when === 'style' && m.style && m.style._loaded && m.getStyle().layers.length > 5) { clearInterval(wait); tilt(); }
        else if (when === 'idle') { clearInterval(wait); m.once('idle', tilt); }
      }, 5);
    }
  }, { lng, lat, regions, when, link, frame });
  await ctx.route((u) => u.hostname === HOST, async (route) => { await new Promise((r) => setTimeout(r, delay)); await route.continue().catch(() => {}); });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  if (cpu > 1) await cdp.send('Emulation.setCPUThrottlingRate', { rate: cpu });
  await page.goto(link ? url + '?regions=' + regions : url, { waitUntil: 'load', timeout: 120000 });
  // rest: the map loaded and still for half a second, or 30 s
  const rested = await page.evaluate(() => new Promise((done) => {
    let n = 0; const t0 = performance.now();
    const t = () => { const m = window.map; if (m && m.loaded && m.loaded() && m.areTilesLoaded() && !m.isMoving() && m.getStyle().layers.length > 5) { if (++n > 5) return done(Math.round(performance.now() - t0)); } else n = 0; setTimeout(t, 100); };
    t(); setTimeout(() => done(-1), 30000);
  }));
  await page.waitForTimeout(2500); // (the tilted map's parts come 1.5 s after the first rest)
  const r = await page.evaluate(() => ({ notes: window.__notes, tilted: window.__tilted || null, layers: window.map.getStyle().layers.length, pitch: window.map.getPitch() }));
  seen += r.notes.length;
  console.log(`run ${i + 1}: host +${delay} ms, tilt at '${when}' (${r.tilted} ms), rest ${rested} ms, ${r.layers} layers, pitch ${r.pitch}: ${r.notes.length ? r.notes.length + ' recorded' : 'ok'}`);
  for (const n of r.notes) console.log(`   [${n.kind} at ${n.t} ms] ${n.text.replace(/\n/g, '\n      ')}\n      -- from:\n      ${n.from.replace(/\n/g, '\n      ')}`);
  await ctx.close();
}
console.log(seen ? `FAILED: ${seen} call(s) or message(s) on a style not loaded in ${runs} runs` : `ok: none in ${runs} runs`);
await browser.close();
process.exit(seen ? 1 : 0);
