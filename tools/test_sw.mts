// Service-worker tests for outside map tiles, TileJSON SWR, offline/error resilience, caps, and cache cleanup.
import assert from 'node:assert/strict';
import { OUTSIDE } from '../src/map-outside-source.ts';

class MockCache {
  map = new Map<string, Response>();
  private key(k: string | { url: string }) {
    return typeof k === 'string' ? k : k.url;
  }
  match(k: string | { url: string }) {
    return Promise.resolve(this.map.get(this.key(k))?.clone());
  }
  put(k: string | { url: string }, r: Response) {
    this.map.delete(this.key(k));
    this.map.set(this.key(k), r);
    return Promise.resolve();
  }
  delete(k: string | { url: string }) {
    return Promise.resolve(this.map.delete(this.key(k)));
  }
  keys() {
    return Promise.resolve([...this.map.keys()].map((url) => ({ url })));
  }
}

const stores = new Map<string, MockCache>();
const handlers = new Map<string, (e: unknown) => void>();
const net = new Map<string, number | 'down'>();
let asked: string[] = [];
let answers = 0;
let now = Date.UTC(2026, 11, 14, 12);
Date.now = () => now;

const network = (input: string | { url: string }): Promise<Response> => {
  const url = typeof input === 'string' ? input : input.url;
  asked.push(url);
  const st = net.get(url) ?? 200;
  if (st === 'down') return Promise.reject(new TypeError('Failed to fetch'));
  const res = new Response(st === 200 ? `${url} #${++answers}` : 'no', {
    status: st,
    headers: { 'content-type': 'application/x-protobuf', 'content-encoding': 'gzip', 'content-length': '7' },
  });
  Object.defineProperty(res, 'type', { value: 'cors' });
  Object.defineProperty(res, 'url', { value: url });
  return Promise.resolve(res);
};

Object.assign(globalThis, {
  self: {
    location: { origin: 'https://app.example' },
    registration: { scope: 'https://app.example/' },
    navigator: { onLine: true },
    clients: {
      claim: () => Promise.resolve(),
      matchAll: () => Promise.resolve([]),
      get: () => Promise.resolve(undefined),
    },
    skipWaiting: () => Promise.resolve(),
    addEventListener: (t: string, fn: (e: unknown) => void) => handlers.set(t, fn),
  },
  caches: {
    open: (n: string) => {
      if (!stores.has(n)) stores.set(n, new MockCache());
      return Promise.resolve(stores.get(n)!);
    },
    keys: () => Promise.resolve([...stores.keys()]),
    delete: (n: string) => Promise.resolve(stores.delete(n)),
  },
  fetch: network,
});

await import(String(new URL('../src/sw/sw.ts', import.meta.url)));

async function ask(
  url: string,
  init?: RequestInit,
): Promise<{ handled: boolean; res: Response | null; error: unknown; text: string | null }> {
  let ans: Promise<Response> | null = null;
  const waits: Promise<unknown>[] = [];
  handlers.get('fetch')!({
    request: new Request(url, init),
    clientId: '',
    resultingClientId: '',
    respondWith: (r: Promise<Response>) => {
      ans = Promise.resolve(r);
    },
    waitUntil: (p: Promise<unknown>) => waits.push(p),
  });
  let res: Response | null = null;
  let error: unknown = null;
  if (ans) {
    await (ans as Promise<Response>).then(
      (r) => {
        res = r;
      },
      (e: unknown) => {
        error = e;
      },
    );
  }
  await Promise.all(waits);
  return { handled: !!ans, res, error, text: res ? await (res as Response).clone().text() : null };
}

const kept = (s: string) => stores.get(`santiago-map-${s}-v1`)?.map ?? new Map<string, Response>();
const DAY = 864e5;
const tile = (z: number, x: number, y: number) => `https://tiles.openfreemap.org/planet/20261122_124456_pt/${z}/${x}/${y}.pbf`;
const SWISS = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8540/5721.pbf';

// ---- outside vector tile caching & 14-day SWR ----
{
  const t = tile(14, 8801, 5372);
  const first = await ask(t);
  assert.strictEqual(first.handled, true, 'first outside tile fetch is handled');
  assert.strictEqual(first.res?.status, 200, 'first outside tile returns 200');
  assert.strictEqual(asked.length, 1, 'first outside tile makes 1 network request');
  assert.strictEqual(kept('vector-out').has(t), true, 'stored in vector-out cache');
  assert.strictEqual(kept('vector').has(t), false, 'not stored in Swiss vector cache');

  const stored = kept('vector-out').get(t)!;
  assert.strictEqual(stored.headers.has('content-encoding'), false, 'stored unzipped without content-encoding');
  assert.strictEqual(stored.headers.has('content-length'), false, 'stored without stale content-length');
  assert.strictEqual(Number(stored.headers.get('x-stored-at')), now, 'x-stored-at records fetch time');

  asked = [];
  const second = await ask(t);
  assert.strictEqual(second.text, first.text, 'immediate repeat returns cached tile');
  assert.strictEqual(asked.length, 0, 'immediate repeat makes 0 network requests');

  now += 13 * DAY;
  await ask(t);
  assert.strictEqual(asked.length, 0, '13 days later still makes 0 network requests');

  now += 2 * DAY;
  const old = await ask(t);
  assert.strictEqual(old.text, first.text, 'after 14 days serves stale tile immediately');
  assert.deepStrictEqual(asked, [t], 'after 14 days revalidates in background');
  assert.notStrictEqual(await kept('vector-out').get(t)!.clone().text(), first.text, 'background refresh replaces cache entry');
}

// ---- offline & error resilience with separate per-step counts ----
{
  const t = tile(14, 8801, 5372);
  const other = tile(14, 8802, 5372);
  const before = await kept('vector-out').get(t)!.clone().text();
  net.set(t, 'down');
  net.set(other, 'down');

  asked = [];
  const offline = await ask(t);
  assert.strictEqual(offline.text, before, 'offline serves fresh cached tile');
  assert.strictEqual(asked.length, 0, 'offline fresh cache hit makes 0 network requests');

  now += 20 * DAY;
  const stale = await ask(t);
  assert.strictEqual(stale.text, before, 'offline serves stale cached tile past 14 days');
  assert.strictEqual(asked.length, 1, 'stale tile attempts 1 background refresh');
  assert.strictEqual(await kept('vector-out').get(t)!.clone().text(), before, 'failed background refresh preserves cached tile');

  const miss = await ask(other);
  assert.strictEqual(miss.handled, true, 'uncached offline tile is handled');
  assert.strictEqual(miss.res, null, 'uncached offline tile yields no response');
  assert.ok(miss.error instanceof TypeError, 'uncached offline tile rejects with network TypeError');
  assert.strictEqual(kept('vector-out').has(other), false, 'failed uncached tile not stored');

  for (const status of [503, 404, 500]) {
    net.set(t, status);
    net.set(other, status);
    const f = await ask(other);
    assert.strictEqual(f.res?.status, status, `status ${status} passed through for uncached tile`);
    assert.strictEqual(kept('vector-out').has(other), false, `status ${status} response not cached`);
    now += 20 * DAY;
    const h = await ask(t);
    assert.strictEqual(h.text, before, `cached tile still served when refresh gets ${status}`);
    assert.strictEqual(await kept('vector-out').get(t)!.clone().text(), before, `status ${status} refresh preserves cached tile`);
  }

  net.delete(t);
  net.delete(other);
  const back = await ask(other);
  assert.strictEqual(back.res?.status, 200, 'recovers when host returns');
  assert.strictEqual(kept('vector-out').has(other), true, 'recovered tile is cached');
}

// ---- TileJSON SWR with separate per-step counts ----
{
  const tj = OUTSIDE.tilejson;
  asked = [];
  const tj1 = await ask(tj);
  assert.strictEqual(tj1.handled, true, 'TileJSON request is handled');
  assert.strictEqual(asked.length, 1, 'initial TileJSON fetch makes 1 request');
  assert.strictEqual(kept('static').has(tj), true, 'TileJSON stored in static cache');

  asked = [];
  const tj2 = await ask(tj);
  assert.strictEqual(tj2.text, tj1.text, 'second TileJSON call serves cached copy immediately');
  assert.strictEqual(asked.length, 1, 'second TileJSON call triggers 1 background SWR fetch');

  const tj3 = await ask(tj);
  assert.notStrictEqual(tj3.text, tj1.text, 'third TileJSON call sees updated copy');
  const last = await kept('static').get(tj)!.clone().text();

  net.set(tj, 'down');
  const tjOff = await ask(tj);
  assert.strictEqual(tjOff.text, last, 'offline serves cached TileJSON');

  net.set(tj, 503);
  const tj503 = await ask(tj);
  assert.strictEqual(tj503.text, last, '503 serves cached TileJSON');
  assert.strictEqual(await kept('static').get(tj)!.clone().text(), last, '503 refresh preserves cached TileJSON');

  net.delete(tj);
  asked = [];
  const tjAgain = await ask(tj + '?again');
  assert.strictEqual(tjAgain.handled, false, '?again bypasses service worker');
  assert.strictEqual(asked.length, 0, '?again triggers no SW fetch');
}

// ---- ignored requests, opaque responses, cache cap, and activate cleanup ----
{
  const ignored = [
    'https://tiles.openfreemap.org/styles/liberty',
    'https://tiles.openfreemap.org/fonts/Noto%20Sans%20Regular/0-255.pbf',
    'https://tiles.openfreemap.org/planet/',
    'https://openfreemap.org/',
    'https://tiles.openfreemap.org.example/planet/1/2/3.pbf',
  ];
  for (const u of ignored) {
    assert.strictEqual((await ask(u)).handled, false, `ignored URL: ${u}`);
  }
  assert.strictEqual((await ask(tile(14, 1, 2), { method: 'POST' })).handled, false, 'POST ignored');
  assert.strictEqual((await ask(tile(14, 1, 2), { headers: { range: 'bytes=0-9' } })).handled, false, 'Range request ignored');

  const opaque = tile(14, 9000, 5000);
  Object.assign(globalThis, {
    fetch: (u: string | { url: string }) =>
      network(u).then((r) => {
        Object.defineProperty(r, 'type', { value: 'opaque' });
        return r;
      }),
  });
  await ask(opaque);
  Object.assign(globalThis, { fetch: network });
  assert.strictEqual(kept('vector-out').has(opaque), false, 'opaque response not cached');

  await ask(SWISS);
  assert.strictEqual(kept('vector').has(SWISS), true, 'Swiss tile stored in vector cache');
  assert.strictEqual(kept('vector-out').has(SWISS), false, 'Swiss tile not in vector-out cache');
  const swBefore = kept('vector').size;
  for (let i = 0; i < 300; i++) await ask(tile(14, 8000 + i, 5300));
  const outN = kept('vector-out').size;
  assert.ok(outN >= 250 && outN <= 275, `outside cache capped near 250 (got ${outN})`);
  assert.strictEqual(kept('vector-out').has(tile(14, 8000, 5300)), false, 'oldest outside tile evicted');
  assert.strictEqual(kept('vector-out').has(tile(14, 8299, 5300)), true, 'newest outside tile retained');
  assert.strictEqual(kept('vector').size, swBefore, 'Swiss vector cache size untouched');
  net.set(SWISS, 'down');
  for (const u of [...kept('vector-out').keys()].slice(0, 5)) net.set(u, 'down');
  assert.strictEqual((await ask(SWISS)).res?.status, 200, 'Swiss cached tile still served offline');

  const waits: Promise<unknown>[] = [];
  stores.set('santiago-map-vector-v0', new MockCache());
  handlers.get('activate')!({ waitUntil: (p: Promise<unknown>) => waits.push(p) });
  await Promise.all(waits);
  assert.strictEqual(stores.has('santiago-map-vector-out-v1'), true, 'activate keeps vector-out-v1');
  assert.strictEqual(stores.has('santiago-map-vector-v1'), true, 'activate keeps vector-v1');
  assert.strictEqual(stores.has('santiago-map-vector-v0'), false, 'activate drops legacy vector-v0');
}

console.log('sw: ok');
