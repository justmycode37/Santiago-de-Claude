// Infrastructure & data-format tests: engine RPC & lazy loading, gRPC-Web headers/codes,
// platform-pack & gunzip, map-places tiles, osm_pbf.py, host allowlist, dev server & bundle
// hashing, screen-reader announce, progress-bar touch targets, and i18n dictionaries.
//
//   node --experimental-test-module-mocks tools/test_infra.mts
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
import { CODE, REQUEST_HEADERS } from '../src/grpc-web.ts';
import { packPlatforms, stopMode, stopName, unpackPlatforms } from '../src/platform-pack.ts';
import { PlatformIndex } from '../src/platform-index.ts';
import { gunzip } from '../src/inflate.ts';
import { platformKey } from '../src/util.ts';
import { rowsOfTile, tileFile, tileFileName } from '../src/map-places-file.ts';
import { barTargets, TARGET, type BarSpan, type BarTarget } from '../src/app/bar-targets.ts';
import { coord } from '../src/kante-api.ts';
import { serve } from '../scripts/dev.mts';
import { bundle, platformsBin } from '../scripts/build.mts';
import { ROOT, SRC_URL, assert, deepEq, eq, finish, group, loadMod, test, testAsync } from './test-util.mts';

// ─── gRPC-Web & Engine RPC call / retry / lazy-loading ──────────────────────
group('Engine RPC, gRPC-Web & screen-reader announce');
test('gRPC-Web status codes and request headers match Connect', () => {
  for (const [name, n] of Object.entries(CODE)) eq(Code[name as keyof typeof Code], n, name);
  deepEq(REQUEST_HEADERS, Object.fromEntries(requestHeader(true, undefined, undefined, false)));
});

await testAsync('engine call(), NaN refusal, retry window, lazy load failures & timeouts', async () => {
  const g = globalThis as unknown as Record<string, unknown>;
  const prevFetch = g.fetch;
  let sent = 0, up = true, hang = false;
  const asked: { url: string; headers: Record<string, string> }[] = [];
  const frame = (flag: number, body: Uint8Array) => [
    flag, ...new Uint8Array(new Uint32Array([body.length]).buffer).reverse(), ...body,
  ];
  const answer = new Uint8Array([
    ...frame(0, new Uint8Array()), ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n')),
  ]);
  const bernQ = { q: 'Bern', near: coord([7.44, 46.95]) };
  const okBox = { $typeName: 'kante.v1.BBox', southWest: coord([7.4, 46.9]), northEast: coord([7.5, 47]) };

  Object.assign(globalThis, {
    location: { search: '?kante=http://localhost:1' },
    window: { APP_CONFIG: {} },
    fetch: async (url: unknown, init?: RequestInit) => {
      sent++;
      asked.push({ url: String(url), headers: Object.fromEntries(new Headers(init?.headers)) });
      if (hang) {
        return new Promise((_ok, no) =>
          init?.signal?.addEventListener('abort', () => no(new DOMException('aborted', 'AbortError'))),
        );
      }
      if (!up) throw new TypeError('Failed to fetch');
      return new Response(answer, { headers: { 'content-type': 'application/grpc-web+proto' } });
    },
  });

  class LoadError extends Error {
    failure: string;
    constructor(message: string, failure: string) {
      super(message);
      this.failure = failure;
    }
  }
  let loading: 'ok' | 'offline' | 'updated' | 'slow' = 'ok';
  const held: (() => void)[] = [];
  const lazyMock = mock.module(new URL('lazy.ts', SRC_URL).href, {
    exports: {
      LoadError,
      load: (_base: string, part: () => Promise<unknown>) =>
        loading === 'ok' ? part()
          : loading === 'slow' ? new Promise((ok) => held.push(() => ok(part())))
            : Promise.reject(new LoadError('Could not load engine-rpc', loading)),
      reloadNote: (e: unknown, action: string) =>
        e instanceof LoadError && e.failure !== 'offline' ? `Reload the page ${action}.` : null,
    },
  });

  try {
    const fresh = async (tag: string) => (await import(new URL(`engine.ts?${tag}`, SRC_URL).href)).KANTE;
    const KANTE = await fresh('init');
    const reason = (p: Promise<unknown>) => p.then(
      () => 'answered',
      (e) => `${KANTE.failure(e)} ${(e as { code?: number }).code ?? ''} ${(e as Error).message}`,
    );

    assert(sent === 1 && asked[0].url === 'http://localhost:1/kante.v1.Engine/GetMeta', 'GetMeta asked at startup');
    deepEq(asked[0].headers, Object.fromEntries(requestHeader(true, undefined, undefined, false)));
    await new Promise((ok) => setTimeout(ok, 50));
    assert(!KANTE.ok(), 'waits for client');
    KANTE.load();
    assert((await KANTE.ready()) && KANTE.available() && KANTE.ok() && sent === 1, 'answers without second request');

    sent = 0;
    const nanRes = await reason(KANTE.search({ q: 'Bern', near: coord([NaN, NaN]) }));
    assert(nanRes.startsWith('refused 3 ') && sent === 0 && KANTE.available(), 'NaN search refused locally');
    const nanBox = { $typeName: 'kante.v1.BBox', southWest: coord([NaN, 46.9]), northEast: coord([7.5, 47]) };
    const sr = await reason(KANTE.streamVehicles(nanBox, new AbortController().signal).next());
    assert(sr.startsWith('refused 3 ') && KANTE.available() && sent === 0, 'NaN stream refused locally');

    up = false;
    assert((await reason(KANTE.search(bernQ))).startsWith('down ') && sent === 1 && !KANTE.available(), 'unreachable marks down');

    const realNow = Date.now;
    let skew = 0;
    Date.now = () => realNow() + skew;
    try {
      skew = KANTE.RETRY_MS - 1000;
      assert(!KANTE.available(), 'still down before RETRY_MS');
      skew = KANTE.RETRY_MS;
      assert(KANTE.available() && KANTE.available(), 'available at RETRY_MS');
      await reason(KANTE.search({ q: 'Bern', near: coord([NaN, NaN]) }));
      assert(KANTE.available(), 'unsent returns retry');

      const quiet = reason(KANTE.formation('SBBP', '2026-11-24', '1'));
      assert(KANTE.available(), 'quiet call not retry');
      await quiet;
      assert(KANTE.available(), 'failed quiet not retry');

      const ac = new AbortController(), sp = KANTE.streamVehicles(okBox, ac.signal).next();
      ac.abort();
      await sp.catch(() => null);
      assert(KANTE.available(), 'aborted stream returns retry');

      const pRetry = reason(KANTE.search(bernQ));
      assert(!KANTE.available(), 'in-flight retry blocks others');
      assert((await pRetry).startsWith('down ') && !KANTE.available(), 'failed retry keeps down');

      skew = 2 * KANTE.RETRY_MS - 1000;
      assert(!KANTE.available(), 'down before 2nd retry');
      skew = 2 * KANTE.RETRY_MS;
      up = true;
      assert(KANTE.available(), 'available for 2nd retry');
      assert((await reason(KANTE.search(bernQ))) === 'answered' && KANTE.available(), 'success marks up');

      up = false;
      await reason(KANTE.search(bernQ));
      skew -= 60000;
      assert(KANTE.available(), 'clock setback ends wait');

      const tFixed = Date.now();
      Date.now = () => tFixed;
      hang = true;
      const ac2 = new AbortController(), sp2 = KANTE.streamVehicles(okBox, ac2.signal).next().catch(() => null);
      const before = sent;
      for (let i = 0; i < 20 && sent === before; i++) await new Promise((ok) => setTimeout(ok, 0));
      hang = false;
      assert(sent > before && !KANTE.available(), 'stream holds retry');
      const r3 = await reason(KANTE.search(bernQ));
      ac2.abort();
      await sp2;
      assert(r3.startsWith('down ') && !KANTE.available(), 'concurrent failure not cleared by abort');
    } finally {
      Date.now = realNow;
    }

    up = true;
    const kOff = await fresh('offline');
    loading = 'offline';
    assert((await reason(kOff.search(bernQ))).startsWith('down ') && !kOff.available(), 'offline lazy load');
    loading = 'ok';
    assert((await reason(kOff.search(bernQ))) === 'answered' && kOff.available(), 'recovers online');

    const kUpd = await fresh('updated'), reloads: string[] = [];
    g.scriptFailed = (src: string) => reloads.push(src);
    loading = 'updated';
    const rUpd = await reason(kUpd.search(bernQ));
    assert(
      rUpd.startsWith('down ') && rUpd.includes('Reload the page') && kUpd.available()
        && reloads.length === 1 && reloads[0].includes('engine.ts'),
      'updated triggers scriptFailed',
    );
    delete g.scriptFailed;
    loading = 'ok';

    const kSlow = await fresh('slow');
    loading = 'slow';
    mock.timers.enable({ apis: ['setTimeout'] });
    try {
      const p = reason(kSlow.search(bernQ));
      mock.timers.tick(7999);
      let settled = false;
      p.then(() => { settled = true; });
      for (let i = 0; i < 5; i++) await Promise.resolve();
      assert(!settled, 'waits full timeout + LOAD_MS');
      mock.timers.tick(1);
      const rs = await p;
      assert(rs.startsWith('down ') && rs.includes('still loading') && kSlow.available(), 'slow load timeout');

      const ac = new AbortController(), sp = kSlow.streamVehicles(okBox, ac.signal).next();
      ac.abort();
      eq(await sp.then((x: IteratorResult<unknown>) => (x.done ? 'ended' : 'answered'), () => 'threw'), 'ended');

      kSlow.load();
      for (let i = 0; i < 5; i++) await Promise.resolve();
      mock.timers.tick(9000);
      assert((await kSlow.ready()) === null && !kSlow.ok(), 'startup meta gives up');
    } finally {
      mock.timers.reset();
    }
    loading = 'ok';
    const beforeDone = sent;
    for (const done of held.splice(0)) done();
    assert((await kSlow.ready(true)) && kSlow.ok() && sent === beforeDone, 'reuses arrived startup meta');

    const kOld = await fresh('old');
    Date.now = () => realNow() + 30000;
    try {
      const b = sent;
      kOld.load();
      assert((await kOld.ready()) && kOld.ok() && sent === b + 1, 'stale startup meta re-asked');
    } finally {
      Date.now = realNow;
    }

    up = false;
    const bOff = sent, kStartOff = await fresh('started-offline');
    await new Promise((ok) => setTimeout(ok, 10));
    up = true;
    kStartOff.load();
    assert((await kStartOff.ready()) && kStartOff.ok() && sent === bOff + 2, 'startup offline retried');
  } finally {
    lazyMock.restore();
    g.fetch = prevFetch;
    delete g.location;
    delete g.window;
  }
});

await testAsync('announce: part-by-part translation, timeout fallback & missing APP_LANG', async () => {
  const g = globalThis as unknown as Record<string, unknown>;
  const srSay = { textContent: '' }, asked: string[] = [];
  const DE: Record<string, string> = { '3 of 5.': '3 von 5.', 'Turn left': 'Links abbiegen', 'No results': 'Keine Ergebnisse' };
  let lang: { say(text: string, cb: (t: string) => void): void } | undefined = {
    say(text, cb) {
      asked.push(text);
      setTimeout(() => cb(DE[text] ?? text), text === '3 of 5.' ? 50 : 10);
    },
  };
  g.document = { getElementById: (id: string) => (id === 'srSay' ? srSay : null) };
  g.window = { get APP_LANG() { return lang; } };
  mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  try {
    const A = await loadMod('announce.ts', SRC_URL);
    A.announce(['3 of 5.', 'Turn left']);
    mock.timers.tick(130);
    assert(srSay.textContent === '' && asked.join('|') === '3 of 5.|Turn left', 'waits for all parts');
    mock.timers.tick(60);
    eq(srSay.textContent, '3 von 5. Links abbiegen');
    mock.timers.tick(3000);
    eq(srSay.textContent, '3 von 5. Links abbiegen');

    asked.length = 0;
    A.announce('No results');
    mock.timers.tick(130);
    mock.timers.tick(20);
    assert(asked.join('|') === 'No results' && srSay.textContent === 'Keine Ergebnisse', 'single text');

    lang = { say() {} };
    A.announce(['3 of 5.', 'Turn left']);
    mock.timers.tick(200);
    eq(srSay.textContent, '');
    mock.timers.tick(2000);
    eq(srSay.textContent, '3 of 5. Turn left');

    lang = { say(text, cb) { if (text === 'Turn left') setTimeout(() => cb(DE[text]), 10); } };
    A.announce(['4 of 5.', 'Turn left']);
    mock.timers.tick(200);
    mock.timers.tick(2000);
    eq(srSay.textContent, '4 of 5. Links abbiegen');

    lang = undefined;
    A.announce(['', 'Turn right']);
    mock.timers.tick(200);
    eq(srSay.textContent, 'Turn right');
  } finally {
    mock.timers.reset();
    delete g.document;
    delete g.window;
  }
});

// ─── Data formats: platforms.bin, inflate, map-places tiles ─────────────────
group('Binary & tile data formats');
test('platforms.bin pack/unpack, PlatformIndex parity, determinism & gunzip', () => {
  const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
  vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'platforms.js'), 'utf8'), sandbox);
  const data = sandbox.window.PLATFORM_DATA!;
  const packed = packPlatforms(data), pack = unpackPlatforms(packed)!;
  const stops = Object.entries(data.stops);
  assert(!!pack && pack.uic.length === stops.length, 'packed stop count');

  let wrong = 0, edges = 0;
  stops.forEach(([id, [name, mode, es]], s) => {
    if (String(pack.uic[s]) !== id || stopName(pack, s) !== name || stopMode(pack, s) !== mode || pack.first[s + 1] - pack.first[s] !== es.length) {
      wrong++;
      return;
    }
    es.forEach(([x, y, ref = '', bearing = null, level = null], i) => {
      const e = pack.first[s] + i;
      edges++;
      const b = pack.bearing[e] < 0 ? null : pack.bearing[e];
      if (pack.x[e] !== x || pack.y[e] !== y || pack.refNames[pack.ref[e]] !== (ref || '') || b !== bearing || (pack.level.get(e) ?? null) !== level) {
        wrong++;
      }
    });
  });
  assert(
    !wrong && pack.first[stops.length] === edges && pack.date === data.date
      && JSON.stringify(pack.sectors) === JSON.stringify(data.sectors)
      && JSON.stringify(pack.tramMarks) === JSON.stringify(data.tramMarks),
    'full stop/edge roundtrip',
  );

  const MODES: Record<string, string> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
  const before = new Map(stops.map(([id, [name, m, raw]]) => [id, {
    name, mode: MODES[m] || 'bus',
    edges: Array.from(raw, ([x, y, ref = '', bearing = null, level = null]) => ({
      ref: ref || '', key: platformKey(ref), bearing, level, ll: [x / 1e5, y / 1e5],
    })),
  }]));

  const index = new PlatformIndex();
  assert(index.size === 0 && index.get('8507000') === undefined && [...index].length === 0, 'empty index');
  index.load(pack);
  const keys = [...index].map(([id]) => id);
  assert(index.size === before.size, 'index size');
  deepEq(keys, [...before.keys()]);
  for (const [id, st] of before) {
    const got = index.get(id)!;
    assert(index.has(id) && got.name === st.name && got.mode === st.mode, `stop ${id}`);
    deepEq(got.edges, st.edges);
  }
  const bern = index.get('8507000')!;
  assert(bern === index.get('8507000') && bern.edges === bern.edges && [...index].every(([id, st]) => st === index.get(id)), 'memoized objects');
  deepEq([...index].map(([id]) => id), keys);

  const fresh = new PlatformIndex();
  fresh.load(pack);
  const zug = fresh.get('8502204')!;
  deepEq({ ...zug }, { name: zug.name, mode: zug.mode, edges: zug.edges });
  deepEq(JSON.parse(JSON.stringify(zug)), JSON.parse(JSON.stringify(before.get('8502204'))));
  deepEq(structuredClone(zug).edges, zug.edges);
  zug.edges = [];
  eq(fresh.get('8502204')!.edges.length, 0);
  const badIds = ['08507000', '8507000.0', ' 8507000', '', 'abc', '1', '99999999'];
  assert(badIds.every((id) => !index.has(id) && index.get(id) === undefined), 'invalid ids rejected');

  const tiny: PlatformData = {
    date: '2026-01-01',
    stops: {
      8500002: ['B', 'c', [[700000, 4600000]]],
      8500001: ['A, Süd', 'm', [[812345, 4712345, 'C', 0, -1.5], [812340, 4712350, '', 359], [700001, 4600001, 'Gleis 7', null, 2]]],
    },
  };
  const t = unpackPlatforms(packPlatforms(tiny))!;
  assert(
    [...t.uic].join() === '8500001,8500002' && [0, 1].map((s) => stopName(t, s)).join('|') === 'A, Süd|B' && t.nameAt.length === 3
      && [...t.x].join() === '812345,812340,700001,700000' && [...t.y].join() === '4712345,4712350,4600001,4600000'
      && [...t.bearing].join() === '0,359,-1,-1' && [...t.ref].map((r) => t.refNames[r]).join('|') === 'C||Gleis 7|'
      && t.level.get(0) === -1.5 && t.level.get(2) === 2 && !t.level.has(1) && !t.sectors && !t.tramMarks,
    'tiny roundtrip',
  );

  const zipped = platformsBin();
  assert(Buffer.from(packPlatforms(data)).equals(Buffer.from(packed)) && zipped.equals(platformsBin()) && zipped.length < 500_000, 'deterministic & compact');
  const other = packed.slice(), bent = packed.slice();
  other[3] = '2'.charCodeAt(0);
  bent[8] = 0x5b;
  assert(
    unpackPlatforms(other) === null && unpackPlatforms(new Uint8Array(3)) === null
      && unpackPlatforms(packed.subarray(0, packed.length - 1)) === null
      && unpackPlatforms(Uint8Array.from([...packed, 0])) === null && unpackPlatforms(bent) === null,
    'corrupt rejected',
  );

  assert(Buffer.from(gunzip(zipped)).equals(Buffer.from(packed)), 'gunzip platforms.bin');
  const sample = Buffer.from(
    'Gleis 7, Gleis 7, Gleis 7 — Bern, Bahnhof; '.repeat(500) + Array.from({ length: 3000 }, (_, i) => (i * 7919) % 251).join(),
  );
  for (const level of [0, 1, 6, 9]) assert(Buffer.from(gunzip(zlib.gzipSync(sample, { level }))).equals(sample), `gzip level ${level}`);
  eq(Buffer.from(gunzip(zlib.gzipSync(Buffer.alloc(0)))).length, 0);
  const fails = (gz: Uint8Array) => {
    try {
      gunzip(gz);
      return false;
    } catch {
      return true;
    }
  };
  const flipped = Buffer.from(zipped);
  flipped[flipped.length >> 1] ^= 0x10;
  assert(fails(Uint8Array.from([1, 2, 3])) && fails(zipped.subarray(0, zipped.length - 9)) && fails(flipped), 'gunzip rejects corrupt');
});

test('map-places columnar tiles roundtrip and repository tile integrity', () => {
  const rows: MapPlaceRow[] = [
    [7.439122, 46.948833, 3, 'Apotheke Bahnhof', { a: 'Bahnhofplatz 10, 3011 Bern', h: 'Mo-Fr 07:00-20:00', w: 'yes' }],
    [7.43, 46.95, 3, 0],
    [8.540212, 46.000001, 3, 'Löwen', { u: 'https://example.ch/', s: 2 }],
    [-0.000001, 47.5, 0, 0, { a: 'Weg 1', c: 1, e: 1 }],
    [7.1, 45.9, 7, 'Bank', { h: '24/7' }],
  ];
  const file = tileFile('abc', rows);
  deepEq(rowsOfTile(JSON.parse(JSON.stringify(file))), rows);
  eq(file.c.join(), '3,3,0,1,7,1');
  deepEq(file.d.a, [[0, 3], ['Bahnhofplatz 10, 3011 Bern', 'Weg 1']]);
  deepEq(rowsOfTile(tileFile('abc', [])), []);

  const refused = (row: unknown) => {
    try {
      tileFile('abc', [row as MapPlaceRow]);
      return false;
    } catch {
      return true;
    }
  };
  const badRows = [[7.1234567, 46, 0, 0], [7.1, 46, 0, 0, {}], [7.1, 46, 0, 0, { a: undefined }], [7.1, 46, 0], [7.1, 46, 0, null]];
  assert(badRows.every(refused), 'refused rows');
  assert(rowsOfTile({ v: 'abc', rows } as unknown as MapPlaceTileFile) === null, 'legacy rejected');

  const broken = (change: (f: MapPlaceTileFile) => void) => {
    const f = structuredClone(file);
    change(f);
    return rowsOfTile(f) === null;
  };
  const mutations: ((f: MapPlaceTileFile) => void)[] = [
    (f) => f.y.pop(), (f) => f.n.pop(), (f) => { f.c[1]--; }, (f) => { f.c[1]++; },
    (f) => f.c.pop(), (f) => { f.d.a![0][1] = 99; }, (f) => { f.d.a![0][1] = 0; }, (f) => { f.d.a![1].pop(); },
  ];
  assert(mutations.every(broken), 'corrupt tiles rejected');

  const dir = path.join(ROOT, 'map-places');
  const index = JSON.parse(fs.readFileSync(path.join(dir, 'index.json'), 'utf8')) as MapPlacesIndex;
  let wrong = 0;
  for (const [key, , , , , count] of index.tiles) {
    const text = fs.readFileSync(path.join(dir, tileFileName(key)), 'utf8');
    const tile = JSON.parse(text) as MapPlaceTileFile;
    const back = rowsOfTile(tile);
    if (!back || back.length !== count || tile.v !== index.version || JSON.stringify(tileFile(tile.v, back)) !== text) wrong++;
  }
  assert(!wrong && fs.readdirSync(dir).length === index.tiles.length + 1, `map-places (${wrong} wrong)`);
});

// ─── Repo checks: hosts allowlist, i18n, bar-targets, dev/build, osm_pbf.py ──
group('Repo checks, dev server, bundle hashing & osm_pbf.py');
test('external host allowlist, i18n dictionaries & bar-targets', () => {
  const CONTACTED = new Set([
    'kante.omniroute.app', 'vectortiles.geo.admin.ch', 'tiles.mapterhorn.com', '3d.geo.admin.ch',
    'translate.googleapis.com', 'upload.wikimedia.org', 'unpkg.com', 'routing.openstreetmap.de',
    'photon.komoot.io', 'api.openstreetmap.org', 'www.wikidata.org', 'api3.geo.admin.ch',
    'wmts.geo.admin.ch', 'transport.opendata.ch', 'liftradar.eu',
  ]);
  const NAMED = new Set([
    'www.w3.org', 'www.openstreetmap.org', 'www.swisstopo.admin.ch', 'mapterhorn.com', 'commons.wikimedia.org',
    'creativecommons.org', 'api.panoramax.xyz', 'www.mapillary.com', 'github.com', 'www.sbb.ch',
    'www.stadt-zuerich.ch', 'www.stadlerrail.com', 'www.bvb.ch', 'www.bernmobil.ch', 'sbv-fsa.ch',
    'www.vd.ch', 'www.tpg.ch', 'www.t-l.ch', 'www.speakout-zueri.ch', 'www.sob.ch', 'www.blt.ch',
    'gz-zh.ch', 'aoz.ch',
  ]);
  const walk = (dir: string, out: string[] = []): string[] => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) { if (p !== path.join(ROOT, 'src', 'gen')) walk(p, out); }
      else if (/\.(ts|mts)$/.test(e.name)) out.push(p);
    }
    return out;
  };
  const htmlFiles = fs.readdirSync(ROOT).filter((f) => f.endsWith('.html')).map((f) => path.join(ROOT, f));
  const found = new Map<string, string>();
  for (const f of [...walk(path.join(ROOT, 'src')), ...htmlFiles]) {
    for (const m of fs.readFileSync(f, 'utf8').matchAll(/https?:\/\/([a-z0-9.-]+\.[a-z]{2,})/gi)) {
      const host = m[1].toLowerCase();
      if (!found.has(host)) found.set(host, path.relative(ROOT, f));
    }
  }
  const unlisted = [...found.keys()].filter((h) => !CONTACTED.has(h) && !NAMED.has(h));
  const stale = [...CONTACTED, ...NAMED].filter((h) => !found.has(h));
  assert(!unlisted.length && !stale.length, `hosts mismatch: unlisted=${unlisted.join()} stale=${stale.join()}`);

  // i18n
  const LANGS = ['de', 'fr', 'it'] as const;
  const dicts = Object.fromEntries(
    LANGS.map((l) => [l, JSON.parse(fs.readFileSync(path.join(ROOT, 'src/i18n', `${l}.json`), 'utf8')) as Record<string, string>]),
  );
  const holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();
  for (const l of LANGS) {
    assert(Object.entries(dicts[l]).every(([en, t]) => typeof t === 'string' && t.trim() && holes(en) === holes(t)), `${l} placeholders`);
    assert(
      Object.keys(dicts[l]).every((en) => en === en.trim() && !/(?<![\p{L}\d{])\d+(?![\p{L}\d}])/u.test(en.replace(/\{\d+\}/g, ''))),
      `${l} keys`,
    );
    for (const en of ['{1} m', '{1} km', '{1} min']) assert(!dicts[l][en] || dicts[l][en] === en, `${l} ${en}`);
  }
  assert(Object.values(dicts.de).every((t) => !t.includes('ß')), 'Swiss de no ß');
  const expectedI18n = {
    'Arrive by': { de: 'Ankunft bis', fr: 'Arrivée avant', it: 'Arrivo entro' },
    'Leave now': { de: 'Jetzt', fr: 'Maintenant', it: 'Adesso' },
    '{1} change': { de: '{1} Umstieg', fr: '{1} correspondance', it: '{1} cambio' },
    '{1} changes': { de: '{1} Umstiege', fr: '{1} correspondances', it: '{1} cambi' },
    Bay: { de: 'Kante', fr: 'Quai', it: 'Corsia' },
    'Change to Bay C': { de: 'Umsteigen auf Kante C', fr: 'Correspondance au quai C', it: 'Cambio alla corsia C' },
    'Maximum walk': { de: 'Maximaler Fussweg', fr: 'Trajet à pied maximal', it: 'Percorso a piedi massimo' },
    'Step-free': { de: 'Stufenlos', fr: 'Sans marches', it: 'Senza gradini' },
    Ticket: { de: 'Billett', fr: 'Billet', it: 'Biglietto' },
    Platform: { de: 'Gleis', fr: 'Voie', it: 'Binario' },
  };
  for (const [en, by] of Object.entries(expectedI18n)) {
    for (const [l, want] of Object.entries(by)) eq(dicts[l][en], want, `${l} ${en}`);
  }

  // barTargets
  const spans = (...parts: [BarSpan['kind'], number][]): BarSpan[] => {
    let x = 6;
    return parts.map(([kind, w]) => ({ kind, x0: x, x1: (x += w) }));
  };
  const sound = (t: BarTarget[], W: number) =>
    t[0].lo === 0 && t.at(-1)!.hi === W
    && t.every((z, i) => i === 0 || Math.abs(z.lo - t[i - 1].hi) < 1e-9)
    && (t.every((z) => z.hi - z.lo >= TARGET - 1e-9) || t.length === 1);

  const t390 = barTargets(spans(['gap', 17], ['ride', 40], ['gap', 16], ['ride', 30], ['gap', 16], ['ride', 34], ['gap', 17]), 182);
  assert(sound(t390, 182) && t390.every((z) => z.kind === 'ride') && t390.length === 3, '3 rides @ 390');
  const tWalk = barTargets(spans(['gap', 80], ['ride', 30], ['gap', 16], ['ride', 33], ['gap', 11]), 182);
  assert(sound(tWalk, 182) && tWalk[0].kind === 'gap' && tWalk.length === 3, 'long first walk');

  const f = 100 / (17 + 26 * 5 + 16 * 4 + 17), parts5: [BarSpan['kind'], number][] = [['gap', 17 * f]];
  for (let k = 0; k < 5; k++) parts5.push(['ride', 26 * f], ['gap', (k < 4 ? 16 : 17) * f]);
  const t320 = barTargets(spans(...parts5), 112);
  assert(sound(t320, 112) && t320.filter((z) => z.kind === 'ride').reduce((a, z) => a + z.parts.length, 0) === 5 && t320.length === 2, '5 rides @ 320');
  const t1 = barTargets(spans(['ride', 30]), 42), t0 = barTargets(spans(['gap', 100]), 112);
  assert(t1.length === 1 && t1[0].lo === 0 && t1[0].hi === 42, 'single ride');
  assert(t0.length === 1 && t0[0].kind === 'gap' && t0[0].lo === 0 && t0[0].hi === 112, 'walk-only');
});

await testAsync('dev server safety & bundle MapLibre hash sensitivity', async () => {
  const parent = fs.mkdtempSync(path.join(os.tmpdir(), 'dev-serve-')), dir = path.join(parent, 'dist');
  fs.mkdirSync(dir);
  fs.writeFileSync(path.join(dir, 'a.js'), 'let a = 1;\n');
  fs.mkdirSync(path.join(parent, 'dist-other'));
  fs.writeFileSync(path.join(parent, 'dist-other', 'secret.txt'), 'no\n');
  const server = http.createServer(serve(dir));
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as { port: number }).port;
  const get = (p: string) => new Promise<number | string>((resolve) => {
    http.get({ host: '127.0.0.1', port, path: p, agent: false }, (res) => {
      res.resume();
      res.on('end', () => resolve(res.statusCode!));
      res.on('error', (e) => resolve(e.message));
    }).on('error', (e) => resolve(e.message));
  });

  try {
    eq(await get('/a.js'), 200);
    eq(await get('/nothing.js'), 404);
    eq(await get('/%E0%A4%A'), 400);
    const nul = await get('/%00');
    assert(nul === 400 || nul === 404, `NUL status ${nul}`);
    assert((await get('/a%00b.js')) !== 200, 'inner NUL');
    for (const p of ['/%2f..%2fdist-other%2fsecret.txt', '/%5c..%5cdist-other%5csecret.txt', '/..%2fdist-other%2fsecret.txt']) {
      assert((await get(p)) !== 200, p);
    }
    eq(await get('/a.js'), 200);

    const orig = fs.createReadStream;
    fs.createReadStream = (() => new Readable({
      read() { this.destroy(Object.assign(new Error('ENOENT'), { code: 'ENOENT' })); },
    })) as unknown as typeof fs.createReadStream;
    let gone: number | string;
    try {
      gone = await get('/a.js');
    } finally {
      fs.createReadStream = orig;
    }
    assert(gone !== 200 && (await get('/a.js')) === 200, 'survives ENOENT mid-read');
  } finally {
    server.close();
    fs.rmSync(parent, { recursive: true, force: true });
  }

  const names = (ml: string) => bundle(false, new Map(), { lines: 'l.js', buildings: 'b.js', platforms: 'p.js', ppocr: 'o.js' }, {}, ml, new Set())
    .filter((m) => m.file.endsWith('.js'))
    .map((m) => ({
      file: m.file,
      maplibre: (typeof m.content === 'string' ? m.content : Buffer.from(m.content).toString('utf8')).includes(`${ml}/maplibre-gl.mjs`),
    }));
  const a = names('maplibre-0000000000'), again = names('maplibre-0000000000'), b = names('maplibre-1111111111');
  const main = (fs_: typeof a) => fs_.find((f) => /^main-[^/]+\.js$/.test(f.file));
  assert(main(a)?.maplibre === true && JSON.stringify(a) === JSON.stringify(again) && main(a)?.file !== main(b)?.file, 'bundle hashes');
  const before = new Set(a.map((f) => f.file));
  assert(b.filter((f) => f.maplibre).every((f) => !before.has(f.file)) && b.some((f) => !f.maplibre), 'maplibre hash propagation');
});

test('osm_pbf.py Overpass batch, multi-extract, box_geom & api_map (when osmium+shapely present)', () => {
  const python = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
  if (spawnSync(python, ['-c', 'import osmium, shapely'], { stdio: 'ignore' }).status !== 0) return;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'osm-pbf-test-'));
  const pbf = path.join(dir, 't.osm.pbf'), pbf2 = path.join(dir, 'u.osm.pbf');
  const tools = fileURLToPath(new URL('.', import.meta.url));
  try {
    fs.writeFileSync(path.join(dir, 'w1.py'), `import sys, osmium
w = osmium.SimpleWriter(sys.argv[1])
N, W, R = osmium.osm.mutable.Node, osmium.osm.mutable.Way, osmium.osm.mutable.Relation
def node(i, lon, lat, **tags):
    w.add_node(N(id=i, location=(lon, lat), tags=tags))
node(1, 7.45, 46.45, amenity="toilets", name="in the box")
node(2, 7.80, 46.80, amenity="toilets", name="in the canton")
node(3, 9.00, 46.80, amenity="toilets", name="outside")
node(4, 7.46, 46.46, amenity="bench")
node(5, 7.47, 46.47, shop="bakery", name="Brot")
node(6, 7.47, 46.48, shop="bakery")
for i, lon, lat in [
    (10, 7.0, 46.0), (11, 8.0, 46.0), (12, 8.0, 47.0), (13, 7.0, 47.0),
    (20, 7.3, 46.45), (21, 7.6, 46.45), (30, 7.41, 46.41), (31, 7.42, 46.43), (32, 7.43, 46.41),
    (40, 7.2, 46.2), (41, 7.3, 46.2),
]:
    node(i, lon, lat)
node(50, 7.1, 46.1, public_transport="platform", level="-1", ref="3")
node(51, 7.2, 46.1, public_transport="platform", level="0")
node(52, 7.3, 46.1, public_transport="platform")
w.add_way(W(id=100, nodes=[10, 11, 12, 13, 10], tags={"boundary": "administrative"}))
w.add_way(W(id=101, nodes=[20, 21], tags={"shop": "kiosk", "name": "long"}))
w.add_way(W(id=102, nodes=[30, 31, 32], tags={"highway": "bus_guideway"}))
w.add_way(W(id=103, nodes=[40, 41], tags={"highway": "service"}))
w.add_relation(R(id=200, members=[("w", 100, "outer")], tags={"type": "boundary", "boundary": "administrative", "admin_level": "4", "ISO3166-2": "CH-XX"}))
w.add_relation(R(id=201, members=[("w", 102, ""), ("n", 40, "stop")], tags={"type": "route", "route": "bus", "ref": "7", "colour": "#ff0000"}))
w.add_relation(R(id=202, members=[("r", 201, "")], tags={"type": "route_master", "route_master": "bus", "ref": "7", "colour": "#ff0000"}))
w.add_relation(R(id=204, members=[("w", 102, "outer"), ("w", 103, "outer")], tags={"type": "multipolygon", "landuse": "grass"}))
w.close()
`);
    fs.writeFileSync(path.join(dir, 'w2.py'), `import sys, osmium
w = osmium.SimpleWriter(sys.argv[1])
N = osmium.osm.mutable.Node
w.add_node(N(id=1, location=(7.45, 46.45), tags={"amenity": "toilets", "name": "in the box"}))
w.add_node(N(id=70, location=(8.5, 46.2)))
w.add_node(N(id=71, location=(8.6, 46.3)))
w.add_way(osmium.osm.mutable.Way(id=105, nodes=[70, 71], tags={"highway": "primary"}))
w.add_relation(osmium.osm.mutable.Relation(
    id=203, members=[("w", 103, ""), ("w", 105, "")], tags={"type": "route", "route": "bus", "ref": "8", "colour": "#00ff00"},
))
w.close()
`);
    execFileSync(python, [path.join(dir, 'w1.py'), pbf]);
    execFileSync(python, [path.join(dir, 'w2.py'), pbf2]);

    const queries: Record<string, string> = {
      box: '[out:json][bbox:46.4,7.4,46.5,7.5];(nwr[amenity=toilets]; nwr[amenity~"^(toilets|bench)$"][!name];);out center tags;',
      area: '[out:json];area["ISO3166-2"="CH-XX"][admin_level=4]->.a;(nwr[amenity=toilets](area.a););out center tags;',
      bakery: '[out:json];nwr[shop](46.4,7.4,46.5,7.5);out tags center;',
      bakeryNameless: '[out:json][bbox:46.4,7.4,46.5,7.5];nwr[shop]["name"!="Brot"];out tags center;',
      route: '[out:json];relation["type"~"^(route|route_master)$"]["colour"](46.0,7.0,46.5,7.5);out tags center;',
      levels: '[out:json];(nwr["public_transport"="platform"]["level"]["level"!="0"];);out tags bb;',
      set: '[out:json];nwr["amenity"](46.4,7.4,46.5,7.5)->.s;(nwr.s["name"];);out tags center;',
      keyRegex: '[out:json][bbox:46.4,7.4,46.5,7.5];nwr[amenity][~"^na"~"^in"];out tags center;',
    };
    const runBatch = (pbfs: string[], qs: Record<string, string>) => JSON.parse(
      execFileSync(python, [path.join(tools, 'osm_pbf.py'), ...pbfs.flatMap((p) => ['--pbf', p]), '--batch'], {
        input: JSON.stringify(qs), stdio: ['pipe', 'pipe', 'ignore'], maxBuffer: 1 << 26,
      }).toString(),
    ) as Record<string, any[]>;
    const ans = runBatch([pbf], queries);
    const ids = (k: string) => ans[k].map((e) => `${e.type[0]}${e.id}`);
    deepEq(ids('box'), ['n1', 'n4']);
    deepEq(ids('area'), ['n1', 'n2']);
    deepEq(ids('bakery'), ['n5', 'n6', 'w101']);
    deepEq(ids('bakeryNameless'), ['n6', 'w101']);
    deepEq(ans.bakery.find((e) => e.id === 101).center, { lat: 46.45, lon: 7.45 });
    deepEq(ids('route'), ['r201']);
    deepEq(ans.route[0].center, { lat: 46.315, lon: 7.315 });
    deepEq(ids('levels'), ['n50']);
    eq(ans.levels[0].lat, 46.1);
    deepEq(ids('set'), ['n1']);
    deepEq(ids('keyRegex'), ['n1']);

    const both = runBatch([pbf, pbf2], { box: queries.box, route: queries.route });
    deepEq(both.box.map((e) => `${e.type[0]}${e.id}`), ['n1', 'n4']);
    deepEq(both.route.map((e) => `${e.type[0]}${e.id}`), ['r201', 'r203']);
    deepEq(both.route[1].center, { lat: 46.25, lon: 7.9 });

    const py = (code: string) => JSON.parse(execFileSync(
      python,
      ['-c', `import sys, json\nsys.path.insert(0, sys.argv[1])\nimport osm_pbf\n${code}`, tools, pbf, pbf2, dir],
      { stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 1 << 26 },
    ).toString());
    const geom = py('print(json.dumps(osm_pbf.box_geom({"b": (46.4, 7.4, 46.5, 7.5)}, sys.argv[2:4])["b"]["elements"]))') as any[];
    deepEq(geom.map((e) => `${e.type[0]}${e.id}`), ['n1', 'n4', 'n5', 'n6', 'w101', 'w102', 'r204']);
    const w101 = geom.find((e) => e.id === 101), r204 = geom.find((e) => e.id === 204);
    deepEq(w101.geometry, [{ lat: 46.45, lon: 7.3 }, { lat: 46.45, lon: 7.6 }]);
    deepEq(w101.bounds, { minlat: 46.45, minlon: 7.3, maxlat: 46.45, maxlon: 7.6 });
    deepEq(w101.nodes, [20, 21]);
    deepEq(r204.members[1], { type: 'way', ref: 103, role: 'outer', geometry: [{ lat: 46.2, lon: 7.2 }, { lat: 46.2, lon: 7.3 }] });
    deepEq(r204.bounds, { minlat: 46.2, minlon: 7.2, maxlat: 46.43, maxlon: 7.43 });
    py('osm_pbf.api_map({"m": (7.4, 46.4, 7.5, 46.5)}, sys.argv[4], sys.argv[2:4], around=False)\nprint(1)');
    deepEq(
      py('import osmium\nprint(json.dumps([o.type_str() + str(o.id) for o in osmium.FileProcessor(sys.argv[4] + "/m.osm")]))'),
      ['n1', 'n4', 'n5', 'n6', 'n30', 'n31', 'n32', 'w102', 'r201', 'r202', 'r204'],
    );
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

finish('infra');
