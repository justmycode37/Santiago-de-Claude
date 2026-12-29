// The service worker (apps/web/src/sw/sw.ts) after an update that moved the stations' two index scripts
// (station-index-<hash>.js, station-layout-index-<hash>.js) from the named data's cache to the app's code: the worker
// before stored them as data (BIG_DATA), so the copy it kept for a start without a connection lacks them in the code's
// cache. The new worker finds them there: the copy still starts offline, and keeping the same page again fills in
// what is missing. The worker runs in a sandbox with caches and fetch of its own. Offline; exit code 1 on any failure.
//
//   node apps/web/tests/test_sw_upgrade.mts
import fs from 'node:fs';
import vm from 'node:vm';
import * as esbuild from 'esbuild';
import { check, finish } from './test-util.mts';

const SOURCE = 'apps/web/src/sw/sw.ts';
const code = esbuild.buildSync({
  entryPoints: [SOURCE],
  bundle: true,
  format: 'iife',
  write: false,
  logLevel: 'silent',
}).outputFiles[0].text;
const version = /-v(\d+)`/.exec(fs.readFileSync(SOURCE, 'utf8'))![1];
const store = (name: string) => `santiago-map-${name}-v${version}`;

const SCOPE = 'https://example.test/app/';
const MAIN = `${SCOPE}main-ABCDEFGH.js`,
  INDEX = `${SCOPE}station-index-0123456789.js`,
  LAYOUTS = `${SCOPE}station-layout-index-abcdef0123.js`;
const PAGE_HTML = `<!doctype html><html><head><script src="station-layout-index-abcdef0123.js" onerror="scriptFailed(this.src)"></script>
<script src="station-index-0123456789.js" onerror="scriptFailed(this.src)"></script>
<script type="module" src="main-ABCDEFGH.js"></script></head></html>`;

type Key = string | { url: string };
const keyOf = (k: Key) => (typeof k === 'string' ? k : k.url);
class FakeCache {
  entries = new Map<string, Response>();
  async match(k: Key) {
    return this.entries.get(keyOf(k))?.clone();
  }
  async put(k: Key, res: Response) {
    this.entries.set(keyOf(k), res);
  }
  async delete(k: Key) {
    return this.entries.delete(keyOf(k));
  }
  async keys() {
    return [...this.entries.keys()].map((url) => new Request(url));
  }
}
class FakeCaches {
  all = new Map<string, FakeCache>();
  async open(name: string) {
    if (!this.all.has(name)) this.all.set(name, new FakeCache());
    return this.all.get(name)!;
  }
  async keys() {
    return [...this.all.keys()];
  }
  async delete(name: string) {
    return this.all.delete(name);
  }
  has(name: string, url: string) {
    return !!this.all.get(name)?.entries.has(url);
  }
}
const js = (body: string) => new Response(body, { headers: { 'content-type': 'text/javascript' } });
/** An answer as the browser gives one of the site's own: of type basic, at its address (also its clones). */
function basic(res: Response, url: string): Response {
  const clone = res.clone.bind(res);
  Object.defineProperties(res, {
    type: { value: 'basic' },
    url: { value: url },
    clone: { value: () => basic(clone(), url) },
  });
  return res;
}

/** A worker started in a sandbox with `caches` and `fetch`; returns how to send it a page's request. */
function startWorker(caches: FakeCaches, fetch: (req: unknown) => Promise<Response>) {
  const listeners = new Map<string, (e: unknown) => void>();
  const sandbox: Record<string, unknown> = {
    caches,
    fetch,
    Request,
    Response,
    Headers,
    URL,
    DOMException,
    console,
    Promise,
    setTimeout: (f: () => void) => setTimeout(f, 0), // (keepPage() waits 10 s for the page's own requests)
    clearTimeout,
    WindowClient: class {},
    location: new URL(SCOPE),
    navigator: { onLine: false },
    registration: { scope: SCOPE },
    clients: { claim: async () => {}, matchAll: async () => [], get: async () => undefined },
    skipWaiting: async () => {},
    addEventListener: (type: string, f: (e: unknown) => void) => listeners.set(type, f),
  };
  sandbox.self = sandbox;
  vm.runInNewContext(code, sandbox);
  return async function navigate(): Promise<{ res: Response | null; settled: Promise<unknown> }> {
    let answer: Promise<Response> | null = null;
    const waits: Promise<unknown>[] = [];
    listeners.get('fetch')!({
      request: { method: 'GET', url: SCOPE, mode: 'navigate', cache: 'default', headers: new Headers() },
      clientId: '',
      resultingClientId: 'tab-1',
      respondWith: (p: Promise<Response>) => {
        answer = p;
      },
      waitUntil: (p: Promise<unknown>) => {
        waits.push(p);
      },
    });
    const res = (await (answer as Promise<Response> | null)?.catch(() => null)) ?? null;
    return {
      res,
      settled: (async () => {
        for (let i = 0; i < waits.length; i++) await waits[i];
      })(),
    };
  };
}

/** What the worker before this update left: the page kept, its code in CODE, the stations' indexes in BIG_DATA. */
async function leftByOldWorker(withIndexes = true): Promise<FakeCaches> {
  const caches = new FakeCaches();
  await (await caches.open(store('page'))).put(
    SCOPE,
    new Response(PAGE_HTML, { headers: { 'content-type': 'text/html' } }),
  );
  await (await caches.open(store('code'))).put(MAIN, js('main'));
  if (withIndexes) {
    const big = await caches.open(store('big-data'));
    await big.put(INDEX, js('window.STATION3D_INDEX = {}'));
    await big.put(LAYOUTS, js('window.STATION_LAYOUT_IDS = []'));
  }
  return caches;
}
const offline = async () => {
  throw new TypeError('Failed to fetch');
};

console.log('a start without a connection, the first after the update');
{
  const caches = await leftByOldWorker();
  const { res } = await startWorker(caches, offline)();
  const html = res ? await res.text() : '';
  check(
    !!res && res.status === 200 && html.includes('data-offline-copy="main-ABCDEFGH.js"'),
    'the kept page is answered',
  );
  check(
    caches.has(store('code'), INDEX) && caches.has(store('code'), LAYOUTS),
    "the stations' indexes are now with the app's code",
  );
  check(
    !caches.has(store('big-data'), INDEX) && !caches.has(store('big-data'), LAYOUTS),
    "and no longer in the named data's cache",
  );
  check(!html.includes('sw-offline'), "the copy does not mark them (they come from the code's cache)");
}
{
  const caches = await leftByOldWorker(false);
  const { res } = await startWorker(caches, offline)();
  check(res === null, 'a copy whose indexes are nowhere is not answered (the browser shows it is offline)');
}

console.log('the same page again, with a connection');
{
  const caches = await leftByOldWorker();
  const asked: string[] = [];
  const { res, settled } = await startWorker(caches, async (req) => {
    const url = typeof req === 'string' ? req : (req as { url: string }).url;
    asked.push(url);
    if (url === SCOPE) return basic(new Response(PAGE_HTML, { headers: { 'content-type': 'text/html' } }), SCOPE);
    throw new TypeError('not expected: ' + url);
  })();
  await settled;
  check(!!res && res.status === 200, "the server's page is answered");
  check(
    caches.has(store('code'), INDEX) && caches.has(store('code'), LAYOUTS),
    "keeping it fills in the indexes the code's cache lacked",
  );
  check(asked.length === 1, 'from the other cache, without fetching them');
  check(caches.has(store('page'), SCOPE), 'the page stays kept');
}
{
  const caches = await leftByOldWorker(false);
  const { settled } = await startWorker(caches, async (req) => {
    const url = typeof req === 'string' ? req : (req as { url: string }).url;
    if (url === SCOPE) return basic(new Response(PAGE_HTML, { headers: { 'content-type': 'text/html' } }), SCOPE);
    return basic(js(`// ${url}`), url);
  })();
  await settled;
  check(
    caches.has(store('code'), INDEX) && caches.has(store('code'), LAYOUTS),
    'indexes found nowhere are fetched, though the page is the same',
  );
  check(caches.has(store('page'), SCOPE), 'and the page is kept, whole');
}

finish();
