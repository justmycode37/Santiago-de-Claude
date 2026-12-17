// Unified browser perf benchmarks and HTTPS/2 replay server.
//   node tools/perf/benches.mjs <station3d|ar|map-load|platforms|places|tilt|replay-server> [args...]
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import http2 from 'node:http2';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import {
  cli, launchChrome, makeRouteReplay, med, medKeys, openPage,
  openPhone, printProfile, sha1, startGzReplay, throttle, wait, waitMap,
} from './pw.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const REPLAY_CACHE = process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay/`;

function trackNet(cdp, onFinish) {
  const urls = new Map();
  cdp.on('Network.requestWillBeSent', (e) => urls.set(e.requestId, [e.request.url, e.timestamp]));
  cdp.on('Network.loadingFinished', (e) => {
    const u = urls.get(e.requestId);
    if (u) onFinish(u[0], e.encodedDataLength, (e.timestamp - u[1]) * 1000);
  });
}

async function planBernThun(page, sel) {
  await page.evaluate(() => {
    window.map.jumpTo({ center: [7.4372, 46.9483], zoom: 16 });
    window.showDestinationJourney({ title: 'Thun', lngLat: [7.6297, 46.7548] });
  });
  for (let i = 0; i < 120 && !(await page.$(sel)); i++) {
    const row = await page.$('.jrow');
    if (row && i % 10 === 5) await row.click().catch(() => {});
    await page.waitForTimeout(500);
  }
  await page.waitForSelector(sel, { timeout: 5000, state: 'attached' });
}

async function cmdStation3d(argv) {
  const { args, has, opt } = cli(argv);
  const url = args[0] || 'http://127.0.0.1:8150/';
  const runs = Number(args[1]) || 3;
  const doThrottle = has('--throttle');
  const prof = has('--prof');
  const only = opt('--only')?.split(',') ?? null;
  const jsonOut = opt('--json');
  const log = has('-v') ? (...a) => console.error(new Date().toISOString().slice(14, 23), ...a) : () => {};
  const ALL = [
    { name: 'bern', uic: '8507000', ll: [7.4393, 46.9490] },
    { name: 'zurich', uic: '8503000', ll: [8.5398, 47.3780] },
    { name: 'wankdorf', uic: '8516161', ll: [7.4660, 46.9680] },
    { name: 'rail-small', uic: '8507003', ll: [7.5055, 46.9342] },
  ];
  const STATIONS = ALL.filter((s) => !only || only.includes(s.name));
  const gz = await startGzReplay(REPLAY_CACHE);
  const browser = await launchChrome();

  async function page0() {
    const { ctx, page, cdp, errors } = await openPage(browser, { ext: { 'station-3d': true } });
    page.on('console', (m) => {
      if (m.text() === 'TAP 3D') log('--- tap 3D');
      else if (m.text().startsWith('perf:')) log(m.text());
    });
    await gz.attach(cdp, { blockKante: !has('--journey') });
    let bytes = 0;
    trackNet(cdp, (u, b, ms) => {
      bytes += b;
      log('  req', Math.round(b / 1024) + 'k', Math.round(ms) + 'ms', u.replace(/^https?:\/\/[^/]+\//, '').slice(0, 90));
    });
    await page.goto(url, { waitUntil: 'load', timeout: 120000 });
    await waitMap(page, { style: true });
    await page.evaluate(() => {
      window.__lt = [];
      new PerformanceObserver((l) => {
        for (const e of l.getEntries()) window.__lt.push([e.startTime, e.duration]);
      }).observe({ type: 'longtask', buffered: false });
    });
    log('map ready');
    return { ctx, page, cdp, errors, bytes: () => bytes };
  }

  async function tapPlatform(page, s) {
    await page.evaluate((ll) => window.map.jumpTo({ center: ll, zoom: 17.2 }), s.ll);
    const ll = await page.waitForFunction((uic) => {
      const m = window.map;
      if (!m.getLayer('platform-dot') || !m.areTilesLoaded()) return null;
      const f = m.queryRenderedFeatures({ layers: ['platform-dot'] })
        .filter((x) => x.properties.id === uic && x.properties.ref)
        .sort((a, b) => String(a.properties.ref).localeCompare(String(b.properties.ref)))[0];
      return f ? f.geometry.coordinates : null;
    }, s.uic, { timeout: 60000, polling: 200 }).then((h) => h.jsonValue());
    await page.evaluate((pt) => window.map.jumpTo({ center: pt, zoom: 18 }), ll);
    await page.waitForTimeout(300);
    const r = await page.evaluate(() => {
      const b = window.map.getCanvas().getBoundingClientRect();
      return { x: b.left + b.width / 2, y: b.top + b.height / 2 };
    });
    log('tap', s.name, ll);
    await page.mouse.click(r.x, r.y);
    await page.waitForSelector('.pf-pop .pf-3d:not(.pf-retry)', { timeout: 30000, state: 'attached' });
    await page.waitForTimeout(1500);
  }

  async function open3d(page, sel) {
    await page.evaluate(() => { window.__lt.length = 0; });
    if (doThrottle) await throttle(page.__cdp, true);
    const t = await page.evaluate(([sel, press]) => new Promise((resolve, reject) => {
      const b = document.querySelector(sel);
      if (!b) return reject(new Error('no button ' + sel));
      const t0 = performance.now();
      const done = () => requestAnimationFrame(() => requestAnimationFrame(() => resolve({
        ms: performance.now() - t0, t0, title: document.querySelector('.stv-title')?.textContent,
      })));
      const tick = () => {
        const st = document.querySelector('.stv-state');
        if (st?.classList.contains('stv-error')) return reject(new Error('error: ' + st.textContent));
        if (document.querySelector('.stv-canvas canvas') && st?.hidden) return done();
        if (performance.now() - t0 > 90000) return reject(new Error('timeout'));
        setTimeout(tick, 5);
      };
      console.log('TAP 3D');
      if (press) {
        b.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, pointerType: 'touch', isPrimary: true }));
        setTimeout(() => b.click(), 100);
      } else {
        b.click();
      }
      tick();
    }), [sel, has('--press')]);
    if (doThrottle) await throttle(page.__cdp, false);
    const lt = await page.evaluate((t0) => window.__lt.filter(([s]) => s >= t0 - 1), t.t0);
    return {
      title: t.title, ms: Math.round(t.ms),
      longest: Math.round(Math.max(0, ...lt.map((x) => x[1]))),
      longSum: Math.round(lt.reduce((s, x) => s + x[1], 0)),
    };
  }

  const close3d = (page) => page.evaluate(() => new Promise((r) => {
    history.back();
    setTimeout(r, 400);
  }));

  async function profiled(cdp, fn) {
    if (!prof) return fn();
    await cdp.send('Profiler.enable');
    await cdp.send('Profiler.setSamplingInterval', { interval: 200 });
    await cdp.send('Profiler.start');
    const r = await fn();
    printProfile('station3d', (await cdp.send('Profiler.stop')).profile, { outFile: '/tmp/station3d.cpuprofile' });
    return r;
  }

  const all = [];
  const btn = '.pf-pop .pf-3d:not(.pf-retry)';
  if (has('--reopen')) {
    const [A, B] = only ? only.map((n) => STATIONS.find((s) => s.name === n)) : [STATIONS[0], STATIONS[1]];
    if (!A || !B) {
      console.error('--reopen needs two stations: --only <a>,<b> of ' + ALL.map((s) => s.name).join(', '));
      process.exit(2);
    }
    for (let i = 0; i < runs; i++) {
      const { ctx, page, cdp, errors } = await page0();
      try {
        await tapPlatform(page, A);
        const a = await open3d(page, btn);
        await close3d(page);
        await tapPlatform(page, A);
        const aAgain = await profiled(cdp, () => open3d(page, btn));
        await close3d(page);
        await tapPlatform(page, B);
        const b = await profiled(cdp, () => open3d(page, btn));
        await close3d(page);
        const r = {
          run: i, station: `${A.name}>${B.name}`, a: a.ms, aAgain: aAgain.ms, aAgainLongest: aAgain.longest,
          b: b.ms, bLongest: b.longest, canvases: await page.evaluate(() => document.querySelectorAll('canvas').length),
        };
        all.push(r);
        console.log(JSON.stringify(r));
      } catch (e) {
        console.log('reopen FAILED', e.message.split('\n')[0]);
      }
      if (errors.length) console.log('page errors:', errors);
      await ctx.close();
    }
  } else {
    for (let i = 0; i < runs; i++) {
      if (has('--journey')) {
        for (const delay of [4000, 300]) {
          const { ctx, page, errors } = await page0();
          try {
            await planBernThun(page, '.view3d');
            await page.waitForTimeout(delay);
            const r = { station: delay > 3000 ? 'journey' : 'journey-quick', ...(await open3d(page, '.view3d')), errors };
            all.push(r);
            console.log(JSON.stringify(r));
          } catch (e) {
            console.log('journey FAILED', e.message.split('\n')[0]);
          }
          await ctx.close();
        }
        continue;
      }
      for (const s of STATIONS) {
        const { ctx, page, cdp, errors, bytes } = await page0();
        try {
          await tapPlatform(page, s);
          const b0 = bytes();
          const first = await profiled(cdp, () => open3d(page, btn));
          const kb = Math.round((bytes() - b0) / 1024);
          await close3d(page);
          await tapPlatform(page, s);
          const again = await open3d(page, btn);
          await close3d(page);
          const r = {
            run: i, station: s.name, title: first.title, open: first.ms, longest: first.longest,
            longSum: first.longSum, kb, again: again.ms, againLongest: again.longest,
          };
          all.push(r);
          console.log(JSON.stringify(r));
        } catch (e) {
          console.log(s.name, 'FAILED', e.message.split('\n')[0]);
        }
        if (errors.length) console.log('page errors:', errors);
        await ctx.close();
      }
    }
  }
  const keys = ['open', 'longest', 'longSum', 'kb', 'again', 'againLongest', 'ms', 'a', 'aAgain', 'aAgainLongest', 'b', 'bLongest'];
  for (const s of [...new Set(all.map((r) => r.station))]) console.log('MEDIAN', s, medKeys(all.filter((r) => r.station === s), keys));
  if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
  await browser.close();
  gz.close();
}

async function cmdAr(argv) {
  const { args, has, opt } = cli(argv);
  const url = args[0] || 'http://127.0.0.1:8150/';
  const runs = Number(args[1]) || 3;
  const doThrottle = has('--throttle');
  const cameraMs = Number(opt('--camera-ms', 0));
  const verbose = has('-v');
  const log = verbose ? (...a) => console.error(new Date().toISOString().slice(14, 23), ...a) : () => {};
  const cam = path.join(os.tmpdir(), 'ar-bench-cam.mjpeg');
  if (!fs.existsSync(cam)) {
    execFileSync('ffmpeg', [
      '-loglevel', 'error', '-y', '-loop', '1', '-i', path.join(ROOT, 'tools/fixtures/ppocr-display-near.png'),
      '-vf', 'pad=1280:720:100:225:0x303030,format=yuv420p', '-t', '4', '-r', '15', cam,
    ]);
  }
  const all = [];
  for (let i = 0; i < runs; i++) {
    try {
      const browser = await launchChrome({
        extraArgs: [
          '--use-fake-ui-for-media-stream',
          '--use-fake-device-for-media-stream',
          '--use-file-for-fake-video-capture=' + cam,
        ],
      });
      const killer = setTimeout(() => browser.close(), 240000);
      const { page, cdp, errors } = await openPage(browser, {
        permissions: ['camera'], ext: { ar: true }, network: false,
        init: [([delay]) => {
          const t = (window.__ar = { tap: 0, words: 0, runs: {} });
          addEventListener('scan:words', () => { if (!t.words) t.words = performance.now(); });
          let ortV;
          Object.defineProperty(window, 'ort', {
            configurable: true, get: () => ortV,
            set: (v) => {
              ortV = v;
              const S = v?.InferenceSession;
              if (!S || S.__wrapped) return;
              S.__wrapped = true;
              const create = S.create;
              S.create = async function (...a) {
                const c0 = performance.now();
                const s = await create.apply(this, a);
                const run = s.run.bind(s);
                const name = s.inputNames.join(',');
                (t.made = t.made || []).push([name, Math.round(c0 - t.tap), Math.round(performance.now() - t.tap)]);
                s.run = async (...b) => {
                  const r = await run(...b);
                  if (!t.runs[name]) t.runs[name] = performance.now();
                  return r;
                };
                return s;
              };
            },
          });
          const mark = (k, ok) => { if (t.tap && !t[k] && ok()) t[k] = performance.now(); };
          const look = () => {
            const v = document.querySelector('.sv video');
            const info = document.querySelector('.ar-info');
            mark('screen', () => document.querySelector('.sv'));
            mark('video', () => v && v.readyState >= 2 && v.currentTime > 0);
            mark('layer', () => document.querySelector('.ar-layer'));
            mark('info', () => info?.textContent.trim() && info.offsetParent);
            mark('box', () => document.querySelector('.ar-boxes > *'));
            requestAnimationFrame(look);
          };
          requestAnimationFrame(look);
          if (delay && navigator.mediaDevices) {
            const gum = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
            navigator.mediaDevices.getUserMedia = (c) => new Promise((r) => setTimeout(r, delay)).then(() => gum(c));
          }
        }, [cameraMs]],
      });
      page.on('console', (m) => {
        if (/^AR|ort\.|wasm/.test(m.text()) && !/CleanUnused/.test(m.text()) && m.type() !== 'log') {
          log('console', m.type(), m.text().slice(0, 300));
        }
      });
      log('page');
      await page.goto(url, { waitUntil: 'load', timeout: 120000 });
      await waitMap(page);
      await planBernThun(page, '.ar-trip');
      log('AR button');
      if (doThrottle) await throttle(cdp, true);
      await page.evaluate(() => {
        window.__ar.tap = performance.now();
        document.querySelector('.ar-trip').click();
      });
      log('tapped');
      await page.waitForFunction(
        () => window.__ar.words && Object.keys(window.__ar.runs).length >= 2, null, { timeout: 120000, polling: 50 },
      ).catch(() => log('not all readers within 2 min'));
      const r = await page.evaluate(() => {
        const t = window.__ar;
        const ms = (x) => (x ? Math.round(x - t.tap) : null);
        return {
          screen: ms(t.screen), video: ms(t.video), layer: ms(t.layer), info: ms(t.info),
          box: ms(t.box), words: ms(t.words),
          ...Object.fromEntries(Object.entries(t.runs).map(([k, v]) => [k, ms(v)])),
        };
      });
      log('sessions made (input, from, to):', JSON.stringify(await page.evaluate(() => window.__ar.made)));
      if (verbose) {
        const entries = await page.evaluate(() =>
          performance.getEntriesByType('resource')
            .filter((e) => e.startTime >= window.__ar.tap)
            .map((e) => [
              e.name.replace(/^https?:\/\/[^/]+\//, '').slice(0, 80),
              Math.round(e.startTime - window.__ar.tap),
              Math.round(e.responseEnd - window.__ar.tap),
            ]),
        );
        for (const [n, a, b] of entries) log('  ', a, '→', b, n);
      }
      clearTimeout(killer);
      await browser.close();
      const row = { ...r, errors };
      all.push(row);
      console.log(JSON.stringify(row));
    } catch (e) {
      console.log('FAILED', e.message.split('\n')[0]);
    }
  }
  const keys = [...new Set(all.flatMap((r) => Object.keys(r)))].filter((k) => k !== 'errors');
  console.log('MEDIAN', Object.fromEntries(keys.map((k) => [k, med(all.map((r) => r[k]))])));
}

async function cmdMapLoad(argv) {
  const { args, has, opt, opt2 } = cli(argv);
  const url = args[0];
  const runs = Number(args[1]) || 3;
  const at = has('--at') ? opt('--at').split(',').map(Number) : null;
  const gps = has('--gps') ? opt('--gps').split(',').map(Number) : null;
  const browser = await launchChrome({ replay: opt2('--replay') });
  async function load(ctx, label) {
    const page = await ctx.newPage();
    const cdp = await ctx.newCDPSession(page);
    await cdp.send('Network.enable');
    if (!has('--fast')) await throttle(cdp, true);
    const reqs = [];
    const errors = [];
    const t0 = Date.now();
    const onReq = (r) => reqs.push({ r, t: Date.now() - t0 });
    ctx.on('request', onReq);
    page.on('pageerror', (e) => errors.push(String(e)));
    await page.goto(url, { waitUntil: 'commit', timeout: 120000 });
    const times = await page.evaluate(() => new Promise((done) => {
      let style = 0;
      const tick = () => {
        const m = window.map;
        const styled = m && typeof m.isStyleLoaded === 'function' && m.isStyleLoaded() && m.getStyle().layers.length > 5;
        if (styled && !style) style = performance.now();
        if (styled && m.areTilesLoaded() && m.loaded()) return done({ style: Math.round(style), drawn: Math.round(performance.now()) });
        setTimeout(tick, 10);
      };
      tick();
      setTimeout(() => done({ style: -1, drawn: -1 }), 60000);
    }));
    ctx.off('request', onReq);
    const counted = new Set();
    const lines = [];
    let bytes = 0;
    let n = 0;
    for (const { r, t } of reqs) {
      const res = await r.response().catch(() => null);
      const sz = await r.sizes().catch(() => null);
      const zeroCached = sz?.responseBodySize === 0 && res?.status() === 200 && sz.responseHeadersSize === 0;
      const fromCache = res ? (res.fromServiceWorker() || zeroCached) : false;
      const b = sz ? sz.responseBodySize + sz.responseHeadersSize : 0;
      if (!fromCache && res && !counted.has(r.url())) {
        counted.add(r.url());
        bytes += b;
        n++;
      }
      const tm = r.timing();
      const status = (res?.fromServiceWorker() ? 'SW ' : '') + (res ? res.status() : 'ERR');
      const shortUrl = r.url().replace(/^https?:\/\/(127\.0\.0\.1:\d+)?/, '').slice(0, 100);
      lines.push([t, Math.round(t + (tm.responseEnd > 0 ? tm.responseEnd : 0)), Math.round(b / 1024), status, shortUrl]);
    }
    if (has('-t')) {
      for (const l of lines.sort((a, b) => a[0] - b[0])) {
        console.log(String(l[0]).padStart(6), String(l[1]).padStart(6), String(l[2]).padStart(5) + 'k', String(l[3]).padEnd(7), l[4]);
      }
    }
    await page.close();
    return { label, ...times, kB: Math.round(bytes / 1024), reqs: n, errors };
  }
  const all = [];
  for (let i = 0; i < runs; i++) {
    const geoOpts = gps ? { geo: { longitude: gps[0], latitude: gps[1], accuracy: 20 }, permissions: ['geolocation'] } : {};
    const ctx = await openPhone(browser, { sw: has('--sw') ? 'allow' : 'block', at, ...geoOpts });
    const cold = await load(ctx, 'cold');
    all.push(cold);
    console.log(JSON.stringify(cold));
    if (has('--repeat')) {
      await wait(4000);
      const again = await load(ctx, 'repeat');
      all.push(again);
      console.log(JSON.stringify(again));
    }
    await ctx.close();
  }
  for (const lab of ['cold', 'repeat']) {
    const rows = all.filter((r) => r.label === lab);
    if (rows.length) console.log('MEDIAN', lab, JSON.stringify(medKeys(rows, ['style', 'drawn', 'kB', 'reqs'])));
  }
  await browser.close();
}

async function cmdPlatforms(argv) {
  const { args, has } = cli(argv);
  const url = args[0] || 'http://127.0.0.1:8130/';
  const runs = Number(args[1]) || 3;
  const replay = makeRouteReplay(REPLAY_CACHE);
  const browser = await launchChrome({ fallbackExe: true });
  const results = [];
  for (let i = 0; i < runs; i++) {
    const { ctx, page, cdp, errors } = await openPage(browser, {
      route: replay, routeOrigin: new URL(url).origin, doThrottle: has('--throttle'),
      init: [() => {
        window.__long = [];
        new PerformanceObserver((l) => {
          for (const e of l.getEntries()) window.__long.push([e.startTime, e.duration]);
        }).observe({ type: 'longtask', buffered: true });
      }],
    });
    const bytes = new Map();
    trackNet(cdp, (u, b) => { if (/platforms/.test(u)) bytes.set(u.replace(/^.*\//, ''), b); });
    await page.goto(url, { waitUntil: 'load', timeout: 120000 });
    await page.waitForFunction(() => performance.getEntriesByName('platforms-ready').length, null, { timeout: 120000, polling: 20 });
    const r = await page.evaluate(() => {
      const t = (n) => performance.getEntriesByName(n)[0]?.startTime;
      const start = t('platforms-start');
      const ready = t('platforms-ready');
      const data = t('platforms-data');
      const long = window.__long
        .filter(([s, d]) => s + d > start && s < ready)
        .reduce((a, [s, d]) => a + Math.min(d, ready - s) - Math.max(0, start - s), 0);
      return {
        start: Math.round(start), ready: Math.round(ready), loadMs: Math.round(ready - start),
        indexMs: data == null ? null : Math.round(ready - data), longMs: Math.round(long),
      };
    });
    await page.waitForTimeout(500);
    const dots = await page.evaluate(() => new Promise((resolve) => {
      const t0 = performance.now();
      window.__long.length = 0;
      window.map.jumpTo({ center: [7.4391, 46.9489], zoom: 17.5 });
      const check = () => {
        const n = window.map.getLayer('platform-dot') ? window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length : 0;
        if (n) {
          const dotsLong = window.__long.filter(([s]) => s >= t0).reduce((a, [, d]) => a + d, 0);
          resolve({ dotsMs: Math.round(performance.now() - t0), dotsLongMs: Math.round(dotsLong), dots: n });
        } else {
          requestAnimationFrame(check);
        }
      };
      check();
    }));
    const res = { ...r, ...dots, kB: Object.fromEntries([...bytes].map(([k, v]) => [k, Math.round(v / 1024)])), errors };
    results.push(res);
    console.log(JSON.stringify(res));
    await ctx.close();
  }
  console.log('MEDIAN', medKeys(results, ['loadMs', 'indexMs', 'longMs', 'dotsMs', 'dotsLongMs']));
  await browser.close();
}

async function cmdPlaces(argv) {
  const { args, has, opt } = cli(argv);
  const url = args[0] || 'http://127.0.0.1:8130/';
  const runs = Number(args[1]) || 2;
  const waitMs = Number(opt('--wait', 0));
  const typeMs = Number(opt('--type', 0));
  const QUERIES = [['Apotheke', 'Pharmacy'], ['Sternen Taufeld', 'Sternen Taufeld']];
  const replay = makeRouteReplay(REPLAY_CACHE, {
    abortRe: /photon|kante|googleapis|api3\.geo\.admin|SearchServer/, nonGet: 'abort',
  });
  const browser = await launchChrome({ fallbackExe: true });
  const results = [];
  for (let i = 0; i < runs * QUERIES.length; i++) {
    const [query, expect] = QUERIES[i % QUERIES.length];
    const { ctx, page, cdp, errors } = await openPage(browser, {
      route: replay, routeOrigin: new URL(url).origin, doThrottle: has('--throttle'),
    });
    const tiles = [];
    let t0 = 0;
    trackNet(cdp, (u, b) => { if (u.includes('/map-places/')) tiles.push([Date.now() - t0, b]); });
    t0 = Date.now();
    await page.goto(url, { waitUntil: 'load', timeout: 120000 });
    await waitMap(page, { tiles: true });
    const tIdle = Date.now() - t0;
    await page.waitForTimeout(waitMs);
    const tSearch = Date.now();
    await page.click('#q');
    if (typeMs) await page.type('#q', query, { delay: typeMs });
    else await page.fill('#q', query);
    let searchMs = -1;
    try {
      await page.waitForFunction(
        (x) =>
          [...document.querySelectorAll('#results li, .results li, [role="option"]')].some((li) => li.textContent.includes(x))
          || document.body.innerText.split('\n').some((l) => l.includes(x) && l.includes('·')),
        expect, { timeout: 30000, polling: 20 },
      );
      searchMs = Date.now() - tSearch;
    } catch {
      errors.push('not found: ' + query);
    }
    const kB = (until) => Math.round(tiles.filter(([t]) => t <= until).reduce((s, [, b]) => s + b, 0) / 1024);
    const res = {
      query, tIdle, searchMs, placesKbAtIdle: kB(tIdle),
      placesKbBeforeSearch: kB(tSearch - t0), placesKbTotal: kB(Infinity), errors,
    };
    results.push(res);
    console.log(JSON.stringify(res));
    await ctx.close();
  }
  for (const [q] of QUERIES) {
    console.log('MEDIAN', q, medKeys(results.filter((r) => r.query === q), ['searchMs', 'placesKbBeforeSearch', 'placesKbTotal']));
  }
  await browser.close();
}

async function cmdTilt(argv) {
  const { args, has, opt, opt2 } = cli(argv);
  const url = args[0];
  const runs = Number(args[1]) || 3;
  const at = has('--at') ? opt('--at').split(',').map(Number) : null;
  const waitMs = Number(opt('--wait', 10000));
  const net = has('--slow') ? { latency: 150, down: 1.6e6, type: '3g' } : { latency: 60, down: 9e6, type: '4g' };
  const browser = await launchChrome({ replay: opt2('--replay') });
  const all = [];
  for (let i = 0; i < runs; i++) {
    const { ctx, page, errors } = await openPage(browser, {
      sw: 'allow', at, connection: { effectiveType: net.type, saveData: has('--save-data') },
      doThrottle: !has('--fast'), net: { latency: net.latency, down: net.down },
    });
    let phase = 'load';
    const seen = new Set();
    const bytes = { load: 0, flat: 0, tilt: 0 };
    const tiles = { flat: 0, tilt: 0 };
    ctx.on('requestfinished', async (r) => {
      const p = phase;
      const res = await r.response().catch(() => null);
      const sz = await r.sizes().catch(() => null);
      const zero = sz && sz.responseBodySize === 0 && sz.responseHeadersSize === 0;
      if (!res || !sz || res.fromServiceWorker() || seen.has(r.url()) || zero) return;
      seen.add(r.url());
      bytes[p] += sz.responseBodySize + sz.responseHeadersSize;
      if (p !== 'load' && /\.(pbf|webp)$/.test(r.url())) {
        tiles[p]++;
        if (has('-t')) console.log(p, Math.round(sz.responseBodySize / 1024) + 'k', r.url().replace(/^https:\/\//, ''));
      }
    });
    await page.goto(url, { waitUntil: 'commit' });
    await waitMap(page, { style: true, layers: true, tiles: true, timeout: 60000 });
    phase = 'flat';
    await page.waitForTimeout(waitMs);
    phase = 'tilt';
    const tiltMs = await page.evaluate(() => new Promise((done) => {
      const t0 = performance.now();
      map.easeTo({ pitch: 45, duration: 250 });
      const tick = () => (!map.isMoving() && map.getTerrain() && map.areTilesLoaded() && map.loaded()
        ? done(Math.round(performance.now() - t0))
        : setTimeout(tick, 10));
      setTimeout(tick, 260);
      setTimeout(() => done(-1), 60000);
    }));
    await page.waitForTimeout(300);
    await ctx.close();
    const r = {
      tiltMs, flatKB: Math.round(bytes.flat / 1024), flatTiles: tiles.flat,
      tiltKB: Math.round(bytes.tilt / 1024), tiltTiles: tiles.tilt, errors,
    };
    all.push(r);
    console.log(JSON.stringify(r));
  }
  console.log('MEDIAN', JSON.stringify(medKeys(all, ['tiltMs', 'flatKB', 'flatTiles', 'tiltKB', 'tiltTiles'])));
  await browser.close();
}

function cmdReplayServer(argv) {
  const [dir, port, key, cert] = argv;
  const gz = new Map();
  const opts = { key: fs.readFileSync(key), cert: fs.readFileSync(cert), allowHTTP1: true };
  http2.createSecureServer(opts, async (req, res) => {
    const url = `https://${req.headers[':authority'] || req.headers.host}${req.url}`;
    const cors = {
      'access-control-allow-origin': req.headers.origin || '*',
      'access-control-allow-headers': '*',
      'access-control-allow-methods': '*',
    };
    if (req.method === 'OPTIONS') {
      res.writeHead(204, cors);
      return res.end();
    }
    const file = `${dir}/${sha1(url)}`;
    try {
      if (!fs.existsSync(file + '.json')) {
        if (req.method !== 'GET') {
          res.writeHead(404, cors);
          return res.end();
        }
        const r = await fetch(url, { signal: AbortSignal.timeout(60000) });
        const headers = Object.fromEntries(r.headers);
        for (const h of ['content-encoding', 'content-length', 'transfer-encoding', 'connection']) delete headers[h];
        fs.writeFileSync(file + '.bin', Buffer.from(await r.arrayBuffer()));
        fs.writeFileSync(file + '.json', JSON.stringify({ url, status: r.status, headers }));
      }
      const m = JSON.parse(fs.readFileSync(file + '.json', 'utf8'));
      const headers = { ...m.headers, ...cors, date: new Date().toUTCString() };
      for (const h of Object.keys(headers)) {
        if (h.startsWith(':') || /^(set-cookie|age|keep-alive|connection)$/.test(h)) delete headers[h];
      }
      let body = fs.readFileSync(file + '.bin');
      const isBin = /^(image\/|binary\/)/.test(String(headers['content-type'] || ''));
      if (!isBin && /gzip/.test(req.headers['accept-encoding'] || '') && body.length > 256) {
        if (!gz.has(file)) gz.set(file, zlib.gzipSync(body, { level: 6 }));
        body = gz.get(file);
        headers['content-encoding'] = 'gzip';
      }
      headers['content-length'] = body.length;
      res.writeHead(m.status, headers);
      res.end(req.method === 'HEAD' ? undefined : body);
    } catch (e) {
      res.writeHead(504, cors);
      res.end(String(e));
    }
  }).listen(Number(port), '127.0.0.1');
}

const CMDS = {
  station3d: cmdStation3d, ar: cmdAr, 'map-load': cmdMapLoad,
  platforms: cmdPlatforms, places: cmdPlaces, tilt: cmdTilt, 'replay-server': cmdReplayServer,
};
const [cmd, ...rest] = process.argv.slice(2);
if (!CMDS[cmd]) {
  console.error(`usage: node tools/perf/benches.mjs <${Object.keys(CMDS).join('|')}> [args...]`);
  process.exit(2);
}
await CMDS[cmd](rest);
