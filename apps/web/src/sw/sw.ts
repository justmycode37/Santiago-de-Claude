// Lean offline app-shell & map tile Service Worker with safe post-put LRU cache trimming.

declare const __SW_VERSION__: string | undefined;

export const CACHE_PREFIX = 'santiago-';
export const SHELL_CACHE = `santiago-shell-${typeof __SW_VERSION__ === 'string' && __SW_VERSION__.length > 0 ? __SW_VERSION__ : 'dev'}`;
export const TILE_CACHE = 'santiago-tiles-v2';
export const MAX_TILE_ENTRIES = 250;

export const APP_SHELL_FILES: readonly string[] = [
  './',
  'index.html',
  'main.js',
  'styles/app.css',
  'styles/maplibre-gl.css',
  'maplibre-gl-worker.mjs',
  'manifest.webmanifest',
  'icons/icon.svg',
  'icons/icon-192.png',
];

export interface CacheLike {
  match(request: Request | string): Promise<Response | undefined>;
  put(request: Request | string, response: Response): Promise<void>;
  addAll(requests: readonly (Request | string)[]): Promise<void>;
  keys(): Promise<readonly Request[]>;
  delete(request: Request | string): Promise<boolean>;
}

export interface CacheStorageLike {
  open(name: string): Promise<CacheLike>;
  keys(): Promise<string[]>;
  delete(name: string): Promise<boolean>;
}

export function isApiRequest(url: URL): boolean {
  return url.pathname.includes('/kante.v1.Engine/');
}

export function isTileRequest(url: URL): boolean {
  return (
    url.hostname.includes('openstreetmap.org') ||
    url.hostname.includes('basemaps.cartocdn.com') ||
    url.hostname.includes('openfreemap.org') ||
    url.hostname.includes('geo.admin.ch')
  );
}

export function isShellAsset(url: URL, origin: string): boolean {
  if (url.origin !== origin) return false;
  return /\.(js|mjs|css|json|svg|png|webmanifest|html)$/.test(url.pathname) || url.pathname.endsWith('/');
}

/** Trim oldest entries AFTER putting, never deleting `keepUrl`. */
export async function trimCache(cache: CacheLike, maxEntries: number, keepUrl?: string): Promise<number> {
  const keys = await cache.keys();
  let excess = keys.length - maxEntries;
  if (excess <= 0) return 0;

  let removed = 0;
  for (const key of keys) {
    if (excess <= 0) break;
    if (keepUrl && key.url === keepUrl) continue;
    await cache.delete(key);
    removed++;
    excess--;
  }
  return removed;
}

/** Safe LRU put: never deletes the target before putting; trims older entries on quota errors or overflow. */
export async function putWithSafeLru(
  cache: CacheLike,
  request: Request,
  response: Response,
  maxEntries = MAX_TILE_ENTRIES,
): Promise<boolean> {
  try {
    await cache.put(request, response.clone());
    await trimCache(cache, maxEntries, request.url);
    return true;
  } catch {
    // On QuotaExceededError, evict oldest OTHER entries and retry once without ever deleting the target.
    const keys = await cache.keys();
    const targetSize = Math.max(1, Math.floor(keys.length / 2));
    await trimCache(cache, targetSize, request.url);
    try {
      await cache.put(request, response.clone());
      return true;
    } catch {
      return false;
    }
  }
}

export async function installAppShell(storage: CacheStorageLike): Promise<void> {
  const cache = await storage.open(SHELL_CACHE);
  await cache.addAll(APP_SHELL_FILES);
}

export async function cleanupOldCaches(storage: CacheStorageLike): Promise<string[]> {
  const keep = new Set([SHELL_CACHE, TILE_CACHE]);
  const names = await storage.keys();
  const deleted: string[] = [];
  for (const name of names) {
    if (name.startsWith(CACHE_PREFIX) && !keep.has(name)) {
      await storage.delete(name);
      deleted.push(name);
    }
  }
  return deleted;
}

export async function handleFetch(
  request: Request,
  storage: CacheStorageLike,
  fetcher: typeof fetch,
  origin: string,
): Promise<Response> {
  if (request.method !== 'GET') {
    return fetcher(request);
  }

  const url = new URL(request.url);
  if (isApiRequest(url)) {
    return fetcher(request);
  }

  // Navigations: network-first with cached app shell fallback when offline.
  if (request.mode === 'navigate') {
    const shellCache = await storage.open(SHELL_CACHE);
    try {
      const fresh = await fetcher(request);
      if (fresh.ok) {
        await shellCache.put(request, fresh.clone());
      }
      return fresh;
    } catch {
      const fallback =
        (await shellCache.match(request)) ?? (await shellCache.match('./')) ?? (await shellCache.match('index.html'));
      if (fallback) return fallback;
      return new Response('Offline', { status: 503, statusText: 'Service Unavailable' });
    }
  }

  // Map tiles: cache-first with safe LRU eviction.
  if (isTileRequest(url)) {
    const tileCache = await storage.open(TILE_CACHE);
    const cached = await tileCache.match(request);
    if (cached) return cached;
    const fresh = await fetcher(request);
    if (fresh.ok || fresh.type === 'opaque') {
      await putWithSafeLru(tileCache, request, fresh, MAX_TILE_ENTRIES);
    }
    return fresh;
  }

  // Static app shell assets: cache-first, populate on miss.
  if (isShellAsset(url, origin)) {
    const shellCache = await storage.open(SHELL_CACHE);
    const cached = await shellCache.match(request);
    if (cached) return cached;
    const fresh = await fetcher(request);
    if (fresh.ok) {
      await shellCache.put(request, fresh.clone());
    }
    return fresh;
  }

  return fetcher(request);
}

interface SwExtendableEvent {
  waitUntil(promise: Promise<unknown>): void;
}

interface SwFetchEvent {
  readonly request: Request;
  respondWith(response: Promise<Response> | Response): void;
}

interface SwScopeLike {
  readonly caches: CacheStorageLike;
  readonly clients: { claim(): Promise<void> };
  readonly location: { origin: string };
  skipWaiting(): Promise<void>;
  addEventListener(type: 'install' | 'activate', listener: (event: SwExtendableEvent) => void): void;
  addEventListener(type: 'fetch', listener: (event: SwFetchEvent) => void): void;
  __SANTIAGO_SW_TEST__?: boolean;
}

const swGlobal = globalThis as unknown as SwScopeLike;

if (typeof swGlobal.addEventListener === 'function' && 'clients' in swGlobal && !swGlobal.__SANTIAGO_SW_TEST__) {
  swGlobal.addEventListener('install', (event) => {
    event.waitUntil(installAppShell(swGlobal.caches).then(() => swGlobal.skipWaiting()));
  });

  swGlobal.addEventListener('activate', (event) => {
    event.waitUntil(cleanupOldCaches(swGlobal.caches).then(() => swGlobal.clients.claim()));
  });

  swGlobal.addEventListener('fetch', (event) => {
    event.respondWith(handleFetch(event.request, swGlobal.caches, fetch, swGlobal.location.origin));
  });
}
