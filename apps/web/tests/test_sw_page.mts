// The service worker's answer to the page (apps/web/src/sw/sw.ts page()): the navigation preload's answer when there is one,
// the server's when it comes within SLOW_MS, else the kept copy if it is whole (marked as one: markCopy()), and the
// server's however long it takes when there is no copy, on a reload, or once the copy's build is known to be replaced
// (staleBuild()). Also the copy's start-up files (only from the browser's cache) and the site's other pages. The worker runs here with its globals stubbed: Cache Storage
// in memory, fetch() answered by the test, and its timers 50 times as fast. Offline; exit code 1 on any failure.
//
//   node apps/web/tests/test_sw_page.mts

import { check, finish } from './test-util.mts';

const ORIGIN = 'https://app.test',
  SCOPE = `${ORIGIN}/`;

/** Cache Storage in memory: an entry's body is read again on every match. */
class MemoryCache {
  entries = new Map<string, { body: ArrayBuffer; init: ResponseInit }>();
  async match(key: string | Request) {
    const e = this.entries.get(typeof key === 'string' ? key : key.url);
    return e ? new Response(e.body.slice(0), e.init) : undefined;
  }
  async put(key: string | Request, res: Response) {
    const body = await res.arrayBuffer();
    this.entries.set(typeof key === 'string' ? key : key.url, {
      body,
      init: { status: res.status, statusText: res.statusText, headers: res.headers },
    });
  }
  async delete(key: string | Request) {
    return this.entries.delete(typeof key === 'string' ? key : key.url);
  }
  async keys() {
    return [...this.entries.keys()].map((url) => ({ url }));
  }
}
const stores = new Map<string, MemoryCache>();
const g = globalThis as Record<string, unknown>;
g.caches = {
  async open(name: string) {
    if (!stores.has(name)) stores.set(name, new MemoryCache());
    return stores.get(name)!;
  },
  async keys() {
    return [...stores.keys()];
  },
  async delete(name: string) {
    return stores.delete(name);
  },
};

/** fetch() as the test answers it: each call waits for `answer` (set per case), told the request's cache mode. */
const fetched: string[] = [];
let answer: (url: string, cache: string) => Promise<Response> = () => new Promise(() => {});
g.fetch = (input: string | { url: string; cache?: string }, init?: { cache?: string }) => {
  const url = typeof input === 'string' ? input : input.url;
  fetched.push(url);
  return answer(url, (typeof input === 'string' ? undefined : input.cache) ?? init?.cache ?? 'default');
};
let unhandled = 0;
process.on('unhandledRejection', () => {
  unhandled++;
});
const realSetTimeout = setTimeout;
g.setTimeout = (fn: () => void, ms = 0) => realSetTimeout(fn, ms / 50);

/** The messages the worker sent to tabs: [tab, message]. */
const told: [string, unknown][] = [];
let absent = false; // (the new tab's page not there yet: clients.get() finds none)
const listeners = new Map<string, (event: unknown) => void>();
let preloadEnabled = false;
g.self = {
  location: { origin: ORIGIN },
  registration: {
    scope: SCOPE,
    navigationPreload: {
      enable: async () => {
        preloadEnabled = true;
      },
    },
  },
  navigator: { onLine: true },
  clients: {
    claim: async () => {},
    matchAll: async () => [],
    get: async (id: string) => (absent ? undefined : { postMessage: (m: unknown) => told.push([id, m]) }),
  },
  addEventListener: (type: string, fn: (event: unknown) => void) => listeners.set(type, fn),
  skipWaiting: async () => {},
};
g.WindowClient = class {};

const sw = '../src/sw/sw.ts'; // (by a name tsc does not follow: the worker is checked with its own globals, apps/web/src/sw)
await import(sw);

const PAGE = 'santiago-map-page-v1',
  CODE = 'santiago-map-code-v1';
const pageHtml = (build: string, extra = '') =>
  `<!doctype html><html lang="en"><head><script type="module" src="main-${build}.js"></script>` +
  `<script src="config.js"></script></head><body>${extra}</body></html>`;
/** A file as the server answers it (fetch()'s answers are "basic", from the page's address). */
function served(
  body: string,
  type = 'text/html; charset=utf-8',
  url = SCOPE,
  status = 200,
  redirected = false,
): Response {
  const res = new Response(body, { status, headers: { 'content-type': type } });
  const kind = { type: { value: 'basic' }, url: { value: url }, redirected: { value: redirected } };
  Object.defineProperties(res, kind);
  const clone = res.clone.bind(res); // (a copy is of the same kind, as in a browser)
  Object.defineProperty(res, 'clone', { value: () => Object.defineProperties(clone(), kind) });
  return res;
}
/** The server: the page `page` answers (a promise: when the test says), its files at once. */
const server = (page: () => Promise<Response>) => (url: string) =>
  url === SCOPE ? page() : Promise.resolve(served('//', 'text/javascript', url));
async function keepCopy(build: string) {
  await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(CODE)).put(
    `${ORIGIN}/main-${build}.js`,
    new Response('//', { headers: { 'content-type': 'text/javascript' } }),
  );
  await (await (g.caches as { open(n: string): Promise<MemoryCache> }).open(PAGE)).put(
    SCOPE,
    new Response(pageHtml(build)),
  );
}
const pageCache = () => (g.caches as { open(n: string): Promise<MemoryCache> }).open(PAGE);
const keptHtml = async () => (await (await pageCache()).match(SCOPE))?.text();
const kept = async (key: string) => (await (await pageCache()).match(SCOPE + key))?.text();

/** Asks the worker for `url` as a request of `mode` would (a navigation, from a new tab, by default); resolves to its
 *  answer (null: left to the browser) and the work it goes on with (waitUntil). */
let tabs = 0;
function ask(
  o: {
    url?: string;
    mode?: string;
    preload?: Promise<Response | undefined>;
    cache?: string;
    tab?: string;
    from?: string;
  } = {},
) {
  let answered: Promise<Response> | null = null;
  const pending: Promise<unknown>[] = [];
  const tab = o.tab ?? `tab-${++tabs}`;
  listeners.get('fetch')!({
    request: {
      method: 'GET',
      url: o.url ?? SCOPE,
      mode: o.mode ?? 'navigate',
      headers: new Headers(),
      cache: o.cache ?? 'default',
    },
    clientId: o.from ?? '',
    resultingClientId: o.mode && o.mode !== 'navigate' ? '' : tab,
    preloadResponse: o.preload,
    respondWith: (p: Promise<Response>) => {
      answered = p;
    },
    waitUntil: (p: Promise<unknown>) => {
      pending.push(p);
    },
  });
  const res = answered as Promise<Response> | null;
  // (the answer first: the work it goes on with is known only then)
  return {
    tab,
    res,
    settled: async () => {
      await res?.catch(() => {});
      for (let n = 0; n < pending.length; n++) await pending[n];
    },
  };
}
/** Opens the page (see ask()). */
function open(o: Parameters<typeof ask>[0] = {}) {
  const asked = ask(o);
  if (!asked.res) throw new Error('the worker did not answer the page');
  return asked as typeof asked & { res: Promise<Response> };
}
/** Whether `p` settles within `ms` (real time; SLOW_MS, 3.5 s, is 70 ms here). */
const within = (p: Promise<unknown>, ms: number) =>
  Promise.race([
    p.then(
      () => true,
      () => true,
    ),
    new Promise((r) => realSetTimeout(() => r(false), ms)),
  ]);
/** A promise and its resolve(), for an answer that comes when the test says so. */
function later<T>() {
  let resolve!: (v: T) => void;
  const p = new Promise<T>((r) => {
    resolve = r;
  });
  return { p, resolve };
}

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
  answer = (url) =>
    url === SCOPE ? Promise.reject(new Error('fetched again')) : Promise.resolve(served('//', 'text/javascript', url));
  const opened = open({ preload: Promise.resolve(served(pageHtml('AAAAAAAA', 'preloaded'))) });
  check((await (await opened.res).text()).includes('preloaded'), "its answer is the page's");
  await opened.settled();
  check(!fetched.includes(SCOPE), 'the page is not fetched a second time');
}

console.log('the navigation preload fails');
{
  fetched.length = 0;
  answer = server(() => Promise.resolve(served(pageHtml('A2AAAAAA', 'retried'))));
  const opened = open({ preload: Promise.reject(new TypeError('Failed to fetch')) });
  check((await (await opened.res).text()).includes('retried'), 'the page is asked for again (RETRY_MS)');
  check(fetched.filter((u) => u === SCOPE).length === 1, 'once');
  await opened.settled();
}

console.log('a fast server');
{
  await keepCopy('BBBBBBBB');
  answer = server(() => Promise.resolve(served(pageHtml('CCCCCCCC', 'fresh'))));
  const opened = open();
  const text = await (await opened.res).text();
  check(text.includes('fresh') && !text.includes('data-offline-copy'), "the server's page, though a copy is kept");
  await opened.settled();
  check((await keptHtml())?.includes('main-CCCCCCCC.js'), 'and kept, with its files');
}

console.log('a fast error');
for (const status of [404, 500]) {
  await keepCopy('B2BBBBBB');
  answer = server(() => Promise.resolve(served(`<!doctype html><p>${status}`, 'text/html', SCOPE, status)));
  const opened = open();
  check((await opened.res).status === status, `${status}: answered as it is`);
  await opened.settled();
  check((await keptHtml())?.includes('main-B2BBBBBB.js'), `${status}: not kept`);
}

console.log('a slow server, a whole copy kept');
{
  await keepCopy('DDDDDDDD');
  const net = later<Response>();
  answer = server(() => net.p);
  const opened = open();
  const text = await (await opened.res).text();
  check(text.includes('data-offline-copy="main-DDDDDDDD.js"'), 'the kept copy, marked as one (markCopy())');
  check(text.includes('src="config.js?sw-offline"'), "its scripts that keep their names come from the browser's cache");
  // the server answers late, with the same build: the copy stays the page last run
  net.resolve(served(pageHtml('DDDDDDDD', 'late')));
  await opened.settled();
  check(
    new Map(JSON.parse((await kept('offline-tabs')) ?? '[]')).has(opened.tab),
    'the tab is known as started from it (markOffline())',
  );
  check(!(await keptHtml())?.includes('late'), "the server's late answer is not kept");
  check(!told.length, 'nobody is told of a newer version');
}

console.log('a slow server, its late answer of another build');
{
  await keepCopy('EEEEEEEE');
  const net = later<Response>();
  answer = server(() => net.p);
  const opened = open();
  check((await (await opened.res).text()).includes('data-offline-copy="main-EEEEEEEE.js"'), 'the kept copy');
  net.resolve(served(pageHtml('FFFFFFFF', 'newer')));
  await opened.settled();
  check((await keptHtml())?.includes('main-EEEEEEEE.js'), 'the copy stays: it is the page last run');
  check((await kept('stale-build')) === 'main-EEEEEEEE.js', 'its build is known to be replaced (staleBuild())');
  check(
    told.some(([tab, m]) => tab === opened.tab && (m as { newerVersion?: boolean }).newerVersion),
    'the tab is told of a newer version',
  );
  check(
    new Map<string, { told?: boolean }>(JSON.parse((await kept('offline-tabs')) ?? '[]')).get(opened.tab)?.told ===
      true,
    'and known as told',
  );
  // the next start: the server is waited for
  const next = later<Response>();
  answer = server(() => next.p);
  const again = open();
  check(!(await within(again.res, 300)), 'the next slow start waits for the server');
  next.resolve(served(pageHtml('FFFFFFFF', 'newer')));
  check((await (await again.res).text()).includes('newer'), "then the server's page");
  await again.settled();
  check((await keptHtml())?.includes('main-FFFFFFFF.js'), 'which is kept');
  told.length = 0;
}

console.log('the late answer comes before the tab has its page');
{
  await keepCopy('GGGGGGGG');
  const net = later<Response>();
  answer = server(() => net.p);
  const opened = open();
  await opened.res;
  absent = true;
  net.resolve(served(pageHtml('FFFFFFFF', 'newer')));
  await opened.settled();
  absent = false;
  const tab = new Map<string, { told?: boolean }>(JSON.parse((await kept('offline-tabs')) ?? '[]')).get(opened.tab);
  check(!told.length && !!tab && !tab.told, 'not told, and not taken as told: it is when it next asks for a file');
}

console.log('the server has the replaced build again');
{
  await keepCopy('GGGGGGGG');
  answer = server(() => Promise.resolve(served(pageHtml('GGGGGGGG'))));
  await open().settled();
  check((await kept('stale-build')) === '', 'it is no longer marked replaced');
}

console.log('a reload');
{
  await keepCopy('LLLLLLLL');
  const net = later<Response>();
  answer = server(() => net.p);
  const opened = open({ cache: 'no-cache' });
  check(!(await within(opened.res, 300)), 'a slow server is waited for, though a copy is kept');
  net.resolve(served(pageHtml('LLLLLLLL', 'reloaded')));
  check((await (await opened.res).text()).includes('reloaded'), "the server's page");
  await opened.settled();
  answer = () => Promise.reject(new TypeError('Failed to fetch'));
  const offline = open({ cache: 'reload' });
  check(
    (await (await offline.res).text()).includes('data-offline-copy="main-LLLLLLLL.js"'),
    'no connection at all: the kept copy',
  );
  await offline.settled();
}

console.log("the copy's start-up files, the server slow");
for (const [what, hit] of [
  ['a 404', () => Promise.resolve(served('nope', 'text/html', `${ORIGIN}/config.js`, 404))],
  ['none', () => Promise.reject(new TypeError('not cached'))],
] as const) {
  fetched.length = 0;
  answer = (url, cache) => (cache === 'only-if-cached' ? hit() : new Promise(() => {}));
  const asked = ask({ url: `${ORIGIN}/config.js?sw-offline`, mode: 'no-cors', from: 'tab-copy' });
  check(asked.res && (await within(asked.res, 30)), `${what} in the browser's cache: answered at once`);
  check(
    asked.res && (await asked.res).status === (what === 'a 404' ? 404 : 0),
    `${what}: ${what === 'a 404' ? 'the 404' : 'an error'}`,
  );
  check(fetched.length === 1 && fetched[0] === `${ORIGIN}/config.js`, `${what}: the network is not asked`);
}

console.log('a late answer that says nothing');
for (const [what, res] of [
  ['fails', () => Promise.reject(new TypeError('Failed to fetch'))],
  ['404', () => Promise.resolve(served('<p>gone', 'text/html', SCOPE, 404))],
  ['sent elsewhere', () => Promise.resolve(served(pageHtml('RRRRRRRR'), 'text/html', `${ORIGIN}/login`, 200, true))],
] as const) {
  await keepCopy('MMMMMMMM');
  const net = later<void>();
  answer = server(() => net.p.then(res));
  const opened = open();
  check((await (await opened.res).text()).includes('data-offline-copy="main-MMMMMMMM.js"'), `${what}: the kept copy`);
  net.resolve();
  await opened.settled();
  check(
    (await keptHtml()) === pageHtml('MMMMMMMM') && (await kept('stale-build')) !== 'main-MMMMMMMM.js' && !told.length,
    `${what}: nothing kept, nothing marked`,
  );
}

console.log('a late answer, another tab kept a newer page meanwhile');
{
  await keepCopy('NNNNNNNN');
  const net = later<Response>();
  answer = server(() => net.p);
  const slow = open();
  check((await (await slow.res).text()).includes('data-offline-copy="main-NNNNNNNN.js"'), 'the kept copy');
  answer = server(() => Promise.resolve(served(pageHtml('PPPPPPPP'))));
  await open().settled();
  net.resolve(served(pageHtml('NNNNNNNN', 'late')));
  await slow.settled();
  check((await keptHtml())?.includes('main-PPPPPPPP.js'), 'the newer page stays kept');
}

console.log("the app's check for a newer build");
{
  await keepCopy('QQQQQQQQ');
  answer = () => Promise.reject(new TypeError('Failed to fetch'));
  const opened = open();
  await opened.settled();
  check(
    ask({ url: SCOPE, mode: 'cors', cache: 'no-cache', from: opened.tab }).res === null,
    "in a tab started from the copy: left to the network, not answered from the browser's cache",
  );
  const other = ask({ url: SCOPE, mode: 'cors', from: opened.tab });
  check(other.res !== null, 'any other request for the page there: answered by the worker');
  await other.settled();
}

console.log('another page of the site');
{
  fetched.length = 0;
  const asked = ask({
    url: `${ORIGIN}/demo.html`,
    preload: Promise.resolve(served('<p>demo', 'text/html', `${ORIGIN}/demo.html`)),
  });
  check(asked.res && (await (await asked.res).text()) === '<p>demo', "the navigation preload's answer");
  check(!fetched.length, 'not fetched a second time');
  check(ask({ url: `${ORIGIN}/demo.html` }).res === null, 'without a preload: left to the browser');
}

console.log('a slow server, no copy');
{
  await (await pageCache()).delete(SCOPE);
  const net = later<Response>();
  answer = server(() => net.p);
  const opened = open();
  check(!(await within(opened.res, 300)), 'still waiting for the server');
  net.resolve(served(pageHtml('GGGGGGGG', 'slow but there')));
  check((await (await opened.res).text()).includes('slow but there'), "then the server's page");
  await opened.settled();
}

console.log('a copy that is not whole');
{
  await (await pageCache()).put(SCOPE, new Response(pageHtml('HHHHHHHH')));
  const net = later<Response>();
  answer = (url) => (url === SCOPE ? net.p : new Promise(() => {}));
  const opened = open();
  realSetTimeout(() => net.resolve(served(pageHtml('IIIIIIII', 'server'))), 300);
  check((await (await opened.res).text()).includes('server'), 'not answered: its script is not kept');
  answer = server(() => new Promise(() => {}));
  await opened.settled();
}

console.log('no connection');
{
  await keepCopy('JJJJJJJJ');
  (g.self as { navigator: { onLine: boolean } }).navigator.onLine = false;
  answer = () => Promise.reject(new TypeError('Failed to fetch'));
  const opened = open();
  check((await (await opened.res).text()).includes('data-offline-copy="main-JJJJJJJJ.js"'), 'the kept copy, at once');
  await opened.settled();
  (g.self as { navigator: { onLine: boolean } }).navigator.onLine = true;
}

console.log('the new look: what the page asks for only as it runs (look-files)');
{
  const LOOK = ['look-shell-0123456789.css', 'look-pages-abcdef0123.css', 'chunks/frame-ABCDEFGH.js'],
    code = () => (g.caches as { open(n: string): Promise<MemoryCache> }).open(CODE);
  const page = pageHtml('KKKKKKKK', `<script type="application/json" id="look-files">${JSON.stringify(LOOK)}</script>`);
  const files = (url: string) =>
    url === SCOPE
      ? Promise.resolve(served(page))
      : Promise.resolve(served('x', url.endsWith('.css') ? 'text/css' : 'text/javascript', url));
  await (await pageCache()).delete(SCOPE);
  answer = files;
  await open().settled();
  for (const f of LOOK)
    check(
      !!(await (await code()).match(`${ORIGIN}/${f}`)),
      `${f}: kept with the page, though this visit never asked for it`,
    );
  answer = () => Promise.reject(new TypeError('Failed to fetch'));
  const css = ask({ url: `${ORIGIN}/${LOOK[0]}`, mode: 'no-cors', from: 'tab-look' });
  check(
    css.res && (await css.res).ok && (await (await css.res).text()) === 'x',
    "without a connection the styles come from the app's store",
  );
  const start = () =>
    open().res.then(
      (r) => r.text(),
      () => '',
    );
  check(/<html data-offline-copy="[^"]+" lang/.test(await start()), 'the copy with all of them: started as it is');
  await (await code()).delete(`${ORIGIN}/${LOOK[1]}`);
  check(
    /<html data-offline-copy="[^"]+" data-look-lost lang/.test(await start()),
    'a copy that lacks one of them (kept by the worker before an update): started all the same, and told to be the old look',
  );
  await (await code()).delete(`${ORIGIN}/main-KKKKKKKK.js`);
  check((await start()) === '', "without one of the page's own files it is not whole, and not answered");
}

console.log(
  'the page tells the worker which one it is (keepPage): a first visit, or an update that brought this worker',
);
{
  const clients = (g.self as { clients: { matchAll: unknown } }).clients,
    all = clients.matchAll,
    told: unknown[] = [],
    waits: Promise<unknown>[] = [];
  clients.matchAll = async (o: { includeUncontrolled?: boolean }) =>
    o.includeUncontrolled ? [{ postMessage: (m: unknown) => told.push(m) }] : [];
  listeners.get('install')!({ waitUntil: (p: Promise<unknown>) => waits.push(p) });
  await Promise.all(waits);
  clients.matchAll = all;
  check(
    JSON.stringify(told) === '[{"whichPage":true}]',
    'as it is installed it asks the open page, which another worker still answers for',
  );
  const say = async (build: string) => {
    const waits: Promise<unknown>[] = [];
    listeners.get('message')!({
      data: { keepPage: { url: SCOPE, build: `main-${build}.js` } },
      source: new (g.WindowClient as new () => object)(),
      waitUntil: (p: Promise<unknown>) => waits.push(p),
    });
    await Promise.all(waits);
  };
  const from = (where: 'cache' | 'server') => (url: string, cache: string) =>
    url !== SCOPE
      ? Promise.resolve(served('//', 'text/javascript', url))
      : (cache === 'only-if-cached') === (where === 'cache')
        ? Promise.resolve(served(pageHtml('SSSSSSSS')))
        : Promise.reject(new TypeError('Failed to fetch'));
  for (const where of ['cache', 'server'] as const) {
    await (await pageCache()).delete(SCOPE);
    answer = from(where);
    await say('SSSSSSSS');
    check(
      (await keptHtml())?.includes('main-SSSSSSSS.js'),
      where === 'cache' ? "kept, from the browser's cache" : "not in the browser's cache: kept, from the server",
    );
  }
  await (await pageCache()).delete(SCOPE);
  const asked: string[] = [];
  answer = (url, cache) => (
    url === SCOPE && asked.push(cache),
    Promise.resolve(
      url === SCOPE
        ? served(pageHtml(cache === 'only-if-cached' ? 'RRRRRRRR' : 'SSSSSSSS'))
        : served('//', 'text/javascript', url),
    )
  );
  await say('SSSSSSSS');
  check(
    (await keptHtml())?.includes('main-SSSSSSSS.js'),
    "the browser's cache still has the page before the update: kept, from the server",
  );
  check(
    asked.join() === 'only-if-cached,no-store',
    "and the server's answer stays out of the browser's cache (WebKit would start from it without a connection, and break off)",
  );
  answer = server(() => Promise.resolve(served(pageHtml('UUUUUUUU'))));
  await say('SSSSSSSS');
  check(
    (await keptHtml())?.includes('main-SSSSSSSS.js'),
    'the server has a newer one already: the copy of the page that runs stays',
  );
  await say('TTTTTTTT');
  check((await keptHtml()) === undefined, 'neither the copy nor the server has the page that runs: none is kept');
}

console.log('files kept two days ago, used again');
{
  const NAME = 'santiago-map-big-data-v1',
    old = String(Date.now() - 2 * 864e5),
    file = (n: number) => `${ORIGIN}/platforms-${String(n).padStart(10, '0')}.bin`;
  const fill = async (count: number) => {
    stores.delete(NAME);
    const cache = await (g.caches as { open(n: string): Promise<MemoryCache> }).open(NAME);
    for (let n = 0; n < count; n++)
      await cache.put(
        file(n),
        new Response(`${n}`, { headers: { 'content-type': 'application/octet-stream', 'x-stored-at': old } }),
      );
    return cache;
  };
  const use = async (from: typeof listeners, n: number) => {
    const pending: Promise<unknown>[] = [];
    let answered: Promise<Response> | undefined;
    from.get('fetch')!({
      request: { method: 'GET', url: file(n), mode: 'cors', headers: new Headers(), cache: 'default' },
      clientId: '',
      respondWith: (p: Promise<Response>) => {
        answered = p;
      },
      waitUntil: (p: Promise<unknown>) => {
        pending.push(p);
      },
    });
    const body = await (await answered!).text();
    for (let i = 0; i < pending.length; i++) await pending[i];
    return body;
  };
  /** A worker started anew: it knows nothing of the files used before. */
  const restarted = async (n: number) => {
    listeners.clear();
    await import(`${sw}?again=${n}`);
    return new Map(listeners);
  };
  const urls = async (c: MemoryCache) => (await c.keys()).map((k) => k.url).join();
  answer = () => Promise.reject(new Error('fetched'));

  const few = await fill(5),
    before = await urls(few),
    worker = await restarted(1); // (the store holds 10)
  let removed = 0;
  few.delete = async () => {
    removed++;
    return true;
  };
  for (let n = 0; n < 5; n++) check((await use(worker, n)) === `${n}`, `file ${n} of 5: answered from the store`);
  check(!removed && (await urls(few)) === before, 'none is taken out and stored again: the store is at most half full');

  const many = await fill(8),
    next = await restarted(2);
  await use(next, 0);
  await use(next, 6);
  check(
    (await urls(many)) === [1, 2, 3, 4, 5, 6, 7, 0].map(file).join(),
    'of 8, the oldest moves to the end, away from being trimmed; a new one stays',
  );
  check(
    !!(await many.match(file(0)))?.headers.get('x-used-at') && (await (await many.match(file(0)))!.text()) === '0',
    'whole, with the time it was used',
  );
}

check(!unhandled, 'no rejection left unhandled');
finish();
