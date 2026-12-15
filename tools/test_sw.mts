// Service-worker tests for outside map tiles, TileJSON SWR, offline/error resilience, caps, and cache cleanup.
import { OUTSIDE } from '../src/map-outside-source.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
class MockCache {
  map = new Map<string, Response>();
  private k(k: string | { url: string }) { return typeof k === 'string' ? k : k.url; }
  match(k: string | { url: string }) { return Promise.resolve(this.map.get(this.k(k))?.clone()); }
  put(k: string | { url: string }, r: Response) { this.map.delete(this.k(k)); this.map.set(this.k(k), r); return Promise.resolve(); }
  delete(k: string | { url: string }) { return Promise.resolve(this.map.delete(this.k(k))); }
  keys() { return Promise.resolve([...this.map.keys()].map((url) => ({ url }))); }
}
const stores = new Map<string, MockCache>(), handlers = new Map<string, (e: unknown) => void>(), net = new Map<string, number | 'down'>();
let asked: string[] = [], answers = 0, now = Date.UTC(2026, 11, 14, 12);
Date.now = () => now;
const network = (input: string | { url: string }): Promise<Response> => {
  const url = typeof input === 'string' ? input : input.url; asked.push(url);
  const st = net.get(url) ?? 200;
  if (st === 'down') return Promise.reject(new TypeError('Failed to fetch'));
  const res = new Response(st === 200 ? `${url} #${++answers}` : 'no', { status: st, headers: { 'content-type': 'application/x-protobuf', 'content-encoding': 'gzip', 'content-length': '7' } });
  Object.defineProperty(res, 'type', { value: 'cors' }); Object.defineProperty(res, 'url', { value: url }); return Promise.resolve(res);
};
Object.assign(globalThis, {
  self: { location: { origin: 'https://app.example' }, registration: { scope: 'https://app.example/' }, navigator: { onLine: true },
    clients: { claim: () => Promise.resolve(), matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) }, skipWaiting: () => Promise.resolve(),
    addEventListener: (t: string, fn: (e: unknown) => void) => handlers.set(t, fn) },
  caches: { open: (n: string) => { if (!stores.has(n)) stores.set(n, new MockCache()); return Promise.resolve(stores.get(n)!); }, keys: () => Promise.resolve([...stores.keys()]), delete: (n: string) => Promise.resolve(stores.delete(n)) },
  fetch: network,
});
await import(String(new URL('../src/sw/sw.ts', import.meta.url)));

async function ask(url: string, init?: RequestInit): Promise<{ handled: boolean; res: Response | null; error: unknown; text: string | null }> {
  let ans: Promise<Response> | null = null; const waits: Promise<unknown>[] = [];
  handlers.get('fetch')!({ request: new Request(url, init), clientId: '', resultingClientId: '', respondWith: (r: Promise<Response>) => { ans = Promise.resolve(r); }, waitUntil: (p: Promise<unknown>) => waits.push(p) });
  let res: Response | null = null, error: unknown = null;
  if (ans) await (ans as Promise<Response>).then((r) => { res = r; }, (e: unknown) => { error = e; });
  await Promise.all(waits);
  return { handled: !!ans, res, error, text: res ? await (res as Response).clone().text() : null };
}
const kept = (s: string) => stores.get(`santiago-map-${s}-v1`)?.map ?? new Map<string, Response>();
const DAY = 864e5, tile = (z: number, x: number, y: number) => `https://tiles.openfreemap.org/planet/20261122_124456_pt/${z}/${x}/${y}.pbf`;
const SWISS = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8540/5721.pbf';

const t = tile(14, 8801, 5372), other = tile(14, 8802, 5372), first = await ask(t), stored = kept('vector-out').get(t)!;
check(first.handled && first.res?.status === 200 && asked.length === 1 && kept('vector-out').has(t) && !kept('vector').has(t)
  && !stored.headers.has('content-encoding') && !stored.headers.has('content-length') && Number(stored.headers.get('x-stored-at')) === now, 'tile fetched, unzipped, cached in vector-out');
asked = []; const second = await ask(t); now += 13 * DAY; await ask(t);
check(second.text === first.text && asked.length === 0, 'tile cache hit for 13 days');
now += 2 * DAY; const old = await ask(t);
check(old.text === first.text && asked.length === 1 && asked[0] === t && await kept('vector-out').get(t)!.clone().text() !== first.text, 'tile SWR after 14 days replaces entry');

const before = await kept('vector-out').get(t)!.clone().text();
net.set(t, 'down'); net.set(other, 'down'); asked = [];
const offline = await ask(t); now += 20 * DAY; const stale = await ask(t), miss = await ask(other);
check(offline.text === before && stale.text === before && asked.length === 2 && await kept('vector-out').get(t)!.clone().text() === before
  && miss.handled && !miss.res && miss.error instanceof TypeError && !kept('vector-out').has(other), 'offline serves cached/stale & fails uncached');
for (const status of [503, 404, 500]) {
  net.set(t, status); net.set(other, status);
  const f = await ask(other); now += 20 * DAY; const h = await ask(t);
  check(f.res?.status === status && !kept('vector-out').has(other) && h.text === before && await kept('vector-out').get(t)!.clone().text() === before, `status ${status} passed through, cached kept`);
}
net.delete(t); net.delete(other); check((await ask(other)).res?.status === 200 && kept('vector-out').has(other), 'recovers when host returns');

const tj = OUTSIDE.tilejson; asked = [];
const tj1 = await ask(tj); asked = []; const tj2 = await ask(tj), tj3 = await ask(tj), last = await kept('static').get(tj)!.clone().text();
check(tj1.handled && kept('static').has(tj) && tj2.text === tj1.text && asked.length === 2 && tj3.text !== tj1.text, 'TileJSON cached & SWR refreshed');
net.set(tj, 'down'); const tjOff = await ask(tj); net.set(tj, 503); const tj503 = await ask(tj); net.delete(tj); asked = []; const tjAgain = await ask(tj + '?again');
check(tjOff.text === last && tj503.text === last && await kept('static').get(tj)!.clone().text() === last && !tjAgain.handled && asked.length === 0, 'TileJSON offline/503 resilience & ?again bypass');

const ignored = ['https://tiles.openfreemap.org/styles/liberty', 'https://tiles.openfreemap.org/fonts/Noto%20Sans%20Regular/0-255.pbf', 'https://tiles.openfreemap.org/planet/', 'https://openfreemap.org/', 'https://tiles.openfreemap.org.example/planet/1/2/3.pbf'];
for (const u of ignored) check(!(await ask(u)).handled, `ignored: ${u}`);
check(!(await ask(tile(14, 1, 2), { method: 'POST' })).handled && !(await ask(tile(14, 1, 2), { headers: { range: 'bytes=0-9' } })).handled, 'non-GET & range ignored');
const opaque = tile(14, 9000, 5000);
Object.assign(globalThis, { fetch: (u: string | { url: string }) => network(u).then((r) => { Object.defineProperty(r, 'type', { value: 'opaque' }); return r; }) });
await ask(opaque); Object.assign(globalThis, { fetch: network });
check(!kept('vector-out').has(opaque), 'opaque response not cached');

await ask(SWISS); const swBefore = kept('vector').size;
for (let i = 0; i < 300; i++) await ask(tile(14, 8000 + i, 5300));
const outN = kept('vector-out').size;
net.set(SWISS, 'down'); for (const u of [...kept('vector-out').keys()].slice(0, 5)) net.set(u, 'down');
check(kept('vector').has(SWISS) && !kept('vector-out').has(SWISS) && outN >= 250 && outN <= 275
  && !kept('vector-out').has(tile(14, 8000, 5300)) && kept('vector-out').has(tile(14, 8299, 5300))
  && kept('vector').size === swBefore && (await ask(SWISS)).res?.status === 200, 'outside cache capped ~250 without affecting Swiss cache');

const waits: Promise<unknown>[] = []; stores.set('santiago-map-vector-v0', new MockCache());
handlers.get('activate')!({ waitUntil: (p: Promise<unknown>) => waits.push(p) }); await Promise.all(waits);
check(stores.has('santiago-map-vector-out-v1') && stores.has('santiago-map-vector-v1') && !stores.has('santiago-map-vector-v0'), 'activate keeps current caches and drops v0');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
