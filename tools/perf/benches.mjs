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
  cacheRead,
  cacheWrite,
  cli,
  distM,
  errLine,
  jump,
  kb,
  logIf,
  makeRouteReplay,
  med,
  openPage,
  openPhone,
  pct,
  planBernThun,
  printMedians,
  r1,
  reqInfo,
  runBrowser,
  runCmd,
  sha1,
  startGzReplay,
  stripHeaders,
  sum,
  throttle,
  timeWait,
  trackNet,
  wait,
  waitMap,
  withPage,
  withProfile,
} from './pw.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..'),
  REPLAY_CACHE = process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay/`;
const emit = (all, r) => console.log(JSON.stringify(all[all.push(r) - 1]));
const runCli = (argv, defUrl = 'http://127.0.0.1:8150/', defRuns = 3, c = cli(argv)) => ({
  ...c,
  url: c.args[0] ?? defUrl,
  runs: Number(c.args[1]) || defRuns,
});
const csvNums = (has, opt, flag) => (has(flag) ? opt(flag).split(',').map(Number) : null),
  r0 = Math.round;

async function cmdStation3d(argv) {
  const { has, opt, url, runs } = runCli(argv),
    doThrottle = has('--throttle'),
    prof = has('--prof'),
    only = opt('--only')?.split(',') ?? null;
  const jsonOut = opt('--json'),
    log = logIf(has('-v')),
    btn = '.pf-pop .pf-3d:not(.pf-retry)';
  const ALL = [
    ['bern', '8507000', 7.4393, 46.949],
    ['zurich', '8503000', 8.5398, 47.378],
    ['wankdorf', '8516161', 7.466, 46.968],
    ['rail-small', '8507003', 7.5055, 46.9342],
  ].map(([name, uic, lon, lat]) => ({ name, uic, ll: [lon, lat] }));
  const STATIONS = ALL.filter((s) => !only || only.includes(s.name)),
    gz = await startGzReplay(REPLAY_CACHE),
    all = [];
  await runBrowser({}, async (browser) => {
    async function runPage(label, fn) {
      let bytes = 0;
      try {
        await withPage(
          browser,
          {
            ext: { 'station-3d': true },
            longTasks: true,
            goto: url,
            mapWait: { style: true },
            beforeGoto: async ({ page, cdp }) => {
              page.on('console', (m) =>
                m.text() === 'TAP 3D' ? log('--- tap 3D') : m.text().startsWith('perf:') && log(m.text()),
              );
              await gz.attach(cdp, { blockKante: !has('--journey') });
              trackNet(cdp, (u, b, ms) => {
                bytes += b;
                log('  req', kb(b) + 'k', r0(ms) + 'ms', u.replace(/^https?:\/\/[^/]+\//, '').slice(0, 90));
              });
            },
          },
          async (p) => {
            log('map ready');
            emit(all, await fn({ ...p, bytes: () => bytes }));
            if (p.errors.length && label !== 'journey') console.log('page errors:', p.errors);
          },
        );
      } catch (e) {
        console.log(label, 'FAILED', errLine(e));
      }
    }
    async function open3d(page, sel) {
      if (doThrottle) await throttle(page.__cdp, true);
      const t = await page.evaluate(
        ([sel, press]) =>
          new Promise((resolve, reject) => {
            window.__lt.length = 0;
            const b = document.querySelector(sel),
              t0 = performance.now(),
              R = Math.round;
            if (!b) return reject(new Error('no button ' + sel));
            const tick = () => {
              const st = document.querySelector('.stv-state');
              if (st?.classList.contains('stv-error')) return reject(new Error('error: ' + st.textContent));
              if (document.querySelector('.stv-canvas canvas') && st?.hidden)
                return requestAnimationFrame(() =>
                  requestAnimationFrame(() => {
                    const lt = window.__lt.filter(([s]) => s >= t0 - 1).map((x) => x[1]);
                    resolve({
                      title: document.querySelector('.stv-title')?.textContent,
                      ms: R(performance.now() - t0),
                      longest: R(Math.max(0, ...lt)),
                      longSum: R(lt.reduce((a, x) => a + x, 0)),
                    });
                  }),
                );
              if (performance.now() - t0 > 90000) return reject(new Error('timeout'));
              setTimeout(tick, 5);
            };
            console.log('TAP 3D');
            if (press) {
              b.dispatchEvent(
                new PointerEvent('pointerdown', { bubbles: true, pointerType: 'touch', isPrimary: true }),
              );
              setTimeout(() => b.click(), 100);
            } else b.click();
            tick();
          }),
        [sel, has('--press')],
      );
      if (doThrottle) await throttle(page.__cdp, false);
      return t;
    }
    async function visit(page, s, cdp, doProf = false, bytes = null) {
      await jump(page, { center: s.ll, zoom: 17.2 });
      const ll = await page
        .waitForFunction(
          (uic) => {
            const m = window.map;
            return m.getLayer('platform-dot') && m.areTilesLoaded()
              ? (m
                  .queryRenderedFeatures({ layers: ['platform-dot'] })
                  .filter((x) => x.properties.id === uic && x.properties.ref)
                  .sort((a, b) => String(a.properties.ref).localeCompare(String(b.properties.ref)))[0]?.geometry
                  .coordinates ?? null)
              : null;
          },
          s.uic,
          { timeout: 60000, polling: 200 },
        )
        .then((h) => h.jsonValue());
      const xy = await page.evaluate((pt) => {
        window.map.jumpTo({ center: pt, zoom: 18 });
        const b = window.map.getCanvas().getBoundingClientRect();
        return [b.left + b.width / 2, b.top + b.height / 2];
      }, ll);
      await page.waitForTimeout(300);
      log('tap', s.name, ll);
      await page.mouse.click(...xy);
      await page.waitForSelector(btn, { timeout: 30000, state: 'attached' });
      await page.waitForTimeout(1500);
      const b0 = bytes ? bytes() : 0;
      const res = await withProfile(cdp, doProf && prof, 'station3d', { outFile: '/tmp/station3d.cpuprofile' }, () =>
        open3d(page, btn),
      );
      const kbytes = bytes ? kb(bytes() - b0) : 0;
      await page.evaluate(() => history.back());
      await page.waitForTimeout(400);
      return { ...res, kb: kbytes };
    }
    if (has('--reopen')) {
      const [A, B] = only ? only.map((n) => STATIONS.find((s) => s.name === n)) : STATIONS;
      if (!A || !B) {
        console.error('--reopen needs two stations: --only <a>,<b> of ' + ALL.map((s) => s.name).join(', '));
        process.exit(2);
      }
      for (let i = 0; i < runs; i++)
        await runPage('reopen', async ({ page, cdp }) => {
          const a = await visit(page, A, cdp),
            aAgain = await visit(page, A, cdp, true),
            b = await visit(page, B, cdp, true);
          return {
            run: i,
            station: `${A.name}>${B.name}`,
            a: a.ms,
            aAgain: aAgain.ms,
            aAgainLongest: aAgain.longest,
            b: b.ms,
            bLongest: b.longest,
            canvases: await page.evaluate(() => document.querySelectorAll('canvas').length),
          };
        });
    } else
      for (let i = 0; i < runs; i++) {
        if (has('--journey'))
          for (const delay of [4000, 300])
            await runPage('journey', async ({ page, errors }) => {
              await planBernThun(page, '.view3d');
              await page.waitForTimeout(delay);
              return {
                station: delay > 3000 ? 'journey' : 'journey-quick',
                ...(await open3d(page, '.view3d')),
                errors,
              };
            });
        else
          for (const s of STATIONS)
            await runPage(s.name, async ({ page, cdp, bytes }) => {
              const first = await visit(page, s, cdp, true, bytes),
                again = await visit(page, s, cdp);
              return {
                run: i,
                station: s.name,
                title: first.title,
                open: first.ms,
                longest: first.longest,
                longSum: first.longSum,
                kb: first.kb,
                again: again.ms,
                againLongest: again.longest,
              };
            });
      }
  });
  printMedians(
    all,
    [
      'open',
      'longest',
      'longSum',
      'kb',
      'again',
      'againLongest',
      'ms',
      'a',
      'aAgain',
      'aAgainLongest',
      'b',
      'bLongest',
    ],
    { by: 'station' },
  );
  if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify(all, null, 1));
  gz.close();
}

async function cmdAr(argv) {
  const { has, opt, url, runs } = runCli(argv),
    doThrottle = has('--throttle'),
    cameraMs = Number(opt('--camera-ms', 0)),
    verbose = has('-v'),
    log = logIf(verbose);
  const cam = opt('--cam', path.join(os.tmpdir(), 'ar-bench-cam.mjpeg')),
    watchMs = Number(opt('--watch-ms', 10000));
  if (!fs.existsSync(cam))
    execFileSync('ffmpeg', [
      '-loglevel',
      'error',
      '-y',
      '-loop',
      '1',
      '-i',
      path.join(ROOT, 'shared/fixtures/ppocr-display-near.png'),
      '-vf',
      'pad=1280:720:100:225:0x303030,format=yuv420p',
      '-t',
      '4',
      '-r',
      '15',
      cam,
    ]);
  const all = [],
    extraArgs = [
      '--use-fake-ui-for-media-stream',
      '--use-fake-device-for-media-stream',
      `--use-file-for-fake-video-capture=${cam}`,
    ];
  for (let i = 0; i < runs; i++)
    try {
      await runBrowser({ extraArgs }, async (browser) => {
        const killer = setTimeout(() => browser.close(), 240000);
        try {
          const { page, cdp, errors } = await openPage(browser, {
            permissions: ['camera', 'geolocation'],
            geo: { longitude: 7.4372, latitude: 46.9483, accuracy: 15 },
            ext: { ar: true },
            network: false,
            goto: url,
            mapWait: true,
            longTasks: true,
            beforeGoto: ({ page }) => {
              page.on(
                'console',
                (m) =>
                  /^AR|ort\.|wasm/.test(m.text()) &&
                  !/CleanUnused/.test(m.text()) &&
                  m.type() !== 'log' &&
                  log('console', m.type(), m.text().slice(0, 300)),
              );
              log('page');
            },
            init: [
              ([delay]) => {
                const t = (window.__ar = { tap: 0, words: 0, runs: { detector: [], reader: [] }, frames: [] });
                // the models in workers: seen by their answers (the detector's `found`, the reader's `words`)
                window.Worker = class extends Worker {
                  constructor(...a) {
                    super(...a);
                    this.addEventListener('message', ({ data: d }) =>
                      (d?.found ? t.runs.detector : d?.type === 'words' ? t.runs.reader : []).push(performance.now()),
                    );
                  }
                };
                addEventListener('scan:words', () => (t.words ||= performance.now()));
                let ortV;
                Object.defineProperty(window, 'ort', {
                  configurable: true,
                  get: () => ortV,
                  set(v) {
                    const S = (ortV = v)?.InferenceSession;
                    if (!S || S.__wrapped) return;
                    S.__wrapped = true;
                    const create = S.create;
                    S.create = async function (...a) {
                      const c0 = performance.now(),
                        s = await create.apply(this, a),
                        run = s.run.bind(s),
                        name = s.inputNames.join(',');
                      (t.made ||= []).push([name, Math.round(c0 - t.tap), Math.round(performance.now() - t.tap)]);
                      s.run = async (...b) => {
                        const r = await run(...b);
                        (name === 'images' ? t.runs.detector : t.runs.reader).push(performance.now());
                        return r;
                      };
                      return s;
                    };
                  },
                });
                const look = (at) => {
                  t.frames.push(at);
                  const v = document.querySelector('.sv video'),
                    info = document.querySelector('.ar-info');
                  const checks = [
                    ['screen', document.querySelector('.sv')],
                    ['video', v && v.readyState >= 2 && v.currentTime > 0],
                    ['layer', document.querySelector('.ar-layer')],
                    ['info', info?.textContent.trim() && info.offsetParent],
                    ['box', document.querySelector('.ar-boxes > *')],
                  ];
                  for (const [k, ok] of checks) if (t.tap && !t[k] && ok) t[k] = performance.now();
                  requestAnimationFrame(look);
                };
                requestAnimationFrame(look);
                if (delay && navigator.mediaDevices) {
                  const gum = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
                  navigator.mediaDevices.getUserMedia = (c) =>
                    new Promise((r) => setTimeout(r, delay)).then(() => gum(c));
                }
              },
              [cameraMs],
            ],
          });
          await planBernThun(page, '.ar-trip');
          log('AR button');
          if (doThrottle) await throttle(cdp, true);
          await page.evaluate(() => {
            window.__ar.tap = performance.now();
            document.querySelector('.ar-trip').click();
          });
          log('tapped');
          await page
            .waitForFunction(() => window.__ar.words && Object.values(window.__ar.runs).every((a) => a.length), null, {
              timeout: 120000,
              polling: 50,
            })
            .catch(() => log('not all readers within 2 min'));
          // what the page's thread did from the tap until every reader had its first picture (open…), then with AR running (run…)
          const ready = await page.evaluate(() => performance.now());
          await wait(watchMs);
          const { row, made, entries } = await page.evaluate(
            ([v, ready, watchMs]) => {
              const t = window.__ar,
                ms = (x) => (x ? Math.round(x - t.tap) : null);
              const thread = (k, from, to) => {
                const d = window.__lt.filter(([at]) => at >= from && at < to).map((x) => x[1]),
                  late = t.frames
                    .map((x, i) => x - t.frames[i - 1])
                    .filter((x, i) => t.frames[i] >= from && t.frames[i] < to && x > 50);
                return [
                  [`${k}Tasks`, d.length],
                  [`${k}TasksMs`, Math.round(d.reduce((a, x) => a + x, 0))],
                  [`${k}Longest`, Math.round(Math.max(0, ...d))],
                  [`${k}LateFrames`, late.length],
                ];
              };
              return {
                row: Object.fromEntries([
                  ...['screen', 'video', 'layer', 'info', 'box', 'words'].map((k) => [k, ms(t[k])]),
                  ...Object.entries(t.runs).map(([k, a]) => [k, ms(a[0])]),
                  ...thread('open', t.tap, ready),
                  ...thread('run', ready, ready + watchMs),
                  ...Object.entries(t.runs).map(([k, a]) => [
                    `${k}Runs`,
                    a.filter((x) => x >= ready && x < ready + watchMs).length,
                  ]),
                ]),
                made: t.made,
                entries: v
                  ? performance
                      .getEntriesByType('resource')
                      .filter((e) => e.startTime >= t.tap)
                      .map((e) => [
                        e.name.replace(/^https?:\/\/[^/]+\//, '').slice(0, 80),
                        Math.round(e.startTime - t.tap),
                        Math.round(e.responseEnd - t.tap),
                      ])
                  : [],
              };
            },
            [verbose, ready, watchMs],
          );
          log('sessions made (input, from, to):', JSON.stringify(made));
          for (const [n, a, b] of entries) log('  ', a, '→', b, n);
          emit(all, { ...row, errors });
        } finally {
          clearTimeout(killer);
        }
      });
    } catch (e) {
      console.log('FAILED', errLine(e));
    }
  console.log(
    'MEDIAN',
    Object.fromEntries(
      [...new Set(all.flatMap(Object.keys))].filter((k) => k !== 'errors').map((k) => [k, med(all.map((r) => r[k]))]),
    ),
  );
}

async function cmdMapLoad(argv) {
  const { has, opt, opt2, url, runs } = runCli(argv, undefined, 3),
    at = csvNums(has, opt, '--at'),
    gps = csvNums(has, opt, '--gps'),
    all = [];
  await runBrowser({ replay: opt2('--replay') }, async (browser) => {
    for (let i = 0; i < runs; i++) {
      const geoOpts = gps
        ? { geo: { longitude: gps[0], latitude: gps[1], accuracy: 20 }, permissions: ['geolocation'] }
        : {};
      const ctx = await openPhone(browser, { sw: has('--sw') ? 'allow' : 'block', at, ...geoOpts });
      for (const [label, pause] of has('--repeat')
        ? [
            ['cold', 0],
            ['repeat', 4000],
          ]
        : [['cold', 0]]) {
        if (pause) await wait(pause);
        const reqs = [],
          t0 = Date.now(),
          onReq = (r) => reqs.push({ r, t: Date.now() - t0 });
        const { page, errors } = await openPage(browser, {
          ctx,
          doThrottle: !has('--fast'),
          goto: url,
          waitUntil: 'commit',
          beforeGoto: () => ctx.on('request', onReq),
        });
        const times = await page.evaluate(
          () =>
            new Promise((done) => {
              let style = 0;
              const tick = () => {
                const m = window.map,
                  styled =
                    m && typeof m.isStyleLoaded === 'function' && m.isStyleLoaded() && m.getStyle().layers.length > 5;
                if (styled) style ||= performance.now();
                if (styled && m.areTilesLoaded() && m.loaded())
                  return done({ style: Math.round(style), drawn: Math.round(performance.now()) });
                setTimeout(tick, 10);
              };
              tick();
              setTimeout(() => done({ style: -1, drawn: -1 }), 60000);
            }),
        );
        ctx.off('request', onReq);
        const counted = new Set(),
          lines = [];
        let bytes = 0,
          n = 0;
        for (const { r, t } of reqs) {
          const { res, bytes: b, zero, sw } = await reqInfo(r),
            tm = r.timing(),
            status = (sw ? 'SW ' : '') + (res ? res.status() : 'ERR');
          if (res && !(sw || (zero && res.status() === 200)) && !counted.has(r.url()) && counted.add(r.url()))
            [bytes, n] = [bytes + b, n + 1];
          lines.push([
            t,
            r0(t + (tm.responseEnd > 0 ? tm.responseEnd : 0)),
            kb(b),
            status,
            r
              .url()
              .replace(/^https?:\/\/(127\.0\.0\.1:\d+)?/, '')
              .slice(0, 100),
          ]);
        }
        if (has('-t'))
          for (const l of lines.sort((a, b) => a[0] - b[0])) {
            console.log(
              String(l[0]).padStart(6),
              String(l[1]).padStart(6),
              String(l[2]).padStart(5) + 'k',
              String(l[3]).padEnd(7),
              l[4],
            );
          }
        await page.close();
        emit(all, { label, ...times, kB: kb(bytes), reqs: n, errors });
      }
      await ctx.close();
    }
  });
  printMedians(all, ['style', 'drawn', 'kB', 'reqs'], { by: 'label', json: true });
}

async function cmdPlatforms(argv) {
  const { has, url, runs } = runCli(argv, 'http://127.0.0.1:8130/'),
    replay = makeRouteReplay(REPLAY_CACHE),
    results = [];
  await runBrowser({ fallbackExe: true }, async (browser) => {
    for (let i = 0; i < runs; i++) {
      const bytes = new Map();
      await withPage(
        browser,
        {
          route: replay,
          routeOrigin: new URL(url).origin,
          doThrottle: has('--throttle'),
          longTasks: 'buffered',
          goto: url,
          beforeGoto: ({ cdp }) => trackNet(cdp, (u, b) => /platforms/.test(u) && bytes.set(u.replace(/^.*\//, ''), b)),
        },
        async ({ page, errors }) => {
          await page.waitForFunction(() => performance.getEntriesByName('platforms-ready').length, null, {
            timeout: 120000,
            polling: 20,
          });
          const r = await page.evaluate(() => {
            const t = (n) => performance.getEntriesByName(n)[0]?.startTime,
              start = t('platforms-start'),
              ready = t('platforms-ready'),
              data = t('platforms-data'),
              R = Math.round;
            const long = window.__lt
              .filter(([s, d]) => s + d > start && s < ready)
              .reduce((a, [s, d]) => a + Math.min(d, ready - s) - Math.max(0, start - s), 0);
            return {
              start: R(start),
              ready: R(ready),
              loadMs: R(ready - start),
              indexMs: data == null ? null : R(ready - data),
              longMs: R(long),
            };
          });
          await page.waitForTimeout(500);
          const t0 = await page.evaluate(() => {
            window.__lt.length = 0;
            window.map.jumpTo({ center: [7.4391, 46.9489], zoom: 17.5 });
            return performance.now();
          });
          const dots = await page
            .waitForFunction(
              () =>
                (window.map.getLayer('platform-dot')
                  ? window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length
                  : 0) || false,
              null,
              { polling: 'raf', timeout: 60000 },
            )
            .then((h) => h.jsonValue());
          const dotStats = await page.evaluate(
            ([t0, dots]) => ({
              dotsMs: Math.round(performance.now() - t0),
              dotsLongMs: Math.round(window.__lt.filter(([s]) => s >= t0).reduce((a, [, d]) => a + d, 0)),
              dots,
            }),
            [t0, dots],
          );
          emit(results, { ...r, ...dotStats, kB: Object.fromEntries([...bytes].map(([k, v]) => [k, kb(v)])), errors });
        },
      );
    }
  });
  printMedians(results, ['loadMs', 'indexMs', 'longMs', 'dotsMs', 'dotsLongMs']);
}

async function cmdPlaces(argv) {
  const { has, opt, url, runs } = runCli(argv, 'http://127.0.0.1:8130/', 2),
    waitMs = Number(opt('--wait', 0)),
    typeMs = Number(opt('--type', 0));
  const QUERIES = [
      ['Apotheke', 'Pharmacy'],
      ['Sternen Taufeld', 'Sternen Taufeld'],
    ],
    results = [];
  const replay = makeRouteReplay(REPLAY_CACHE, {
    abortRe: /photon|kante|googleapis|api3\.geo\.admin|SearchServer/,
    nonGet: 'abort',
  });
  await runBrowser({ fallbackExe: true }, async (browser) => {
    for (let i = 0; i < runs * QUERIES.length; i++) {
      const [query, expect] = QUERIES[i % QUERIES.length],
        tiles = [];
      let t0 = 0,
        searchMs = -1;
      await withPage(
        browser,
        {
          route: replay,
          routeOrigin: new URL(url).origin,
          doThrottle: has('--throttle'),
          goto: url,
          mapWait: { tiles: true },
          beforeGoto: ({ cdp }) => {
            trackNet(cdp, (u, b) => u.includes('/map-places/') && tiles.push([Date.now() - t0, b]));
            t0 = Date.now();
          },
        },
        async ({ page, errors }) => {
          const tIdle = Date.now() - t0;
          await page.waitForTimeout(waitMs);
          const tSearch = Date.now();
          await page.click('#q');
          await (typeMs ? page.type('#q', query, { delay: typeMs }) : page.fill('#q', query));
          try {
            await page.waitForFunction(
              (x) =>
                [...document.querySelectorAll('#results li, .results li, [role="option"]')].some((li) =>
                  li.textContent.includes(x),
                ) || document.body.innerText.split('\n').some((l) => l.includes(x) && l.includes('·')),
              expect,
              { timeout: 30000, polling: 20 },
            );
            searchMs = Date.now() - tSearch;
          } catch {
            errors.push('not found: ' + query);
          }
          const sumKb = (until) => kb(sum(tiles.filter(([t]) => t <= until).map(([, b]) => b)));
          emit(results, {
            query,
            tIdle,
            searchMs,
            placesKbAtIdle: sumKb(tIdle),
            placesKbBeforeSearch: sumKb(tSearch - t0),
            placesKbTotal: sumKb(Infinity),
            errors,
          });
        },
      );
    }
  });
  printMedians(results, ['searchMs', 'placesKbBeforeSearch', 'placesKbTotal'], { by: 'query' });
}

async function cmdTilt(argv) {
  const { has, opt, opt2, url, runs } = runCli(argv, undefined, 3),
    waitMs = Number(opt('--wait', 10000)),
    at = csvNums(has, opt, '--at'),
    all = [];
  const net = has('--slow') ? { latency: 150, down: 1.6e6, type: '3g' } : { latency: 60, down: 9e6, type: '4g' };
  await runBrowser({ replay: opt2('--replay') }, async (browser) => {
    for (let i = 0; i < runs; i++) {
      let phase = 'load';
      const seen = new Set(),
        bytes = { load: 0, flat: 0, tilt: 0 },
        tiles = { flat: 0, tilt: 0 };
      await withPage(
        browser,
        {
          sw: 'allow',
          at,
          connection: { effectiveType: net.type, saveData: has('--save-data') },
          doThrottle: !has('--fast'),
          net,
          goto: url,
          waitUntil: 'commit',
          mapWait: { style: true, layers: true, tiles: true, timeout: 60000 },
          beforeGoto: ({ ctx }) =>
            ctx.on('requestfinished', async (r) => {
              const p = phase,
                { res, sz, bytes: b, zero, sw } = await reqInfo(r);
              if (!res || !sz || sw || seen.has(r.url()) || zero) return;
              seen.add(r.url());
              bytes[p] += b;
              if (p !== 'load' && /\.(pbf|webp)$/.test(r.url())) {
                tiles[p]++;
                if (has('-t')) console.log(p, kb(sz.responseBodySize) + 'k', r.url().replace(/^https:\/\//, ''));
              }
            }),
        },
        async ({ page, errors }) => {
          phase = 'flat';
          await page.waitForTimeout(waitMs);
          phase = 'tilt';
          const tiltMs = await timeWait(
            page,
            () => {
              map.easeTo({ pitch: 45, duration: 250 });
              return performance.now();
            },
            () => !map.isMoving() && map.getTerrain() && map.areTilesLoaded() && map.loaded(),
            { delay: 260, polling: 10 },
          );
          await page.waitForTimeout(300);
          emit(all, {
            tiltMs,
            flatKB: kb(bytes.flat),
            flatTiles: tiles.flat,
            tiltKB: kb(bytes.tilt),
            tiltTiles: tiles.tilt,
            errors,
          });
        },
      );
    }
  });
  printMedians(all, ['tiltMs', 'flatKB', 'flatTiles', 'tiltKB', 'tiltTiles'], { json: true });
}

async function cmdBuildings(argv) {
  const { args, has, opt } = cli(argv),
    url = args[0],
    out = opt('--out', 'buildings-shots'),
    zoom = Number(opt('--zoom', 16.5));
  const themes = opt('--theme', 'both') === 'both' ? ['light', 'dark'] : [opt('--theme')];
  const jArg = opt('--journey', '') ?? '',
    JOURNEY = (/^[^-]/.test(jArg) ? jArg : 'Zürich HB|Lausanne').split('|');
  const PLACES = [
    ['zurich-hb', 8.5403, 47.3779, 20],
    ['stadelhofen', 8.5486, 47.3664, -30],
    ['oerlikon', 8.5446, 47.4115, 60],
    ['bellevue', 8.5452, 47.3672, 180],
    ['lausanne-cite', 6.6355, 46.5235, 20],
  ].map(([name, lon, lat, bearing]) => ({ name, at: [lon, lat], bearing }));
  const RIDE = [
    [8.517, 47.3851],
    [8.5403, 47.3779],
    [8.5486, 47.3664],
    [8.5614, 47.3505],
  ];
  fs.mkdirSync(out, { recursive: true });
  await runBrowser(
    { gpuArgs: ['--enable-gpu', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] },
    async (browser) => {
      const withBldPage = (at, theme, fn) => {
        const s = {
          counting: false,
          seen: new Set(),
          got: { bytes: 0, cells: 0, empty: 0, draco: 0, tilesets: 0, turn: 0, again: 0 },
        };
        return withPage(
          browser,
          {
            sw: 'allow',
            colorScheme: theme,
            at,
            connection: { effectiveType: '4g', saveData: has('--save-data') },
            goto: url,
            waitUntil: 'commit',
            mapWait: { style: true, tiles: true, timeout: 90000, polling: 100 },
            beforeGoto: ({ ctx }) =>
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
                else s.got[res.status() === 200 ? 'cells' : 'empty']++;
              }),
          },
          (p) => fn(Object.assign(s, p)),
        );
      };
      const jumpFlat = async (page, at, z, bearing) => {
        await page.evaluate(
          ({ at, z, bearing }) =>
            new Promise((done) => {
              map.once('idle', done);
              setTimeout(done, 30000);
              map.jumpTo({ center: at, zoom: z, bearing, pitch: 0 });
            }),
          { at, z, bearing },
        );
        await page.waitForTimeout(2500);
      };
      const easeSettled = (page, ease, { tiles = false, allowOff = false, tickMs = 50, timeout = 60000 } = {}) =>
        timeWait(
          page,
          ({ ease }) => {
            map.easeTo(ease.offsetY ? { ...ease, offset: [0, map.getContainer().clientHeight * ease.offsetY] } : ease);
            return performance.now();
          },
          ({ tiles, allowOff }) => {
            const b = window.buildings3d,
              off = allowOff && document.querySelector('[data-setting="buildings3d"]')?.checked === false;
            return !map.isMoving() && !!b && (off || b.cells() > 0) && b.settled() && (!tiles || map.areTilesLoaded());
          },
          { arg: { ease, tiles, allowOff }, delay: 450, polling: tickMs, timeout },
        );
      const run = (place, theme) =>
        withBldPage(place.at, theme, async (s) => {
          const { page, cdp, got, errors } = s;
          if (has('--journey')) {
            await page.evaluate(
              () => !document.body.classList.contains('plan-open') && document.getElementById('tripBtn').click(),
            );
            for (const [sel, text, pause] of [
              ['#qFrom', JOURNEY[0], 800],
              ['#q', JOURNEY[1], 0],
            ]) {
              await page.click(sel);
              await page.fill(sel, '');
              await page.keyboard.type(text, { delay: 60 });
              await page.waitForTimeout(2500);
              await page.locator('#results li[role=option]:not(.on-map)').first().tap();
              if (pause) await page.waitForTimeout(pause);
            }
            await page.waitForFunction(() => /\d/.test(document.getElementById('jDep')?.textContent || ''), null, {
              polling: 100,
              timeout: 45000,
            });
            await page.waitForTimeout(1500);
            await page.locator('ol.journeys li').first().tap();
            await page.waitForTimeout(2500);
          }
          await jumpFlat(page, place.at, zoom, place.bearing);
          if (has('--off'))
            await page
              .locator('[data-setting="buildings3d"]:checked')
              .click()
              .catch(() => {});
          if (!has('--fast')) await throttle(cdp, true);
          s.counting = true;
          const tiltMs = await easeSettled(
            page,
            { pitch: 60, duration: 400 },
            { tiles: true, allowOff: true, tickMs: 25, timeout: 90000 },
          );
          await page.waitForTimeout(800);
          s.counting = 'turn';
          const { gpu, drawn, tilted, frames, tris, crossed, own0, own1, worstCall } = await page.evaluate(
            () =>
              new Promise((done) => {
                const g = map.getCanvas().getContext('webgl2'),
                  x = g.getExtension('WEBGL_debug_renderer_info'),
                  B = buildings3d;
                const tilted = { feet: B.basesMs, route: B.routeMs },
                  impl = map.getLayer('buildings')?.implementation;
                const drawn = {
                  cells: B.cells(),
                  ready: B.ready(),
                  empty: B.empty(),
                  triangles: B.triangles,
                  gpuKB: Math.round(B.gpuBytes() / 1024),
                };
                const gpu = x ? g.getParameter(x.UNMASKED_RENDERER_WEBGL) : '?';
                B.basesMs = B.routeMs = 0;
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
                const own = () => ({
                  render: B.renderMs,
                  mask: B.maskMs,
                  pick: B.pickMs,
                  frames: B.frames,
                  maskFrames: B.maskFrames ?? 0,
                });
                const own0 = own(),
                  times = [],
                  tris = [],
                  crossed = [];
                let last = 0;
                const step = (t) => {
                  if (last) {
                    times.push(t - last);
                    tris.push(B.triangles);
                    crossed.push(B.crossed ?? 0);
                  }
                  last = t;
                  if (map.isMoving()) requestAnimationFrame(step);
                  else
                    done({
                      gpu,
                      drawn,
                      tilted,
                      frames: times,
                      tris,
                      crossed,
                      own0,
                      own1: own(),
                      worstCall: { ...window.worstCall, feet: B.basesMs, route: B.routeMs },
                    });
                };
                map.easeTo({ bearing: map.getBearing() + 40, duration: 3000, easing: (x) => x });
                requestAnimationFrame(step);
              }),
          );
          const per = (k) => r0(((own1[k] - own0[k]) / Math.max(1, frames.length)) * 100) / 100;
          await cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 });
          await page
            .waitForFunction(() => !map.isMoving() && buildings3d.settled() && map.areTilesLoaded(), null, {
              timeout: 60000,
              polling: 100,
            })
            .catch(() => {});
          await page.waitForTimeout(1000);
          const shot = path.join(out, `${place.name}-${theme}.png`);
          await page.screenshot({ path: shot });
          const { idle, datasets } = await page.evaluate(
            () =>
              new Promise((done) => {
                const t0 = performance.now(),
                  datasets = buildings3d.datasets?.();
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
              }),
          );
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
          const worstEntries = ['prerender', 'render', 'feet', 'route'].map((k) => [k, r1(worstCall[k])]);
          return {
            place: place.name,
            theme,
            tiltMs,
            KB: kb(got.bytes),
            cellKB: kb(got.bytes - got.draco - got.tilesets),
            dracoKB: kb(got.draco),
            cellsFetched: got.cells,
            emptyCells: got.empty,
            turnKB: kb(got.turn),
            turnTriangles: {
              atRest: drawn.triangles,
              min: tris.length ? Math.min(...tris) : 0,
              median: med(tris) ?? 0,
            },
            againKB,
            ...drawn,
            datasets,
            frames: frames.length,
            frameMs: { median: r0(med(frames) ?? 0), p90: r0(pct(frames, 0.9) ?? 0), max: r0(Math.max(0, ...frames)) },
            ownMsPerFrame: Object.fromEntries(['render', 'mask', 'pick'].map((k) => [k, per(k)])),
            worstCallMs: {
              ...Object.fromEntries(worstEntries),
              feetTilting: r1(tilted.feet),
              routeTilting: r1(tilted.route),
            },
            mask: {
              frames: `${own1.maskFrames - own0.maskFrames} of ${own1.frames - own0.frames}`,
              crossedMedian: med(crossed) ?? 0,
            },
            idle,
            idleOk: idle.ms >= 0 && idle.ms <= 2000 && idle.rendersAfter === 0,
            shot,
            gpu,
            errors,
          };
        });
      const ride = (theme) => {
        const kmh = Number(opt('--kmh', 100)),
          view = { zoom: 15.6, pitch: 45 },
          rad = Math.PI / 180;
        let total = 0;
        const legs = RIDE.slice(0, -1).map((u, i) => {
          const v = RIDE[i + 1],
            d = distM(u, v),
            from = total;
          total += d;
          return { a: u, b: v, d, from, bearing: Math.atan2((v[0] - u[0]) * Math.cos(u[1] * rad), v[1] - u[1]) / rad };
        });
        return withBldPage(RIDE[0], theme, async (s) => {
          const { page, cdp, got } = s;
          await jumpFlat(page, RIDE[0], view.zoom, legs[0].bearing);
          if (!has('--fast')) await throttle(cdp, true);
          await page.evaluate(() => (window.buildings3d.ride = true));
          await easeSettled(page, { center: RIDE[0], pitch: view.pitch, offsetY: 0.2, duration: 400 }, { tiles: true });
          s.counting = true;
          const t0 = Date.now();
          const r = await page.evaluate(
            ({ legs, total, kmh, view }) =>
              new Promise((done) => {
                const el = map.getContainer(),
                  oy = el.clientHeight * 0.2,
                  start = performance.now();
                let aim = null,
                  glides = 0,
                  cells = 0,
                  drawn = 0,
                  looks = 0;
                const timer = setInterval(() => {
                  const pos = (((performance.now() - start) / 1000) * kmh) / 3.6;
                  if (pos >= total) {
                    clearInterval(timer);
                    return done({
                      km: total / 1000,
                      glides,
                      cells: Math.round(cells / looks),
                      drawn: Math.round(drawn / looks),
                    });
                  }
                  [looks, cells, drawn] = [looks + 1, cells + buildings3d.cells(), drawn + buildings3d.ready()];
                  const l = legs.find((x) => pos <= x.from + x.d) ?? legs.at(-1),
                    f = Math.min(1, (pos - l.from) / l.d);
                  const center = [l.a[0] + (l.b[0] - l.a[0]) * f, l.a[1] + (l.b[1] - l.a[1]) * f],
                    bearing = l.bearing;
                  const gliding = map.isMoving() && aim,
                    p = map.project(gliding ? aim.center : center);
                  const q = gliding ? map.project(center) : { x: el.clientWidth / 2, y: el.clientHeight / 2 + oy };
                  if (
                    Math.hypot(p.x - q.x, p.y - q.y) <= 4 &&
                    Math.abs(((bearing - (gliding ? aim.bearing : map.getBearing()) + 540) % 360) - 180) < 5
                  )
                    return;
                  aim = { center, bearing };
                  glides++;
                  map.easeTo({
                    center,
                    zoom: view.zoom,
                    pitch: view.pitch,
                    bearing,
                    offset: [0, oy],
                    padding: { top: 0, bottom: 0, left: 0, right: 0 },
                    duration: 900,
                    easing: (t) => t * (2 - t),
                  });
                }, 250);
              }),
            { legs, total, kmh, view },
          );
          await page.waitForTimeout(4000);
          const shot = path.join(out, `ride-${theme}.png`);
          await page.screenshot({ path: shot });
          const cellMB = (got.bytes - got.draco - got.tilesets) / 1e6;
          return {
            ride: `${r.km.toFixed(2)} km at ${kmh} km/h`,
            s: r0((Date.now() - t0) / 1000),
            MBperKm: r0((cellMB / r.km) * 100) / 100,
            MBperHour: r0((cellMB / r.km) * kmh),
            cellsFetched: got.cells,
            emptyCells: got.empty,
            glides: r.glides,
            cellsWanted: r.cells,
            cellsDrawn: r.drawn,
            shot,
            errors: s.errors,
          };
        });
      };
      if (has('--ride')) for (const theme of themes.slice(0, 1)) console.log(JSON.stringify(await ride(theme)));
      else
        for (const theme of themes)
          for (const place of PLACES.filter((p) => !has('--place') || p.name === opt('--place')))
            console.log(JSON.stringify(await run(place, theme)));
    },
  );
}

function cmdReplayServer(argv) {
  const [dir, port, key, cert] = argv,
    gz = new Map();
  http2
    .createSecureServer(
      { key: fs.readFileSync(key), cert: fs.readFileSync(cert), allowHTTP1: true },
      async (req, res) => {
        const url = `https://${req.headers[':authority'] || req.headers.host}${req.url}`,
          file = `${dir}/${sha1(url)}`;
        const cors = {
          'access-control-allow-origin': req.headers.origin || '*',
          'access-control-allow-headers': '*',
          'access-control-allow-methods': '*',
        };
        if (req.method === 'OPTIONS') return res.writeHead(204, cors).end();
        try {
          let m = cacheRead(file);
          if (!m) {
            if (req.method !== 'GET') return res.writeHead(404, cors).end();
            const r = await fetch(url, { signal: AbortSignal.timeout(60000) });
            m = { url, status: r.status, headers: stripHeaders(Object.fromEntries(r.headers), ['connection']) };
            cacheWrite(file, m, Buffer.from(await r.arrayBuffer()));
          }
          const headers = Object.fromEntries(
            Object.entries({ ...m.headers, ...cors, date: new Date().toUTCString() }).filter(
              ([h]) => !h.startsWith(':') && !/^(set-cookie|age|keep-alive|connection)$/.test(h),
            ),
          );
          let body = fs.readFileSync(file + '.bin');
          if (
            !/^(image\/|binary\/)/.test(String(headers['content-type'] || '')) &&
            /gzip/.test(req.headers['accept-encoding'] || '') &&
            body.length > 256
          ) {
            body = gz.get(file) ?? gz.set(file, zlib.gzipSync(body, { level: 6 })).get(file);
            headers['content-encoding'] = 'gzip';
          }
          res
            .writeHead(m.status, { ...headers, 'content-length': body.length })
            .end(req.method === 'HEAD' ? undefined : body);
        } catch (e) {
          res.writeHead(504, cors).end(String(e));
        }
      },
    )
    .listen(Number(port), '127.0.0.1');
}

await runCmd(
  {
    station3d: cmdStation3d,
    ar: cmdAr,
    'map-load': cmdMapLoad,
    platforms: cmdPlatforms,
    places: cmdPlaces,
    tilt: cmdTilt,
    buildings: cmdBuildings,
    'replay-server': cmdReplayServer,
  },
  'tools/perf/benches.mjs',
);
