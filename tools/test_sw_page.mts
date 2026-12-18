// The service worker's answer to the page (src/sw/sw.ts page()): the navigation preload's answer when there is one,
// the server's when it comes within SLOW_MS, else the kept copy if it is whole (marked as one: markCopy()), and the
// server's however long it takes when there is no copy. The worker runs here with its globals stubbed: Cache Storage
// in memory, fetch() answered by the test, and its timers 50 times as fast. Offline; exit code 1 on any failure.
//
//   node tools/test_sw_page.mts

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const ORIGIN = 'https://app.test', SCOPE = `${ORIGIN}/`;

/** Cache Storage in memory: an entry's body is read again on every match. */
class MemoryCache {
  entries = new Map<string, { body: ArrayBuffer; init: ResponseInit }>();
  async match(key: string | Request) {
    const e = this.entries.get(typeof key === 'string' ? key : key.url);
    return e ? new Response(e.body.slice(0), e.init) : undefined;
  }
  async put(key: string | Request, res: Response) {
    const body = await res.arrayBuffer();
    this.entries.set(typeof key === 'string' ? key : key.url, { body, init: { status: res.status, statusText: res.statusText, headers: res.headers } });
  }
  async delete(key: string | Request) { return this.entries.delete(typeof key === 'string' ? key : key.url); }
  async keys() { return [...this.entries.keys()].map((url) => ({ url })); }
}
const stores = new Map<string, MemoryCache>();
const g = globalThis as Record<string, unknown>;
g.caches = {
  async open(name: string) { if (!stores.has(name)) stores.set(name, new MemoryCache()); return stores.get(name)!; },
  async keys() { return [...stores.keys()]; },
  async delete(name: string) { return stores.delete(name); },
};

/** fetch() as the test answers it: each call waits for `answer` (set per case). */
const fetched: string[] = [];
let answer: (url: string) => Promise<Response> = () => new Promise(() => {});
g.fetch = (input: string | { url: string }) => {
  const url = typeof input === 'string' ? input : input.url;
  fetched.push(url);
  return answer(url);
};
const realSetTimeout = setTimeout;
g.setTimeout = (fn: () => void, ms = 0) => realSetTimeout(fn, ms / 50);

const listeners = new Map<string, (event: unknown) => void>();
let preloadEnabled = false;
g.self = {
  location: { origin: ORIGIN },
  registration: { scope: SCOPE, navigationPreload: { enable: async () => { preloadEnabled = true; } } },
  navigator: { onLine: true },
  clients: { claim: async () => {}, matchAll: async () => [], get: async () => undefined },
  addEventListener: (type: string, fn: (event: unknown) => void) => listeners.set(type, fn),
  skipWaiting: async () => {},
};
g.WindowClient = class {};

const sw = '../src/sw/sw.ts'; // (by a name tsc does not follow: the worker is checked with its own globals, src/sw)
await import(sw);

const PAGE = 'santiago-map-page-v1', CODE = 'santiago-map-code-v1';
const pageHtml = (build: string, extra = '') => `<!doctype html><html lang="en"><head><script type="module" src="main-${build}.js"></script>`
  + `<script src="config.js"></script></head><body>${extra}</body></html>`;
/** A file as the server answers it (fetch()'s answers are "basic", from the page's address). */
function served(body: string, type = 'text/html; charset=utf-8', url = SCOPE): Response {
  const res = new Response(body, { status: 200, headers: { 'content-type': type } });
  Object.defineProperty(res, 'type', { value: 'basic' });
  Object.defineProperty(res, 'url', { value: url });
  const clone = res.clone.bind(res); // (a copy is of the same kind, as in a browser)
  Object.defineProperty(res, 'clone', { value: () => Object.defineProperties(clone(), { type: { value: 'basic' }, url: { value: url } }) });
  return res;
}
async function keepCopy(build: string) {
  await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(CODE))
    .put(`${ORIGIN}/main-${build}.js`, new Response('//', { headers: { 'content-type': 'text/javascript' } }));
  await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(PAGE)).put(SCOPE, new Response(pageHtml(build)));
}
const keptHtml = async () => (await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(PAGE)).match(SCOPE))?.text();

/** Opens the page; resolves to the worker's answer and the work it goes on with (waitUntil). */
function open(preload?: Promise<Response | undefined>) {
  let answered: Promise<Response> | null = null;
  const pending: Promise<unknown>[] = [];
  listeners.get('fetch')!({
    request: { method: 'GET', url: SCOPE, mode: 'navigate', headers: new Headers(), cache: 'default' },
    clientId: '', resultingClientId: 'tab-1', preloadResponse: preload,
    respondWith: (p: Promise<Response>) => { answered = p; },
    waitUntil: (p: Promise<unknown>) => { pending.push(p); },
  });
  if (!answered) throw new Error('the worker did not answer the page');
  return { res: answered as Promise<Response>, settled: async () => { for (let n = 0; n < pending.length; n++) await pending[n]; } };
}
/** A promise and its resolve(), for an answer that comes when the test says so. */
function later<T>() { let resolve!: (v: T) => void; const p = new Promise<T>((r) => { resolve = r; }); return { p, resolve }; }

console.log('activate');
{
  const waits: Promise<unknown>[] = [];
  listeners.get('activate')!({ waitUntil: (p: Promise<unknown>) => waits.push(p) });
  await Promise.all(waits);
  check(preloadEnabled, 'navigation preload is enabled');
}

console.log('the navigation preload');
{
  fetched.length = 0;
  answer = () => Promise.reject(new Error('fetched again'));
  const res = await open(Promise.resolve(served(pageHtml('AAAAAAAA', 'preloaded')))).res;
  check((await res.text()).includes('preloaded'), "its answer is the page's");
  check(!fetched.includes(SCOPE), 'the page is not fetched a second time');
}

console.log('a fast server');
{
  await keepCopy('BBBBBBBB');
  answer = (url) => Promise.resolve(url === SCOPE ? served(pageHtml('CCCCCCCC', 'fresh')) : served('//', 'text/javascript', url));
  const opened = open();
  const text = await (await opened.res).text();
  check(text.includes('fresh') && !text.includes('data-offline-copy'), "the server's page, though a copy is kept");
  await opened.settled();
  check((await keptHtml())?.includes('main-CCCCCCCC.js'), 'and kept, with its files');
}

console.log('a slow server, a whole copy kept');
{
  await keepCopy('DDDDDDDD');
  const net = later<Response>();
  answer = (url) => (url === SCOPE ? net.p : new Promise(() => {}));
  const opened = open();
  const text = await (await opened.res).text();
  check(text.includes('data-offline-copy="main-DDDDDDDD.js"'), 'the kept copy, marked as one (markCopy())');
  check(text.includes('src="config.js?sw-offline"'), "its scripts that keep their names come from the browser's cache");
  // the server answers late, with the same build: kept for the next start
  net.resolve(served(pageHtml('DDDDDDDD', 'late')));
  await opened.settled();
  check((await keptHtml())?.includes('late'), "the server's late answer of the same build is kept");
}

console.log('a slow server, its late answer of another build');
{
  await keepCopy('EEEEEEEE');
  const net = later<Response>();
  answer = (url) => (url === SCOPE ? net.p : new Promise(() => {}));
  const opened = open();
  check((await (await opened.res).text()).includes('data-offline-copy="main-EEEEEEEE.js"'), 'the kept copy');
  net.resolve(served(pageHtml('FFFFFFFF', 'newer')));
  await opened.settled();
  check((await keptHtml())?.includes('main-EEEEEEEE.js'), 'the copy stays: it is the page last run');
}

console.log('a slow server, no copy');
{
  await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(PAGE)).delete(SCOPE);
  const net = later<Response>();
  answer = (url) => (url === SCOPE ? net.p : new Promise(() => {}));
  const opened = open();
  let done = false;
  void opened.res.then(() => { done = true; });
  await new Promise((r) => realSetTimeout(r, 300)); // well past SLOW_MS (3.5 s, here 70 ms)
  check(!done, 'still waiting for the server');
  net.resolve(served(pageHtml('GGGGGGGG', 'slow but there')));
  check((await (await opened.res).text()).includes('slow but there'), "then the server's page");
}

console.log('a copy that is not whole');
{
  await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(PAGE)).put(SCOPE, new Response(pageHtml('HHHHHHHH')));
  const net = later<Response>();
  answer = (url) => (url === SCOPE ? net.p : new Promise(() => {}));
  const opened = open();
  realSetTimeout(() => net.resolve(served(pageHtml('IIIIIIII', 'server'))), 300);
  check((await (await opened.res).text()).includes('server'), 'not answered: its script is not kept');
}

console.log('no connection');
{
  await keepCopy('JJJJJJJJ');
  (g.self as { navigator: { onLine: boolean } }).navigator.onLine = false;
  answer = () => Promise.reject(new TypeError('Failed to fetch'));
  check((await (await open().res).text()).includes('data-offline-copy="main-JJJJJJJJ.js"'), 'the kept copy, at once');
  (g.self as { navigator: { onLine: boolean } }).navigator.onLine = true;
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
