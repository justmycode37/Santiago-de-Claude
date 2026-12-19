// src/engine.ts's call(), with the network stubbed: the meta is asked for as the page starts, and its answer read
// once the client has loaded; a request that cannot be put into protobuf (a NaN position) is refused without leaving
// the page and does not mark the engine down; a request that reaches no engine does; a client's module that cannot
// be fetched, is gone (the site updated) or slow to come (src/lazy.ts stubbed); an engine that answers "busy" stays
// available, one that fails does not.
// Offline; exit code 1 on any failure.
//
//   node tools/test_engine_call.mts
import { mock } from 'node:test';
import { requestHeader } from '@connectrpc/connect/protocol-grpc-web';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// an engine that answers every call with an empty message (gRPC-Web: the message's frame, then the trailers'), until
// it is gone; `status`: the gRPC status it answers every call with instead (trailers alone)
let sent = 0, up = true, hang = false, status = 0;
const asked: { url: string; headers: Record<string, string> }[] = [];
const frame = (flag: number, body: Uint8Array) => [flag, ...new Uint8Array(new Uint32Array([body.length]).buffer).reverse(), ...body];
const trailers = (s: number) => frame(0x80, new TextEncoder().encode(`grpc-status: ${s}\r\n`));
const answer = () => new Uint8Array(status ? trailers(status) : [...frame(0, new Uint8Array()), ...trailers(0)]);
Object.assign(globalThis, {
  location: { search: '?kante=http://localhost:1' },
  window: { APP_CONFIG: {} },
  fetch: async (url: unknown, init?: RequestInit) => {
    sent++;
    asked.push({ url: String(url), headers: Object.fromEntries(new Headers(init?.headers)) });
    // hang: no answer until the request is aborted
    if (hang) return new Promise((_ok, no) => init?.signal?.addEventListener('abort', () => no(new DOMException('aborted', 'AbortError'))));
    if (!up) throw new TypeError('Failed to fetch');
    return new Response(answer(), { headers: { 'content-type': 'application/grpc-web+proto' } });
  },
});
// src/lazy.ts, which loads the client's module: as it is (Node imports the module at once), or failing as it fails
// in a page (`loading`), or held back (a slow download) until `held` lets it come
class LoadError extends Error {
  failure: string;
  constructor(message: string, failure: string) { super(message); this.failure = failure; }
}
let loading: 'ok' | 'offline' | 'updated' | 'slow' = 'ok';
const held: (() => void)[] = [];
mock.module(new URL('../src/lazy.ts', import.meta.url).href, { exports: {
  LoadError,
  load: (_base: string, part: () => Promise<unknown>) => (loading === 'ok' ? part() : loading === 'slow' ? new Promise((ok) => held.push(() => ok(part())))
    : Promise.reject(new LoadError('Could not load engine-rpc', loading))),
  reloadNote: (e: unknown, action: string) => (e instanceof LoadError && e.failure !== 'offline' ? `Reload the page ${action}.` : null),
} });
// (by its URL: engine.ts is the page's, typed against the DOM, which the tools' type check has not got; `fresh`:
// another copy of it, as a page that has just started)
const fresh = async (tag: string) => (await import(new URL('../src/engine.ts?' + tag, import.meta.url).href)).KANTE;
const { KANTE } = await import(new URL('../src/engine.ts', import.meta.url).href);
const { coord } = await import('../src/kante-api.ts');
console.log('The meta, as the page starts');
{
  check(sent === 1 && asked[0].url === 'http://localhost:1/kante.v1.Engine/GetMeta', `asked for at once: ${asked[0]?.url}`);
  check(JSON.stringify(asked[0].headers) === JSON.stringify(Object.fromEntries(requestHeader(true, undefined, undefined, false))), 'as the client asks for it');
  await new Promise((ok) => setTimeout(ok, 50));
  check(!KANTE.ok(), 'its answer waits for the client');
  KANTE.load(); // (src/main.ts, once the map has drawn)
  check(await KANTE.ready() && KANTE.available() && KANTE.ok(), 'the engine answers');
  check(sent === 1, 'the client reads that answer: no second request');
}
sent = 0;
const reason = (p: Promise<unknown>) => p.then(() => 'answered', (e) => `${KANTE.failure(e)} ${(e as { code?: number }).code ?? ''} ${(e as Error).message}`);

console.log('A request with a NaN position');
{
  const r = await reason(KANTE.search({ q: 'Bern', near: coord([NaN, NaN]) }));
  check(r.startsWith('refused 3 '), `refused as INVALID_ARGUMENT: ${r}`);
  check(sent === 0, 'never sent');
  check(KANTE.available(), 'the engine is not marked down');
  const s = KANTE.streamVehicles({ $typeName: 'kante.v1.BBox', southWest: coord([NaN, 46.9]), northEast: coord([7.5, 47]) }, new AbortController().signal);
  const sr = await reason(s.next());
  check(sr.startsWith('refused 3 ') && KANTE.available() && sent === 0, `nor is a stream of one: ${sr}`);
}
console.log('A request that reaches no engine');
{
  up = false;
  const r = await reason(KANTE.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
  check(r.startsWith('down ') && sent === 1, `down: ${r}`);
  check(!KANTE.available(), 'the engine is marked down');
}
console.log('Down, then the network comes back (search asks only while available())');
{
  const now = Date.now;
  let skew = 0;
  Date.now = () => now() + skew;
  try {
    skew = KANTE.RETRY_MS - 1000;
    check(!KANTE.available(), 'still down just before RETRY_MS');
    skew = KANTE.RETRY_MS;
    check(KANTE.available() && KANTE.available(), 'available again RETRY_MS after the failure');
    await reason(KANTE.search({ q: 'Bern', near: coord([NaN, NaN]) }));
    check(KANTE.available(), 'a request that is never sent gives the retry back');
    const f = reason(KANTE.formation('SBBP', '2026-11-24', '1'));
    check(KANTE.available(), 'a quiet call is not the retry (it says nothing about the engine)');
    await f;
    check(KANTE.available(), 'nor does it take the retry when it fails');
    const ac = new AbortController(), st = KANTE.streamVehicles({ $typeName: 'kante.v1.BBox', southWest: coord([7.4, 46.9]), northEast: coord([7.5, 47]) }, ac.signal);
    const sp = st.next();
    ac.abort();
    await sp.catch(() => null);
    check(KANTE.available(), 'and a stream aborted before any answer');
    const p = reason(KANTE.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
    check(!KANTE.available(), 'until a request is sent: that one is the retry, the others wait for its answer');
    const r = await p;
    check(r.startsWith('down ') && !KANTE.available(), `a failed retry marks it down for another RETRY_MS: ${r}`);
    skew = 2 * KANTE.RETRY_MS - 1000;
    check(!KANTE.available(), 'still down just before the next RETRY_MS');
    skew = 2 * KANTE.RETRY_MS;
    up = true;
    check(KANTE.available(), 'available again for the next retry');
    const r2 = await reason(KANTE.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
    check(r2 === 'answered' && KANTE.available() && KANTE.available(), `an answer marks it up, for every caller: ${r2}`);
    up = false;
    await reason(KANTE.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
    skew -= 60000;
    check(KANTE.available(), 'a clock set back ends the wait');
    // the retry, a stream, is on its way; another request fails in the same millisecond; the stream is then
    // aborted: it must not give back a retry that is no longer its own
    const t = Date.now();
    Date.now = () => t;
    hang = true;
    const ac2 = new AbortController(), st2 = KANTE.streamVehicles({ $typeName: 'kante.v1.BBox', southWest: coord([7.4, 46.9]), northEast: coord([7.5, 47]) }, ac2.signal);
    const sp2 = st2.next().catch(() => null);
    const before = sent;
    for (let i = 0; i < 20 && sent === before; i++) await new Promise((ok) => setTimeout(ok, 0));
    hang = false;
    check(sent > before && !KANTE.available(), 'the stream is the retry');
    const r3 = await reason(KANTE.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
    ac2.abort();
    await sp2;
    check(r3.startsWith('down ') && !KANTE.available(), `a failure while the retry is on its way is not given back with it: ${r3}`);
  } finally {
    Date.now = now;
  }
}

up = true;
console.log('The client\'s module cannot be fetched (offline), then can');
{
  const K = await fresh('offline');
  loading = 'offline';
  const r = await reason(K.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
  check(r.startsWith('down ') && !K.available(), `down, as a request that reaches no engine: ${r}`);
  loading = 'ok';
  const r2 = await reason(K.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
  check(r2 === 'answered' && K.available(), `the next call loads it: ${r2}`);
}
console.log('The site has been updated since the page loaded (the module is gone)');
{
  const K = await fresh('updated');
  const reloads: string[] = [];
  Object.assign(globalThis, { scriptFailed: (src: string) => reloads.push(src) });
  loading = 'updated';
  const r = await reason(K.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
  check(r.startsWith('down ') && r.includes('Reload the page'), `fails, saying a reload helps: ${r}`);
  check(K.available(), 'the engine is not marked down');
  check(reloads.length === 1 && reloads[0].includes('engine.ts'), `scriptFailed checks for an update (and reloads once): ${reloads}`);
  delete (globalThis as { scriptFailed?: unknown }).scriptFailed;
  loading = 'ok';
}
console.log('The client\'s module is slow to come');
{
  const K = await fresh('slow');
  loading = 'slow';
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    const p = reason(K.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
    mock.timers.tick(3000 + 4999);
    let settled = false;
    p.then(() => { settled = true; });
    for (let i = 0; i < 5; i++) await Promise.resolve();
    check(!settled, 'a call waits for it its timeout and LOAD_MS');
    mock.timers.tick(1);
    const r = await p;
    check(r.startsWith('down ') && r.includes('still loading') && K.available(), `then fails, not marking the engine down: ${r}`);
    const ac = new AbortController(), st = K.streamVehicles({ $typeName: 'kante.v1.BBox', southWest: coord([7.4, 46.9]), northEast: coord([7.5, 47]) }, ac.signal);
    const sp = st.next();
    ac.abort();
    const sr = await sp.then((x: IteratorResult<unknown>) => (x.done ? 'ended' : 'answered'), () => 'threw');
    check(sr === 'ended' && K.available(), `a stream aborted while it waits ends quietly: ${sr}`);
    // the meta asked as the page started waits for the client too, and does not stay busy
    K.load();
    for (let i = 0; i < 5; i++) await Promise.resolve();
    mock.timers.tick(4000 + 5000);
    check(await K.ready() === null && !K.ok(), 'the meta asked as the page started gives up');
  } finally {
    mock.timers.reset();
  }
  loading = 'ok';
  const before = sent;
  for (const done of held.splice(0)) done(); // (the download comes)
  check(await K.ready(true) && K.ok() && sent === before, 'and is asked again by the next caller (with the answer that came)');
}
console.log('The meta asked as the page started is old when the client comes');
{
  const K = await fresh('old');
  const now = Date.now;
  Date.now = () => now() + 30000;
  try {
    const before = sent;
    K.load();
    check(await K.ready() && K.ok() && sent === before + 1, 'it is asked again');
  } finally {
    Date.now = now;
  }
}
console.log('The page started offline (the meta asked then failed)');
{
  up = false;
  const before = sent;
  const K = await fresh('started-offline');
  await new Promise((ok) => setTimeout(ok, 10));
  up = true;
  K.load();
  check(await K.ready() && K.ok(), 'the meta is asked again once the client is there');
  check(sent === before + 2, 'with a request of its own, not the failed one');
}
console.log('A busy engine (RESOURCE_EXHAUSTED: no slot came free for the work)');
{
  const K = await fresh('busy');
  K.load();
  check(await K.ready() && K.available(), 'the engine answers');
  status = 8;
  const r = await reason(K.plan({}));
  check(r.startsWith('down 8 '), `the request failed: ${r}`);
  check(K.available(), 'the engine is not marked down: the next request is sent to it');
  status = 13;
  const r2 = await reason(K.plan({}));
  check(r2.startsWith('down 13 ') && !K.available(), `a failure of the engine (INTERNAL) marks it down: ${r2}`);
  status = 8;
  const now = Date.now;
  Date.now = () => now() + K.RETRY_MS;
  let r3: string;
  try {
    r3 = await reason(K.plan({})); // (the retry of the engine marked down)
  } finally {
    Date.now = now;
  }
  // (at the real time again, within RETRY_MS of the failure: available only if "busy" marked it up)
  check(r3.startsWith('down 8 ') && K.available(), `"busy" is an answer: the engine is up again after it: ${r3}`);
  status = 0;
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
