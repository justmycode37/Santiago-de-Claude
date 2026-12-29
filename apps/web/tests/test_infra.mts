// Infrastructure & data-format tests: engine RPC, gRPC-Web, platform-pack, map-places, osm_pbf, hosts, dev/build, announce, bar-targets, i18n.
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { execFileSync, spawnSync } from 'node:child_process';
import { Readable } from 'node:stream';
import { mock } from 'node:test';
import { fileURLToPath } from 'node:url';
import { Code } from '@connectrpc/connect';
import { requestHeader } from '@connectrpc/connect/protocol-grpc-web';
import { CODE, REQUEST_HEADERS, coord } from '../src/kante-api.ts';
import { PlatformIndex, packPlatforms, stopMode, stopName, unpackPlatforms } from '../src/platform-pack.ts';
import { gunzip } from '../src/inflate.ts';
import { platformKey, snapTo } from '../src/util.ts';
import { rowsOfTile, tileFile, tileFileName } from '../src/places.ts';
import { barTargets, TARGET, type BarSpan, type BarTarget } from '../src/geom2d.ts';
import { nearbyServices } from '../src/engine-departures.ts';
import { rideStopLabel, stopZoom } from '../src/geo.ts';
import { webChecks } from '../../../tools/pr-checks.mts';
import { serve } from '../scripts/dev.mts';
import { bundle, platformsBin } from '../scripts/build.mts';
import {
  ROOT,
  SRC_URL,
  WEB,
  assert,
  deepEq,
  eq,
  finish,
  group,
  loadMod,
  test,
  testAsync,
  tick,
  withGlobals,
  withMocks,
} from './test-util.mts';

const throws = (fn: () => void) => {
  try {
    return (fn(), false);
  } catch {
    return true;
  }
};
const withTimers = (apis: ('setTimeout' | 'Date')[], fn: () => Promise<void>) => (
  mock.timers.enable({ apis }), fn().finally(() => mock.timers.reset())
);

group('Engine RPC, gRPC-Web & screen-reader announce');
test('gRPC-Web status codes and request headers match Connect', () => {
  for (const [name, n] of Object.entries(CODE)) eq(Code[name as keyof typeof Code], n, name);
  deepEq(REQUEST_HEADERS, Object.fromEntries(requestHeader(true, undefined, undefined, false)));
});

await testAsync('engine call(), NaN refusal, retry window, lazy load failures & timeouts', async () => {
  const st = { sent: 0, up: true, hang: false, loading: 'ok' as 'ok' | 'offline' | 'updated' | 'slow' };
  const asked: { url: string; headers: Record<string, string> }[] = [],
    held: (() => void)[] = [];
  const frame = (f: number, b: Uint8Array) => [
    f,
    ...new Uint8Array(new Uint32Array([b.length]).buffer).reverse(),
    ...b,
  ];
  const answer = new Uint8Array([
    ...frame(0, new Uint8Array()),
    ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n')),
  ]);
  const bernQ = { q: 'Bern', near: coord([7.44, 46.95]) },
    nanQ = { q: 'Bern', near: coord([NaN, NaN]) };
  const box = (lon: number) => ({
      $typeName: 'kante.v1.BBox',
      southWest: coord([lon, 46.9]),
      northEast: coord([7.5, 47]),
    }),
    okBox = box(7.4);
  class LoadError extends Error {
    failure = '';
  }
  const fetchMock = async (url: unknown, init?: RequestInit) => {
    st.sent++;
    asked.push({ url: String(url), headers: Object.fromEntries(new Headers(init?.headers)) });
    if (st.hang)
      return new Promise((_, no) =>
        init?.signal?.addEventListener('abort', () => no(new DOMException('aborted', 'AbortError'))),
      );
    if (!st.up) throw new TypeError('Failed to fetch');
    return new Response(answer, { headers: { 'content-type': 'application/grpc-web+proto' } });
  };
  await withGlobals(
    { location: { search: '?kante=http://localhost:1' }, window: { APP_CONFIG: {} }, fetch: fetchMock },
    () =>
      withMocks(
        [
          [
            'lazy.ts',
            {
              LoadError,
              load: (_b: string, part: () => Promise<unknown>) =>
                st.loading === 'ok'
                  ? part()
                  : st.loading === 'slow'
                    ? new Promise((ok) => held.push(() => ok(part())))
                    : Promise.reject(
                        Object.assign(new LoadError('Could not load engine-rpc'), { failure: st.loading }),
                      ),
              reloadNote: (e: unknown, a: string) =>
                e instanceof LoadError && e.failure !== 'offline' ? `Reload the page ${a}.` : null,
            },
            SRC_URL,
          ],
        ],
        async () => {
          const fresh = async (tag: string) => (await import(new URL(`engine.ts?${tag}`, SRC_URL).href)).KANTE;
          const KANTE = await fresh('init'),
            realNow = Date.now;
          const reason = (p: Promise<unknown>) =>
            p.then(
              () => 'answered',
              (e) => `${KANTE.failure(e)} ${(e as { code?: number }).code ?? ''} ${(e as Error).message}`,
            );
          const ask = (k: typeof KANTE, patch?: Partial<typeof st>, req = bernQ) => (
            patch && Object.assign(st, patch), reason(k.search(req))
          );
          const readyOk = async (k: typeof KANTE, f?: boolean) => !!(await k.ready(f)) && k.ok();
          const drain = async () => {
            for (let i = 0; i < 5; i++) await Promise.resolve();
          };
          const abortStream = (k: typeof KANTE, ac = new AbortController()) =>
            ((p) => (ac.abort(), p))(k.streamVehicles(okBox, ac.signal, true).next());
          let skew = 0;
          const withNow = (fn: () => Promise<void>, off = 0) => (
            (skew = off),
            (Date.now = () => realNow() + skew),
            fn().finally(() => {
              Date.now = realNow;
            })
          );
          const availAt = (s: number) => ((skew = s), KANTE.available());
          deepEq(asked[0].headers, Object.fromEntries(requestHeader(true, undefined, undefined, false)));
          const metaOk = st.sent === 1 && asked[0].url === 'http://localhost:1/kante.v1.Engine/GetMeta';
          await tick(50);
          const waitCli = !KANTE.ok();
          KANTE.load();
          const initOk = metaOk && waitCli && (await readyOk(KANTE)) && KANTE.available() && st.sent === 1;
          const nanOk =
            (await ask(KANTE, { sent: 0 }, nanQ)).startsWith('refused 3 ') &&
            st.sent === 0 &&
            KANTE.available() &&
            (await reason(KANTE.streamVehicles(box(NaN), new AbortController().signal, true).next())).startsWith(
              'refused 3 ',
            ) &&
            KANTE.available() &&
            st.sent === 0;
          assert(
            initOk &&
              nanOk &&
              (await ask(KANTE, { up: false })).startsWith('down ') &&
              st.sent === 1 &&
              !KANTE.available(),
            'GetMeta, NaN & down',
          );
          await withNow(async () => {
            const w1 = !availAt(KANTE.RETRY_MS - 1000) && availAt(KANTE.RETRY_MS) && KANTE.available();
            await ask(KANTE, undefined, nanQ);
            const w2 =
              KANTE.available() &&
              (await reason(KANTE.formation('SBBP', '2026-11-24', '1'))).startsWith('down ') &&
              KANTE.available();
            await abortStream(KANTE).catch(() => null);
            const w3 = KANTE.available(),
              pRetry = ask(KANTE);
            const w4 =
              !KANTE.available() &&
              (await pRetry).startsWith('down ') &&
              !KANTE.available() &&
              !availAt(2 * KANTE.RETRY_MS - 1000) &&
              availAt(2 * KANTE.RETRY_MS) &&
              (await ask(KANTE, { up: true })) === 'answered' &&
              KANTE.available();
            await ask(KANTE, { up: false });
            const w5 = availAt(skew - 60000),
              tFixed = Date.now(),
              before = st.sent,
              ac2 = new AbortController();
            [Date.now, st.hang] = [() => tFixed, true];
            const sp2 = KANTE.streamVehicles(okBox, ac2.signal, true)
              .next()
              .catch(() => null);
            for (let i = 0; i < 20 && st.sent === before; i++) await tick();
            st.hang = false;
            const hold = st.sent > before && !KANTE.available(),
              r3 = await ask(KANTE);
            ac2.abort();
            await sp2;
            assert(
              w1 && w2 && w3 && w4 && w5 && hold && r3.startsWith('down ') && !KANTE.available(),
              'retry & concurrent abort',
            );
          });
          st.up = true;
          const [kOff, kUpd] = await Promise.all([fresh('offline'), fresh('updated')]),
            reloads: string[] = [];
          const offOk =
            (await ask(kOff, { loading: 'offline' })).startsWith('down ') &&
            !kOff.available() &&
            (await ask(kOff, { loading: 'ok' })) === 'answered' &&
            kOff.available();
          await withGlobals({ scriptFailed: (src: string) => reloads.push(src) }, async () => {
            assert(
              offOk &&
                /^down .*Reload the page/.test(await ask(kUpd, { loading: 'updated' })) &&
                kUpd.available() &&
                reloads.length === 1 &&
                reloads[0].includes('engine.ts'),
            );
          });
          st.loading = 'ok';
          const kSlow = await fresh('slow');
          await withTimers(['setTimeout'], async () => {
            const p = ask(kSlow, { loading: 'slow' });
            mock.timers.tick(7999);
            const waited = await Promise.race([p.then(() => false), drain().then(() => true)]);
            mock.timers.tick(1);
            const timed = /^down .*still loading/.test(await p) && kSlow.available();
            const ended = await abortStream(kSlow).then(
              (x: IteratorResult<unknown>) => (x.done ? 'ended' : 'answered'),
              () => 'threw',
            );
            kSlow.load();
            await drain();
            mock.timers.tick(9000);
            assert(
              waited && timed && ended === 'ended' && (await kSlow.ready()) === null && !kSlow.ok(),
              'slow load & timeout',
            );
          });
          const beforeDone = ((st.loading = 'ok'), st.sent);
          held.splice(0).forEach((d) => d());
          const reused = (await readyOk(kSlow, true)) && st.sent === beforeDone,
            kOld = await fresh('old');
          await withNow(async () => {
            const b = st.sent;
            kOld.load();
            assert(reused && (await readyOk(kOld)) && st.sent === b + 1, 'reused & stale startup meta');
          }, 30000);
          const planEnds = async (vias: number, ms: number) => {
            const p = reason(kOld.plan({ via: Array.from({ length: vias }, () => ({ stayS: 0 })) }, true)).then((r) =>
              /too slow/.test(r) ? 'too slow' : r,
            );
            for (let i = 0, was = st.sent; i < 50 && st.sent === was; i++) await drain();
            mock.timers.tick(ms - 1);
            const early = await Promise.race([p, new Promise((go) => setImmediate(go, 'waiting'))]);
            mock.timers.tick(1);
            return [early, await p];
          };
          await withTimers(['setTimeout'], async () => {
            st.hang = true;
            deepEq(
              [await planEnds(0, 15000), await planEnds(1, 15000), await planEnds(2, 30000)],
              Array(3).fill(['waiting', 'too slow']),
              'a plan through several vias may take 30 s',
            );
            st.hang = false;
          });
          const bOff = ((st.up = false), st.sent),
            kStartOff = await fresh('started-offline');
          await tick(10);
          st.up = true;
          kStartOff.load();
          assert((await readyOk(kStartOff)) && st.sent === bOff + 2, 'startup offline retried');
        },
      ),
  );
});

await testAsync(
  'a time limit that fires late, the page having stood still, leaves a moment to read an answer that has come',
  async () => {
    const frame = (f: number, b: Uint8Array) => [f, 0, 0, 0, b.length, ...b];
    const answer = new Uint8Array([
      ...frame(0, new Uint8Array()),
      ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n')),
    ]);
    let clock = 0,
      sent = 0,
      come = () => {},
      loaded = () => {},
      isHeld = false;
    const fetchMock = (_: unknown, init?: RequestInit) =>
      new Promise((ok, no) => {
        sent++;
        come = () => ok(new Response(answer, { headers: { 'content-type': 'application/grpc-web+proto' } }));
        init?.signal?.addEventListener('abort', () => no(new DOMException('aborted', 'AbortError')));
      });
    const settled = async () => {
      for (let i = 0; i < 10; i++) await new Promise((r) => setImmediate(r));
    };
    const pass = (ms: number, by = ms) => {
      clock += by;
      mock.timers.tick(ms);
    };
    await withGlobals(
      {
        location: { search: '?kante=http://localhost:1' },
        window: { APP_CONFIG: {} },
        fetch: fetchMock,
        performance: { now: () => clock },
      },
      () =>
        withMocks(
          [
            [
              'lazy.ts',
              {
                LoadError: class extends Error {},
                reloadNote: () => null,
                load: (_: string, part: () => Promise<unknown>) =>
                  isHeld
                    ? new Promise<void>((ok) => {
                        loaded = ok;
                      }).then(part)
                    : part(),
              },
              SRC_URL,
            ],
          ],
          async () => {
            const { KANTE } = await import(new URL('engine.ts?late', SRC_URL).href),
              { KANTE: held } = await import(new URL('engine.ts?late-client', SRC_URL).href);
            await import(new URL('engine-rpc.ts', SRC_URL).href);
            const ask = async (K: typeof KANTE = KANTE) => {
              const said = { is: 'waiting' },
                before = sent;
              void K.search({ q: 'Bern' }).then(
                () => {
                  said.is = 'answered';
                },
                (e: Error) => {
                  said.is = e.message;
                },
              );
              await settled();
              eq(sent - before, isHeld ? 0 : 1);
              return said;
            };
            const after = async (said: { is: string }, ...step: [number, number?]) => {
              pass(...step);
              await settled();
              return said.is;
            };
            await withTimers(['setTimeout'], async () => {
              const had = await ask(); // 3 s, and the page stands still until 3.5 s
              const late = await after(had, 3000, 3500);
              come();
              await settled();
              deepEq([late, had.is], ['waiting', 'answered'], 'late, the answer there');
              const none = await ask();
              deepEq(
                [await after(none, 3000, 9000), await after(none, 999), await after(none, 1)],
                ['waiting', 'waiting', 'engine: too slow'],
                'late, no answer',
              );
              const usual = await ask();
              deepEq([await after(usual, 2999), await after(usual, 1)], ['waiting', 'engine: too slow'], 'on time');
              isHeld = true;
              const client = await ask(held); // 3 s and 5 s for its client
              const stood = await after(client, 8000, 9000);
              isHeld = false;
              loaded();
              await settled();
              come();
              await settled();
              deepEq([stood, client.is], ['waiting', 'answered'], 'the same for its client');
            });
          },
        ),
    );
  },
);

await testAsync('announce: part-by-part translation, timeout fallback & missing APP_LANG', async () => {
  const srSay = { textContent: '' },
    asked: string[] = [];
  const DE: Record<string, string> = {
    '3 of 5.': '3 von 5.',
    'Turn left': 'Links abbiegen',
    'No results': 'Keine Ergebnisse',
  };
  type Lang = { say(t: string, cb: (s: string) => void): void } | undefined;
  const full: Lang = { say: (t, cb) => (asked.push(t), setTimeout(() => cb(DE[t] ?? t), t === '3 of 5.' ? 50 : 10)) };
  const cases: [Lang, string | string[], [number, string | null, string?][]][] = [
    [
      full,
      ['3 of 5.', 'Turn left'],
      [
        [130, '', '3 of 5.|Turn left'],
        [60, '3 von 5. Links abbiegen'],
        [3000, '3 von 5. Links abbiegen'],
      ],
    ],
    [
      full,
      'No results',
      [
        [130, null],
        [20, 'Keine Ergebnisse', 'No results'],
      ],
    ],
    [
      { say() {} },
      ['3 of 5.', 'Turn left'],
      [
        [200, ''],
        [2000, '3 of 5. Turn left'],
      ],
    ],
    [
      {
        say(t, cb) {
          if (t === 'Turn left') setTimeout(() => cb(DE[t]), 10);
        },
      },
      ['4 of 5.', 'Turn left'],
      [
        [200, null],
        [2000, '4 of 5. Links abbiegen'],
      ],
    ],
    [undefined, ['', 'Turn right'], [[200, 'Turn right']]],
  ];
  await withGlobals(
    { document: { getElementById: (id: string) => (id === 'srSay' ? srSay : null) }, APP_LANG: undefined },
    () =>
      withTimers(['setTimeout', 'Date'], async () => {
        const { announce } = await loadMod('announce.ts', SRC_URL);
        for (const [l, inp, steps] of cases) {
          [asked.length, (globalThis as Record<string, unknown>).APP_LANG] = [0, l];
          announce(inp);
          for (const [ms, want, wantAsked] of steps) {
            mock.timers.tick(ms);
            if (want !== null) eq(srSay.textContent, want);
            if (wantAsked !== undefined) eq(asked.join('|'), wantAsked);
          }
        }
      }),
  );
});

group('Binary & tile data formats');
test('platforms.bin pack/unpack, PlatformIndex parity, determinism & gunzip', () => {
  const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
  vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'data/stops/platforms.js'), 'utf8'), sandbox);
  const data = sandbox.window.PLATFORM_DATA!,
    packed = packPlatforms(data),
    pack = unpackPlatforms(packed)!,
    stops = Object.entries(data.stops);
  const edges = stops.reduce((n, [, [, , es]]) => n + es.length, 0),
    MODES: Record<string, string> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
  const edgesOf = (raw: PlatformData['stops'][string][2]) =>
    Array.from(raw, ([x, y, ref = '', bearing = null, level = null, src]) => ({
      ref: ref || '',
      key: platformKey(ref),
      bearing,
      recordedBearing: bearing != null && !src,
      level,
      ll: [x / 1e5, y / 1e5],
    }));
  const okStops = stops.every(
    ([id, [name, mode, es]], s) =>
      String(pack.uic[s]) === id &&
      stopName(pack, s) === name &&
      stopMode(pack, s) === mode &&
      pack.first[s + 1] - pack.first[s] === es.length &&
      es.every(([x, y, ref = '', bearing = null, level = null], i) => {
        const e = pack.first[s] + i,
          b = pack.bearing[e] < 0 ? null : pack.bearing[e];
        return (
          pack.x[e] === x &&
          pack.y[e] === y &&
          pack.refNames[pack.ref[e]] === (ref || '') &&
          b === bearing &&
          (pack.level.get(e) ?? null) === level
        );
      }),
  );
  const index = new PlatformIndex(),
    fresh = new PlatformIndex();
  const emptyOk = index.size === 0 && index.get('8507000') === undefined && ![...index].length;
  index.load(pack);
  fresh.load(pack);
  const keys = [...index].map(([id]) => id),
    bern = index.get('8507000')!,
    zug = fresh.get('8502204')!,
    [zn, zm, zr] = data.stops['8502204'];
  deepEq(
    [keys, [...index].map(([id]) => id), { ...zug }, JSON.parse(JSON.stringify(zug)), structuredClone(zug).edges],
    [
      stops.map(([id]) => id),
      keys,
      { name: zug.name, mode: zug.mode, edges: zug.edges },
      { name: zn, mode: MODES[zm] || 'bus', edges: edgesOf(zr) },
      zug.edges,
    ],
  );
  zug.edges = [];
  const t = unpackPlatforms(
    packPlatforms({
      date: '2026-01-01',
      stops: {
        8500002: ['B', 'c', [[700000, 4600000]]],
        8500001: [
          'A, Süd',
          'm',
          [
            [812345, 4712345, 'C', 0, -1.5],
            [812340, 4712350, '', 359, null, 'b'],
            [700001, 4600001, 'Gleis 7', null, 2],
          ],
        ],
      },
    }),
  )!;
  const zipped = platformsBin(),
    flip = Buffer.from(zipped);
  flip[flip.length >> 1] ^= 0x10;
  const badBins = [
    Object.assign(packed.slice(), { 3: 49 }),
    new Uint8Array(3),
    packed.subarray(0, packed.length - 1),
    Uint8Array.from([...packed, 0]),
    Object.assign(packed.slice(), { 8: 0x5b }),
  ];
  const sample = Buffer.from(
    'Gleis 7, Gleis 7, Gleis 7 — Bern, Bahnhof; '.repeat(500) +
      Array.from({ length: 3000 }, (_, i) => (i * 7919) % 251).join(),
  );
  assert(
    !!pack &&
      pack.uic.length === stops.length &&
      okStops &&
      pack.first[stops.length] === edges &&
      pack.date === data.date &&
      emptyOk &&
      JSON.stringify([pack.sectors, pack.tramMarks]) === JSON.stringify([data.sectors, data.tramMarks]) &&
      index.size === stops.length &&
      stops.every(([id, [name, m, raw]]) => {
        const got = index.get(id)!;
        return (
          index.has(id) &&
          got.name === name &&
          got.mode === (MODES[m] || 'bus') &&
          JSON.stringify(got.edges) === JSON.stringify(edgesOf(raw))
        );
      }) &&
      bern === index.get('8507000') &&
      bern.edges === bern.edges &&
      [...index].every(([id, st]) => st === index.get(id)) &&
      fresh.get('8502204')!.edges.length === 0 &&
      ['08507000', '8507000.0', ' 8507000', '', 'abc', '1', '99999999'].every(
        (id) => !index.has(id) && index.get(id) === undefined,
      ) &&
      [...t.uic].join() === '8500001,8500002' &&
      [0, 1].map((s) => stopName(t, s)).join('|') === 'A, Süd|B' &&
      t.nameAt.length === 3 &&
      [...t.x].join() === '812345,812340,700001,700000' &&
      [...t.y].join() === '4712345,4712350,4600001,4600000' &&
      [...t.bearing].join() === '0,359,-1,-1' &&
      [...t.ref].map((r) => t.refNames[r]).join('|') === 'C||Gleis 7|' &&
      [...t.recorded].join() === '1,0,0,0' &&
      t.level.get(0) === -1.5 &&
      t.level.get(2) === 2 &&
      !t.level.has(1) &&
      !t.sectors &&
      !t.tramMarks &&
      Buffer.from(packPlatforms(data)).equals(Buffer.from(packed)) &&
      zipped.equals(platformsBin()) &&
      zipped.length < 500_000 &&
      badBins.every((b) => !unpackPlatforms(b)) &&
      Buffer.from(gunzip(zipped)).equals(Buffer.from(packed)) &&
      [0, 1, 6, 9].every((level) => Buffer.from(gunzip(zlib.gzipSync(sample, { level }))).equals(sample)) &&
      gunzip(zlib.gzipSync(Buffer.alloc(0))).length === 0 &&
      [Uint8Array.from([1, 2, 3]), zipped.subarray(0, zipped.length - 9), flip].every((gz) => throws(() => gunzip(gz))),
    'platforms & gunzip',
  );
});

test('map-places columnar tiles roundtrip and repository tile integrity', () => {
  const rows: MapPlaceRow[] = [
    [7.439122, 46.948833, 3, 'Apotheke Bahnhof', { a: 'Bahnhofplatz 10, 3011 Bern', h: 'Mo-Fr 07:00-20:00', w: 'yes' }],
    [7.43, 46.95, 3, 0],
    [8.540212, 46.000001, 3, 'Löwen', { u: 'https://example.ch/', s: 2 }],
    [-0.000001, 47.5, 0, 0, { a: 'Weg 1', c: 1, e: 1 }],
    [7.1, 45.9, 7, 'Bank', { h: '24/7' }],
  ];
  const file = tileFile('abc', rows),
    badRows = [
      [7.1234567, 46, 0, 0],
      [7.1, 46, 0, 0, {}],
      [7.1, 46, 0, 0, { a: undefined }],
      [7.1, 46, 0],
      [7.1, 46, 0, null],
    ];
  const muts: ((f: MapPlaceTileFile) => void)[] = [
    (f) => f.y.pop(),
    (f) => f.n.pop(),
    (f) => f.c[1]--,
    (f) => f.c[1]++,
    (f) => f.c.pop(),
    (f) => (f.d.a![0][1] = 99),
    (f) => (f.d.a![0][1] = 0),
    (f) => f.d.a![1].pop(),
  ];
  const dir = path.join(ROOT, 'data/map-places'),
    index = JSON.parse(fs.readFileSync(path.join(dir, 'index.json'), 'utf8')) as MapPlacesIndex;
  deepEq(
    [rowsOfTile(JSON.parse(JSON.stringify(file))), file.c.join(), file.d.a, rowsOfTile(tileFile('abc', []))],
    [
      rows,
      '3,3,0,1,7,1',
      [
        [0, 3],
        ['Bahnhofplatz 10, 3011 Bern', 'Weg 1'],
      ],
      [],
    ],
  );
  assert(
    badRows.every((r) => throws(() => tileFile('abc', [r as MapPlaceRow]))) &&
      rowsOfTile({ v: 'abc', rows } as unknown as MapPlaceTileFile) === null &&
      muts.every((fn) => ((f) => (fn(f), rowsOfTile(f) === null))(structuredClone(file))) &&
      fs.readdirSync(dir).length === index.tiles.length + 1 &&
      index.tiles.every(([key, , , , , count]) => {
        const text = fs.readFileSync(path.join(dir, tileFileName(key)), 'utf8'),
          tile = JSON.parse(text) as MapPlaceTileFile,
          back = rowsOfTile(tile);
        return (
          !!back && back.length === count && tile.v === index.version && JSON.stringify(tileFile(tile.v, back)) === text
        );
      }),
    'map-places integrity',
  );
});

group('Repo checks, dev server, bundle hashing & osm_pbf.py');
test('PRs run the site build and tests only where needed', () => {
  const neither = { build: false, check: false },
    tests = { build: false, check: true },
    both = { build: true, check: true };
  deepEq(webChecks(['AGENTS.md', 'apps/ios/docs/architecture.md', 'docs/repository.md']), neither);
  deepEq(webChecks(['apps/ios/Santiago/Home.swift', 'apps/android/app/Home.kt', 'apps/ios/scripts/dev.sh']), neither);
  for (const file of [
    'apps/ios/Santiago/Design/Palette.swift',
    'apps/ios/Santiago/World/Model/GroundStyle.swift',
    'apps/ios/Santiago/Resources/Data/Map/ground-colours.json',
    'apps/ios/scripts/swift-texts.mjs',
    'apps/android/tools/community-catalog.mjs',
    'apps/android/app/src/main/kotlin/app/omniroute/santiago/community/PlaceCatalog.kt',
    'apps/web/tests/test_infra.mts',
    'tools/shared.mts',
  ])
    deepEq(webChecks([file]), tests, file);
  const native = Array.from({ length: 400 }, (_, i) => `apps/android/${i}.kt`);
  for (const file of [
    'apps/web/src/places.ts',
    'data/models/hf/NOTICE.md',
    'shared/catalogs/events.mts',
    'package.json',
    'new/input',
  ])
    deepEq(webChecks([...native, file]), both, file);
});

test('external host allowlist, i18n dictionaries & bar-targets', () => {
  const ALLOWED = new Set(
    (
      'vectortiles.geo.admin.ch tiles.mapterhorn.com 3d.geo.admin.ch translate.googleapis.com upload.wikimedia.org thumb.wikimedia.org unpkg.com ' +
      'photon.komoot.io api.openstreetmap.org www.wikidata.org api3.geo.admin.ch wmts.geo.admin.ch transport.opendata.ch liftradar.eu www.w3.org www.openstreetmap.org ' +
      'www.swisstopo.admin.ch mapterhorn.com commons.wikimedia.org creativecommons.org api.panoramax.xyz www.mapillary.com github.com www.sbb.ch www.stadt-zuerich.ch ' +
      'www.stadlerrail.com www.bvb.ch www.bernmobil.ch sbv-fsa.ch www.vd.ch www.tpg.ch www.t-l.ch www.speakout-zueri.ch www.sob.ch www.blt.ch gz-zh.ch aoz.ch maplibre.org'
    ).split(' '),
  );
  const srcDir = path.join(ROOT, 'apps/web/src'),
    found = new Set<string>();
  const files = [
    ...[srcDir, path.join(ROOT, 'shared/catalogs'), path.join(ROOT, 'shared/lines')].flatMap((dir) =>
      fs
        .readdirSync(dir, { recursive: true, encoding: 'utf8' })
        .filter((f) => /\.m?ts$/.test(f) && !/^gen[\\/]/.test(f))
        .map((f) => path.join(dir, f)),
    ),
    ...fs
      .readdirSync(WEB)
      .filter((f) => f.endsWith('.html'))
      .map((f) => path.join(WEB, f)),
  ];
  for (const f of files)
    for (const m of fs.readFileSync(f, 'utf8').matchAll(/https?:\/\/([a-z0-9.-]+\.[a-z]{2,})/gi))
      found.add(m[1].toLowerCase());
  const unlisted = [...found].filter((h) => !ALLOWED.has(h)),
    stale = [...ALLOWED].filter((h) => !found.has(h));
  const LANGS = ['de', 'fr', 'it'] as const,
    holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();
  const dicts = Object.fromEntries(
    LANGS.map((l) => [l, JSON.parse(fs.readFileSync(path.join(ROOT, 'shared/i18n', `${l}.json`), 'utf8'))]),
  ) as Record<(typeof LANGS)[number], Record<string, string>>;
  assert(!unlisted.length && !stale.length, `hosts mismatch: unlisted=${unlisted.join()} stale=${stale.join()}`);
  assert(
    LANGS.every(
      (l) =>
        Object.entries(dicts[l]).every(([en, t]) => typeof t === 'string' && t.trim() && holes(en) === holes(t)) &&
        Object.keys(dicts[l]).every(
          (en) =>
            en === en.trim() &&
            !/(?<![\p{L}\d{])\d+(?![\p{L}\d}])/u.test(en.replace(/\{\d+\}/g, '')) &&
            !(en.match(/\{\d+\}/g) || []).some((x, i) => x !== `{${i + 1}}`),
        ) &&
        ['{1} m', '{1} km', '{1} min'].every((en) => !dicts[l][en] || dicts[l][en] === en) &&
        ['Walk to', 'Change to', 'Arrive at', 'The way to', '{1} m to', '{1} km to'].every((en) => !!dicts[l][en]),
    ) && Object.values(dicts.de).every((t) => !t.includes('ß')),
    'i18n dicts',
  );
  const JOIN = [
    'Join this trip',
    'Where do you start?',
    'You can’t catch their trains from here',
    'More ways to meet',
    'together',
    'Together from',
  ];
  const wording = ['app/sheet-content.ts', 'app/journey-nav.ts', 'app/pill.ts']
    .map((f) => fs.readFileSync(path.join(srcDir, f), 'utf8'))
    .join('\n');
  deepEq(
    JOIN.filter((en) => !wording.includes(`${en}'`) || LANGS.some((l) => !dicts[l][en])),
    [],
    'joining a trip: as the app says it, in each language',
  );
  for (const [en, de, fr, it] of [
    ['Arrive by', 'Ankunft bis', 'Arrivée avant', 'Arrivo entro'],
    ['Leave now', 'Jetzt', 'Maintenant', 'Adesso'],
    ['{1} change', '{1} Umstieg', '{1} correspondance', '{1} cambio'],
    ['{1} changes', '{1} Umstiege', '{1} correspondances', '{1} cambi'],
    ['Bay', 'Kante', 'Quai', 'Corsia'],
    ['Change to Bay C', 'Umsteigen auf Kante C', 'Correspondance au quai C', 'Cambio alla corsia C'],
    ['Maximum walk', 'Maximaler Fussweg', 'Trajet à pied maximal', 'Percorso a piedi massimo'],
    ['Step-free', 'Stufenlos', 'Sans marches', 'Senza gradini'],
    ['Ticket', 'Billett', 'Billet', 'Biglietto'],
    ['Platform', 'Gleis', 'Voie', 'Binario'],
  ] as const)
    eq([dicts.de[en], dicts.fr[en], dicts.it[en]], [de, fr, it], en);
  const g = (w: number): [BarSpan['kind'], number] => ['gap', w],
    r = (w: number): [BarSpan['kind'], number] => ['ride', w];
  const spans = (ps: [BarSpan['kind'], number][]): BarSpan[] => {
    let x = 6;
    return ps.map(([kind, w]) => ({ kind, x0: x, x1: (x += w) }));
  };
  const sound = (t: BarTarget[], W: number) =>
    t[0].lo === 0 &&
    t.at(-1)!.hi === W &&
    t.every((z, i) => i === 0 || Math.abs(z.lo - t[i - 1].hi) < 1e-9) &&
    (t.every((z) => z.hi - z.lo >= TARGET - 1e-9) || t.length === 1);
  const f = 100 / (17 + 26 * 5 + 16 * 4 + 17),
    p5 = [g(17 * f), ...Array.from({ length: 5 }, (_, k) => [r(26 * f), g((k < 4 ? 16 : 17) * f)]).flat()];
  for (const [ps, W, chk] of [
    [
      [g(17), r(40), g(16), r(30), g(16), r(34), g(17)],
      182,
      (t: BarTarget[]) => t.every((z) => z.kind === 'ride') && t.length === 3,
    ],
    [[g(80), r(30), g(16), r(33), g(11)], 182, (t: BarTarget[]) => t[0].kind === 'gap' && t.length === 3],
    [
      p5,
      112,
      (t: BarTarget[]) =>
        t.filter((z) => z.kind === 'ride').reduce((a, z) => a + z.parts.length, 0) === 5 && t.length === 2,
    ],
    [[r(30)], 42, (t: BarTarget[]) => t.length === 1],
    [[g(100)], 112, (t: BarTarget[]) => t.length === 1 && t[0].kind === 'gap'],
  ] as [[BarSpan['kind'], number][], number, (t: BarTarget[]) => boolean][])
    assert(((t) => sound(t, W) && chk(t))(barTargets(spans(ps), W)), `barTargets ${W}`);
});

test('travel UI: nearbyServices, stopZoom, rideStopLabel & snapTo', () => {
  const dep = (time: number, headsign: string, cancelled = false) => ({
    time,
    headsign,
    cancelled,
    shown: { category: 'S', number: '1' },
  });
  const board = [
    dep(9, 'Past'),
    dep(10, 'Bern', true),
    dep(11, 'Bern'),
    dep(12, 'Bern'),
    dep(13, 'Thun'),
    dep(14, 'Fribourg'),
    dep(15, 'Neuchâtel'),
  ];
  const tram: LngLat[] = [
      [8.554, 47.377],
      [8.552, 47.375],
      [8.549, 47.377],
    ],
    rail: LngLat[] = [
      [8.54, 47.378],
      [8.05, 47.39],
      [7.44, 46.948],
    ];
  const pos = { low: 720, mid: 380, full: 60 };
  deepEq(
    [
      [...nearbyServices(board, 10).values()].map((d) => d.time),
      [...nearbyServices(board, 12).values()].map((d) => d.time),
      nearbyServices(board, 16).size,
    ],
    [[10, 11, 13, 14], [12, 13, 14, 15], 0],
  );
  assert(
    stopZoom(rail, 0) <= 7 &&
      stopZoom(tram, 0) > 9 &&
      stopZoom(tram, 1) > stopZoom(tram, 0) &&
      stopZoom(tram, 1) <= 14 &&
      Number.isFinite(stopZoom([tram[0], tram[0], tram[2]], 1)),
    'stopZoom',
  );
  for (const [a, b, c, want] of [
    ['Zürich, ETH', 'Zürich, Voltastrasse', 'Zürich, Platte', 'Platte'],
    ['Zürich, ETH', 'Zürich, Voltastrasse', undefined, 'Voltastrasse'],
    ['Bern, Bahnhof', 'Zürich, Bahnhof', undefined, 'Zürich, Bahnhof'],
    ['Bern, Bahnhof', 'Bern, Bahnhof', 'Muri, Bahnhof', 'Muri, Bahnhof'],
  ] as const)
    eq(rideStopLabel(a, b, c), want, `rideStopLabel ${b}`);
  for (const [p, cur, y, v, want] of [
    [pos, 'low', 690, -0.8, 'mid'],
    [pos, 'low', 106, -0.8, 'full'],
    [pos, 'full', 80, 0.8, 'mid'],
    [pos, 'mid', 320, -0.1, 'mid'],
    [{ ...pos, mid: pos.low }, 'low', 700, -0.8, 'full'],
  ] as const)
    eq(snapTo(p, cur, y, v), want, `snapTo ${cur} ${y}`);
});

await testAsync('dev server safety & bundle MapLibre hash sensitivity', async () => {
  const parent = fs.mkdtempSync(path.join(os.tmpdir(), 'dev-serve-')),
    dir = path.join(parent, 'dist');
  for (const [rel, txt] of [
    ['dist/a.js', 'let a = 1;\n'],
    ['dist-other/secret.txt', 'no\n'],
  ]) {
    fs.mkdirSync(path.dirname(path.join(parent, rel)), { recursive: true });
    fs.writeFileSync(path.join(parent, rel), txt);
  }
  const server = http.createServer(serve(dir));
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as { port: number }).port;
  const get = (p: string) =>
    new Promise<number | string>((res) =>
      http
        .get(
          { host: '127.0.0.1', port, path: p, agent: false },
          (r) => (r.resume(), r.on('end', () => res(r.statusCode!)), r.on('error', (e) => res(e.message))),
        )
        .on('error', (e) => res(e.message)),
    );
  try {
    for (const [p, want] of [
      ['/a.js', 200],
      ['/nothing.js', 404],
      ['/%E0%A4%A', 400],
    ] as const)
      eq(await get(p), want, p);
    const nul = await get('/%00');
    assert(nul === 400 || nul === 404, `NUL status ${nul}`);
    for (const p of [
      '/a%00b.js',
      '/%2f..%2fdist-other%2fsecret.txt',
      '/%5c..%5cdist-other%5csecret.txt',
      '/..%2fdist-other%2fsecret.txt',
    ])
      assert((await get(p)) !== 200, p);
    eq(await get('/a.js'), 200);
    const orig = fs.createReadStream;
    fs.createReadStream = (() =>
      new Readable({
        read() {
          this.destroy(Object.assign(new Error('ENOENT'), { code: 'ENOENT' }));
        },
      })) as never;
    const gone = await get('/a.js').finally(() => {
      fs.createReadStream = orig;
    });
    assert(gone !== 200 && (await get('/a.js')) === 200, 'survives ENOENT mid-read');
  } finally {
    server.close();
    fs.rmSync(parent, { recursive: true, force: true });
  }
  const names = async (ml: string) =>
    (
      await bundle(
        false,
        new Map(),
        {
          lines: 'l.js',
          buildings: 'b.js',
          models: 'm.js',
          platforms: 'p.js',
          ppocr: 'o.js',
          yolox: 'y.js',
          engine: 'e.js',
        },
        {},
        ml,
        new Set(),
      )
    )
      .filter((m) => m.file.endsWith('.js'))
      .map((m) => ({
        file: m.file,
        ml: (typeof m.content === 'string' ? m.content : Buffer.from(m.content).toString('utf8')).includes(
          `${ml}/maplibre-gl.mjs`,
        ),
      }));
  const a = await names('maplibre-0000000000'),
    again = await names('maplibre-0000000000'),
    b = await names('maplibre-1111111111');
  const main = (xs: typeof a) => xs.find((f) => /^main-[^/]+\.js$/.test(f.file)),
    before = new Set(a.map((f) => f.file));
  // (which part of the bundle has the library is esbuild's: main.ts itself, or one it shares)
  assert(
    a.some((f) => f.ml) &&
      JSON.stringify(a) === JSON.stringify(again) &&
      main(a)?.file !== main(b)?.file &&
      b.filter((f) => f.ml).every((f) => !before.has(f.file)) &&
      b.some((f) => !f.ml),
    'bundle hashes',
  );
});

test('osm_pbf.py Overpass batch, multi-extract, box_geom & api_map (when osmium+shapely present)', () => {
  const python = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
  if (spawnSync(python, ['-c', 'import osmium, shapely'], { stdio: 'ignore' }).status !== 0) return;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'osm-pbf-test-')),
    pbf = path.join(dir, 't.osm.pbf'),
    pbf2 = path.join(dir, 'u.osm.pbf');
  const tools = fileURLToPath(new URL('../../../tools/', import.meta.url));
  const pyOut = (args: string[], input?: string) =>
    JSON.parse(
      execFileSync(python, args, {
        input,
        stdio: [input ? 'pipe' : 'ignore', 'pipe', 'ignore'],
        maxBuffer: 1 << 26,
      }).toString(),
    );
  try {
    fs.writeFileSync(
      path.join(dir, 'mk.py'),
      `import sys, osmium
N, W, R = osmium.osm.mutable.Node, osmium.osm.mutable.Way, osmium.osm.mutable.Relation
T, P = (lambda n: {"amenity": "toilets", "name": n}), (lambda **k: {"public_transport": "platform", **k})
def build(path, nodes, ways, rels):
    w = osmium.SimpleWriter(path)
    for i, lon, lat, tags in nodes: w.add_node(N(id=i, location=(lon, lat), tags=tags))
    for i, ns, tags in ways: w.add_way(W(id=i, nodes=ns, tags=tags))
    for i, ms, tags in rels: w.add_relation(R(id=i, members=ms, tags=tags))
    w.close()
build(sys.argv[1], [
    (1, 7.45, 46.45, T("in the box")), (2, 7.8, 46.8, T("in the canton")), (3, 9.0, 46.8, T("outside")), (4, 7.46, 46.46, {"amenity": "bench"}),
    (5, 7.47, 46.47, {"shop": "bakery", "name": "Brot"}), (6, 7.47, 46.48, {"shop": "bakery"}),
    *[(i, x, y, {}) for i, x, y in [(10, 7.0, 46.0), (11, 8.0, 46.0), (12, 8.0, 47.0), (13, 7.0, 47.0), (20, 7.3, 46.45), (21, 7.6, 46.45),
        (30, 7.41, 46.41), (31, 7.42, 46.43), (32, 7.43, 46.41), (40, 7.2, 46.2), (41, 7.3, 46.2)]],
    (50, 7.1, 46.1, P(level="-1", ref="3")), (51, 7.2, 46.1, P(level="0")), (52, 7.3, 46.1, P()),
], [(100, [10, 11, 12, 13, 10], {"boundary": "administrative"}), (101, [20, 21], {"shop": "kiosk", "name": "long"}),
    (102, [30, 31, 32], {"highway": "bus_guideway"}), (103, [40, 41], {"highway": "service"})], [
    (200, [("w", 100, "outer")], {"type": "boundary", "boundary": "administrative", "admin_level": "4", "ISO3166-2": "CH-XX"}),
    (201, [("w", 102, ""), ("n", 40, "stop")], {"type": "route", "route": "bus", "ref": "7", "colour": "#ff0000"}),
    (202, [("r", 201, "")], {"type": "route_master", "route_master": "bus", "ref": "7", "colour": "#ff0000"}),
    (204, [("w", 102, "outer"), ("w", 103, "outer")], {"type": "multipolygon", "landuse": "grass"}),
])
build(sys.argv[2], [(1, 7.45, 46.45, T("in the box")), (70, 8.5, 46.2, {}), (71, 8.6, 46.3, {})], [(105, [70, 71], {"highway": "primary"})],
    [(203, [("w", 103, ""), ("w", 105, "")], {"type": "route", "route": "bus", "ref": "8", "colour": "#00ff00"})])
`,
    );
    execFileSync(python, [path.join(dir, 'mk.py'), pbf, pbf2]);
    const B = '46.4,7.4,46.5,7.5',
      cases: [string, string, string[]][] = [
        [
          'box',
          `[bbox:${B}];(nwr[amenity=toilets]; nwr[amenity~"^(toilets|bench)$"][!name];);out center tags;`,
          ['n1', 'n4'],
        ],
        [
          'area',
          ';area["ISO3166-2"="CH-XX"][admin_level=4]->.a;(nwr[amenity=toilets](area.a););out center tags;',
          ['n1', 'n2'],
        ],
        ['bakery', `;nwr[shop](${B});out tags center;`, ['n5', 'n6', 'w101']],
        ['bakeryNameless', `[bbox:${B}];nwr[shop]["name"!="Brot"];out tags center;`, ['n6', 'w101']],
        ['route', ';relation["type"~"^(route|route_master)$"]["colour"](46.0,7.0,46.5,7.5);out tags center;', ['r201']],
        ['levels', ';(nwr["public_transport"="platform"]["level"]["level"!="0"];);out tags bb;', ['n50']],
        ['set', `;nwr["amenity"](${B})->.s;(nwr.s["name"];);out tags center;`, ['n1']],
        ['keyRegex', `[bbox:${B}];nwr[amenity][~"^na"~"^in"];out tags center;`, ['n1']],
      ];
    const queries = Object.fromEntries(cases.map(([k, q]) => [k, '[out:json]' + q])),
      tagIds = (xs: any[]) => xs.map((e) => `${e.type[0]}${e.id}`);
    const runBatch = (pbfs: string[], qs: Record<string, string>) =>
      pyOut(
        [path.join(tools, 'osm_pbf.py'), ...pbfs.flatMap((p) => ['--pbf', p]), '--batch'],
        JSON.stringify(qs),
      ) as Record<string, any[]>;
    const ans = runBatch([pbf], queries),
      both = runBatch([pbf, pbf2], { box: queries.box, route: queries.route });
    const [geom, osmIds] = pyOut([
      '-c',
      `import sys, json, osmium\nsys.path.insert(0, sys.argv[1])\nimport osm_pbf
g = osm_pbf.box_geom({"b": (46.4, 7.4, 46.5, 7.5)}, sys.argv[2:4])["b"]["elements"]
osm_pbf.api_map({"m": (7.4, 46.4, 7.5, 46.5)}, sys.argv[4], sys.argv[2:4], around=False)
print(json.dumps([g, [o.type_str() + str(o.id) for o in osmium.FileProcessor(sys.argv[4] + "/m.osm")]]))`,
      tools,
      pbf,
      pbf2,
      dir,
    ]) as [any[], string[]];
    const w101 = geom.find((e) => e.id === 101),
      r204 = geom.find((e) => e.id === 204);
    deepEq(
      [
        ...cases.map(([k]) => tagIds(ans[k])),
        ans.bakery.find((e) => e.id === 101).center,
        ans.route[0].center,
        ans.levels[0].lat,
        tagIds(both.box),
        tagIds(both.route),
        both.route[1].center,
        tagIds(geom),
        w101.geometry,
        w101.bounds,
        w101.nodes,
        r204.members[1],
        r204.bounds,
        osmIds,
      ],
      [
        ...cases.map(([, , w]) => w),
        { lat: 46.45, lon: 7.45 },
        { lat: 46.315, lon: 7.315 },
        46.1,
        ['n1', 'n4'],
        ['r201', 'r203'],
        { lat: 46.25, lon: 7.9 },
        ['n1', 'n4', 'n5', 'n6', 'w101', 'w102', 'r204'],
        [
          { lat: 46.45, lon: 7.3 },
          { lat: 46.45, lon: 7.6 },
        ],
        { minlat: 46.45, minlon: 7.3, maxlat: 46.45, maxlon: 7.6 },
        [20, 21],
        {
          type: 'way',
          ref: 103,
          role: 'outer',
          geometry: [
            { lat: 46.2, lon: 7.2 },
            { lat: 46.2, lon: 7.3 },
          ],
        },
        { minlat: 46.2, minlon: 7.2, maxlat: 46.43, maxlon: 7.43 },
        ['n1', 'n4', 'n5', 'n6', 'n30', 'n31', 'n32', 'w102', 'r201', 'r202', 'r204'],
      ],
    );
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
finish('infra');
