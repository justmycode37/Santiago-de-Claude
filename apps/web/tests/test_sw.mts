import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

(globalThis as Record<string, unknown>).__SANTIAGO_SW_TEST__ = true;

import {
  APP_SHELL_FILES,
  SHELL_CACHE,
  TILE_CACHE,
  cleanupOldCaches,
  handleFetch,
  installAppShell,
  isApiRequest,
  isShellAsset,
  isTileRequest,
  putWithSafeLru,
  trimCache,
  type CacheLike,
  type CacheStorageLike,
} from '../src/sw/sw.ts';

class MemoryCache implements CacheLike {
  readonly entries = new Map<string, Response>();
  readonly opLog: string[] = [];
  failNextPuts = 0;

  private keyOf(req: Request | string): string {
    return typeof req === 'string' ? req : req.url;
  }

  async match(request: Request | string): Promise<Response | undefined> {
    const res = this.entries.get(this.keyOf(request));
    return res ? res.clone() : undefined;
  }

  async put(request: Request | string, response: Response): Promise<void> {
    const key = this.keyOf(request);
    this.opLog.push(`put:${key}`);
    if (this.failNextPuts > 0) {
      this.failNextPuts--;
      throw new DOMException('QuotaExceededError', 'QuotaExceededError');
    }
    this.entries.set(key, response.clone());
  }

  async addAll(requests: readonly (Request | string)[]): Promise<void> {
    for (const req of requests) {
      await this.put(req, new Response(`cached:${this.keyOf(req)}`, { status: 200 }));
    }
  }

  async keys(): Promise<readonly Request[]> {
    return [...this.entries.keys()].map((url) => new Request(url.startsWith('http') ? url : `https://app.test/${url}`));
  }

  async delete(request: Request | string): Promise<boolean> {
    const key = this.keyOf(request);
    this.opLog.push(`delete:${key}`);
    return this.entries.delete(key);
  }
}

class MemoryCacheStorage implements CacheStorageLike {
  readonly buckets = new Map<string, MemoryCache>();

  async open(name: string): Promise<MemoryCache> {
    let bucket = this.buckets.get(name);
    if (!bucket) {
      bucket = new MemoryCache();
      this.buckets.set(name, bucket);
    }
    return bucket;
  }

  async keys(): Promise<string[]> {
    return [...this.buckets.keys()];
  }

  async delete(name: string): Promise<boolean> {
    return this.buckets.delete(name);
  }
}

describe('service worker classification and lifecycle', () => {
  it('classifies API, tile, and shell asset URLs accurately', () => {
    assert.equal(isApiRequest(new URL('https://engine.test/kante.v1.Engine/Plan')), true);
    assert.equal(isApiRequest(new URL('https://app.test/main.js')), false);

    assert.equal(isTileRequest(new URL('https://tile.openstreetmap.org/12/2140/1440.png')), true);
    assert.equal(isTileRequest(new URL('https://a.basemaps.cartocdn.com/dark_all/12/2140/1440@2x.png')), true);
    assert.equal(isTileRequest(new URL('https://app.test/styles/app.css')), false);

    assert.equal(isShellAsset(new URL('https://app.test/main.js'), 'https://app.test'), true);
    assert.equal(isShellAsset(new URL('https://app.test/i18n/de.json'), 'https://app.test'), true);
    assert.equal(isShellAsset(new URL('https://other.test/main.js'), 'https://app.test'), false);
  });

  it('pre-caches app shell on install and deletes only obsolete Santiago caches on activate', async () => {
    const storage = new MemoryCacheStorage();
    await storage.open('santiago-shell-v1');
    await storage.open('santiago-tiles-v0');
    await storage.open('other-app-cache-v1');
    await installAppShell(storage);

    const shell = await storage.open(SHELL_CACHE);
    assert.equal(shell.entries.size, APP_SHELL_FILES.length);

    const deleted = await cleanupOldCaches(storage);
    assert.deepEqual(deleted.sort(), ['santiago-shell-v1', 'santiago-tiles-v0']);
    assert.equal(storage.buckets.has(SHELL_CACHE), true);
    assert.equal(storage.buckets.has('other-app-cache-v1'), true);
  });
});

describe('service worker fetch handling and safe LRU eviction', () => {
  it('serves navigations network-first and falls back to cached shell offline', async () => {
    const storage = new MemoryCacheStorage();
    const shell = await storage.open(SHELL_CACHE);
    await shell.put('./', new Response('<html>cached-shell</html>', { status: 200 }));

    const navReq = {
      url: 'https://app.test/',
      method: 'GET',
      mode: 'navigate',
    } as unknown as Request;

    // Online: returns fresh HTML and updates cache
    const onlineRes = await handleFetch(
      navReq,
      storage,
      async () => new Response('<html>fresh</html>', { status: 200 }),
      'https://app.test',
    );
    assert.equal(await onlineRes.text(), '<html>fresh</html>');

    // Offline: returns cached copy cleanly
    const offlineRes = await handleFetch(
      navReq,
      storage,
      async () => {
        throw new TypeError('offline');
      },
      'https://app.test',
    );
    assert.equal(offlineRes.status, 200);
    assert.equal(await offlineRes.text(), '<html>fresh</html>');
  });

  it('serves static shell assets cache-first and bypasses cache for engine API & POST requests', async () => {
    const storage = new MemoryCacheStorage();
    let networkCalls = 0;
    const fetcher: typeof fetch = async (req) => {
      networkCalls++;
      const url = req instanceof Request ? req.url : String(req);
      return new Response(`net:${url}`, { status: 200 });
    };

    const assetReq = new Request('https://app.test/styles/app.css');
    const first = await handleFetch(assetReq, storage, fetcher, 'https://app.test');
    const second = await handleFetch(assetReq, storage, fetcher, 'https://app.test');
    assert.equal(await first.text(), await second.text());
    assert.equal(networkCalls, 1, 'second static fetch must hit cache');

    const apiReq = new Request('https://engine.test/kante.v1.Engine/Plan', { method: 'POST' });
    await handleFetch(apiReq, storage, fetcher, 'https://app.test');
    await handleFetch(apiReq, storage, fetcher, 'https://app.test');
    assert.equal(networkCalls, 3, 'gRPC-Web POST calls must never be cached');
  });

  it('NEVER deletes before putting and safely recovers from QuotaExceededError via LRU trim', async () => {
    const cache = new MemoryCache();
    for (let i = 1; i <= 4; i++) {
      await cache.put(`https://tile.openstreetmap.org/10/0/${i}.png`, new Response(`tile-${i}`));
    }
    cache.opLog.length = 0;

    // 1. Overflow case: puts new tile FIRST, then trims oldest OTHER entries
    const newReq = new Request('https://tile.openstreetmap.org/10/0/5.png');
    const stored = await putWithSafeLru(cache, newReq, new Response('tile-5'), 3);
    assert.equal(stored, true);
    assert.equal(cache.opLog[0], `put:${newReq.url}`, 'must put BEFORE any delete');
    assert.equal(cache.entries.size, 3);
    assert.ok(cache.entries.has(newReq.url), 'newly inserted entry must survive trim');
    assert.equal(cache.entries.has('https://tile.openstreetmap.org/10/0/1.png'), false);

    // 2. QuotaExceededError case: trims older entries while keeping target safe, then retries put
    cache.opLog.length = 0;
    cache.failNextPuts = 1;
    const quotaReq = new Request('https://tile.openstreetmap.org/10/0/6.png');
    const recovered = await putWithSafeLru(cache, quotaReq, new Response('tile-6'), 3);
    assert.equal(recovered, true);
    assert.equal(cache.opLog[0], `put:${quotaReq.url}`);
    assert.ok(cache.entries.has(quotaReq.url));
    assert.equal(cache.opLog.includes(`delete:${quotaReq.url}`), false, 'must never delete target URL');

    // Direct trimCache check
    const removed = await trimCache(cache, 1, quotaReq.url);
    assert.ok(removed >= 1);
    assert.ok(cache.entries.has(quotaReq.url));
  });

  it('caches map tiles on fetch miss and serves from TILE_CACHE on hit', async () => {
    const storage = new MemoryCacheStorage();
    let fetches = 0;
    const fetcher: typeof fetch = async () => {
      fetches++;
      return new Response('png-bytes', { status: 200 });
    };

    const tileReq = new Request('https://tile.openstreetmap.org/12/2140/1440.png');
    await handleFetch(tileReq, storage, fetcher, 'https://app.test');
    await handleFetch(tileReq, storage, fetcher, 'https://app.test');
    assert.equal(fetches, 1);
    assert.equal((await storage.open(TILE_CACHE)).entries.size, 1);
  });
});
