// The page's service worker (dist/sw.js, registered by src/main.ts): it keeps the base map and the app's code on this
// device. Only these go through it: swisstopo's vector tiles, satellite photos (SWISSIMAGE), and the styles, fonts and
// icons that come with them, the tilted map's terrain tiles (Mapterhorn), and the app's own files named by their
// content (main-<hash>.js, chunks/…-<hash>.js: see "Files and deploys" in docs/development.md). Every other request,
// the pages and the data above all, is left to the browser as if there were no service worker, so a new version of
// the site is never held back by it: a page names the files of its own build, and a name is only ever that content.
//
// The app's code: from the cache when there (no network at all, not even the check the browser's own cache makes
// once its ten minutes are up), else fetched and kept; with it the versions of MapLibre (and three.js) from unpkg,
// whose addresses name their version. A file of an older build is no longer asked for and goes first as the cache
// fills (touch()).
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
/** Styles, TileJSON, fonts (glyph ranges) and icon sheets: refreshed in the background on every use. */
const STATIC: Store = { name: `${PREFIX}static-v${VERSION}`, max: 400, maxAgeMs: 0 };
/** The app's own files named by their content: never fetched again (respond()). A build is some 60. */
const CODE: Store = { name: `${PREFIX}code-v${VERSION}`, max: 300, maxAgeMs: Infinity };
const STORES = [VECTOR, RASTER, TERRAIN, STATIC, CODE];

/** A file name the build gives by content (esbuild's hash: 8 of A–Z and 2–7): main-<hash>.js, chunk-<hash>.js, … */
const HASHED = /\/[\w.-]+-[A-Z2-7]{8}\.js$/;

/** A package of unpkg at an exact version (maplibre-gl@6.19.0/…): that address is only ever that file. */
const VERSIONED = /^\/(@[\w.-]+\/)?[\w.-]+@\d+\.\d+\.\d+(-[\w.]+)?\//;

/** Which cache a request belongs in, or null to leave it alone. */
function storeFor(url: URL): Store | null {
  if (url.origin === self.location.origin) {
    return url.href.startsWith(self.registration.scope) && !url.search && HASHED.test(url.pathname) ? CODE : null;
  }
  if (url.hostname === 'unpkg.com') return VERSIONED.test(url.pathname) && /\.(m?js|css)$/.test(url.pathname) ? CODE : null;
  if (/^vectortiles\d*\.geo\.admin\.ch$/.test(url.hostname)) {
    if (/^\/tiles\/[^/]+\/[^/]+\/\d+\/\d+\/\d+\.pbf$/.test(url.pathname)) return VECTOR;
    if (/^\/(styles|fonts|tiles)\//.test(url.pathname)) return STATIC;
    return null;
  }
  if (url.hostname === 'wmts.geo.admin.ch' && url.pathname.startsWith('/1.0.0/ch.swisstopo.swissimage/')) return RASTER;
  if (url.hostname === 'tiles.mapterhorn.com' && /^\/\d+\/\d+\/\d+\.webp$/.test(url.pathname)) return TERRAIN;
  return null;
}
/** The same file from vectortiles0–4 or vectortiles is one entry. */
const cacheKey = (url: URL) => url.href.replace(/^https:\/\/vectortiles\d\./, 'https://vectortiles.');

self.addEventListener('install', () => { void self.skipWaiting(); });
self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keep = new Set(STORES.map((s) => s.name));
    for (const name of await caches.keys()) if (name.startsWith(PREFIX) && !keep.has(name)) await caches.delete(name);
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET' || req.headers.has('range')) return;
  let url: URL;
  try { url = new URL(req.url); } catch (e) { return; }
  const store = storeFor(url);
  if (!store) return; // not ours: the browser handles it as without a service worker
  event.respondWith(respond(event, req, store, cacheKey(url)));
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
    if (store === CODE) { // never fetched again: the name is that content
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

/** Fetches a file again in the background (without the map's signal: nobody waits for it). */
async function refresh(req: Request, store: Store, key: string): Promise<void> {
  const res = await fetch(req.url, { mode: 'cors', credentials: 'omit' });
  if (storable(res, store)) await put(await caches.open(store.name), store, key, res);
}

/**
 * A whole, readable answer: not an error, not part of a file, not an opaque one (no size, counted large). The app's
 * code only as JavaScript (a stylesheet as CSS) and from its own address: a server that answers an unknown address with a page, or sends it
 * on elsewhere, must not leave that in place of a script for good.
 */
const storable = (res: Response, store: Store) => res.status === 200 && (res.type === 'cors' || res.type === 'basic')
  && (store !== CODE || (!res.redirected && (/\.css$/.test(new URL(res.url).pathname) ? /^text\/css\b/i
    : /^(text|application)\/(x-)?javascript\b/i).test(res.headers.get('content-type') || '')));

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
  if (n + 1 >= TRIM_EVERY) { sinceTrim.set(store.name, 0); await trim(cache, store.max).catch(() => {}); }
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
/** Storage is full: the oldest half of this cache goes. */
async function halve(cache: Cache): Promise<void> {
  await trim(cache, Math.floor((await cache.keys()).length / 2));
}
/** Deletes the oldest files (keys come back in the order they were stored) down to `keep`. */
async function trim(cache: Cache, keep: number): Promise<void> {
  const keys = await cache.keys();
  for (const k of keys.slice(0, Math.max(0, keys.length - keep))) await cache.delete(k);
}
