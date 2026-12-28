/// <reference lib="webworker" />
import { buildOf } from '../app-update.ts';
import { BOOT_FILES, LOOK_FILES, LOOK_STYLES, STATION_INDEX } from './names.ts';
declare const self: ServiceWorkerGlobalScope;
const PREFIX = 'santiago-map-',
  ORIGIN = self.location.origin,
  LOCAL_APK = ORIGIN === 'https://localhost',
  noop = () => {};
const FROM_SERVER = new Set<RequestCache>(['no-store', 'reload', 'no-cache']);
// SLOW_MS: how long the page waits for the server before the kept copy, if whole, is answered (a weak connection).
const SLOW_MS = 3500,
  RETRY_MS = 500,
  RETRY_IF_FAILED_WITHIN_MS = 1500,
  SERVER_CHECK_MS = 30000,
  KEEP_AFTER_MS = 10000;
const OFFLINE_TABS = 'offline-tabs',
  STALE = 'stale-build',
  OFFLINE_MARK = 'sw-offline',
  STORED_AT = 'x-stored-at',
  USED_AT = 'x-used-at',
  TOUCH_EVERY = 864e5,
  TRIM_EVERY = 25;
interface Store {
  name: string;
  max: number;
  maxAgeMs: number;
}
const STORES: Store[] = (
  [
    ['vector', 400, 7 * 864e5],
    ['raster', 3000, 7 * 864e5],
    ['terrain', 600, 30 * 864e5],
    ['buildings', 1200, 30 * 864e5],
    ['static', 400, 0],
    ['code', 300, Infinity],
    ['libs', 24, Infinity],
    ['data', 2000, Infinity],
    ['big-data', 10, Infinity],
    ['thumbs', 300, Infinity],
    ['page', 1, 0],
  ] as const
).map(([k, max, maxAgeMs]) => ({ name: `${PREFIX}${k}-v1`, max, maxAgeMs }));
const [VECTOR, RASTER, TERRAIN, BUILDINGS, STATIC, CODE, LIBS, DATA, BIG_DATA, THUMBS, PAGE] = STORES;
const FIXED = new Set([CODE, LIBS, DATA, BIG_DATA, THUMBS]),
  MAPLIBRE = /\/maplibre-[0-9a-f]{10}\/maplibre-gl[\w.-]*\.(?:mjs|css)$/;
const OWN_STORES: [RegExp, Store][] = [
  [/\/[\w.-]+-[A-Z2-7]{8}\.js$/, CODE],
  [STATION_INDEX, CODE],
  [LOOK_STYLES, CODE],
  [/\/app-rest-[0-9a-f]{10}\.css$/, CODE],
  [/\/(?:three|ort)-[0-9a-f]{10}\/[\w./-]+\.(?:m?js|wasm)$/, LIBS],
  [/\/stop-images\/thumbs\/[0-9a-f]{16}\.webp$/, THUMBS],
  [/-[0-9a-f]{10}\/[\w.%-]+\.json$/, DATA],
  [/-[0-9a-f]{10}\.(?:bin|js|wasm)$/, BIG_DATA],
];
const TYPES: [RegExp, RegExp][] = [
  [/\.m?js$/, /^(text|application)\/(x-)?javascript\b/i],
  [/\.css$/, /^text\/css\b/i],
  [/\.json$/, /^application\/json\b/i],
  [/\.bin$/, /^application\/octet-stream\b/i],
  [/\.wasm$/, /^application\/wasm\b/i],
  [/\.webp$/, /^image\/webp\b/i],
];
const openCache = new Map<string, Promise<Cache>>();
const scope = () => self.registration.scope;
const open = (s: Store) =>
  openCache.get(s.name) ??
  openCache
    .set(
      s.name,
      caches.open(s.name).catch((e) => (openCache.delete(s.name), Promise.reject(e))),
    )
    .get(s.name)!;
const keptPage = () => open(PAGE).then((c) => c.match(scope()));
const tryUrl = (s: string, base?: string) => {
  try {
    return new URL(s, base);
  } catch {
    return null;
  }
};
const cacheKey = (url: URL) => url.href.replace(/^https:\/\/vectortiles\d\./, 'https://vectortiles.');
const isPageUrl = (url: URL) =>
  url.origin === ORIGIN && ((p) => url.pathname === p || url.pathname === p + 'index.html')(new URL(scope()).pathname);
const sameOriginCache = (url: string) =>
  fetch(new Request(url, { cache: 'only-if-cached', mode: 'same-origin', credentials: 'same-origin' })).catch(
    () => null,
  );
const bg = (e: ExtendableEvent, p: Promise<unknown>) => e.waitUntil(p.catch(noop));
function storeFor(url: URL): Store | null {
  const { hostname: host, pathname: p } = url;
  if (url.origin === ORIGIN)
    return LOCAL_APK || !url.href.startsWith(scope())
      ? null
      : MAPLIBRE.test(p)
        ? CODE
        : url.search
          ? null
          : (OWN_STORES.find(([re]) => re.test(p))?.[1] ?? null);
  if (/^vectortiles\d*\.geo\.admin\.ch$/.test(host))
    return /^\/tiles\/[^/]+\/[^/]+\/\d+\/\d+\/\d+\.pbf$/.test(p)
      ? VECTOR
      : /^\/(styles|fonts|tiles)\//.test(p)
        ? STATIC
        : null;
  if (host === 'wmts.geo.admin.ch' && p.startsWith('/1.0.0/ch.swisstopo.swissimage/')) return RASTER;
  if (host === 'tiles.mapterhorn.com' && /^\/\d+\/\d+\/\d+\.webp$/.test(p)) return TERRAIN;
  return host === '3d.geo.admin.ch' && p.startsWith('/ch.swisstopo.swissbuildings3d.3d/')
    ? /\/\d+\/\d+\/\d+\.b3dm$/.test(p)
      ? BUILDINGS
      : p.endsWith('/tileset.json')
        ? STATIC
        : null
    : null;
}
function stamped(body: BodyInit | null, res: Response, field = STORED_AT, strip = true): Response {
  const headers = new Headers(res.headers);
  if (strip) ['content-length', 'content-encoding'].forEach((k) => headers.delete(k));
  headers.set(field, String(Date.now()));
  return new Response(body, { status: res.status, statusText: res.statusText, headers });
}
self.addEventListener('install', (e) => {
  void self.skipWaiting();
  // Which page runs, to keep it with this version's files (it answers with keepPage): the worker before this one knows only its own.
  if (!LOCAL_APK)
    bg(
      e,
      self.clients
        .matchAll({ type: 'window', includeUncontrolled: true })
        .then((tabs) => tabs.forEach((tab) => tab.postMessage({ whichPage: true }))),
    );
});
self.addEventListener('activate', (e) =>
  e.waitUntil(
    caches
      .keys()
      .then((ks) =>
        Promise.all(
          ks
            .filter((k) => k.startsWith(PREFIX) && !(LOCAL_APK ? STORES.slice(0, 5) : STORES).some((s) => s.name === k))
            .map((k) => (openCache.delete(k), caches.delete(k))),
        ),
      )
      .then(() => (LOCAL_APK ? undefined : self.registration.navigationPreload?.enable().catch(noop)))
      .then(() => self.clients.claim()),
  ),
);
self.addEventListener('message', (e) => {
  const d = e.data as { offlineTab?: string; keepPage?: { url?: string; build?: string } } | null;
  if (LOCAL_APK || !(e.source instanceof WindowClient) || !d) return;
  if (d.offlineTab) bg(e, markOffline(e.source.id, d.offlineTab));
  else if (d.keepPage) bg(e, keepTabPage(String(d.keepPage.url), String(d.keepPage.build)));
});
self.addEventListener('fetch', (e) => {
  const req = e.request,
    id = e.clientId,
    url = req.method === 'GET' && !req.headers.has('range') ? tryUrl(req.url) : null;
  if (!url || (LOCAL_APK && url.origin === ORIGIN)) return;
  if (req.mode === 'navigate' && isPageUrl(url)) return e.respondWith(page(e, req));
  if (req.mode === 'navigate' && (e.preloadResponse as Promise<unknown> | undefined))
    return e.respondWith(firstAnswer(e, req));
  // The app's check for a newer build (src/main.ts) reads the server's page, also in a tab started from the kept copy.
  if (isPageUrl(url) && FROM_SERVER.has(req.cache)) return;
  if (url.origin === ORIGIN && url.searchParams.has(OFFLINE_MARK)) {
    url.searchParams.delete(OFFLINE_MARK);
    // Only from the browser's cache, whatever it holds: the copy waits for these as it starts, which a slow server must not hold up.
    return e.respondWith(sameOriginCache(url.href).then((hit) => hit ?? Response.error()));
  }
  const s = storeFor(url);
  if (s) return e.respondWith(respond(e, req, s, cacheKey(url)));
  if (url.origin === ORIGIN && id && (!offlineTabsRead || offlineTabsRead.has(id)))
    e.respondWith(
      offlineTabIds().then((tabs) => (tabs.has(id) ? forOfflineTab(req.url, id, tabs.get(id)!.build) : fetch(req))),
    );
});
async function keepTabPage(href: string, build: string): Promise<void> {
  const url = tryUrl(href),
    at = url && isPageUrl(url) && build ? Object.assign(url, { hash: '' }).href : '';
  // The browser's cache may lack the page that runs, or after an update still have the one before: then the server's, if it is the same build
  // (no-store: WebKit would answer the next start without a connection from the cache with this answer, and break off within it).
  if (at)
    for (const get of [
      () => sameOriginCache(at),
      () => fetch(at, { cache: 'no-store', credentials: 'same-origin' }).catch(() => null),
    ]) {
      const res = await get();
      if (res?.ok && buildOf(await res.clone().text()) === build) return keepPage(res);
    }
  const kept = await keptPage();
  if (!kept || buildOf(await kept.text()) !== build) await (await open(PAGE)).delete(scope());
}
async function respond(e: FetchEvent, req: Request, s: Store, key: string): Promise<Response> {
  const cache = await open(s).catch(() => null),
    hit = cache && !FROM_SERVER.has(req.cache) ? await cache.match(key).catch(() => undefined) : undefined;
  if (hit) {
    const stored = Number(hit.headers.get(STORED_AT));
    if (FIXED.has(s)) bg(e, touch(cache!, s, key, hit));
    else if ((stored > 0 ? Date.now() - stored : Infinity) >= s.maxAgeMs)
      bg(
        e,
        fetch(req.url, { mode: 'cors', credentials: 'omit' }).then((r) =>
          storable(r, s) ? put(cache!, s, key, r) : undefined,
        ),
      );
    return hit;
  }
  const res = await fetch(req);
  if (cache && storable(res, s)) bg(e, put(cache, s, key, res.clone()));
  return res;
}
const firstAnswer = async (e: FetchEvent, req: Request): Promise<Response> =>
  ((await e.preloadResponse) as Response | undefined) || fetch(req);
async function page(e: FetchEvent, req: Request): Promise<Response> {
  const asked = Date.now(),
    server = firstAnswer(e, req).catch((err: unknown) =>
      self.navigator.onLine === false || Date.now() - asked > RETRY_IF_FAILED_WITHIN_MS
        ? Promise.reject(err)
        : new Promise<Response>((ok, no) => setTimeout(() => fetch(req).then(ok, no), RETRY_MS)),
    );
  let timer: ReturnType<typeof setTimeout> | undefined, res: Response | null;
  try {
    // A reload asks for the server's page: it waits, as does a start whose copy the server is known to have replaced.
    res = await (FROM_SERVER.has(req.cache)
      ? server
      : Promise.race([
          server,
          new Promise<null>((done) => {
            timer = setTimeout(() => done(null), SLOW_MS);
          }),
        ]));
    if (!res) {
      const copy = await offlinePage().catch(() => null),
        build = copy ? buildOf(await copy.clone().text()) : '';
      if (copy && build !== (await staleBuild())) {
        bg(
          e,
          server.then((late) => lateAnswer(late, build, e.resultingClientId)),
        );
        return fromCopy(e, copy);
      }
      res = await server;
    }
  } catch (err) {
    const copy = await offlinePage().catch(() => null);
    if (!copy) throw err;
    return fromCopy(e, copy);
  } finally {
    clearTimeout(timer);
  }
  bg(e, keepPage(res.clone(), KEEP_AFTER_MS));
  return res;
}
async function fromCopy(e: FetchEvent, copy: Response): Promise<Response> {
  if (e.resultingClientId) bg(e, markOffline(e.resultingClientId, buildOf(await copy.clone().text())));
  return markCopy(copy);
}
// The server's page, come after the copy was answered: never kept (the copy stays the page last run), only its build compared.
async function lateAnswer(late: Response, build: string, tab: string): Promise<void> {
  const now = keepable(late) ? buildOf(await late.text()) : '';
  if (!now || now === build) return;
  await markStale(build);
  if (tab) await tellNewer(tab);
}
type Tabs = Map<string, { build: string; told?: boolean }>;
let offlineTabs: Promise<Tabs> | null = null,
  offlineTabsRead: Tabs | null = null,
  keepsStarted = 0;
let serverCheck: { at: number; build: Promise<string | null> } | null = null;
const keeping = new Map<string, number>(),
  sinceTrim = new Map<string, number>(),
  touched = new Set<string>(),
  tabsKey = () => scope() + OFFLINE_TABS;
const offlineTabIds = (): Promise<Tabs> =>
  (offlineTabs ||= open(PAGE)
    .then((c) => c.match(tabsKey()))
    .then((r) => (r ? r.json() : []))
    .then(
      (tabs: [string, { build: string; told?: boolean }][]) => new Map(tabs),
      () => new Map(),
    )
    .then((tabs) => (offlineTabsRead = tabs)));
// The copy's build once the server is known to have another, kept with the copy: a slow start then waits for the server, rather
// than start the old build again and again (its later parts are gone from the server).
let stale: Promise<string> | null = null;
const staleKey = () => scope() + STALE;
const staleBuild = (): Promise<string> =>
  (stale ||= open(PAGE)
    .then((c) => c.match(staleKey()))
    .then(
      (r) => (r ? r.text() : ''),
      () => '',
    ));
async function markStale(build: string): Promise<void> {
  if ((await staleBuild()) === build) return;
  stale = Promise.resolve(build);
  await (await open(PAGE)).put(staleKey(), new Response(build));
}
if (!LOCAL_APK) void Promise.all([offlineTabIds(), staleBuild()]);
const saveTabs = async (tabs: Tabs) =>
  (await open(PAGE)).put(
    tabsKey(),
    new Response(JSON.stringify([...tabs]), { headers: { 'content-type': 'application/json' } }),
  );
async function markOffline(id: string, build: string): Promise<void> {
  offlineTabsRead?.set(id, { build });
  const tabs = await offlineTabIds(),
    openIds = new Set((await self.clients.matchAll({ includeUncontrolled: true })).map((c) => c.id));
  if (tabs.get(id)?.build !== build) tabs.set(id, { build });
  for (const t of tabs.keys()) if (t !== id && !openIds.has(t)) tabs.delete(t);
  await saveTabs(tabs);
}
function serverBuild(): Promise<string | null> {
  if (!serverCheck || Date.now() - serverCheck.at > SERVER_CHECK_MS) {
    const build = fetch(scope(), { cache: 'no-cache' })
      .then((r) => (r.ok ? r.text() : null))
      .then(
        (h) => (h ? buildOf(h) : null),
        () => null,
      );
    const check = (serverCheck = { at: Date.now(), build });
    void build.then((b) => {
      if (!b && serverCheck === check) serverCheck = null;
    });
  }
  return serverCheck.build;
}
async function tellNewer(tab: string): Promise<void> {
  const tabs = await offlineTabIds(),
    known = tabs.get(tab),
    client = known?.told ? undefined : await self.clients.get(tab);
  if (!client || known?.told) return; // (no page there yet: told when it next asks for a file)
  if (known) {
    known.told = true;
    await saveTabs(tabs).catch(noop);
  }
  client.postMessage({ newerVersion: true });
}
async function forOfflineTab(url: string, tab: string | null, build: string): Promise<Response> {
  const hit = await sameOriginCache(url);
  if (hit?.ok) return hit;
  const now = await serverBuild(),
    tabs = tab ? await offlineTabIds() : null;
  if (now && build && now === build) {
    if (tab && tabs?.delete(tab)) await saveTabs(tabs).catch(noop);
    return fetch(url);
  }
  if (now && build) await markStale(build).catch(noop);
  if (now && tab && tabs?.has(tab)) await tellNewer(tab);
  return hit ?? Response.error();
}
async function markCopy(copy: Response): Promise<Response> {
  const text = await copy.text(),
    code = await open(CODE),
    lost = (await allInCode(code, startFiles(text, scope()))) ? '' : ' data-look-lost';
  const html = text
    .replace(/<html\b/, `<html data-offline-copy="${buildOf(text)}"${lost}`)
    .replace(
      /(<script\b[^>]*\ssrc="|<link\b[^>]*\srel="stylesheet"[^>]*\shref=")(?![a-z]+:|\/\/)([^"?#]+)"/g,
      (tag: string, start: string, file: string) =>
        storeFor(new URL(file, scope())) === CODE ? tag : `${start}${file}?${OFFLINE_MARK}"`,
    );
  return new Response(html, { status: 200, headers: copy.headers });
}
/** `look`: also the files of the new look. */
function startFiles(html: string, base: string, look = true): string[] {
  const files = new Set<string>(),
    keep = (ref: string) =>
      ((url) => {
        if (url && storeFor(url) === CODE) files.add(cacheKey(url));
      })(tryUrl(ref, base));
  for (const [, tag] of html.matchAll(/<(?:script|link)\b([^>]*)>/g)) {
    const ref = /\b(?:src|href)="([^"]+)"/.exec(tag);
    if (!ref || (/(?:^|\s)rel=/.test(tag) && !/\srel="(?:modulepreload|preload|stylesheet)"/.test(tag))) continue;
    keep(ref[1].replace(/&amp;/g, '&'));
  }
  const boot = BOOT_FILES.exec(html);
  if (boot) (JSON.parse(boot[1]) as string[]).forEach(keep);
  const list = look && LOOK_FILES.exec(html);
  if (list) (JSON.parse(list[1]) as string[]).forEach(keep);
  return [...files];
}
const keepable = (res: Response) =>
  res.status === 200 &&
  res.type === 'basic' &&
  !res.redirected &&
  /^text\/html/i.test(res.headers.get('content-type') || '');
async function keepPage(res: Response, wait = 0): Promise<void> {
  if (!keepable(res)) return;
  const mine = ++keepsStarted,
    html = await res.text();
  if (buildOf(html) === (await staleBuild())) await markStale('');
  const code = await open(CODE),
    pages = await open(PAGE),
    kept = await pages.match(scope());
  const files = startFiles(html, res.url);
  if (kept && (await kept.text()) === html && (await allInCode(code, files))) return;
  if (kept) await pages.delete(scope());
  if (wait) await new Promise((r) => setTimeout(r, wait));
  files.forEach((f) => keeping.set(f, (keeping.get(f) ?? 0) + 1));
  try {
    for (const file of files)
      if (!(await inCode(code, file))) {
        const got = await fetch(file, { mode: 'cors', credentials: 'same-origin' }).catch(() => null);
        if (!got || !storable(got, CODE)) return;
        await put(code, CODE, file, got);
      }
  } finally {
    files.forEach((f) => (keeping.get(f)! > 1 ? keeping.set(f, keeping.get(f)! - 1) : keeping.delete(f)));
  }
  if (mine === keepsStarted) await pages.put(scope(), stamped(html, res));
}
// Whole with the page's own files: the worker before an update keeps a page without the new look's, and it then starts in the old one (markCopy()).
async function offlinePage(): Promise<Response | null> {
  const copy = await keptPage(),
    code = copy ? await open(CODE) : null;
  if (!copy || !code) return null;
  return (await allInCode(code, startFiles(await copy.clone().text(), scope(), false))) ? copy : null;
}
// A worker before stored the stations' index scripts as named data (BIG_DATA): moved here, so the copy it kept still starts offline.
async function inCode(code: Cache, file: string): Promise<boolean> {
  if (await code.match(file)) return true;
  const other = await open(BIG_DATA),
    old = await other.match(file);
  if (!old) return false;
  await code.put(file, old);
  await other.delete(file);
  return true;
}
async function allInCode(code: Cache, files: string[]): Promise<boolean> {
  for (const file of files) if (!(await inCode(code, file))) return false;
  return true;
}
const safePageFiles = () =>
  keptPage()
    .then(async (c) => new Set([...(c ? startFiles(await c.text(), scope()) : []), ...keeping.keys()]))
    .catch(() => new Set<string>());
const storable = (res: Response, s: Store) =>
  res.status === 200 &&
  (res.type === 'cors' || res.type === 'basic') &&
  (!FIXED.has(s) ||
    (!res.redirected &&
      !!TYPES.find(([end]) => end.test(new URL(res.url).pathname))?.[1].test(res.headers.get('content-type') || '')));
async function put(cache: Cache, s: Store, key: string, res: Response): Promise<void> {
  try {
    await cache.put(key, stamped(await res.arrayBuffer(), res));
  } catch (e) {
    if (e instanceof DOMException && e.name === 'QuotaExceededError')
      await trim(cache, Math.floor((await cache.keys()).length / 2), await safePageFiles()).catch(noop);
    return;
  }
  const n = (sinceTrim.get(s.name) ?? TRIM_EVERY - 1) + 1;
  sinceTrim.set(s.name, n >= TRIM_EVERY ? 0 : n);
  if (n >= TRIM_EVERY) await trim(cache, s.max, s === CODE ? await safePageFiles() : undefined).catch(noop);
}
// The files stored last, half as many as the store may hold: its limit is far from them, so touch() leaves them where they are.
// shortcut: with the device's storage full, put() trims a store below its limit too, by when a file was stored; it is then fetched again.
const newest = new Map<string, Promise<Set<string>>>();
const newestIn = (cache: Cache, s: Store) =>
  newest.get(s.name) ??
  newest
    .set(
      s.name,
      cache.keys().then((ks) => new Set(ks.slice(-s.max / 2).map((k) => k.url))),
    )
    .get(s.name)!;
// Moves a file in use to the store's end, away from trim(). Until it is stored again it is missing: a page asking for it then
// goes to the server, and keepPage() takes its copy for one that is not whole.
async function touch(cache: Cache, s: Store, key: string, hit: Response): Promise<void> {
  if (touched.has(key)) return;
  touched.add(key);
  if (
    Date.now() - Number(hit.headers.get(USED_AT) || hit.headers.get(STORED_AT) || 0) < TOUCH_EVERY ||
    (await newestIn(cache, s)).has(key)
  )
    return;
  const now = await cache.match(key);
  if (!now || now.headers.get(STORED_AT) !== hit.headers.get(STORED_AT)) return;
  await cache.delete(key);
  await cache.put(key, stamped(now.body, now, USED_AT, false));
}
async function trim(cache: Cache, keep: number, spare?: Set<string>): Promise<void> {
  const keys = (await cache.keys()).filter((k) => !spare?.has(k.url));
  for (const k of keys.slice(0, Math.max(0, keys.length - keep))) await cache.delete(k);
}
