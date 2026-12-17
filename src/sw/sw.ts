// Service worker: caches map tiles, content-hashed app assets, and an offline page snapshot.
/// <reference lib="webworker" />
declare const self: ServiceWorkerGlobalScope;

const VERSION = 1;
const PREFIX = 'santiago-map-';
interface Store { name: string; max: number; maxAgeMs: number }

const store = (key: string, max: number, maxAgeMs: number): Store => ({ name: `${PREFIX}${key}-v${VERSION}`, max, maxAgeMs });
const VECTOR = store('vector', 400, 7 * 864e5);
const RASTER = store('raster', 3000, 7 * 864e5);
const TERRAIN = store('terrain', 600, 30 * 864e5);
const BUILDINGS = store('buildings', 1200, 30 * 864e5);
const STATIC = store('static', 400, 0);
const CODE = store('code', 300, Infinity);
const DATA = store('data', 2000, Infinity);
const THUMBS = store('thumbs', 300, Infinity);
const LIBS = store('libs', 24, Infinity);
const BIG_DATA = store('big-data', 10, Infinity);
const PAGE = store('page', 1, 0);
const STORES = [VECTOR, RASTER, TERRAIN, BUILDINGS, STATIC, CODE, LIBS, DATA, BIG_DATA, THUMBS, PAGE];
const FIXED = new Set([CODE, LIBS, DATA, BIG_DATA, THUMBS]);

const HASHED = /\/[\w.-]+-[A-Z2-7]{8}\.js$/;
const MAPLIBRE = /\/maplibre-[0-9a-f]{10}\/maplibre-gl[\w.-]*\.(?:mjs|css)$/;
const LIBRARY = /\/(?:three|ort)-[0-9a-f]{10}\/[\w./-]+\.(?:m?js|wasm)$/;
const NAMED_FILE = /-[0-9a-f]{10}\.(?:bin|js|wasm)$/;
const NAMED_DIR_FILE = /-[0-9a-f]{10}\/[\w.%-]+\.json$/;
const STOP_THUMB = /\/stop-images\/thumbs\/[0-9a-f]{16}\.webp$/;
const TYPES: [RegExp, RegExp][] = [
  [/\.m?js$/, /^(text|application)\/(x-)?javascript\b/i],
  [/\.css$/, /^text\/css\b/i],
  [/\.json$/, /^application\/json\b/i],
  [/\.bin$/, /^application\/octet-stream\b/i],
  [/\.wasm$/, /^application\/wasm\b/i],
  [/\.webp$/, /^image\/webp\b/i],
];

const LOCAL_APK = self.location.origin === 'https://localhost';
const FROM_SERVER = new Set<RequestCache>(['no-store', 'reload', 'no-cache']);
const RETRY_MS = 500;
const RETRY_IF_FAILED_WITHIN_MS = 1500;
const OFFLINE_TABS = 'offline-tabs';
const OFFLINE_MARK = 'sw-offline';
const SERVER_CHECK_MS = 30000;
const KEEP_AFTER_MS = 10000;
const STORED_AT = 'x-stored-at';
const USED_AT = 'x-used-at';
const TOUCH_EVERY = 864e5;
const TRIM_EVERY = 25;

function storeFor(url: URL): Store | null {
  if (url.origin === self.location.origin) {
    if (LOCAL_APK || !url.href.startsWith(self.registration.scope)) return null;
    if (MAPLIBRE.test(url.pathname)) return CODE;
    if (url.search) return null;
    if (HASHED.test(url.pathname)) return CODE;
    if (LIBRARY.test(url.pathname)) return LIBS;
    if (STOP_THUMB.test(url.pathname)) return THUMBS;
    return NAMED_DIR_FILE.test(url.pathname) ? DATA : NAMED_FILE.test(url.pathname) ? BIG_DATA : null;
  }
  if (/^vectortiles\d*\.geo\.admin\.ch$/.test(url.hostname)) {
    if (/^\/tiles\/[^/]+\/[^/]+\/\d+\/\d+\/\d+\.pbf$/.test(url.pathname)) return VECTOR;
    return /^\/(styles|fonts|tiles)\//.test(url.pathname) ? STATIC : null;
  }
  if (url.hostname === 'wmts.geo.admin.ch' && url.pathname.startsWith('/1.0.0/ch.swisstopo.swissimage/')) return RASTER;
  if (url.hostname === 'tiles.mapterhorn.com' && /^\/\d+\/\d+\/\d+\.webp$/.test(url.pathname)) return TERRAIN;
  if (url.hostname === '3d.geo.admin.ch' && url.pathname.startsWith('/ch.swisstopo.swissbuildings3d.3d/')) {
    if (/\/\d+\/\d+\/\d+\.b3dm$/.test(url.pathname)) return BUILDINGS;
    if (url.pathname.endsWith('/tileset.json')) return STATIC;
  }
  return null;
}

const cacheKey = (url: URL) => url.href.replace(/^https:\/\/vectortiles\d\./, 'https://vectortiles.');
const buildOf = (html: string) => /\bmain-[A-Z2-7]{8}\.js\b/.exec(html)?.[0] ?? '';

function isPageUrl(url: URL): boolean {
  const root = new URL(self.registration.scope).pathname;
  return url.origin === self.location.origin && (url.pathname === root || url.pathname === root + 'index.html');
}

self.addEventListener('install', () => { void self.skipWaiting(); });
self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keep = new Set((LOCAL_APK ? [VECTOR, RASTER, TERRAIN, BUILDINGS, STATIC] : STORES).map((s) => s.name));
    for (const name of await caches.keys()) if (name.startsWith(PREFIX) && !keep.has(name)) await caches.delete(name);
    await self.clients.claim();
  })());
});

self.addEventListener('message', (event) => {
  if (LOCAL_APK) return;
  const tab = event.source;
  if (!(tab instanceof WindowClient) || !event.data) return;
  const data = event.data as { offlineTab?: string; keepPage?: { url?: string; build?: string } };
  if (data.offlineTab) { event.waitUntil(markOffline(tab.id, data.offlineTab).catch(() => {})); return; }
  if (data.keepPage) event.waitUntil(keepTabPage(String(data.keepPage.url), String(data.keepPage.build)).catch(() => {}));
});

async function keepTabPage(href: string, build: string): Promise<void> {
  let url: URL | null = null;
  try { url = new URL(href); url.hash = ''; } catch { /* ignore */ }
  const res = url && isPageUrl(url) ? await fetch(new Request(url.href, { cache: 'only-if-cached', mode: 'same-origin' })).catch(() => null) : null;
  const html = res?.ok ? await res.clone().text() : null;
  if (res && html !== null && build && buildOf(html) === build) { await keepPage(res); return; }
  await (await caches.open(PAGE.name)).delete(self.registration.scope);
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET' || req.headers.has('range')) return;
  let url: URL;
  try { url = new URL(req.url); } catch { return; }
  if (LOCAL_APK && url.origin === self.location.origin) return;
  if (req.mode === 'navigate' && isPageUrl(url)) { event.respondWith(page(event, req)); return; }
  if (url.origin === self.location.origin && url.searchParams.has(OFFLINE_MARK)) {
    url.searchParams.delete(OFFLINE_MARK);
    const tab = event.clientId || null;
    event.respondWith(offlineTabIds().then(async (tabs) => forOfflineTab(url.href, tab, (tab && tabs.get(tab)?.build) || await keptBuild())));
    return;
  }
  const s = storeFor(url);
  if (s) { event.respondWith(respond(event, req, s, cacheKey(url))); return; }
  const id = event.clientId;
  if (url.origin !== self.location.origin || !id || (offlineTabsRead && !offlineTabsRead.has(id))) return;
  event.respondWith(offlineTabIds().then((tabs) => (tabs.has(id) ? forOfflineTab(req.url, id, tabs.get(id)!.build) : fetch(req))));
});

async function respond(event: FetchEvent, req: Request, s: Store, key: string): Promise<Response> {
  let cache: Cache | null = null;
  let hit: Response | undefined;
  try {
    cache = await caches.open(s.name);
    if (!FROM_SERVER.has(req.cache)) hit = await cache.match(key);
  } catch { /* no cache available */ }
  if (hit) {
    if (FIXED.has(s)) {
      if (cache) event.waitUntil(touch(cache, key, hit).catch(() => {}));
      return hit;
    }
    if (age(hit) >= s.maxAgeMs) event.waitUntil(refresh(req, s, key).catch(() => {}));
    return hit;
  }
  const res = await fetch(req);
  if (cache && storable(res, s)) event.waitUntil(put(cache, s, key, res.clone()).catch(() => {}));
  return res;
}

async function page(event: FetchEvent, req: Request): Promise<Response> {
  let res: Response;
  try {
    const asked = Date.now();
    res = await fetch(req).catch((e: unknown) =>
      (self.navigator.onLine === false || Date.now() - asked > RETRY_IF_FAILED_WITHIN_MS
        ? Promise.reject(e)
        : new Promise<Response>((done, fail) => setTimeout(() => fetch(req).then(done, fail), RETRY_MS))));
  } catch (e) {
    const copy = await offlinePage().catch(() => null);
    if (!copy) throw e;
    const html = await copy.clone().text();
    if (event.resultingClientId) event.waitUntil(markOffline(event.resultingClientId, buildOf(html)).catch(() => {}));
    return markCopy(copy);
  }
  event.waitUntil(keepPage(res.clone(), KEEP_AFTER_MS).catch(() => {}));
  return res;
}

interface Tab { build: string; told?: boolean }
type Tabs = Map<string, Tab>;
let offlineTabs: Promise<Tabs> | null = null;
let offlineTabsRead: Tabs | null = null;
const tabsKey = () => self.registration.scope + OFFLINE_TABS;

function offlineTabIds(): Promise<Tabs> {
  offlineTabs ||= caches.open(PAGE.name).then((c) => c.match(tabsKey())).then((r) => (r ? r.json() : []))
    .then((tabs: [string, Tab][]) => new Map(tabs), () => new Map<string, Tab>())
    .then((tabs) => (offlineTabsRead = tabs));
  return offlineTabs;
}
if (!LOCAL_APK) void offlineTabIds();

async function saveTabs(tabs: Tabs): Promise<void> {
  await (await caches.open(PAGE.name)).put(tabsKey(), new Response(JSON.stringify([...tabs]), { headers: { 'content-type': 'application/json' } }));
}

async function markOffline(id: string, build: string): Promise<void> {
  offlineTabsRead?.set(id, { build });
  const tabs = await offlineTabIds();
  if (tabs.get(id)?.build !== build) tabs.set(id, { build });
  const open = new Set((await self.clients.matchAll({ includeUncontrolled: true })).map((c) => c.id));
  for (const t of tabs.keys()) if (t !== id && !open.has(t)) tabs.delete(t);
  await saveTabs(tabs);
}

let serverCheck: { at: number; build: Promise<string | null> } | null = null;
function serverBuild(): Promise<string | null> {
  if (!serverCheck || Date.now() - serverCheck.at > SERVER_CHECK_MS) {
    const check: { at: number; build: Promise<string | null> } = {
      at: Date.now(),
      build: fetch(self.registration.scope, { cache: 'no-cache' })
        .then((r) => (r.ok ? r.text() : null))
        .then((h) => (h ? buildOf(h) : null), () => null),
    };
    void check.build.then((b) => { if (!b && serverCheck === check) serverCheck = null; });
    serverCheck = check;
  }
  return serverCheck.build;
}

async function forOfflineTab(url: string, tab: string | null, build: string): Promise<Response> {
  const hit = await fetch(new Request(url, { cache: 'only-if-cached', mode: 'same-origin', credentials: 'same-origin' })).catch(() => null);
  if (hit?.ok) return hit;
  const now = await serverBuild();
  if (now && build && now === build) {
    if (tab) {
      offlineTabsRead?.delete(tab);
      const tabs = await offlineTabIds();
      if (tabs.delete(tab)) await saveTabs(tabs).catch(() => {});
    }
    return fetch(url);
  }
  const tabs = tab ? await offlineTabIds() : null;
  const known = tab ? tabs?.get(tab) : undefined;
  if (now && tab && known && !known.told) {
    known.told = true;
    await saveTabs(tabs!).catch(() => {});
    (await self.clients.get(tab))?.postMessage({ newerVersion: true });
  }
  return hit ?? Response.error();
}

async function keptBuild(): Promise<string> {
  const copy = await (await caches.open(PAGE.name)).match(self.registration.scope);
  return copy ? buildOf(await copy.text()) : '';
}

async function markCopy(copy: Response): Promise<Response> {
  const text = await copy.text();
  const html = text
    .replace(/<html\b/, `<html data-offline-copy="${buildOf(text)}"`)
    .replace(/(<script\b[^>]*\ssrc="|<link\b[^>]*\srel="stylesheet"[^>]*\shref=")(?![a-z]+:|\/\/)([^"?#]+)"/g,
      (tag: string, start: string, file: string) => (storeFor(new URL(file, self.registration.scope)) === CODE ? tag : `${start}${file}?${OFFLINE_MARK}"`));
  return new Response(html, { status: 200, headers: copy.headers });
}

function startFiles(html: string, base: string): string[] {
  const files = new Set<string>();
  for (const [, tag] of html.matchAll(/<(?:script|link)\b([^>]*)>/g)) {
    const ref = /\b(?:src|href)="([^"]+)"/.exec(tag);
    if (!ref || (/^\s*rel=|\srel=/.test(tag) && !/\srel="(?:modulepreload|preload|stylesheet)"/.test(tag))) continue;
    try {
      const url = new URL(ref[1].replace(/&amp;/g, '&'), base);
      if (storeFor(url) === CODE) files.add(cacheKey(url));
    } catch { /* ignore invalid URL */ }
  }
  return [...files];
}

let keepsStarted = 0;
const keeping = new Map<string, number>();

async function keepPage(res: Response, wait = 0): Promise<void> {
  if (res.status !== 200 || res.type !== 'basic' || res.redirected || !/^text\/html/i.test(res.headers.get('content-type') || '')) return;
  const mine = ++keepsStarted;
  const html = await res.text();
  const code = await caches.open(CODE.name);
  const pages = await caches.open(PAGE.name);
  const kept = await pages.match(self.registration.scope);
  if (kept && await kept.text() === html) return;
  if (kept) await pages.delete(self.registration.scope);
  const files = startFiles(html, res.url);
  if (wait) await new Promise((r) => setTimeout(r, wait));
  for (const f of files) keeping.set(f, (keeping.get(f) ?? 0) + 1);
  try {
    for (const file of files) {
      if (await code.match(file)) continue;
      const got = await fetch(file, { mode: 'cors', credentials: 'same-origin' }).catch(() => null);
      if (!got || !storable(got, CODE)) return;
      await put(code, CODE, file, got);
    }
  } finally {
    for (const f of files) {
      const n = keeping.get(f)! - 1;
      if (n) keeping.set(f, n);
      else keeping.delete(f);
    }
  }
  const headers = new Headers(res.headers);
  headers.delete('content-length');
  headers.delete('content-encoding');
  headers.set(STORED_AT, String(Date.now()));
  if (mine !== keepsStarted) return;
  await pages.put(self.registration.scope, new Response(html, { status: 200, headers }));
}

async function offlinePage(): Promise<Response | null> {
  const copy = await (await caches.open(PAGE.name)).match(self.registration.scope);
  if (!copy) return null;
  const code = await caches.open(CODE.name);
  for (const file of startFiles(await copy.clone().text(), self.registration.scope)) if (!(await code.match(file))) return null;
  return copy;
}

async function pageFiles(): Promise<Set<string>> {
  const copy = await (await caches.open(PAGE.name)).match(self.registration.scope);
  return new Set([...(copy ? startFiles(await copy.text(), self.registration.scope) : []), ...keeping.keys()]);
}

async function refresh(req: Request, s: Store, key: string): Promise<void> {
  const res = await fetch(req.url, { mode: 'cors', credentials: 'omit' });
  if (storable(res, s)) await put(await caches.open(s.name), s, key, res);
}

function typeFits(res: Response): boolean {
  const type = TYPES.find(([ending]) => ending.test(new URL(res.url).pathname));
  return !!type && type[1].test(res.headers.get('content-type') || '');
}

const storable = (res: Response, s: Store) =>
  res.status === 200 && (res.type === 'cors' || res.type === 'basic') && (!FIXED.has(s) || (!res.redirected && typeFits(res)));

const age = (res: Response) => {
  const t = Number(res.headers.get(STORED_AT));
  return t > 0 ? Date.now() - t : Infinity;
};

const sinceTrim = new Map<string, number>();
async function put(cache: Cache, s: Store, key: string, res: Response): Promise<void> {
  const headers = new Headers(res.headers);
  headers.set(STORED_AT, String(Date.now()));
  headers.delete('content-length');
  headers.delete('content-encoding');
  const body = await res.arrayBuffer();
  try {
    await cache.put(key, new Response(body, { status: res.status, statusText: res.statusText, headers }));
  } catch (e) {
    if (e instanceof DOMException && e.name === 'QuotaExceededError') await halve(cache).catch(() => {});
    return;
  }
  const n = (sinceTrim.get(s.name) ?? TRIM_EVERY - 1) + 1;
  sinceTrim.set(s.name, n >= TRIM_EVERY ? 0 : n);
  if (n >= TRIM_EVERY) {
    await trim(cache, s.max, s === CODE ? await pageFiles().catch(() => new Set<string>()) : undefined).catch(() => {});
  }
}

const touched = new Set<string>();
async function touch(cache: Cache, key: string, hit: Response): Promise<void> {
  if (touched.has(key)) return;
  touched.add(key);
  if (Date.now() - Number(hit.headers.get(USED_AT) || hit.headers.get(STORED_AT) || 0) < TOUCH_EVERY) return;
  const now = await cache.match(key);
  if (!now || now.headers.get(STORED_AT) !== hit.headers.get(STORED_AT)) return;
  const headers = new Headers(now.headers);
  headers.set(USED_AT, String(Date.now()));
  const moved = new Response(now.body, { status: now.status, statusText: now.statusText, headers });
  await cache.delete(key);
  await cache.put(key, moved);
}

async function halve(cache: Cache): Promise<void> {
  await trim(cache, Math.floor((await cache.keys()).length / 2), await pageFiles().catch(() => new Set<string>()));
}

async function trim(cache: Cache, keep: number, spare?: Set<string>): Promise<void> {
  const keys = (await cache.keys()).filter((k) => !spare?.has(k.url));
  for (const k of keys.slice(0, Math.max(0, keys.length - keep))) await cache.delete(k);
}
