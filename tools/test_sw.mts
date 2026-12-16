// Service-worker tests for outside map tiles, TileJSON SWR, offline/error resilience, caps, and cache cleanup.
import assert from 'node:assert/strict';
import { OUTSIDE } from '../src/map-outside-source.ts';
import { checkEq } from './dach-test-helpers.mts';

class MockCache {
  map = new Map<string, Response>();
  private k = (k: string | { url: string }) => (typeof k === 'string' ? k : k.url);
  match = (k: string | { url: string }) => Promise.resolve(this.map.get(this.k(k))?.clone());
  put = (k: string | { url: string }, r: Response) => (this.map.delete(this.k(k)), this.map.set(this.k(k), r), Promise.resolve());
  delete = (k: string | { url: string }) => Promise.resolve(this.map.delete(this.k(k)));
  keys = () => Promise.resolve([...this.map.keys()].map((url) => ({ url })));
}
const stores = new Map<string, MockCache>(), handlers = new Map<string, (e: unknown) => void>(), net = new Map<string, number | 'down'>();
let asked: string[] = [], answers = 0, now = Date.UTC(2026, 11, 14, 12);
Date.now = () => now;
const network = (input: string | { url: string }): Promise<Response> => {
  const url = typeof input === 'string' ? input : input.url, st = net.get(url) ?? 200;
  asked.push(url);
  if (st === 'down') return Promise.reject(new TypeError('Failed to fetch'));
  const res = new Response(st === 200 ? `${url} #${++answers}` : 'no', { status: st, headers: { 'content-type': 'application/x-protobuf', 'content-encoding': 'gzip', 'content-length': '7' } });
  // (as a browser gives a readable answer of another site: Node's own would be of type "default")
  Object.defineProperty(res, 'type', { value: 'cors' }); Object.defineProperty(res, 'url', { value: url });
  return Promise.resolve(res);
};
Object.assign(globalThis, {
  self: { location: { origin: 'https://app.example' }, registration: { scope: 'https://app.example/' }, navigator: { onLine: true }, clients: { claim: () => Promise.resolve(), matchAll: () => Promise.resolve([]), get: () => Promise.resolve(undefined) }, skipWaiting: () => Promise.resolve(), addEventListener: (t: string, fn: (e: unknown) => void) => handlers.set(t, fn) },
  caches: { open: (n: string) => Promise.resolve(stores.get(n) ?? (stores.set(n, new MockCache()), stores.get(n)!)), keys: () => Promise.resolve([...stores.keys()]), delete: (n: string) => Promise.resolve(stores.delete(n)) },
  fetch: network,
});
// (by an address made here: the worker's file is checked with its own tsconfig, src/sw, not with the tools')
await import(String(new URL('../src/sw/sw.ts', import.meta.url)));

async function ask(url: string, init?: RequestInit) {
  let ans: Promise<Response> | null = null, res: Response | null = null, error: unknown = null;
  const waits: Promise<unknown>[] = [];
  handlers.get('fetch')!({ request: new Request(url, init), clientId: '', resultingClientId: '', respondWith: (r: Promise<Response>) => { ans = Promise.resolve(r); }, waitUntil: (p: Promise<unknown>) => waits.push(p) });
  if (ans) await (ans as Promise<Response>).then((r) => { res = r; }, (e: unknown) => { error = e; });
  await Promise.all(waits);
  return { handled: !!ans, res: res as Response | null, error, text: res ? await (res as Response).clone().text() : null };
}
const kept = (s: string) => stores.get(`santiago-map-${s}-v1`)?.map ?? new Map<string, Response>();
const DAY = 864e5, tile = (z: number, x: number, y: number) => `https://tiles.openfreemap.org/planet/20261122_124456_pt/${z}/${x}/${y}.pbf`;
const SWISS = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8540/5721.pbf';

{
  const t = tile(14, 8801, 5372), first = await ask(t), stored = kept('vector-out').get(t)!;
  checkEq([
    [first.handled, true, 'first handled'], [first.res?.status, 200, 'status 200'], [asked.length, 1, '1 req'], [kept('vector-out').has(t), true, 'in vector-out'],
    [kept('vector').has(t), false, 'not in vector'], [stored.headers.has('content-encoding'), false, 'unzipped'], [stored.headers.has('content-length'), false, 'no content-length'], [Number(stored.headers.get('x-stored-at')), now, 'x-stored-at'],
  ]);
  asked = []; const second = await ask(t); now += 13 * DAY; await ask(t); const reqsAt13 = asked.length; now += 2 * DAY; const old = await ask(t);
  checkEq([[second.text, first.text, 'cached hit'], [reqsAt13, 0, 'fresh 13d'], [old.text, first.text, 'stale at 15d'], [await kept('vector-out').get(t)!.clone().text() !== first.text, true, 'refresh replaced']]);
  assert.deepStrictEqual(asked, [t], '14d background revalidation');
}
{
  const t = tile(14, 8801, 5372), other = tile(14, 8802, 5372), before = await kept('vector-out').get(t)!.clone().text();
  net.set(t, 'down'); net.set(other, 'down'); asked = [];
  const offline = await ask(t), reqFresh = asked.length; now += 20 * DAY; const stale = await ask(t), reqStale = asked.length, miss = await ask(other);
  checkEq([
    [offline.text, before, 'offline fresh'], [reqFresh, 0, '0 reqs fresh'], [stale.text, before, 'offline stale'], [reqStale, 1, '1 bg refresh'],
    [await kept('vector-out').get(t)!.clone().text(), before, 'failed refresh keeps entry'], [miss.handled, true, 'miss handled'],
    [miss.res, null, 'miss no res'], [miss.error instanceof TypeError, true, 'miss TypeError'], [kept('vector-out').has(other), false, 'miss not cached'],
  ]);
  for (const status of [503, 404, 500]) {
    net.set(t, status); net.set(other, status);
    const f = await ask(other); now += 20 * DAY; const h = await ask(t);
    checkEq([[f.res?.status, status, `status ${status}`], [kept('vector-out').has(other), false, `${status} not cached`], [h.text, before, `${status} serves cached`], [await kept('vector-out').get(t)!.clone().text(), before, `${status} preserves cached`]]);
  }
  net.delete(t); net.delete(other); const back = await ask(other);
  checkEq([[back.res?.status, 200, 'recovers 200'], [kept('vector-out').has(other), true, 'recovered cached']]);
}
{
  const tj = OUTSIDE.tilejson; asked = []; const tj1 = await ask(tj), n1 = asked.length; asked = [];
  const tj2 = await ask(tj), n2 = asked.length, tj3 = await ask(tj), last = await kept('static').get(tj)!.clone().text();
  net.set(tj, 'down'); const tjOff = (await ask(tj)).text;
  net.set(tj, 503); const tj503 = (await ask(tj)).text, tjAfter503 = await kept('static').get(tj)!.clone().text();
  net.delete(tj); asked = []; const again = await ask(tj + '?again');
  checkEq([
    [tj1.handled, true, 'TJ handled'], [n1, 1, 'TJ 1 req'], [kept('static').has(tj), true, 'TJ in static'], [tj2.text, tj1.text, 'TJ2 cached'],
    [n2, 1, 'TJ2 SWR'], [tj3.text !== tj1.text, true, 'TJ3 updated'], [tjOff, last, 'TJ offline'], [tj503, last, 'TJ 503'],
    [tjAfter503, last, 'TJ 503 kept'], [again.handled, false, '?again bypasses'], [asked.length, 0, '?again 0 reqs'],
  ]);
}
{
  for (const u of ['https://tiles.openfreemap.org/styles/liberty', 'https://tiles.openfreemap.org/fonts/Noto%20Sans%20Regular/0-255.pbf', 'https://tiles.openfreemap.org/planet/', 'https://openfreemap.org/', 'https://tiles.openfreemap.org.example/planet/1/2/3.pbf']) assert.strictEqual((await ask(u)).handled, false, `ignored: ${u}`);
  const opaque = tile(14, 9000, 5000);
  Object.assign(globalThis, { fetch: (u: string | { url: string }) => network(u).then((r) => (Object.defineProperty(r, 'type', { value: 'opaque' }), r)) });
  await ask(opaque); Object.assign(globalThis, { fetch: network });
  await ask(SWISS); const swBefore = kept('vector').size;
  for (let i = 0; i < 300; i++) await ask(tile(14, 8000 + i, 5300));
  const outN = kept('vector-out').size;
  net.set(SWISS, 'down'); for (const u of [...kept('vector-out').keys()].slice(0, 5)) net.set(u, 'down');
  const waits: Promise<unknown>[] = []; stores.set('santiago-map-vector-v0', new MockCache());
  handlers.get('activate')!({ waitUntil: (p: Promise<unknown>) => waits.push(p) }); await Promise.all(waits);
  checkEq([
    [(await ask(tile(14, 1, 2), { method: 'POST' })).handled, false, 'POST ignored'], [(await ask(tile(14, 1, 2), { headers: { range: 'bytes=0-9' } })).handled, false, 'Range ignored'],
    [kept('vector-out').has(opaque), false, 'opaque not cached'], [kept('vector').has(SWISS), true, 'Swiss in vector'], [kept('vector-out').has(SWISS), false, 'Swiss not in vector-out'],
    [outN >= 250 && outN <= 275, true, `cap near 250 (${outN})`], [kept('vector-out').has(tile(14, 8000, 5300)), false, 'oldest evicted'], [kept('vector-out').has(tile(14, 8299, 5300)), true, 'newest kept'],
    [kept('vector').size, swBefore, 'Swiss untouched'], [(await ask(SWISS)).res?.status, 200, 'Swiss offline 200'],
    [stores.has('santiago-map-vector-out-v1'), true, 'keeps vector-out-v1'], [stores.has('santiago-map-vector-v1'), true, 'keeps vector-v1'], [stores.has('santiago-map-vector-v0'), false, 'drops v0'],
  ]);
}
console.log('sw: ok');
