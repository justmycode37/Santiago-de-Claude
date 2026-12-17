// Unified browser perf benchmarks and HTTPS/2 replay server.
//   node tools/perf/benches.mjs <station3d|ar|map-load|platforms|places|tilt|buildings|replay-server> [args...]
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import http2 from 'node:http2';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import {
  cacheRead, cacheWrite, cli, distM, errLine, jump, kb, launchChrome, logIf, makeRouteReplay, med,
  openPage, openPhone, pct, planBernThun, printMedians, r1, reqInfo, runBrowser, runCmd, sha1,
  startGzReplay, stripHeaders, throttle, timeWait, trackNet, wait, waitMap, withProfile,
} from './pw.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const REPLAY_CACHE = process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay/`;
const emit = (all, r) => {
  all.push(r);
  console.log(JSON.stringify(r));
};

async function cmdStation3d(argv) {
  const { args, has, opt } = cli(argv), [url = 'http://127.0.0.1:8150/', runsArg] = args, runs = Number(runsArg) || 3;
  const doThrottle = has('--throttle'), prof = has('--prof'), only = opt('--only')?.split(',') ?? null;
  const jsonOut = opt('--json'), log = logIf(has('-v')), btn = '.pf-pop .pf-3d:not(.pf-retry)';
  const ALL = [
    { name: 'bern', uic: '8507000', ll: [7.4393, 46.9490] }, { name: 'zurich', uic: '8503000', ll: [8.5398, 47.3780] },
    { name: 'wankdorf', uic: '8516161', ll: [7.4660, 46.9680] }, { name: 'rail-small', uic: '8507003', ll: [7.5055, 46.9342] },
  ];
  const STATIONS = ALL.filter((s) => !only || only.includes(s.name)), gz = await startGzReplay(REPLAY_CACHE), all = [];
  await runBrowser({}, async (browser) => {
    async function withPage(label, fn) {
      const { ctx, page, cdp, errors } = await openPage(browser, { ext: { 'station-3d': true }, longTasks: true });
      page.on('console', (m) => {
        if (m.text() === 'TAP 3D') log('--- tap 3D');
        else if (m.text().startsWith('perf:')) log(m.text());
      });
      await gz.attach(cdp, { blockKante: !has('--journey') });
      let bytes = 0;
      trackNet(cdp, (u, b, ms) => {
        bytes += b;
        log('  req', kb(b) + 'k', Math.round(ms) + 'ms', u.replace(/^https?:\/\/[^/]+\//, '').slice(0, 90));
      });
      try {
        await page.goto(url, { waitUntil: 'load', timeout: 120000 });
        await waitMap(page, { style: true });
        log('map ready');
        emit(all, await fn({ page, cdp, errors, bytes: () => bytes }));
      } catch (e) {
        console.log(label, 'FAILED', errLine(e));
      }
      if (errors.length && label !== 'journey') console.log('page errors:', errors);
      await ctx.close();
    }
    async function tapPlatform(page, s) {
      await jump(page, { center: s.ll, zoom: 17.2 });
      const ll = await page.waitForFunction((uic) => {
        const m = window.map;
        if (!m.getLayer('platform-dot') || !m.areTilesLoaded()) return null;
        return m.queryRenderedFeatures({ layers: ['platform-dot'] }).filter((x) => x.properties.id === uic && x.properties.ref)
          .sort((a, b) => String(a.properties.ref).localeCompare(String(b.properties.ref)))[0]?.geometry.coordinates ?? null;
      }, s.uic, { timeout: 60000, polling: 200 }).then((h) => h.jsonValue());
      const r = await page.evaluate((pt) => {
        window.map.jumpTo({ center: pt, zoom: 18 });
        const b = window.map.getCanvas().getBoundingClientRect();
        return { x: b.left + b.width / 2, y: b.top + b.height / 2 };
      }, ll);
      await page.waitForTimeout(300);
      log('tap', s.name, ll);
      await page.mouse.click(r.x, r.y);
      await page.waitForSelector(btn, { timeout: 30000, state: 'attached' });
      await page.waitForTimeout(1500);
    }
    async function open3d(page, sel) {
      if (doThrottle) await throttle(page.__cdp, true);
      const t = await page.evaluate(([sel, press]) => new Promise((resolve, reject) => {
        window.__lt.length = 0;
        const b = document.querySelector(sel), t0 = performance.now();
        if (!b) return reject(new Error('no button ' + sel));
        const tick = () => {
          const st = document.querySelector('.stv-state');
          if (st?.classList.contains('stv-error')) return reject(new Error('error: ' + st.textContent));
          if (document.querySelector('.stv-canvas canvas') && st?.hidden) {
            return requestAnimationFrame(() => requestAnimationFrame(() => {
              const lt = window.__lt.filter(([s]) => s >= t0 - 1).map((x) => x[1]);
              resolve({
                title: document.querySelector('.stv-title')?.textContent, ms: Math.round(performance.now() - t0),
                longest: Math.round(Math.max(0, ...lt)), longSum: Math.round(lt.reduce((a, x) => a + x, 0)),
              });
            }));
          }
          if (performance.now() - t0 > 90000) return reject(new Error('timeout'));
          setTimeout(tick, 5);
        };
        console.log('TAP 3D');
        if (press) {
          b.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, pointerType: 'touch', isPrimary: true }));
          setTimeout(() => b.click(), 100);
        } else b.click();
        tick();
      }), [sel, has('--press')]);
      if (doThrottle) await throttle(page.__cdp, false);
      return t;
    }
    async function visit(page, s, cdp, doProf = false, bytes = null) {
      await tapPlatform(page, s);
      const b0 = bytes ? bytes() : 0;
      const res = await withProfile(cdp, doProf && prof, 'station3d', { outFile: '/tmp/station3d.cpuprofile' }, () => open3d(page, btn));
      const kbytes = bytes ? kb(bytes() - b0) : 0;
      await page.evaluate(() => history.back());
      await page.waitForTimeout(400);
      return { ...res, kb: kbytes };
    }
    if (has('--reopen')) {
      const [A, B] = only ? only.map((n) => STATIONS.find((s) => s.name === n)) : [STATIONS[0], STATIONS[1]];
      if (!A || !B) {
        console.error('--reopen needs two stations: --only <a>,<b> of ' + ALL.map((s) => s.name).join(', '));
        process.exit(2);
      }
      for (let i = 0; i < runs; i++) {
        await withPage('reopen', async ({ page, cdp }) => {
          const a = await visit(page, A, cdp), aAgain = await visit(page, A, cdp, true), b = await visit(page, B, cdp, true);
          return {
            run: i, station: `${A.name}>${B.name}`, a: a.ms, aAgain: aAgain.ms, aAgainLongest: aAgain.longest,
            b: b.ms, bLongest: b.longest, canvases: await page.evaluate(() => document.querySelectorAll('canvas').length),
          };
        });
      }
    } else for (let i = 0; i < runs; i++) {
      if (has('--journey')) {
        for (const delay of [4000, 300]) {
          await withPage('journey', async ({ page, errors }) => {
            await planBernThun(page, '.view3d');
            await page.waitForTimeout(delay);
            return { station: delay > 3000 ? 'journey' : 'journey-quick', ...(await open3d(page, '.view3d')), errors };
          });
        }
        continue;
      }
      for (const s of STATIONS) {
        await withPage(s.name, async ({ page, cdp, bytes }) => {
          const first = await visit(page, s, cdp, true, bytes), again = await visit(page, s, cdp);
          return {
            run: i, station: s.name, title: first.title, open: first.ms, longest: first.longest,
            longSum: first.longSum, kb: first.kb, again: again.ms, againLongest: again.longest,
          };
        });
      }
    }
  });
  printMedians(all, ['open', 'longest', 'longSum', 'kb', 'again', 'againLongest', 'ms', 'a', 'aAgain', 'aAgainLongest', 'b', 'bLongest'], { by: 'station' });
  if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
  gz.close();
}

async function cmdAr(argv) {
  const { args, has, opt } = cli(argv), [url = 'http://127.0.0.1:8150/', runsArg] = args, runs = Number(runsArg) || 3;
  const doThrottle = has('--throttle'), cameraMs = Number(opt('--camera-ms', 0)), verbose = has('-v'), log = logIf(verbose);
  const cam = path.join(os.tmpdir(), 'ar-bench-cam.mjpeg');
  if (!fs.existsSync(cam)) {
    execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-loop', '1', '-i', path.join(ROOT, 'tools/fixtures/ppocr-display-near.png'),
      '-vf', 'pad=1280:720:100:225:0x303030,format=yuv420p', '-t', '4', '-r', '15', cam]);
  }
  const all = [];
  for (let i = 0; i < runs; i++) {
    try {
      const browser = await launchChrome({
        extraArgs: ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream', `--use-file-for-fake-video-capture=${cam}`],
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
            set(v) {
              ortV = v;
              const S = v?.InferenceSession;
              if (!S || S.__wrapped) return;
              S.__wrapped = true;
              const create = S.create;
              S.create = async function (...a) {
                const c0 = performance.now(), s = await create.apply(this, a), run = s.run.bind(s), name = s.inputNames.join(',');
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
          const look = () => {
            const v = document.querySelector('.sv video'), info = document.querySelector('.ar-info');
            for (const [k, ok] of [
              ['screen', document.querySelector('.sv')], ['video', v && v.readyState >= 2 && v.currentTime > 0],
              ['layer', document.querySelector('.ar-layer')], ['info', info?.textContent.trim() && info.offsetParent],
              ['box', document.querySelector('.ar-boxes > *')],
            ]) if (t.tap && !t[k] && ok) t[k] = performance.now();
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
        if (/^AR|ort\.|wasm/.test(m.text()) && !/CleanUnused/.test(m.text()) && m.type() !== 'log') log('console', m.type(), m.text().slice(0, 300));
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
      await page.waitForFunction(() => window.__ar.words && Object.keys(window.__ar.runs).length >= 2, null, { timeout: 120000, polling: 50 })
        .catch(() => log('not all readers within 2 min'));
      const { row, made, entries } = await page.evaluate((v) => {
        const t = window.__ar, ms = (x) => (x ? Math.round(x - t.tap) : null);
        return {
          row: {
            ...Object.fromEntries(['screen', 'video', 'layer', 'info', 'box', 'words'].map((k) => [k, ms(t[k])])),
            ...Object.fromEntries(Object.entries(t.runs).map(([k, val]) => [k, ms(val)])),
          },
          made: t.made,
          entries: v ? performance.getEntriesByType('resource').filter((e) => e.startTime >= t.tap).map((e) => [
            e.name.replace(/^https?:\/\/[^/]+\//, '').slice(0, 80), Math.round(e.startTime - t.tap), Math.round(e.responseEnd - t.tap),
          ]) : [],
        };
      }, verbose);
      log('sessions made (input, from, to):', JSON.stringify(made));
      for (const [n, a, b] of entries) log('  ', a, '→', b, n);
      clearTimeout(killer);
      await browser.close();
      emit(all, { ...row, errors });
    } catch (e) {
      console.log('FAILED', errLine(e));
    }
  }
  const keys = [...new Set(all.flatMap((r) => Object.keys(r)))].filter((k) => k !== 'errors');
  console.log('MEDIAN', Object.fromEntries(keys.map((k) => [k, med(all.map((r) => r[k]))])));
}

async function cmdMapLoad(argv) {
  const { args, has, opt, opt2 } = cli(argv), [url, runsArg] = args, runs = Number(runsArg) || 3;
  const at = has('--at') ? opt('--at').split(',').map(Number) : null, gps = has('--gps') ? opt('--gps').split(',').map(Number) : null;
  const all = [];
  await runBrowser({ replay: opt2('--replay') }, async (browser) => {
    async function load(ctx, label) {
      const page = await ctx.newPage(), cdp = await ctx.newCDPSession(page), reqs = [], errors = [], t0 = Date.now();
      await cdp.send('Network.enable');
      if (!has('--fast')) await throttle(cdp, true);
      const onReq = (r) => reqs.push({ r, t: Date.now() - t0 });
      ctx.on('request', onReq);
      page.on('pageerror', (e) => errors.push(String(e)));
      await page.goto(url, { waitUntil: 'commit', timeout: 120000 });
      const times = await page.evaluate(() => new Promise((done) => {
        let style = 0;
        const tick = () => {
          const m = window.map, styled = m && typeof m.isStyleLoaded === 'function' && m.isStyleLoaded() && m.getStyle().layers.length > 5;
          if (styled && !style) style = performance.now();
          if (styled && m.areTilesLoaded() && m.loaded()) return done({ style: Math.round(style), drawn: Math.round(performance.now()) });
          setTimeout(tick, 10);
        };
        tick();
        setTimeout(() => done({ style: -1, drawn: -1 }), 60000);
      }));
      ctx.off('request', onReq);
      const counted = new Set(), lines = [];
      let bytes = 0, n = 0;
      for (const { r, t } of reqs) {
        const { res, bytes: b, zero, sw } = await reqInfo(r);
        if (res && !(sw || (zero && res.status() === 200)) && !counted.has(r.url())) {
          counted.add(r.url());
          bytes += b;
          n++;
        }
        const tm = r.timing(), status = (sw ? 'SW ' : '') + (res ? res.status() : 'ERR');
        lines.push([t, Math.round(t + (tm.responseEnd > 0 ? tm.responseEnd : 0)), kb(b), status,
          r.url().replace(/^https?:\/\/(127\.0\.0\.1:\d+)?/, '').slice(0, 100)]);
      }
      if (has('-t')) for (const l of lines.sort((a, b) => a[0] - b[0])) {
        console.log(String(l[0]).padStart(6), String(l[1]).padStart(6), String(l[2]).padStart(5) + 'k', String(l[3]).padEnd(7), l[4]);
      }
      await page.close();
      return { label, ...times, kB: kb(bytes), reqs: n, errors };
    }
    for (let i = 0; i < runs; i++) {
      const geoOpts = gps ? { geo: { longitude: gps[0], latitude: gps[1], accuracy: 20 }, permissions: ['geolocation'] } : {};
      const ctx = await openPhone(browser, { sw: has('--sw') ? 'allow' : 'block', at, ...geoOpts });
      for (const [lab, pause] of has('--repeat') ? [['cold', 0], ['repeat', 4000]] : [['cold', 0]]) {
        if (pause) await wait(pause);
        emit(all, await load(ctx, lab));
      }
      await ctx.close();
    }
  });
  printMedians(all, ['style', 'drawn', 'kB', 'reqs'], { by: 'label', json: true });
}

async function cmdPlatforms(argv) {
  const { args, has } = cli(argv), [url = 'http://127.0.0.1:8130/', runsArg] = args, runs = Number(runsArg) || 3;
  const replay = makeRouteReplay(REPLAY_CACHE), results = [];
  await runBrowser({ fallbackExe: true }, async (browser) => {
    for (let i = 0; i < runs; i++) {
      const { ctx, page, cdp, errors } = await openPage(browser, {
        route: replay, routeOrigin: new URL(url).origin, doThrottle: has('--throttle'), longTasks: 'buffered',
      });
      const bytes = new Map();
      trackNet(cdp, (u, b) => { if (/platforms/.test(u)) bytes.set(u.replace(/^.*\//, ''), b); });
      await page.goto(url, { waitUntil: 'load', timeout: 120000 });
      await page.waitForFunction(() => performance.getEntriesByName('platforms-ready').length, null, { timeout: 120000, polling: 20 });
      const r = await page.evaluate(() => {
        const t = (n) => performance.getEntriesByName(n)[0]?.startTime;
        const start = t('platforms-start'), ready = t('platforms-ready'), data = t('platforms-data');
        const long = window.__lt.filter(([s, d]) => s + d > start && s < ready)
          .reduce((a, [s, d]) => a + Math.min(d, ready - s) - Math.max(0, start - s), 0);
        return {
          start: Math.round(start), ready: Math.round(ready), loadMs: Math.round(ready - start),
          indexMs: data == null ? null : Math.round(ready - data), longMs: Math.round(long),
        };
      });
      await page.waitForTimeout(500);
      const t0 = await page.evaluate(() => {
        window.__lt.length = 0;
        window.map.jumpTo({ center: [7.4391, 46.9489], zoom: 17.5 });
        return performance.now();
      });
      const dots = await page.waitForFunction(
        () => (window.map.getLayer('platform-dot') ? window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length : 0) || false,
        null, { polling: 'raf', timeout: 60000 },
      ).then((h) => h.jsonValue());
      const dotStats = await page.evaluate(([t0, dots]) => ({
        dotsMs: Math.round(performance.now() - t0),
        dotsLongMs: Math.round(window.__lt.filter(([s]) => s >= t0).reduce((a, [, d]) => a + d, 0)), dots,
      }), [t0, dots]);
      emit(results, { ...r, ...dotStats, kB: Object.fromEntries([...bytes].map(([k, v]) => [k, kb(v)])), errors });
      await ctx.close();
    }
  });
  printMedians(results, ['loadMs', 'indexMs', 'longMs', 'dotsMs', 'dotsLongMs']);
}

async function cmdPlaces(argv) {
  const { args, has, opt } = cli(argv), [url = 'http://127.0.0.1:8130/', runsArg] = args, runs = Number(runsArg) || 2;
  const waitMs = Number(opt('--wait', 0)), typeMs = Number(opt('--type', 0));
  const QUERIES = [['Apotheke', 'Pharmacy'], ['Sternen Taufeld', 'Sternen Taufeld']], results = [];
  const replay = makeRouteReplay(REPLAY_CACHE, { abortRe: /photon|kante|googleapis|api3\.geo\.admin|SearchServer/, nonGet: 'abort' });
  await runBrowser({ fallbackExe: true }, async (browser) => {
    for (let i = 0; i < runs * QUERIES.length; i++) {
      const [query, expect] = QUERIES[i % QUERIES.length], tiles = [];
      const { ctx, page, cdp, errors } = await openPage(browser, { route: replay, routeOrigin: new URL(url).origin, doThrottle: has('--throttle') });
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
          (x) => [...document.querySelectorAll('#results li, .results li, [role="option"]')].some((li) => li.textContent.includes(x))
            || document.body.innerText.split('\n').some((l) => l.includes(x) && l.includes('·')),
          expect, { timeout: 30000, polling: 20 },
        );
        searchMs = Date.now() - tSearch;
      } catch {
        errors.push('not found: ' + query);
      }
      const sumKb = (until) => kb(tiles.filter(([t]) => t <= until).reduce((s, [, b]) => s + b, 0));
      emit(results, {
        query, tIdle, searchMs, placesKbAtIdle: sumKb(tIdle),
        placesKbBeforeSearch: sumKb(tSearch - t0), placesKbTotal: sumKb(Infinity), errors,
      });
      await ctx.close();
    }
  });
  printMedians(results, ['searchMs', 'placesKbBeforeSearch', 'placesKbTotal'], { by: 'query' });
}

async function cmdTilt(argv) {
  const { args, has, opt, opt2 } = cli(argv), [url, runsArg] = args, runs = Number(runsArg) || 3, waitMs = Number(opt('--wait', 10000));
  const at = has('--at') ? opt('--at').split(',').map(Number) : null, all = [];
  const net = has('--slow') ? { latency: 150, down: 1.6e6, type: '3g' } : { latency: 60, down: 9e6, type: '4g' };
  await runBrowser({ replay: opt2('--replay') }, async (browser) => {
    for (let i = 0; i < runs; i++) {
      const { ctx, page, errors } = await openPage(browser, {
        sw: 'allow', at, connection: { effectiveType: net.type, saveData: has('--save-data') },
        doThrottle: !has('--fast'), net: { latency: net.latency, down: net.down },
      });
      let phase = 'load';
      const seen = new Set(), bytes = { load: 0, flat: 0, tilt: 0 }, tiles = { flat: 0, tilt: 0 };
      ctx.on('requestfinished', async (r) => {
        const p = phase, { res, sz, bytes: b, zero, sw } = await reqInfo(r);
        if (!res || !sz || sw || seen.has(r.url()) || zero) return;
        seen.add(r.url());
        bytes[p] += b;
        if (p !== 'load' && /\.(pbf|webp)$/.test(r.url())) {
          tiles[p]++;
          if (has('-t')) console.log(p, kb(sz.responseBodySize) + 'k', r.url().replace(/^https:\/\//, ''));
        }
      });
      await page.goto(url, { waitUntil: 'commit' });
      await waitMap(page, { style: true, layers: true, tiles: true, timeout: 60000 });
      phase = 'flat';
      await page.waitForTimeout(waitMs);
      phase = 'tilt';
      const tiltMs = await timeWait(page, () => {
        map.easeTo({ pitch: 45, duration: 250 });
        return performance.now();
      }, () => !map.isMoving() && map.getTerrain() && map.areTilesLoaded() && map.loaded(), { delay: 260, polling: 10 });
      await page.waitForTimeout(300);
      await ctx.close();
      emit(all, { tiltMs, flatKB: kb(bytes.flat), flatTiles: tiles.flat, tiltKB: kb(bytes.tilt), tiltTiles: tiles.tilt, errors });
    }
  });
  printMedians(all, ['tiltMs', 'flatKB', 'flatTiles', 'tiltKB', 'tiltTiles'], { json: true });
}

async function cmdBuildings(argv) {
  const { args, has, opt } = cli(argv), url = args[0], out = opt('--out', 'buildings-shots'), zoom = Number(opt('--zoom', 16.5));
  const themes = opt('--theme', 'both') === 'both' ? ['light', 'dark'] : [opt('--theme')];
  const jArg = opt('--journey', '') ?? '', JOURNEY = (/^[^-]/.test(jArg) ? jArg : 'Zürich HB|Lausanne').split('|');
  const PLACES = [
    { name: 'zurich-hb', at: [8.5403, 47.3779], bearing: 20 }, { name: 'stadelhofen', at: [8.5486, 47.3664], bearing: -30 },
    { name: 'oerlikon', at: [8.5446, 47.4115], bearing: 60 }, { name: 'bellevue', at: [8.5452, 47.3672], bearing: 180 },
    { name: 'lausanne-cite', at: [6.6355, 46.5235], bearing: 20 },
  ];
  const RIDE = [[8.5170, 47.3851], [8.5403, 47.3779], [8.5486, 47.3664], [8.5614, 47.3505]];
  fs.mkdirSync(out, { recursive: true });
  await runBrowser({ gpuArgs: ['--enable-gpu', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] }, async (browser) => {
    async function open(at, theme) {
      const { ctx, page, cdp, errors } = await openPage(browser, {
        sw: 'allow', colorScheme: theme, at, connection: { effectiveType: '4g', saveData: has('--save-data') },
      });
      const s = { ctx, page, cdp, errors, counting: false, seen: new Set(), got: { bytes: 0, cells: 0, empty: 0, draco: 0, tilesets: 0, turn: 0, again: 0 } };
      ctx.on('requestfinished', async (r) => {
        const u = r.url();
        if (!s.counting || s.seen.has(u) || !/3d\.geo\.admin\.ch|draco-decoder/.test(u)) return;
        const { res, sz, bytes: b, sw } = await reqInfo(r);
        if (!res || !sz || sw) return;
        s.seen.add(u);
        if (s.counting !== true) return (s.got[s.counting] += b);
        s.got.bytes += b;
        if (/draco-decoder/.test(u)) s.got.draco += b;
        else if (/tileset\.json$/.test(u)) s.got.tilesets += b;
        else if (res.status() === 200) s.got.cells++;
        else s.got.empty++;
      });
      await page.goto(url, { waitUntil: 'commit' });
      await waitMap(page, { style: true, tiles: true, timeout: 90000, polling: 100 });
      return s;
    }
    const jumpFlat = async (page, at, z, bearing) => {
      await page.evaluate(({ at, z, bearing }) => new Promise((done) => {
        map.once('idle', done);
        setTimeout(done, 30000);
        map.jumpTo({ center: at, zoom: z, bearing, pitch: 0 });
      }), { at, z, bearing });
      await page.waitForTimeout(2500);
    };
    const easeSettled = (page, ease, { tiles = false, allowOff = false, tickMs = 50, timeout = 60000 } = {}) => timeWait(
      page,
      ({ ease }) => {
        if (ease.offsetY) ease = { ...ease, offset: [0, map.getContainer().clientHeight * ease.offsetY] };
        map.easeTo(ease);
        return performance.now();
      },
      ({ tiles, allowOff }) => {
        const b = window.buildings3d, off = allowOff && document.querySelector('[data-setting="buildings3d"]')?.checked === false;
        return !map.isMoving() && !!b && (off || b.cells() > 0) && b.settled() && (!tiles || map.areTilesLoaded());
      },
      { arg: { ease, tiles, allowOff }, delay: 450, polling: tickMs, timeout },
    );
    const ownStats = (page) => page.evaluate(() => ({
      render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs,
      frames: buildings3d.frames, maskFrames: buildings3d.maskFrames ?? 0,
    }));
    async function run(place, theme) {
      const s = await open(place.at, theme), { ctx, page, cdp, got, errors } = s;
      if (has('--journey')) {
        await page.evaluate(() => { if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click(); });
        for (const [sel, text, pause] of [['#qFrom', JOURNEY[0], 800], ['#q', JOURNEY[1], 0]]) {
          await page.click(sel);
          await page.fill(sel, '');
          await page.keyboard.type(text, { delay: 60 });
          await page.waitForTimeout(2500);
          await page.locator('#results li[role=option]:not(.on-map)').first().tap();
          if (pause) await page.waitForTimeout(pause);
        }
        await page.waitForFunction(() => /\d/.test(document.getElementById('jDep')?.textContent || ''), null, { polling: 100, timeout: 45000 });
        await page.waitForTimeout(1500);
        await page.locator('ol.journeys li').first().tap();
        await page.waitForTimeout(2500);
      }
      await jumpFlat(page, place.at, zoom, place.bearing);
      if (has('--off')) await page.evaluate(() => {
        const b = document.querySelector('[data-setting="buildings3d"]');
        if (b.checked) b.click();
      });
      if (!has('--fast')) await throttle(cdp, true);
      s.counting = true;
      const tiltMs = await easeSettled(page, { pitch: 60, duration: 400 }, { tiles: true, allowOff: true, tickMs: 25, timeout: 90000 });
      await page.waitForTimeout(800);
      const { gpu, drawn, tilted } = await page.evaluate(() => {
        const g = map.getCanvas().getContext('webgl2'), x = g.getExtension('WEBGL_debug_renderer_info');
        const was = { feet: buildings3d.basesMs, route: buildings3d.routeMs }, impl = map.getLayer('buildings')?.implementation;
        buildings3d.basesMs = buildings3d.routeMs = 0;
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
          gpu: x ? g.getParameter(x.UNMASKED_RENDERER_WEBGL) : '?', tilted: was,
          drawn: {
            cells: buildings3d.cells(), ready: buildings3d.ready(), empty: buildings3d.empty(),
            triangles: buildings3d.triangles, gpuKB: Math.round(buildings3d.gpuBytes() / 1024),
          },
        };
      });
      s.counting = 'turn';
      const own0 = await ownStats(page);
      const { frames, tris, crossed } = await page.evaluate(() => new Promise((done) => {
        const times = [], tris = [], crossed = [];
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
      const { own1, worstCall } = await page.evaluate(() => ({
        own1: {
          render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs,
          frames: buildings3d.frames, maskFrames: buildings3d.maskFrames ?? 0,
        },
        worstCall: { ...window.worstCall, feet: buildings3d.basesMs, route: buildings3d.routeMs },
      }));
      const per = (k) => Math.round(((own1[k] - own0[k]) / Math.max(1, frames.length)) * 100) / 100;
      await cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 });
      await page.waitForFunction(() => !map.isMoving() && buildings3d.settled() && map.areTilesLoaded(), null, { timeout: 60000, polling: 100 })
        .catch(() => {});
      await page.waitForTimeout(1000);
      const shot = path.join(out, `${place.name}-${theme}.png`);
      await page.screenshot({ path: shot });
      const { idle, datasets } = await page.evaluate(() => new Promise((done) => {
        const t0 = performance.now(), datasets = buildings3d.datasets?.();
        map.once('idle', () => {
          const ms = Math.round(performance.now() - t0);
          let renders = 0;
          const count = () => renders++;
          map.on('render', count);
          setTimeout(() => {
            map.off('render', count);
            done({ idle: { ms, rendersAfter: renders }, datasets });
          }, 3000);
        });
        setTimeout(() => done({ idle: { ms: -1, rendersAfter: -1 }, datasets }), 5000);
        map.triggerRepaint();
      }));
      let againKB;
      if (has('--again')) {
        s.counting = 'again';
        s.seen.clear();
        await page.reload({ waitUntil: 'commit' });
        await waitMap(page, { style: true, timeout: 90000, polling: 100 });
        await jumpFlat(page, place.at, zoom, place.bearing);
        await easeSettled(page, { pitch: 60, duration: 400 });
        againKB = kb(got.again);
      }
      await ctx.close();
      return {
        place: place.name, theme, tiltMs, KB: kb(got.bytes), cellKB: kb(got.bytes - got.draco - got.tilesets), dracoKB: kb(got.draco),
        cellsFetched: got.cells, emptyCells: got.empty, turnKB: kb(got.turn),
        turnTriangles: { atRest: drawn.triangles, min: tris.length ? Math.min(...tris) : 0, median: med(tris) ?? 0 },
        againKB, ...drawn, datasets, frames: frames.length,
        frameMs: { median: Math.round(med(frames) ?? 0), p90: Math.round(pct(frames, 0.9) ?? 0), max: Math.round(Math.max(0, ...frames)) },
        ownMsPerFrame: { render: per('render'), mask: per('mask'), pick: per('pick') },
        worstCallMs: {
          prerender: r1(worstCall.prerender), render: r1(worstCall.render), feet: r1(worstCall.feet), route: r1(worstCall.route),
          feetTilting: r1(tilted.feet), routeTilting: r1(tilted.route),
        },
        mask: { frames: `${own1.maskFrames - own0.maskFrames} of ${own1.frames - own0.frames}`, crossedMedian: med(crossed) ?? 0 },
        idle, idleOk: idle.ms >= 0 && idle.ms <= 2000 && idle.rendersAfter === 0, shot, gpu, errors,
      };
    }
    async function ride(theme) {
      const kmh = Number(opt('--kmh', 100)), view = { zoom: 15.6, pitch: 45 }, rad = Math.PI / 180, legs = [];
      let total = 0;
      for (let i = 0; i < RIDE.length - 1; i++) {
        const [u, v] = [RIDE[i], RIDE[i + 1]], d = distM(u, v);
        legs.push({ a: u, b: v, d, from: total, bearing: Math.atan2((v[0] - u[0]) * Math.cos(u[1] * rad), v[1] - u[1]) / rad });
        total += d;
      }
      const s = await open(RIDE[0], theme), { ctx, page, cdp, got } = s;
      await jumpFlat(page, RIDE[0], view.zoom, legs[0].bearing);
      if (!has('--fast')) await throttle(cdp, true);
      await page.evaluate(() => (window.buildings3d.ride = true));
      await easeSettled(page, { center: RIDE[0], pitch: view.pitch, offsetY: 0.2, duration: 400 }, { tiles: true });
      s.counting = true;
      const t0 = Date.now();
      const r = await page.evaluate(({ legs, total, kmh, view }) => new Promise((done) => {
        const el = map.getContainer(), oy = el.clientHeight * 0.2, start = performance.now();
        let aim = null, glides = 0, cells = 0, drawn = 0, looks = 0;
        const timer = setInterval(() => {
          const pos = ((performance.now() - start) / 1000) * kmh / 3.6;
          if (pos >= total) {
            clearInterval(timer);
            return done({ km: total / 1000, glides, cells: Math.round(cells / looks), drawn: Math.round(drawn / looks) });
          }
          looks++;
          cells += buildings3d.cells();
          drawn += buildings3d.ready();
          const l = legs.find((x) => pos <= x.from + x.d) ?? legs.at(-1), f = Math.min(1, (pos - l.from) / l.d);
          const center = [l.a[0] + (l.b[0] - l.a[0]) * f, l.a[1] + (l.b[1] - l.a[1]) * f], bearing = l.bearing;
          const gliding = map.isMoving() && aim, p = map.project(gliding ? aim.center : center);
          const q = gliding ? map.project(center) : { x: el.clientWidth / 2, y: el.clientHeight / 2 + oy };
          if (Math.hypot(p.x - q.x, p.y - q.y) <= 4 && Math.abs(((bearing - (gliding ? aim.bearing : map.getBearing()) + 540) % 360) - 180) < 5) return;
          aim = { center, bearing };
          glides++;
          map.easeTo({
            center, zoom: view.zoom, pitch: view.pitch, bearing, offset: [0, oy],
            padding: { top: 0, bottom: 0, left: 0, right: 0 }, duration: 900, easing: (t) => t * (2 - t),
          });
        }, 250);
      }), { legs, total, kmh, view });
      await page.waitForTimeout(4000);
      const shot = path.join(out, `ride-${theme}.png`);
      await page.screenshot({ path: shot });
      await ctx.close();
      const cellMB = (got.bytes - got.draco - got.tilesets) / 1e6;
      return {
        ride: `${r.km.toFixed(2)} km at ${kmh} km/h`, s: Math.round((Date.now() - t0) / 1000),
        MBperKm: Math.round((cellMB / r.km) * 100) / 100, MBperHour: Math.round((cellMB / r.km) * kmh),
        cellsFetched: got.cells, emptyCells: got.empty, glides: r.glides, cellsWanted: r.cells, cellsDrawn: r.drawn, shot, errors: s.errors,
      };
    }
    if (has('--ride')) for (const theme of themes.slice(0, 1)) console.log(JSON.stringify(await ride(theme)));
    else {
      const targets = PLACES.filter((p) => !has('--place') || p.name === opt('--place'));
      for (const theme of themes) for (const place of targets) console.log(JSON.stringify(await run(place, theme)));
    }
  });
}

function cmdReplayServer(argv) {
  const [dir, port, key, cert] = argv, gz = new Map();
  http2.createSecureServer({ key: fs.readFileSync(key), cert: fs.readFileSync(cert), allowHTTP1: true }, async (req, res) => {
    const url = `https://${req.headers[':authority'] || req.headers.host}${req.url}`;
    const cors = { 'access-control-allow-origin': req.headers.origin || '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' };
    if (req.method === 'OPTIONS') return res.writeHead(204, cors).end();
    const file = `${dir}/${sha1(url)}`;
    try {
      let m = cacheRead(file);
      if (!m) {
        if (req.method !== 'GET') return res.writeHead(404, cors).end();
        const r = await fetch(url, { signal: AbortSignal.timeout(60000) });
        m = { url, status: r.status, headers: stripHeaders(Object.fromEntries(r.headers), ['connection']) };
        cacheWrite(file, m, Buffer.from(await r.arrayBuffer()));
      }
      const headers = Object.fromEntries(
        Object.entries({ ...m.headers, ...cors, date: new Date().toUTCString() })
          .filter(([h]) => !h.startsWith(':') && !/^(set-cookie|age|keep-alive|connection)$/.test(h)),
      );
      let body = fs.readFileSync(file + '.bin');
      if (!/^(image\/|binary\/)/.test(String(headers['content-type'] || '')) && /gzip/.test(req.headers['accept-encoding'] || '') && body.length > 256) {
        if (!gz.has(file)) gz.set(file, zlib.gzipSync(body, { level: 6 }));
        body = gz.get(file);
        headers['content-encoding'] = 'gzip';
      }
      headers['content-length'] = body.length;
      res.writeHead(m.status, headers).end(req.method === 'HEAD' ? undefined : body);
    } catch (e) {
      res.writeHead(504, cors).end(String(e));
    }
  }).listen(Number(port), '127.0.0.1');
}

await runCmd({
  station3d: cmdStation3d, ar: cmdAr, 'map-load': cmdMapLoad, platforms: cmdPlatforms,
  places: cmdPlaces, tilt: cmdTilt, buildings: cmdBuildings, 'replay-server': cmdReplayServer,
}, 'tools/perf/benches.mjs');
