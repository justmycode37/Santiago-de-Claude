// Tests for the service worker's rules for the base map outside Switzerland (src/sw/sw.ts, docs/map-terrain.md, "When the outside host is down"):
// what of its host is kept, for how long, what is answered without a connection and when the host fails, and that
// none of it touches swisstopo's tiles. The worker's own file runs here against a stand-in for its surroundings
// (Cache Storage, fetch, its events). Offline; exit code 1 on any failure.
//
//   node tools/test_sw.mts
import { OUTSIDE } from '../src/map-outside-source.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- the worker's surroundings ----
/** Cache Storage: each cache keeps its answers in the order they were put. */
class MockCache {
  map = new Map<string, Response>();
  private key(k: string | { url: string }) { return typeof k === 'string' ? k : k.url; }
  match(k: string | { url: string }) { return Promise.resolve(this.map.get(this.key(k))?.clone()); }
  put(k: string | { url: string }, res: Response) { this.map.delete(this.key(k)); this.map.set(this.key(k), res); return Promise.resolve(); }
  delete(k: string | { url: string }) { return Promise.resolve(this.map.delete(this.key(k))); }
  keys() { return Promise.resolve([...this.map.keys()].map((url) => ({ url }))); }
}
const stores = new Map<string, MockCache>();
const cacheStorage = {
  open: (name: string) => { if (!stores.has(name)) stores.set(name, new MockCache()); return Promise.resolve(stores.get(name)!); },
  keys: () => Promise.resolve([...stores.keys()]),
  delete: (name: string) => Promise.resolve(stores.delete(name)),
};
type Handler = (event: unknown) => void;
const handlers = new Map<string, Handler>();
const scope = {
  location: { origin: 'https://app.example' },
  registration: { scope: 'https://app.example/' },
  navigator: { onLine: true },
  clients: { claim: () => Promise.resolve(), matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) },
  skipWaiting: () => Promise.resolve(),
  addEventListener: (type: string, fn: Handler) => { handlers.set(type, fn); },
};
/** The network: what each address answers now (a status, or 'down': no answer at all), and what was asked. */
const net = new Map<string, number | 'down'>();
let asked: string[] = [], answers = 0;
const answer = (url: string, status: number, body: string): Response => {
  const res = new Response(status === 200 ? body : 'no', { status, headers: { 'content-type': 'application/x-protobuf', 'content-encoding': 'gzip', 'content-length': '7' } });
  // (as a browser gives a readable answer of another site: Node's own would be of type "default")
  Object.defineProperty(res, 'type', { value: 'cors' });
  Object.defineProperty(res, 'url', { value: url });
  return res;
};
const network = (input: string | { url: string }): Promise<Response> => {
  const url = typeof input === 'string' ? input : input.url;
  asked.push(url);
  const now = net.get(url) ?? 200;
  return now === 'down' ? Promise.reject(new TypeError('Failed to fetch')) : Promise.resolve(answer(url, now, `${url}, answer ${++answers}`));
};
let now = Date.UTC(2026, 11, 14, 12);
Date.now = () => now;
Object.assign(globalThis, { self: scope, caches: cacheStorage, fetch: network });
// (by an address made here: the worker's file is checked with its own tsconfig, src/sw, not with the tools')
await import(String(new URL('../src/sw/sw.ts', import.meta.url)));

/** One request through the worker: its answer (null: left to the browser), and what it did afterwards. */
async function ask(url: string, init?: RequestInit): Promise<{ handled: boolean; res: Response | null; error: unknown; text: string | null }> {
  let answered: Promise<Response> | null = null;
  const waits: Promise<unknown>[] = [];
  handlers.get('fetch')!({ request: new Request(url, init), clientId: '', resultingClientId: '',
    respondWith: (r: Promise<Response>) => { answered = Promise.resolve(r); }, waitUntil: (p: Promise<unknown>) => { waits.push(p); } });
  let res: Response | null = null, error: unknown = null;
  if (answered) await (answered as Promise<Response>).then((r) => { res = r; }, (e: unknown) => { error = e; });
  await Promise.all(waits);
  return { handled: !!answered, res, error, text: res ? await (res as Response).clone().text() : null };
}
const kept = (store: string) => stores.get(`santiago-map-${store}-v1`)?.map ?? new Map<string, Response>();
const DAY = 864e5;
const WEEK = 'https://tiles.openfreemap.org/planet/20261122_124456_pt';
const tile = (z: number, x: number, y: number) => `${WEEK}/${z}/${x}/${y}.pbf`;
const SWISS = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8540/5721.pbf';

// ---- a tile of the outside base map ----
{
  const t = tile(14, 8801, 5372);
  const first = await ask(t);
  check(first.handled && first.res?.status === 200 && asked.length === 1, 'a tile is fetched the first time');
  check(kept('vector-out').has(t) && !kept('vector').has(t), 'and kept in the outside tiles\' own cache, not with swisstopo\'s');
  const stored = kept('vector-out').get(t)!;
  check(!stored.headers.has('content-encoding') && !stored.headers.has('content-length') && Number(stored.headers.get('x-stored-at')) === now, 'kept unzipped, with the time it was stored');
  asked = [];
  const second = await ask(t);
  check(second.text === first.text && asked.length === 0, 'the second time it comes from the cache: no request');
  now += 13 * DAY;
  await ask(t);
  check(asked.length === 0, 'still none 13 days later');
  now += 2 * DAY;
  const old = await ask(t);
  check(old.text === first.text && asked.length === 1 && asked[0] === t, 'after 14 days it is still answered from the cache at once, and fetched again for next time');
  check(await kept('vector-out').get(t)!.clone().text() !== first.text, '… the new one replaces it');
}

// ---- without a connection, and when the host fails ----
{
  const t = tile(14, 8801, 5372), other = tile(14, 8802, 5372);
  const before = await kept('vector-out').get(t)!.clone().text();
  net.set(t, 'down'); net.set(other, 'down');
  asked = [];
  const offline = await ask(t);
  check(offline.text === before && asked.length === 0, 'without a connection a kept tile is answered');
  now += 20 * DAY;
  const stale = await ask(t);
  check(stale.text === before && asked.length === 1, 'also one past its 14 days (the fetch for next time fails quietly)');
  check(await kept('vector-out').get(t)!.clone().text() === before, '… and the kept one stays');
  const none = await ask(other);
  check(none.handled && !none.res && none.error instanceof TypeError && !kept('vector-out').has(other), 'a tile not kept fails as it would without the worker: the map draws without it');
  for (const status of [503, 404, 500]) {
    net.set(t, status); net.set(other, status);
    const failing = await ask(other);
    check(failing.res?.status === status && !kept('vector-out').has(other), `the host answers ${status}: handed on, not kept`);
    now += 20 * DAY;
    const had = await ask(t);
    check(had.text === before && await kept('vector-out').get(t)!.clone().text() === before, `… and a kept tile is answered and stays, though its refresh got ${status}`);
  }
  net.delete(t); net.delete(other);
  const back = await ask(other);
  check(back.res?.status === 200 && kept('vector-out').has(other), 'the host is back: fetched and kept again');
}

// ---- the file that says where the tiles are this week ----
{
  const tj = OUTSIDE.tilejson;
  asked = [];
  const first = await ask(tj);
  check(first.handled && asked.length === 1 && kept('static').has(tj), 'the TileJSON is fetched and kept with the styles and fonts');
  asked = [];
  const second = await ask(tj);
  check(second.text === first.text && asked.length === 1, 'then answered from the cache at once and fetched again in the background, every time (the tiles\' address changes weekly)');
  const third = await ask(tj);
  check(third.text !== first.text, '… so the next visit has the new one');
  const last = await kept('static').get(tj)!.clone().text(); // (the one fetched while the third was answered)
  net.set(tj, 'down');
  const offline = await ask(tj);
  check(offline.text === last, 'without a connection the kept one is answered: the kept tiles can be found');
  net.set(tj, 503);
  const failing = await ask(tj);
  check(failing.text === last && await kept('static').get(tj)!.clone().text() === last, 'the host fails: the kept one is answered and stays');
  net.delete(tj);
  asked = [];
  const again = await ask(tj + '?again');
  check(!again.handled && asked.length === 0, 'asked for anew (a tile was gone, src/map-tiles.ts): left to the browser, past the kept copy');
}

// ---- only those: nothing else of the host, and swisstopo's tiles apart ----
{
  for (const url of ['https://tiles.openfreemap.org/styles/liberty', 'https://tiles.openfreemap.org/fonts/Noto%20Sans%20Regular/0-255.pbf', 'https://tiles.openfreemap.org/planet/',
    'https://openfreemap.org/', 'https://tiles.openfreemap.org.example/planet/1/2/3.pbf']) {
    check(!(await ask(url)).handled, `not the worker's: ${url}`);
  }
  check(!(await ask(tile(14, 1, 2), { method: 'POST' })).handled && !(await ask(tile(14, 1, 2), { headers: { range: 'bytes=0-9' } })).handled, 'nor a request that is not a plain GET');
  const opaque = tile(14, 9000, 5000);
  const realFetch = network;
  Object.assign(globalThis, { fetch: (u: string | { url: string }) => realFetch(u).then((r) => { Object.defineProperty(r, 'type', { value: 'opaque' }); return r; }) });
  await ask(opaque);
  Object.assign(globalThis, { fetch: network });
  check(!kept('vector-out').has(opaque), 'an answer that cannot be read (opaque) is not kept');

  await ask(SWISS);
  check(kept('vector').has(SWISS) && !kept('vector-out').has(SWISS), 'a tile of swisstopo\'s goes to its own cache');
  const swissBefore = kept('vector').size;
  for (let i = 0; i < 300; i++) await ask(tile(14, 8000 + i, 5300));
  const out = kept('vector-out').size;
  check(out <= 250 + 25 && out >= 250, `the outside tiles\' cache is kept to 250 (trimmed every 25 new ones: ${out} of 300 and more)`);
  check(!kept('vector-out').has(tile(14, 8000, 5300)) && kept('vector-out').has(tile(14, 8299, 5300)), 'the oldest go first');
  check(kept('vector').size === swissBefore && kept('vector').has(SWISS), 'and none of swisstopo\'s tiles goes for them');
  net.set(SWISS, 'down');
  for (const url of [...kept('vector-out').keys()].slice(0, 5)) net.set(url, 'down');
  check((await ask(SWISS)).res?.status === 200, 'the outside host down and no connection: swisstopo\'s kept tile is answered');
}

// ---- a new worker keeps the cache ----
{
  const waits: Promise<unknown>[] = [];
  stores.set('santiago-map-vector-v0', new MockCache());
  handlers.get('activate')!({ waitUntil: (p: Promise<unknown>) => { waits.push(p); } });
  await Promise.all(waits);
  check(stores.has('santiago-map-vector-out-v1') && stores.has('santiago-map-vector-v1') && !stores.has('santiago-map-vector-v0'), 'taking over, the worker keeps both tile caches and drops one of an older version');
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
