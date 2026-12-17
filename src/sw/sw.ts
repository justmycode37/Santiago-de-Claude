// Service worker: caches map tiles, content-hashed app assets, and an offline page snapshot.
/// <reference lib="webworker" />
declare const self: ServiceWorkerGlobalScope;
const PREFIX = 'santiago-map-', LOCAL_APK = self.location.origin === 'https://localhost', noop = () => {};
const FROM_SERVER = new Set<RequestCache>(['no-store', 'reload', 'no-cache']);
const RETRY_MS = 500, RETRY_IF_FAILED_WITHIN_MS = 1500, SERVER_CHECK_MS = 30000, KEEP_AFTER_MS = 10000;
const OFFLINE_TABS = 'offline-tabs', OFFLINE_MARK = 'sw-offline', STORED_AT = 'x-stored-at', USED_AT = 'x-used-at', TOUCH_EVERY = 864e5, TRIM_EVERY = 25;
interface Store { name: string; max: number; maxAgeMs: number }
const STORES: Store[] = ([
  ['vector', 400, 7 * 864e5], ['raster', 3000, 7 * 864e5], ['terrain', 600, 30 * 864e5], ['buildings', 1200, 30 * 864e5], ['static', 400, 0],
  ['code', 300, Infinity], ['libs', 24, Infinity], ['data', 2000, Infinity], ['big-data', 10, Infinity], ['thumbs', 300, Infinity], ['page', 1, 0],
] as const).map(([k, max, maxAgeMs]) => ({ name: `${PREFIX}${k}-v1`, max, maxAgeMs }));
const [VECTOR, RASTER, TERRAIN, BUILDINGS, STATIC, CODE, LIBS, DATA, BIG_DATA, THUMBS, PAGE] = STORES;
const FIXED = new Set([CODE, LIBS, DATA, BIG_DATA, THUMBS]), MAPLIBRE = /\/maplibre-[0-9a-f]{10}\/maplibre-gl[\w.-]*\.(?:mjs|css)$/;
const OWN_STORES: [RegExp, Store][] = [
  [/\/[\w.-]+-[A-Z2-7]{8}\.js$/, CODE], [/\/(?:three|ort)-[0-9a-f]{10}\/[\w./-]+\.(?:m?js|wasm)$/, LIBS],
  [/\/stop-images\/thumbs\/[0-9a-f]{16}\.webp$/, THUMBS], [/-[0-9a-f]{10}\/[\w.%-]+\.json$/, DATA], [/-[0-9a-f]{10}\.(?:bin|js|wasm)$/, BIG_DATA],
];
const TYPES: [RegExp, RegExp][] = [
  [/\.m?js$/, /^(text|application)\/(x-)?javascript\b/i], [/\.css$/, /^text\/css\b/i], [/\.json$/, /^application\/json\b/i],
  [/\.bin$/, /^application\/octet-stream\b/i], [/\.wasm$/, /^application\/wasm\b/i], [/\.webp$/, /^image\/webp\b/i],
];
const scope = () => self.registration.scope, open = (s: Store) => caches.open(s.name), keptPage = () => open(PAGE).then((c) => c.match(scope()));
const cacheKey = (url: URL) => url.href.replace(/^https:\/\/vectortiles\d\./, 'https://vectortiles.');
const buildOf = (html: string) => /\bmain-[A-Z2-7]{8}\.js\b/.exec(html)?.[0] ?? '';
const isPageUrl = (url: URL) => url.origin === self.location.origin && (url.pathname === new URL(scope()).pathname || url.pathname === new URL(scope()).pathname + 'index.html');
const sameOriginCache = (url: string) => fetch(new Request(url, { cache: 'only-if-cached', mode: 'same-origin', credentials: 'same-origin' })).catch(() => null);
function storeFor(url: URL): Store | null {
  const { hostname: host, pathname: p } = url;
  if (url.origin === self.location.origin) {
    return LOCAL_APK || !url.href.startsWith(scope()) ? null : MAPLIBRE.test(p) ? CODE : url.search ? null : OWN_STORES.find(([re]) => re.test(p))?.[1] ?? null;
  }
  if (/^vectortiles\d*\.geo\.admin\.ch$/.test(host)) return /^\/tiles\/[^/]+\/[^/]+\/\d+\/\d+\/\d+\.pbf$/.test(p) ? VECTOR : /^\/(styles|fonts|tiles)\//.test(p) ? STATIC : null;
  if (host === 'wmts.geo.admin.ch' && p.startsWith('/1.0.0/ch.swisstopo.swissimage/')) return RASTER;
  if (host === 'tiles.mapterhorn.com' && /^\/\d+\/\d+\/\d+\.webp$/.test(p)) return TERRAIN;
  return host === '3d.geo.admin.ch' && p.startsWith('/ch.swisstopo.swissbuildings3d.3d/')
    ? (/\/\d+\/\d+\/\d+\.b3dm$/.test(p) ? BUILDINGS : p.endsWith('/tileset.json') ? STATIC : null) : null;
}
function stampedHeaders(from: Headers, field = STORED_AT, strip = true): Headers {
  const h = new Headers(from);
  if (strip) ['content-length', 'content-encoding'].forEach((k) => h.delete(k));
  h.set(field, String(Date.now()));
  return h;
}
self.addEventListener('install', () => { void self.skipWaiting(); });
self.addEventListener('activate', (event) => event.waitUntil((async () => {
  const keep = new Set((LOCAL_APK ? STORES.slice(0, 5) : STORES).map((s) => s.name));
  for (const name of await caches.keys()) if (name.startsWith(PREFIX) && !keep.has(name)) await caches.delete(name);
  await self.clients.claim();
})()));
self.addEventListener('message', (event) => {
  const tab = event.source, data = event.data as { offlineTab?: string; keepPage?: { url?: string; build?: string } } | null;
  if (LOCAL_APK || !(tab instanceof WindowClient) || !data) return;
  if (data.offlineTab) return event.waitUntil(markOffline(tab.id, data.offlineTab).catch(noop));
  if (data.keepPage) event.waitUntil(keepTabPage(String(data.keepPage.url), String(data.keepPage.build)).catch(noop));
});
self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET' || req.headers.has('range')) return;
  let url: URL;
  try { url = new URL(req.url); } catch { return; }
  if (LOCAL_APK && url.origin === self.location.origin) return;
  if (req.mode === 'navigate' && isPageUrl(url)) return event.respondWith(page(event, req));
  if (url.origin === self.location.origin && url.searchParams.has(OFFLINE_MARK)) {
    url.searchParams.delete(OFFLINE_MARK);
    const tab = event.clientId || null;
    return event.respondWith(offlineTabIds().then(async (tabs) => forOfflineTab(url.href, tab, (tab && tabs.get(tab)?.build) || await keptBuild())));
  }
  const s = storeFor(url), id = event.clientId;
  if (s) return event.respondWith(respond(event, req, s, cacheKey(url)));
  if (url.origin === self.location.origin && id && (!offlineTabsRead || offlineTabsRead.has(id))) {
    event.respondWith(offlineTabIds().then((tabs) => (tabs.has(id) ? forOfflineTab(req.url, id, tabs.get(id)!.build) : fetch(req))));
  }
});
async function keepTabPage(href: string, build: string): Promise<void> {
  let url: URL | null = null;
  try { url = Object.assign(new URL(href), { hash: '' }); } catch {}
  const res = url && isPageUrl(url) ? await sameOriginCache(url.href) : null, html = res?.ok ? await res.clone().text() : null;
  if (res && html !== null && build && buildOf(html) === build) return keepPage(res);
  await (await open(PAGE)).delete(scope());
}
async function respond(event: FetchEvent, req: Request, s: Store, key: string): Promise<Response> {
  let cache: Cache | null = null, hit: Response | undefined;
  try {
    cache = await open(s);
    if (!FROM_SERVER.has(req.cache)) hit = await cache.match(key);
  } catch {}
  if (hit) {
    const stored = Number(hit.headers.get(STORED_AT));
    if (FIXED.has(s)) { if (cache) event.waitUntil(touch(cache, key, hit).catch(noop)); }
    else if ((stored > 0 ? Date.now() - stored : Infinity) >= s.maxAgeMs) {
      event.waitUntil(fetch(req.url, { mode: 'cors', credentials: 'omit' })
        .then(async (r) => { if (storable(r, s)) await put(await open(s), s, key, r); }).catch(noop));
    }
    return hit;
  }
  const res = await fetch(req);
  if (cache && storable(res, s)) event.waitUntil(put(cache, s, key, res.clone()).catch(noop));
  return res;
}
async function page(event: FetchEvent, req: Request): Promise<Response> {
  try {
    const asked = Date.now();
    const res = await fetch(req).catch((e: unknown) => (self.navigator.onLine === false || Date.now() - asked > RETRY_IF_FAILED_WITHIN_MS
      ? Promise.reject(e) : new Promise<Response>((done, fail) => setTimeout(() => fetch(req).then(done, fail), RETRY_MS))));
    event.waitUntil(keepPage(res.clone(), KEEP_AFTER_MS).catch(noop));
    return res;
  } catch (e) {
    const copy = await offlinePage().catch(() => null);
    if (!copy) throw e;
    if (event.resultingClientId) event.waitUntil(markOffline(event.resultingClientId, buildOf(await copy.clone().text())).catch(noop));
    return markCopy(copy);
  }
}

interface Tab { build: string; told?: boolean }
type Tabs = Map<string, Tab>;
let offlineTabs: Promise<Tabs> | null = null, offlineTabsRead: Tabs | null = null, keepsStarted = 0;
let serverCheck: { at: number; build: Promise<string | null> } | null = null;
const keeping = new Map<string, number>(), sinceTrim = new Map<string, number>(), touched = new Set<string>(), tabsKey = () => scope() + OFFLINE_TABS;
const offlineTabIds = (): Promise<Tabs> => (offlineTabs ||= open(PAGE).then((c) => c.match(tabsKey())).then((r) => (r ? r.json() : []))
  .then((tabs: [string, Tab][]) => new Map(tabs), () => new Map<string, Tab>()).then((tabs) => (offlineTabsRead = tabs)));
if (!LOCAL_APK) void offlineTabIds();
const saveTabs = async (tabs: Tabs) =>
  (await open(PAGE)).put(tabsKey(), new Response(JSON.stringify([...tabs]), { headers: { 'content-type': 'application/json' } }));
async function markOffline(id: string, build: string): Promise<void> {
  offlineTabsRead?.set(id, { build });
  const tabs = await offlineTabIds(), openIds = new Set((await self.clients.matchAll({ includeUncontrolled: true })).map((c) => c.id));
  if (tabs.get(id)?.build !== build) tabs.set(id, { build });
  for (const t of tabs.keys()) if (t !== id && !openIds.has(t)) tabs.delete(t);
  await saveTabs(tabs);
}
function serverBuild(): Promise<string | null> {
  if (!serverCheck || Date.now() - serverCheck.at > SERVER_CHECK_MS) {
    const check = {
      at: Date.now(),
      build: fetch(scope(), { cache: 'no-cache' }).then((r) => (r.ok ? r.text() : null)).then((h) => (h ? buildOf(h) : null), () => null),
    };
    void check.build.then((b) => { if (!b && serverCheck === check) serverCheck = null; });
    serverCheck = check;
  }
  return serverCheck.build;
}
async function forOfflineTab(url: string, tab: string | null, build: string): Promise<Response> {
  const hit = await sameOriginCache(url);
  if (hit?.ok) return hit;
  const now = await serverBuild();
  if (now && build && now === build) {
    if (tab) {
      offlineTabsRead?.delete(tab);
      const tabs = await offlineTabIds();
      if (tabs.delete(tab)) await saveTabs(tabs).catch(noop);
    }
    return fetch(url);
  }
  const tabs = tab ? await offlineTabIds() : null, known = tab ? tabs?.get(tab) : undefined;
  if (now && tab && known && !known.told) {
    known.told = true;
    await saveTabs(tabs!).catch(noop);
    (await self.clients.get(tab))?.postMessage({ newerVersion: true });
  }
  return hit ?? Response.error();
}
const keptBuild = async () => ((await keptPage())?.text().then(buildOf) ?? '');
async function markCopy(copy: Response): Promise<Response> {
  const text = await copy.text();
  const html = text.replace(/<html\b/, `<html data-offline-copy="${buildOf(text)}"`)
    .replace(/(<script\b[^>]*\ssrc="|<link\b[^>]*\srel="stylesheet"[^>]*\shref=")(?![a-z]+:|\/\/)([^"?#]+)"/g,
      (tag: string, start: string, file: string) => (storeFor(new URL(file, scope())) === CODE ? tag : `${start}${file}?${OFFLINE_MARK}"`));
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
    } catch {}
  }
  return [...files];
}
async function keepPage(res: Response, wait = 0): Promise<void> {
  if (res.status !== 200 || res.type !== 'basic' || res.redirected || !/^text\/html/i.test(res.headers.get('content-type') || '')) return;
  const mine = ++keepsStarted, html = await res.text(), code = await open(CODE), pages = await open(PAGE), kept = await pages.match(scope());
  if (kept && await kept.text() === html) return;
  if (kept) await pages.delete(scope());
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
    for (const f of files) keeping.get(f)! > 1 ? keeping.set(f, keeping.get(f)! - 1) : keeping.delete(f);
  }
  if (mine === keepsStarted) await pages.put(scope(), new Response(html, { status: 200, headers: stampedHeaders(res.headers) }));
}
async function offlinePage(): Promise<Response | null> {
  const copy = await keptPage();
  if (!copy) return null;
  const code = await open(CODE);
  for (const file of startFiles(await copy.clone().text(), scope())) if (!(await code.match(file))) return null;
  return copy;
}
const safePageFiles = () => keptPage().then(async (c) => new Set([...(c ? startFiles(await c.text(), scope()) : []), ...keeping.keys()])).catch(() => new Set<string>());
const storable = (res: Response, s: Store) => {
  if (res.status !== 200 || (res.type !== 'cors' && res.type !== 'basic')) return false;
  if (!FIXED.has(s)) return true;
  const type = !res.redirected && TYPES.find(([ending]) => ending.test(new URL(res.url).pathname));
  return !!type && type[1].test(res.headers.get('content-type') || '');
};
async function put(cache: Cache, s: Store, key: string, res: Response): Promise<void> {
  try {
    await cache.put(key, new Response(await res.arrayBuffer(), { status: res.status, statusText: res.statusText, headers: stampedHeaders(res.headers) }));
  } catch (e) {
    if (e instanceof DOMException && e.name === 'QuotaExceededError') await trim(cache, Math.floor((await cache.keys()).length / 2), await safePageFiles()).catch(noop);
    return;
  }
  const n = (sinceTrim.get(s.name) ?? TRIM_EVERY - 1) + 1;
  sinceTrim.set(s.name, n >= TRIM_EVERY ? 0 : n);
  if (n >= TRIM_EVERY) await trim(cache, s.max, s === CODE ? await safePageFiles() : undefined).catch(noop);
}
async function touch(cache: Cache, key: string, hit: Response): Promise<void> {
  if (touched.has(key)) return;
  touched.add(key);
  if (Date.now() - Number(hit.headers.get(USED_AT) || hit.headers.get(STORED_AT) || 0) < TOUCH_EVERY) return;
  const now = await cache.match(key);
  if (!now || now.headers.get(STORED_AT) !== hit.headers.get(STORED_AT)) return;
  const moved = new Response(now.body, { status: now.status, statusText: now.statusText, headers: stampedHeaders(now.headers, USED_AT, false) });
  await cache.delete(key);
  await cache.put(key, moved);
}
async function trim(cache: Cache, keep: number, spare?: Set<string>): Promise<void> {
  const keys = (await cache.keys()).filter((k) => !spare?.has(k.url));
  for (const k of keys.slice(0, Math.max(0, keys.length - keep))) await cache.delete(k);
}
