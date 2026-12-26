// The new look in a real browser, on a phone and a desktop: its first start is never seen without its styles, and after an update in place or a first visit both looks
// start without a connection. Only the page itself may stay in the browser's own cache, as on GitHub Pages; the files are served with `no-store`, so that they are there only if the service worker keeps them. Not in the test run: it needs a browser.
//   node scripts/build.mts --release --no-config
//   PLAYWRIGHT_CORE=<…/playwright-core/index.mjs> node tools/look-offline.mjs [--browser webkit|chromium] [--exe program] [--before <an older dist>] [--dist dist] [--sizes phone,desktop] [--shots dir]
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { check, finish } from './test-util.mts';
const argv = process.argv.slice(2), opt = (f, or = '') => (argv.includes(f) ? argv[argv.indexOf(f) + 1] : or);
const name = opt('--browser', 'webkit'), dist = path.resolve(opt('--dist', 'dist')), before = opt('--before'), shots = opt('--shots');
const { [name]: browser } = await import(process.env.PLAYWRIGHT_CORE || 'playwright-core');
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.webp': 'image/webp', '.wasm': 'application/wasm', '.webmanifest': 'application/manifest+json' };
const SLOW_CSS_MS = 700, wait = (ms) => new Promise((r) => setTimeout(r, ms));
/** The site from `dir`; `off` is a server that is not there, `slow` one whose stylesheets come late. */
async function site(dir) {
  const S = { dir, page: 'max-age=600', off: false, slow: false, url: '', close: () => {} };
  const server = http.createServer(async (req, res) => {
    if (S.off) return void req.socket.destroy();
    const file = path.join(S.dir, decodeURIComponent(new URL(req.url, 'http://x').pathname).replace(/\/$/, '/index.html'));
    if (!file.startsWith(S.dir) || !fs.statSync(file, { throwIfNoEntry: false })?.isFile()) return void res.writeHead(404).end();
    if (S.slow && file.endsWith('.css')) await wait(SLOW_CSS_MS);
    res.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream', 'cache-control': file.endsWith('index.html') ? S.page : 'no-store' }).end(fs.readFileSync(file));
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  return Object.assign(S, { url: `http://127.0.0.1:${server.address().port}/`, close: () => (server.closeAllConnections(), server.close()) });
}
const SIZES = { phone: { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, hasTouch: true, ...(name === 'webkit' && { isMobile: true }) }, desktop: { viewport: { width: 1440, height: 900 } } };
/** Runs in the page: looks at every frame whether something of the new look stands there without all of its styles. */
function watch(look) {
  localStorage.setItem('onboarding', 'done');
  look ? localStorage.setItem('look', look) : localStorage.removeItem('look');
  const W = (window.__w = { frames: 0, bare: 0 }), step = () => {
    const strip = document.querySelector('.look-strip'), here = document.querySelector('.look-here');
    if (strip && here) {
      W.frames++;
      if (getComputedStyle(strip).position === 'static' || getComputedStyle(here).paddingTop !== '16px') W.bare++; // (shell.css, now.css)
    }
    requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}
const state = () => {
  const seen = (s) => !!document.querySelector(s)?.checkVisibility({ visibilityProperty: true, opacityProperty: true }), at = (el, up) => !!el?.closest(up);
  const strip = document.querySelector('.look-strip')?.getBoundingClientRect(), field = document.querySelector('#q')?.getBoundingClientRect(), hit = (r) => (r ? document.elementFromPoint(r.x + r.width / 3, r.y + r.height / 2) : null);
  return { look: document.documentElement.dataset.look ?? 'old', started: document.documentElement.hasAttribute('data-started'), bare: window.__w?.bare, shell: seen('.look-shell'), strip: at(hit(strip), '.look-strip'),
    field: at(hit(field), '.search-wrap'), styles: [...document.querySelectorAll('link[rel=stylesheet]')].filter((l) => { try { return l.sheet?.cssRules.length; } catch { return false; } }).length, words: document.querySelector('.look-now h1')?.textContent ?? '' };
};
const isNew = (s) => s.look === '13' && s.started && s.shell && s.strip && s.styles >= 3 && !s.bare && !!s.words, isOld = (s) => s.look === 'old' && s.started && !s.shell && s.field;
async function run(size, what) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'look-offline-')), S = await site(what === 'update' ? path.resolve(before) : dist), says = `${size}, ${what === 'update' ? 'updated in place' : 'first visit'}`;
  const ctx = await browser.launchPersistentContext(profile, { ...SIZES[size], executablePath: opt('--exe') || undefined, headless: true, serviceWorkers: 'allow' });
  const visit = async (look, query = '') => {
    const page = await ctx.newPage();
    await page.addInitScript(watch, look);
    await page.goto(S.url + query, { waitUntil: 'commit', timeout: 20_000 }).catch(() => {});
    await page.waitForFunction((l) => (l ? document.querySelector('.look-strip') : document.documentElement.hasAttribute('data-started')), look, { timeout: 15_000 }).catch(() => {});
    await wait(700);
    return page;
  };
  /** Until the worker has kept the page as it is now (ten seconds after an update, KEEP_AFTER_MS). */
  const kept = async (page) => {
    const build = await page.evaluate(() => document.querySelector('script[type=module][src]')?.getAttribute('src')), has = (b) => page.evaluate(async (b) => !!(await (await (await caches.open('santiago-map-page-v1')).match(new URL('.', location.href).href))?.text())?.includes(b), b);
    for (let n = 0; n < 60 && !(await has(build)); n++) await wait(500);
  };
  const shot = (page, as) => (shots ? (fs.mkdirSync(shots, { recursive: true }), page.screenshot({ path: `${shots}/${name}-${size}-${what}-${as}.png` }).catch(() => {})) : null);
  try {
    if (what === 'update') { // the older version, kept by its worker; then the new one is there
      S.page = 'no-cache';
      const old = await visit('');
      await kept(old);
      await old.close();
      [S.dir, S.page] = [dist, 'max-age=600'];
    }
    S.slow = true;
    const first = await visit('13'), s = await first.evaluate(state), w = await first.evaluate(() => window.__w);
    check(isNew(s), `${says}: the new look starts${isNew(s) ? '' : ' ' + JSON.stringify(s)}`);
    check(w.frames > 0 && !w.bare, `${says}: never seen without its styles (${w.bare} of ${w.frames} frames)`);
    await shot(first, 'start');
    await kept(first);
    await first.close();
    S.off = true;
    await ctx.setOffline(true).catch(() => {});
    if (what === 'update') { // Opened again at once, the worker before the update may still be there, which does not know the new styles
      const page = await visit('13'), now = await page.evaluate(state).catch(() => null), good = !!now && (isNew(now) || isOld(now));
      check(good, `${says}, then at once no connection: one look, and all of it${good ? ` (${now.look})` : ' ' + JSON.stringify(now)}`);
      await shot(page, 'offline-at-once');
      await page.close();
      await wait(11_000);
    }
    for (const [look, query, test] of [['13', '', isNew], ['', '?look=old', isOld]]) {
      const page = await visit(look, query), now = await page.evaluate(state).catch(() => null), good = !!now && test(now);
      check(good, `${says}, then no connection: the ${look ? 'new' : 'old'} look is whole${good ? '' : ' ' + JSON.stringify(now)}`);
      await shot(page, `offline-${look || 'old'}`);
      await page.close();
    }
  } finally {
    await ctx.close();
    S.close();
    fs.rmSync(profile, { recursive: true, force: true });
  }
}
await Promise.all(opt('--sizes', 'phone,desktop').split(',').flatMap((size) => [run(size, 'first'), ...(before ? [run(size, 'update')] : [])]));
finish(`look-offline ${name}`);
process.exit();
