// The page's service worker (dist/sw.js, registered by src/main.ts): it keeps the base map, the app's code and a copy
// of the page on this device. Only these go through it: swisstopo's vector tiles, satellite photos (SWISSIMAGE), and
// the styles, fonts and icons that come with them, the tilted map's terrain tiles (Mapterhorn) and buildings in 3D
// (swisstopo's swissBUILDINGS3D cells and the small tilesets that say where they are), the app's own files
// named by their content (main-<hash>.js, chunks/…-<hash>.js, MapLibre's maplibre-<hash>/, the data named so: see
// "Files and deploys" in docs/development.md) and the page itself, which still comes from the server whenever it can
// be reached. Every other request, the data that keeps its name above all, is left to the browser as if there were no
// service worker (but for a tab started offline: markOffline()), so a new version of the site is never held back by
// it: a page names the files of its own build, and a name is only ever that content.
//
// The app's code: from the cache when there (no network at all, not even the check the browser's own cache makes
// once its ten minutes are up), else fetched and kept; with it MapLibre's folder (maplibre-<hash>/). A file of an
// older build is no longer asked for and goes first as the cache fills (touch()), but never one the kept page needs.
// The other libraries the site publishes in folders named by their content (three.js, onnxruntime-web:
// three-<hash>/, ort-<hash>/), the same way once a page has asked for them, in a small cache of
// their own (onnxruntime's WebAssembly is 11 MB). Not the image models (models/hf/…, up to 24 MB): the pages keep those in Cache Storage themselves, checked
// against their SHA-256 (src/util.ts modelBytes()), and a second copy here would only take room. The same for the data the build names by its content
// (platforms-<hash>.bin, shelter-<hash>.js, the stations' layouts in
// stations3d/layouts-<hash>/: NAMED_DATA and NAMED_DIRS in scripts/build.mts), in caches of their own (the large
// files in a small one). And Scan's reference-photo thumbnails (stop-images/thumbs/<hash>.webp, ~2 kB, named by their
// content: tools/stop_thumbs.py), as Scan shows them, one at a time: nothing is fetched ahead.
// The page (index.html): always from the server, as without a service worker. Its last copy is kept, with every file
// it starts with, and answered when the server cannot be reached (no connection), or has not answered within
// SLOW_MS (a weak one, on a train): then the app starts with its own build, as it was on the last visit
// (offlinePage()). Not on a reload (the server's page is asked for), nor once the server is known to have a newer
// build than the copy (staleBuild()). The files that keep their names (config.js, the stations' index, the add-ons'
// data) it then gets from the browser's cache, not the server, which may have a newer build (markCopy(),
// forOfflineTab()). That cache may hold such a file of a newer build, fetched by a tab of it: the copy then runs with
// that one (as a page from the browser's cache would; the stations' indexes name only stations). The page's
// request starts as the worker does, not once it runs (navigation preload: activate), for the site's other pages too.
// Tiles: from the cache when there (no network at all), fetched again in the background once a week old, so
// that coming back to a place draws it at once, also offline. Styles, fonts and icons: from the cache, refreshed in
// the background on every use. Each cache keeps a limited number of files; the oldest go first.
// The browser may still clear all of it (Safari does after some weeks without a visit): it is only a speed-up.

/// <reference lib="webworker" />
declare const self: ServiceWorkerGlobalScope;

/** Raise to start over with empty caches (the old ones are deleted when this worker takes over). */
const VERSION = 1;
const PREFIX = 'santiago-map-';
interface Store { name: string; max: number; maxAgeMs: number }
/** Vector tiles: up to ~0.5 MB each in city centres as stored (the cache keeps them unzipped). */
const VECTOR: Store = { name: `${PREFIX}vector-v${VERSION}`, max: 400, maxAgeMs: 7 * 864e5 };
/** Satellite photos: ~20–40 kB each. */
const RASTER: Store = { name: `${PREFIX}raster-v${VERSION}`, max: 3000, maxAgeMs: 7 * 864e5 };
/** The terrain model of the tilted map (Mapterhorn, ~100 kB each): the ground's shape changes slowly. */
const TERRAIN: Store = { name: `${PREFIX}terrain-v${VERSION}`, max: 600, maxAgeMs: 30 * 864e5 };
/** The tilted map's buildings in 3D (swissBUILDINGS3D cells, 18 kB each in the median, 43 kB at the 90th percentile;
 *  some 25 MB when full): their address names the release, so they hardly change; a view at street level needs
 *  40–70. */
const BUILDINGS: Store = { name: `${PREFIX}buildings-v${VERSION}`, max: 1200, maxAgeMs: 30 * 864e5 };
/** Styles, TileJSON, fonts (glyph ranges) and icon sheets: refreshed in the background on every use. */
const STATIC: Store = { name: `${PREFIX}static-v${VERSION}`, max: 400, maxAgeMs: 0 };
/** The app's own files named by their content: never fetched again (respond()). A build is some 60. */
const CODE: Store = { name: `${PREFIX}code-v${VERSION}`, max: 300, maxAgeMs: Infinity };
/** The data named by its content, a file each (stations3d/layouts-<hash>/, i18n-<hash>/): never fetched
 *  again either; small files, a few dozen a build. */
const DATA: Store = { name: `${PREFIX}data-v${VERSION}`, max: 2000, maxAgeMs: Infinity };
/** Scan's reference-photo thumbnails (stop-images/thumbs/<hash>.webp, ~2 kB each), as it shows them: never fetched
 *  again, the name is the content. */
const THUMBS: Store = { name: `${PREFIX}thumbs-v${VERSION}`, max: 300, maxAgeMs: Infinity };
/** The libraries the pages load only when they need them (LIBRARY), as they are asked for: some 10 files a version. */
const LIBS: Store = { name: `${PREFIX}libs-v${VERSION}`, max: 24, maxAgeMs: Infinity };
/** The large data named by its content (platforms-<hash>.bin, ~0.5 MB; shelter-<hash>.js; Draco's decoder,
 *  draco-decoder-<hash>.js and .wasm, 0.35 MB): a few builds' worth. */
const BIG_DATA: Store = { name: `${PREFIX}big-data-v${VERSION}`, max: 10, maxAgeMs: Infinity };
/** The last copy of the page, for a start without a connection (keepPage(), offlinePage()). */
const PAGE: Store = { name: `${PREFIX}page-v${VERSION}`, max: 1, maxAgeMs: 0 };
const STORES = [VECTOR, RASTER, TERRAIN, BUILDINGS, STATIC, CODE, LIBS, DATA, BIG_DATA, THUMBS, PAGE];
/** The stores whose files never change: a name is only ever that content. */
const FIXED = new Set([CODE, LIBS, DATA, BIG_DATA, THUMBS]);

/** A file name the build gives by content (esbuild's hash: 8 of A–Z and 2–7): main-<hash>.js, chunk-<hash>.js, … */
const HASHED = /\/[\w.-]+-[A-Z2-7]{8}\.js$/;
/** MapLibre's files in the folder the build names by their content (maplibre-<hash>/maplibre-gl.mjs, …; the hash's 10
 *  hex digits: maplibreFiles() in scripts/build.mts). */
const MAPLIBRE = /\/maplibre-[0-9a-f]{10}\/maplibre-gl[\w.-]*\.(?:mjs|css)$/;
/** The code of the other libraries in their folders (three-<hash>/three.module.min.js, three-<hash>/addons/…,
 *  ort-<hash>/ort-wasm-simd-threaded.wasm: LIBRARIES in scripts/build.mts). */
const LIBRARY = /\/(?:three|ort)-[0-9a-f]{10}\/[\w./-]+\.(?:m?js|wasm)$/;
/** Data the build names by its content (10 hex digits): a file (platforms-<hash>.bin, draco-decoder-<hash>.wasm), or a
 *  file in a folder named so (stations3d/layouts-<hash>/8503000.json). */
const NAMED_FILE = /-[0-9a-f]{10}\.(?:bin|js|wasm)$/, NAMED_DIR_FILE = /-[0-9a-f]{10}\/[\w.%-]+\.json$/;
/** A thumbnail of Scan's reference photos, named by its content (16 hex digits: tools/stop_thumbs.py). */
const STOP_THUMB = /\/stop-images\/thumbs\/[0-9a-f]{16}\.webp$/;
/** The type a file of the app's code or data is served as, by its ending: anything else (a page in its place) is not kept. */
const TYPES: [RegExp, RegExp][] = [
  [/\.m?js$/, /^(text|application)\/(x-)?javascript\b/i],
  [/\.css$/, /^text\/css\b/i],
  [/\.json$/, /^application\/json\b/i],
  [/\.bin$/, /^application\/octet-stream\b/i],
  [/\.wasm$/, /^application\/wasm\b/i],
  [/\.webp$/, /^image\/webp\b/i],
];

/** Packaged Capacitor APK (https://localhost): all app files live on disk inside the APK, so only remote map tiles
 *  need Cache Storage — bypassing local interception avoids the cold-start ServiceWorkerClient race and asset duplication. */
const LOCAL_APK = self.location.origin === 'https://localhost';

/** Which cache a request belongs in, or null to leave it alone. */
function storeFor(url: URL): Store | null {
  if (url.origin === self.location.origin) {
    if (LOCAL_APK) return null;
    if (!url.href.startsWith(self.registration.scope)) return null;
    // MapLibre, published in a folder named by its content (scripts/build.mts; its worker asked for with ?v=<version>)
    if (MAPLIBRE.test(url.pathname)) return CODE;
    if (url.search) return null;
    if (HASHED.test(url.pathname)) return CODE;
    if (LIBRARY.test(url.pathname)) return LIBS;
    if (STOP_THUMB.test(url.pathname)) return THUMBS;
    return NAMED_DIR_FILE.test(url.pathname) ? DATA : NAMED_FILE.test(url.pathname) ? BIG_DATA : null;
  }
  if (/^vectortiles\d*\.geo\.admin\.ch$/.test(url.hostname)) {
    if (/^\/tiles\/[^/]+\/[^/]+\/\d+\/\d+\/\d+\.pbf$/.test(url.pathname)) return VECTOR;
    if (/^\/(styles|fonts|tiles)\//.test(url.pathname)) return STATIC;
    return null;
  }
  if (url.hostname === 'wmts.geo.admin.ch' && url.pathname.startsWith('/1.0.0/ch.swisstopo.swissimage/')) return RASTER;
  if (url.hostname === 'tiles.mapterhorn.com' && /^\/\d+\/\d+\/\d+\.webp$/.test(url.pathname)) return TERRAIN;
  // the buildings in 3D: a cell, or one of the small tilesets that say where the cells are (the root's names the
  // folder of the current release: refreshed in the background on every use)
  if (url.hostname === '3d.geo.admin.ch' && url.pathname.startsWith('/ch.swisstopo.swissbuildings3d.3d/')) {
    if (/\/\d+\/\d+\/\d+\.b3dm$/.test(url.pathname)) return BUILDINGS;
    if (url.pathname.endsWith('/tileset.json')) return STATIC;
  }
  return null;
}
/** The same file from vectortiles0–4 or vectortiles is one entry. */
const cacheKey = (url: URL) => url.href.replace(/^https:\/\/vectortiles\d\./, 'https://vectortiles.');

self.addEventListener('install', () => { void self.skipWaiting(); });
self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keep = new Set((LOCAL_APK ? [VECTOR, RASTER, TERRAIN, BUILDINGS, STATIC] : STORES).map((s) => s.name));
    for (const name of await caches.keys()) if (name.startsWith(PREFIX) && !keep.has(name)) await caches.delete(name);
    // the page's request starts while the worker starts, not after (page(): event.preloadResponse; not in the APK,
    // whose pages the worker leaves alone)
    if (!LOCAL_APK && self.registration.navigationPreload) await self.registration.navigationPreload.enable().catch(() => {});
    await self.clients.claim();
  })());
});

/** The page itself: index.html at the worker's scope (with or without its name and a query). */
function isPageUrl(url: URL): boolean {
  const root = new URL(self.registration.scope).pathname;
  return url.origin === self.location.origin && (url.pathname === root || url.pathname === root + 'index.html');
}
const isPage = (req: Request, url: URL) => req.mode === 'navigate' && isPageUrl(url);

// A page the worker did not answer (the first visit: it starts after the page) says so once the worker is there
// (src/main.ts): its copy, as the browser's cache has it (only from there: the page this tab runs, not one the server
// may have now), is kept like one the worker answered.
self.addEventListener('message', (event) => {
  if (LOCAL_APK) return;
  const tab = event.source;
  if (!(tab instanceof WindowClient) || !event.data) return;
  // a tab started from the kept copy (markCopy())
  const data = event.data as { offlineTab?: string; keepPage?: { url?: string; build?: string } };
  if (data.offlineTab) { event.waitUntil(markOffline(tab.id, data.offlineTab).catch(() => {})); return; }
  if (!data.keepPage) return;
  const { url, build } = data.keepPage;
  event.waitUntil(keepTabPage(String(url), String(build)).catch(() => {}));
});
/**
 * Keeps the page a tab runs: the one it was loaded from (`href`, its navigation's address: the tab's own may have
 * changed since, history.pushState), from the browser's cache, and only if it is of the tab's `build`. Else no copy at
 * all: the one kept so far is not the page last run.
 */
async function keepTabPage(href: string, build: string): Promise<void> {
  let url: URL | null = null;
  try { url = new URL(href); url.hash = ''; } catch (e) { /* none */ }
  const res = url && isPageUrl(url) ? await fetch(new Request(url.href, { cache: 'only-if-cached', mode: 'same-origin' })).catch(() => null) : null;
  const html = res && res.ok ? await res.clone().text() : null;
  if (res && html !== null && build && buildOf(html) === build) { await keepPage(res); return; }
  await (await caches.open(PAGE.name)).delete(self.registration.scope);
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET' || req.headers.has('range')) return;
  let url: URL;
  try { url = new URL(req.url); } catch (e) { return; }
  if (LOCAL_APK && url.origin === self.location.origin) return;
  if (isPage(req, url)) { event.respondWith(page(event, req)); return; }
  // another page of the site (demo.html, …): the navigation preload's answer, as the browser would fetch it (else
  // the preload is fetched for nothing, and the page a second time)
  if (req.mode === 'navigate' && event.preloadResponse) {
    event.respondWith(Promise.resolve(event.preloadResponse).then((r: Response | undefined) => r || fetch(req)));
    return;
  }
  if (url.origin === self.location.origin && url.searchParams.has(OFFLINE_MARK)) { // (markCopy())
    url.searchParams.delete(OFFLINE_MARK);
    // only from the browser's cache, at once, whatever it holds (config.js is a 404 on the site): the copy waits for
    // these as it starts, which a slow server must not hold up (a newer build is told of by page() and the tab's
    // later requests: forOfflineTab())
    event.respondWith(cached(url.href).then((hit) => hit ?? Response.error()));
    return;
  }
  const store = storeFor(url);
  if (store) { event.respondWith(respond(event, req, store, cacheKey(url))); return; }
  // not ours: the browser handles it as without a service worker, unless a tab started from the kept copy asks for a
  // file of the site (see markOffline())
  // (until the list is read, as the worker starts, such a request goes through the worker unchanged: fetch(req))
  const id = event.clientId;
  if (url.origin !== self.location.origin || !id || (offlineTabsRead && !offlineTabsRead.has(id))) return;
  event.respondWith(offlineTabIds().then((tabs) => (tabs.has(id) ? forOfflineTab(req.url, id, tabs.get(id)!.build) : fetch(req))));
});

/** Request cache modes that ask for the server's answer, not a stored one (src/lazy.ts checks a part's files so). */
const FROM_SERVER = new Set<RequestCache>(['no-store', 'reload', 'no-cache']);

async function respond(event: FetchEvent, req: Request, store: Store, key: string): Promise<Response> {
  let cache: Cache | null = null, hit: Response | undefined;
  try {
    cache = await caches.open(store.name);
    // asked for the server's answer: fetched, and a good one replaces what is stored (also one that is broken)
    if (!FROM_SERVER.has(req.cache)) hit = await cache.match(key);
  } catch (e) { /* no storage (private browsing, quota): straight to the network */ }
  if (hit) {
    if (FIXED.has(store)) { // never fetched again: the name is that content
      if (cache) event.waitUntil(touch(cache, key, hit).catch(() => {}));
      return hit;
    }
    // stale: still answered from the cache at once, and fetched again for next time
    if (age(hit) >= store.maxAgeMs) event.waitUntil(refresh(req, store, key).catch(() => {}));
    return hit;
  }
  // req carries the map's AbortSignal: a tile it no longer wants is not fetched to the end
  const res = await fetch(req);
  if (cache && storable(res, store)) event.waitUntil(put(cache, store, key, res.clone()).catch(() => {}));
  return res;
}

/** How long the page's request waits before it is tried a second time (a connection that changed or was reset), and
 *  how soon the first must have failed for that (a slow failure, a connection timing out, is not waited for twice). */
const RETRY_MS = 500, RETRY_IF_FAILED_WITHIN_MS = 1500;

/** How long the page waits for the server before the kept copy, if whole, is answered instead (a weak connection). */
const SLOW_MS = 3500;

/**
 * The page: the server's answer, and a good one kept (keepPage()). Without a connection, or with no answer within
 * SLOW_MS, the kept copy if it is whole (without one, the server's answer is waited for as long as it takes). Not
 * for a slow answer on a reload (`req.cache`: the user asks for the server's page, the copy's may be what failed),
 * nor when the server is known to have a newer build than the copy (staleBuild()).
 */
async function page(event: FetchEvent, req: Request): Promise<Response> {
  // (not when the browser knows it has no connection, nor after a slow failure: no reason to wait then)
  const asked = Date.now();
  // the navigation preload's answer, started with the worker (activate); none (not enabled yet): fetched now
  const first = Promise.resolve(event.preloadResponse).then((r: Response | undefined) => r || fetch(req));
  const server = first.catch((e: unknown) => (self.navigator.onLine === false || Date.now() - asked > RETRY_IF_FAILED_WITHIN_MS ? Promise.reject(e)
    : new Promise<Response>((done, fail) => setTimeout(() => fetch(req).then(done, fail), RETRY_MS))));
  let timer: ReturnType<typeof setTimeout> | undefined;
  let res: Response;
  try {
    const slow = FROM_SERVER.has(req.cache) ? null : new Promise<null>((done) => { timer = setTimeout(() => done(null), SLOW_MS); });
    const fast = await (slow ? Promise.race([server, slow]) : server);
    if (fast) res = fast;
    else {
      // slow: the kept copy, unless its build is known to be replaced on the server
      const copy = await offlinePage().catch(() => null);
      const build = copy ? buildOf(await copy.clone().text()) : '';
      if (!copy || build === await staleBuild()) res = await server;
      else {
        // The server's answer, when it comes, is not kept: the copy stays the page last run (keepTabPage()). Of
        // another build, it says the copy's is replaced: the next start waits for the server, and the tab is told.
        event.waitUntil(server.then((late) => lateAnswer(late, build, event.resultingClientId)).catch(() => {}));
        return fromCopy(event, copy);
      }
    }
  } catch (e) {
    // no connection, twice (fetch() fails only when the server cannot be reached)
    const copy = await offlinePage().catch(() => null);
    if (!copy) throw e;
    return fromCopy(event, copy);
  } finally {
    clearTimeout(timer);
  }
  event.waitUntil(keepPage(res.clone(), KEEP_AFTER_MS).catch(() => {}));
  return res;
}
/** The kept copy as the page, for the tab it starts (markOffline(), markCopy()). */
async function fromCopy(event: FetchEvent, copy: Response): Promise<Response> {
  const html = await copy.clone().text();
  if (event.resultingClientId) event.waitUntil(markOffline(event.resultingClientId, buildOf(html)).catch(() => {}));
  return markCopy(copy);
}
/** The server's page, come after the kept copy (of `build`) was answered to `tab`: if it is of another build, that
 *  one is replaced (staleBuild()) and the tab is told. */
async function lateAnswer(late: Response, build: string, tab: string): Promise<void> {
  if (!keepable(late)) return; // (an error, or a page sent elsewhere: says nothing of the build)
  const now = buildOf(await late.text());
  if (!now || now === build) return;
  await markStale(build);
  if (tab) await tellNewer(tab);
}

// The build of the kept copy once the server is known to have another (a late answer: lateAnswer(); a tab's check:
// forOfflineTab()). A slow start then waits for the server, not the copy, which would start an old build again and
// again (its later parts, named by content, gone from the server). Kept with the copy, as the worker is stopped
// meanwhile; it says nothing once the copy is another, and goes once the server answers with that build again
// (keepPage()).
const STALE = 'stale-build';
let stale: Promise<string> | null = null;
const staleKey = () => self.registration.scope + STALE;
function staleBuild(): Promise<string> {
  stale ||= caches.open(PAGE.name).then((c) => c.match(staleKey())).then((r) => (r ? r.text() : ''), () => '');
  return stale;
}
if (!LOCAL_APK) void staleBuild(); // (read as the worker starts)
/** Marks the copy's `build` as replaced on the server ('': none is). */
async function markStale(build: string): Promise<void> {
  if (await staleBuild() === build) return;
  stale = Promise.resolve(build);
  await (await caches.open(PAGE.name)).put(staleKey(), new Response(build));
}
/** Tells a tab started from the kept copy, once, that a newer version is there (src/main.ts; a message sent before its
 *  listener is there waits: the browser holds a page's messages until it has been read in, DOMContentLoaded). */
async function tellNewer(tab: string): Promise<void> {
  // (told once: kept with the tab, as the worker is stopped and started again meanwhile)
  const tabs = await offlineTabIds(), known = tabs.get(tab);
  if (known?.told) return;
  if (known) { known.told = true; await saveTabs(tabs).catch(() => {}); }
  (await self.clients.get(tab))?.postMessage({ newerVersion: true });
}

// A tab started from the kept copy is of that copy's build. Should the connection come back while it runs, the files
// that keep their names (config.js, the stations' index, the add-ons' data) must not come from the server, which may
// have a newer build: for such a tab they come only from the browser's cache (as the copy's last visit left it), or
// not at all. Its tabs are kept with the copy (the worker is stopped and started again meanwhile).
const OFFLINE_TABS = 'offline-tabs';
/** The tabs started from the kept copy: the build each runs (buildOf()), and whether it was told of a newer one. */
interface Tab { build: string; told?: boolean }
type Tabs = Map<string, Tab>;
let offlineTabs: Promise<Tabs> | null = null;
/** The same, once read (null until then): most requests are then left alone at once, without waiting for it. */
let offlineTabsRead: Tabs | null = null;
const tabsKey = () => self.registration.scope + OFFLINE_TABS;
function offlineTabIds(): Promise<Tabs> {
  offlineTabs ||= caches.open(PAGE.name).then((c) => c.match(tabsKey())).then((r) => (r ? r.json() : []))
    .then((tabs: [string, Tab][]) => new Map(tabs), () => new Map<string, Tab>()).then((tabs) => (offlineTabsRead = tabs));
  return offlineTabs;
}
if (!LOCAL_APK) void offlineTabIds(); // (read as the worker starts)
/** A page's build: the name of its script (main-<hash>.js), which differs from one build to the next. */
const buildOf = (html: string) => /\bmain-[A-Z2-7]{8}\.js\b/.exec(html)?.[0] ?? '';
/** Remembers a tab started from the kept copy, of `build` (and forgets those that are closed). */
async function markOffline(id: string, build: string): Promise<void> {
  offlineTabsRead?.set(id, { build }); // at once: the tab's first requests follow the page
  const tabs = await offlineTabIds();
  if (tabs.get(id)?.build !== build) tabs.set(id, { build });
  const open = new Set((await self.clients.matchAll({ includeUncontrolled: true })).map((c) => c.id));
  for (const t of tabs.keys()) if (t !== id && !open.has(t)) tabs.delete(t);
  await saveTabs(tabs);
}
async function saveTabs(tabs: Tabs): Promise<void> {
  await (await caches.open(PAGE.name)).put(tabsKey(), new Response(JSON.stringify([...tabs]), { headers: { 'content-type': 'application/json' } }));
}

/** Whether the server's page is still of `build`, asked at most every SERVER_CHECK_MS. */
const SERVER_CHECK_MS = 30000;
let serverCheck: { at: number; build: Promise<string | null> } | null = null;
function serverBuild(): Promise<string | null> {
  if (!serverCheck || Date.now() - serverCheck.at > SERVER_CHECK_MS) {
    const check: { at: number; build: Promise<string | null> } = { at: Date.now(), build: fetch(self.registration.scope, { cache: 'no-cache' })
      .then((r) => (r.ok ? r.text() : null)).then((h) => (h ? buildOf(h) : null), () => null) };
    // (an answer is kept for a while, not a failure: without a connection, the next file asks again)
    void check.build.then((b) => { if (!b && serverCheck === check) serverCheck = null; });
    serverCheck = check;
  }
  return serverCheck.build;
}
/**
 * A file of the site that keeps its name, asked for by a tab started from the kept copy (`tab`, of `build`): from the
 * browser's cache. If it has none, the server's, when the server still has the tab's build (the tab is then left to
 * the network as any other); else none, and the tab is told once that a newer version is there (src/main.ts).
 */
async function forOfflineTab(url: string, tab: string | null, build: string): Promise<Response> {
  const hit = await cached(url);
  if (hit && hit.ok) return hit;
  const now = await serverBuild();
  if (now && build && now === build) {
    if (tab) {
      offlineTabsRead?.delete(tab);
      const tabs = await offlineTabIds();
      if (tabs.delete(tab)) await saveTabs(tabs).catch(() => {});
    }
    return fetch(url);
  }
  if (now && build) await markStale(build).catch(() => {});
  if (now && tab && (await offlineTabIds()).has(tab)) await tellNewer(tab);
  return hit ?? Response.error();
}
/** A file of the site as the browser's cache has it (never the network), or none. */
const cached = (url: string) => fetch(new Request(url, { cache: 'only-if-cached', mode: 'same-origin', credentials: 'same-origin' })).catch(() => null);

// The kept copy as it is answered names its own plain scripts and stylesheets (config.js, the stations' index) with
// OFFLINE_MARK, so they come only from the browser's cache whatever tab asks: a browser may fetch them before the
// page runs a line, and Safari before 16 does not say which tab a page's request starts (resultingClientId). The
// copy also tells the worker it runs (data-offline-copy: src/inline/updated.ts posts { offlineTab: its build }), for
// what it fetches later.
const OFFLINE_MARK = 'sw-offline';
async function markCopy(copy: Response): Promise<Response> {
  const text = await copy.text();
  const html = text
    .replace(/<html\b/, `<html data-offline-copy="${buildOf(text)}"`)
    .replace(/(<script\b[^>]*\ssrc="|<link\b[^>]*\srel="stylesheet"[^>]*\shref=")(?![a-z]+:|\/\/)([^"?#]+)"/g,
      // (not a file kept with the app's code, such as MapLibre's stylesheet: that one comes from the code's cache)
      (tag: string, start: string, file: string) => (storeFor(new URL(file, self.registration.scope)) === CODE ? tag : `${start}${file}?${OFFLINE_MARK}"`));
  return new Response(html, { status: 200, headers: copy.headers });
}

/** The files of the app's code a page starts with (its scripts, module preloads and stylesheets that are kept). */
function startFiles(html: string, base: string): string[] {
  const files = new Set<string>();
  for (const [, tag] of html.matchAll(/<(?:script|link)\b([^>]*)>/g)) {
    const ref = /\b(?:src|href)="([^"]+)"/.exec(tag);
    if (!ref || (/^\s*rel=|\srel=/.test(tag) && !/\srel="(?:modulepreload|preload|stylesheet)"/.test(tag))) continue;
    let url: URL;
    try { url = new URL(ref[1].replace(/&amp;/g, '&'), base); } catch (e) { continue; }
    if (storeFor(url) === CODE) files.add(cacheKey(url));
  }
  return [...files];
}

/**
 * Keeps the page `res` (the server's, whole) for a start without a connection: first every file it starts with in the
 * code's cache (fetched if missing, from the browser's cache mostly), then the page itself. So the kept copy is never
 * without one of its files (a page of an older build stays until this one is whole).
 */
async function keepPage(res: Response, wait = 0): Promise<void> {
  if (!keepable(res)) return;
  const mine = ++keepsStarted;
  const html = await res.text();
  if (buildOf(html) === await staleBuild()) await markStale(''); // (the server has the copy's build again)
  const code = await caches.open(CODE.name), pages = await caches.open(PAGE.name);
  const kept = await pages.match(self.registration.scope);
  if (kept && await kept.text() === html) return; // the same page: kept already (not written again on every visit)
  // another page: the one kept so far is no longer the page last run, from now on (not only once this one is whole)
  if (kept) await pages.delete(self.registration.scope);
  const files = startFiles(html, res.url);
  // (a page just answered fetches its files itself: those then come into the cache through respond(), not twice)
  if (wait) await new Promise((r) => setTimeout(r, wait));
  for (const f of files) keeping.set(f, (keeping.get(f) ?? 0) + 1); // trimming spares them meanwhile, as the kept page's
  try {
    for (const file of files) {
      if (await code.match(file)) continue;
      const got = await fetch(file, { mode: 'cors', credentials: 'same-origin' }).catch(() => null);
      // not whole: no copy at all (the files that keep their names in the browser's cache may be of this one's
      // build: forOfflineTab())
      if (!got || !storable(got, CODE)) return;
      await put(code, CODE, file, got);
    }
  } finally {
    for (const f of files) { const n = keeping.get(f)! - 1; if (n) keeping.set(f, n); else keeping.delete(f); }
  }
  const headers = new Headers(res.headers);
  headers.delete('content-length');
  headers.delete('content-encoding');
  headers.set(STORED_AT, String(Date.now()));
  if (mine !== keepsStarted) return; // a later page is being kept: it is the one last run
  await pages.put(self.registration.scope, new Response(html, { status: 200, headers }));
}
/** The server's page as it is: not an error, nor one it was sent on to (a sign-in, a portal's page). */
const keepable = (res: Response) => res.status === 200 && res.type === 'basic' && !res.redirected
  && /^text\/html/i.test(res.headers.get('content-type') || '');
/** How many keeps of a page have started: only the latest writes its copy (keepPage()). */
let keepsStarted = 0;
/** How long a page the worker answered is given to fetch its files itself before keepPage() fetches the missing ones. */
const KEEP_AFTER_MS = 10000;
/** The files of the pages being kept (keepPage(); two at once may share files), with how many name each: trimming
 *  the code's cache leaves them, as the kept page's. */
const keeping = new Map<string, number>();

/** The kept page, if every file it starts with is in the code's cache (else none: the browser shows it is offline). */
async function offlinePage(): Promise<Response | null> {
  const copy = await (await caches.open(PAGE.name)).match(self.registration.scope);
  if (!copy) return null;
  const code = await caches.open(CODE.name);
  for (const file of startFiles(await copy.clone().text(), self.registration.scope)) if (!(await code.match(file))) return null;
  return copy;
}

/** The files the kept page starts with, and those of a page being kept: trimming the code's cache leaves them. */
async function pageFiles(): Promise<Set<string>> {
  const copy = await (await caches.open(PAGE.name)).match(self.registration.scope);
  return new Set([...(copy ? startFiles(await copy.text(), self.registration.scope) : []), ...keeping.keys()]);
}

/** Fetches a file again in the background (without the map's signal: nobody waits for it). */
async function refresh(req: Request, store: Store, key: string): Promise<void> {
  const res = await fetch(req.url, { mode: 'cors', credentials: 'omit' });
  if (storable(res, store)) await put(await caches.open(store.name), store, key, res);
}

/**
 * A whole, readable answer: not an error, not part of a file, not an opaque one (no size, counted large). The app's
 * code and named data only as the type their names say (JavaScript, JSON, …) and from their own address: a server
 * that answers an unknown address with a page, or sends it on elsewhere, must not leave that in their place for good.
 */
const storable = (res: Response, store: Store) => res.status === 200 && (res.type === 'cors' || res.type === 'basic')
  && (!FIXED.has(store) || (!res.redirected && typeFits(res)));
/** The answer is of the type its file's ending says (TYPES). */
function typeFits(res: Response): boolean {
  const type = TYPES.find(([ending]) => ending.test(new URL(res.url).pathname));
  return !!type && type[1].test(res.headers.get('content-type') || '');
}

/** When this worker stored the answer. Not the server's Date header: a cross-origin answer does not show it. */
const STORED_AT = 'x-stored-at';
/** How long ago the cached answer was stored (very old if that is not known). */
function age(res: Response): number {
  const t = Number(res.headers.get(STORED_AT));
  return t > 0 ? Date.now() - t : Infinity;
}

// Trimming reads every key of a cache: done on the first new file after the worker starts (the browser stops it
// often), then every so many new files, not on each one
const sinceTrim = new Map<string, number>();
const TRIM_EVERY = 25;
async function put(cache: Cache, store: Store, key: string, res: Response): Promise<void> {
  // the answer as it can be read here (a cross-origin one shows only some headers), with the time it was stored
  const headers = new Headers(res.headers);
  headers.set(STORED_AT, String(Date.now()));
  // the body is kept unzipped: the zipped length and encoding of the original would not match it
  headers.delete('content-length');
  headers.delete('content-encoding');
  const body = await res.arrayBuffer(); // the whole file before anything is stored: a cut-off one is not
  try {
    await cache.put(key, new Response(body, { status: res.status, statusText: res.statusText, headers }));
  } catch (e) {
    // only when storage is full: make room for next time (any other failure leaves the cache as it is)
    if (e instanceof DOMException && e.name === 'QuotaExceededError') await halve(cache).catch(() => {});
    return;
  }
  const n = sinceTrim.get(store.name) ?? TRIM_EVERY - 1;
  sinceTrim.set(store.name, n + 1);
  if (n + 1 >= TRIM_EVERY) {
    sinceTrim.set(store.name, 0);
    await trim(cache, store.max, store === CODE ? await pageFiles().catch(() => new Set<string>()) : undefined).catch(() => {});
  }
}
/**
 * The app's code in use goes to the end of its cache, so that trimming takes the files no longer asked for (those of
 * older builds) first, not the oldest stored: a file unchanged over many builds was stored early and is still in use.
 * At most once a day for each file (USED_AT: when it was last moved), so a visit does not write again every file the
 * page starts with; and once while the worker runs.
 */
const USED_AT = 'x-used-at';
const TOUCH_EVERY = 864e5;
const touched = new Set<string>();
async function touch(cache: Cache, key: string, hit: Response): Promise<void> {
  if (touched.has(key)) return;
  touched.add(key);
  if (Date.now() - Number(hit.headers.get(USED_AT) || hit.headers.get(STORED_AT) || 0) < TOUCH_EVERY) return;
  // put again as it is now, unless it was replaced meanwhile (a request for the server's answer: respond()), which must
  // not be undone. The stored body as it is (not read here); deleted first: Chrome moves a key put again to the end,
  // Safari keeps it in its place (both keep the body of a deleted entry readable)
  const now = await cache.match(key);
  if (!now || now.headers.get(STORED_AT) !== hit.headers.get(STORED_AT)) return;
  const headers = new Headers(now.headers);
  headers.set(USED_AT, String(Date.now()));
  const moved = new Response(now.body, { status: now.status, statusText: now.statusText, headers });
  await cache.delete(key);
  await cache.put(key, moved);
}
/** Storage is full: the oldest half of this cache goes (not the files the kept page needs). */
async function halve(cache: Cache): Promise<void> {
  await trim(cache, Math.floor((await cache.keys()).length / 2), await pageFiles().catch(() => new Set<string>()));
}
/** Deletes the oldest files (keys come back in the order they were stored) down to `keep`, but none of `spare`. */
async function trim(cache: Cache, keep: number, spare?: Set<string>): Promise<void> {
  const keys = (await cache.keys()).filter((k) => !spare?.has(k.url));
  for (const k of keys.slice(0, Math.max(0, keys.length - keep))) await cache.delete(k);
}
