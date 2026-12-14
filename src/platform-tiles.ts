// ---------- The platforms from the engine's tiles ----------
// One of the two sources of platforms (src/platform-source.ts): the static tiles the engine's build writes from its
// own stops, for every country it has (docs/dach/contracts.md, "Tiles"). A station is asked for by the tile of its
// own place, an area by the tiles its box touches. What is loaded stays bounded: the tiles kept are a fixed number,
// the least recently used going first, so memory does not grow with the countries the engine has, nor with how far
// the map has been moved. A request for a tile the map has left is cancelled. An empty tile is 204. A path that is
// no longer there (the engine has a new build, whose tiles are under another path) is answered by asking the
// engine's meta again, once, and going on with the set it lists now.
//
// Pure: the engine's address, the set its meta lists and fetch are handed in (src/app/platforms.ts, the tests).
import { PLATFORM_TILE_FORMAT, tileOf, tileUrl, tilesOfBox, type Box, type Lng_Lat, type PlatformSource, type SourceStation, type TileKey, type TileSetInfo } from './platform-source.ts';
import { platformTileStations } from './platform-tile.ts';
import { stationId, type StationId } from './station-id.ts';

export interface TileSourceHost {
  /** The engine's address without a slash at the end; '' or null: there is none. */
  engine(): string | null;
  /** The set of platform tiles the engine's meta lists (platformTiles()), as last read; null: none. */
  set(): TileSetInfo | null;
  /** Asks the engine's meta again and answers the set it lists now (a path gave 404: the engine has another build). */
  refresh(): Promise<TileSetInfo | null>;
  /** fetch (the tests hand in their own). */
  fetch?: (url: string, init: { signal: AbortSignal }) => Promise<{ status: number; ok: boolean; arrayBuffer(): Promise<ArrayBuffer> }>;
  /** Which of a tile's stations are kept as it is read (default: all). The app leaves out those its Swiss file has:
   *  they are never read from a tile, and a Swiss view's tiles would hold hundreds of them for nothing. */
  take?: (st: SourceStation) => boolean;
  /** How many tiles are kept (default 48: at zoom 12 a phone's view of a town is 1 to 4 of them). */
  keep?: number;
  /** How many tiles one area may ask for (default 16); a larger area (the map zoomed out) is not asked for at all. */
  most?: number;
}
/** What the source has done so far, for measuring (tools/perf). */
export interface TileSourceStats { requests: number; bytes: number; cancelled: number; failed: number; tiles: number; stations: number; edges: number; keptBytes: number }

interface Tile { key: string; stations: SourceStation[]; bytes: number; used: number }
interface Pending { promise: Promise<Tile>; stop: AbortController; /** asked for by station(): not cancelled when the map moves on */ held: number }

const inBox = (ll: Lng_Lat, [w, s, e, n]: Box) => ll[0] >= w && ll[0] <= e && ll[1] >= s && ll[1] <= n;
/** After a failed tile (not 204, not a path gone): how long until it is asked for again. */
const RETRY_MS = 15_000;

export type TilePlatformSource = PlatformSource & {
  /** What has been asked and what is kept. */
  stats(): TileSourceStats;
  /** Every station loaded now (for what goes through all of them near a place; bounded by the tiles kept). */
  loaded(): SourceStation[];
  /** Forgets everything (the engine has changed). */
  clear(): void;
};

export function tilePlatformSource(host: TileSourceHost): TilePlatformSource {
  const keep = host.keep ?? 48, most = host.most ?? 16;
  const tiles = new Map<string, Tile>();
  const pending = new Map<string, Pending>();
  const failedAt = new Map<string, number>();
  /** Every station loaded, by its id, with the tile it is in. */
  const byId = new Map<string, { st: SourceStation; tile: Tile }>();
  const listeners = new Set<() => void>();
  /** The tiles of the area last asked for: never dropped, and the only ones whose requests go on. */
  let wanted = new Set<string>();
  let tick = 0, refreshing: Promise<TileSetInfo | null> | null = null;
  const stats = { requests: 0, bytes: 0, cancelled: 0, failed: 0 };
  const doFetch = host.fetch ?? ((url, init) => fetch(url, init));

  const keyOf = (set: TileSetInfo, t: TileKey) => `${set.path}/${t.z}/${t.x}/${t.y}`;
  const usable = (): TileSetInfo | null => { const s = host.set(); return s && s.format === PLATFORM_TILE_FORMAT && host.engine() ? s : null; };
  let told = false;
  const tell = () => { if (told) return; told = true; queueMicrotask(() => { told = false; for (const fn of [...listeners]) fn(); }); };

  function put(tile: Tile) {
    tiles.set(tile.key, tile);
    for (const st of tile.stations) byId.set(st.id, { st, tile });
    // too many: the least recently used go, never those of the area on show
    if (tiles.size > keep) {
      const old = [...tiles.values()].filter((t) => !wanted.has(t.key)).sort((a, b) => a.used - b.used);
      for (const t of old.slice(0, tiles.size - keep)) {
        tiles.delete(t.key);
        for (const st of t.stations) if (byId.get(st.id)?.st === st) byId.delete(st.id);
      }
    }
  }
  function clear() {
    for (const p of pending.values()) p.stop.abort();
    pending.clear(); tiles.clear(); byId.clear(); failedAt.clear(); wanted = new Set();
  }

  /** The tile, loaded if need be. Rejects when it could not be loaded (not kept: asked again later). */
  function load(set: TileSetInfo, t: TileKey, hold: boolean, again = true): Promise<Tile> {
    const key = keyOf(set, t);
    const have = tiles.get(key);
    if (have) { have.used = ++tick; return Promise.resolve(have); }
    const going = pending.get(key);
    if (going) { if (hold) going.held++; return going.promise; }
    if (Date.now() - (failedAt.get(key) ?? -Infinity) < RETRY_MS) return Promise.reject(new Error('platform tile: failed a moment ago'));
    const stop = new AbortController();
    const entry: Pending = { stop, held: hold ? 1 : 0, promise: null as unknown as Promise<Tile> };
    stats.requests++;
    entry.promise = (async (): Promise<Tile> => {
      try {
        const res = await doFetch(tileUrl(host.engine()!, set, t), { signal: stop.signal });
        if (res.status === 204) return { key, stations: [], bytes: 0, used: ++tick };
        if (res.status === 404 || res.status === 410) {
          // the path is gone: the engine's meta says where the tiles are now (asked once for all the tiles that find it so)
          const now = again ? await (refreshing ||= host.refresh().finally(() => { refreshing = null; })) : null;
          if (now && now.format === PLATFORM_TILE_FORMAT && now.path !== set.path) {
            pending.delete(key);
            for (const k of [...tiles.keys()]) if (k.startsWith(set.path + '/')) { for (const st of tiles.get(k)!.stations) if (byId.get(st.id)?.st === st) byId.delete(st.id); tiles.delete(k); }
            return await load(now, t, hold, false);
          }
          throw new Error('platform tile: ' + res.status);
        }
        if (!res.ok) throw new Error('platform tile: ' + res.status);
        const bytes = new Uint8Array(await res.arrayBuffer());
        stats.bytes += bytes.length;
        const all = platformTileStations(bytes);
        return { key, stations: host.take ? all.filter(host.take) : all, bytes: bytes.length, used: ++tick };
      } catch (e) {
        if (stop.signal.aborted) stats.cancelled++;
        else { stats.failed++; failedAt.set(key, Date.now()); }
        throw e;
      } finally {
        if (pending.get(key) === entry) pending.delete(key);
      }
    })();
    pending.set(key, entry);
    entry.promise.then((tile) => { if (tile.key === key) { put(tile); tell(); } }, () => {});
    return entry.promise;
  }

  /** A loaded station by its id (read: its tile is in use). */
  const find = (id: StationId): SourceStation | undefined => {
    const at = byId.get(id) ?? byId.get(stationId(id) ?? id);
    if (at) at.tile.used = ++tick;
    return at?.st;
  };
  /** The station of that id in a tile's stations: by the id as given, else by the station it names in any spelling. */
  const inTile = (tile: Tile, id: StationId) => tile.stations.find((s) => s.id === id) ?? tile.stations.find((s) => stationId(s.id) === stationId(id)) ?? null;

  return {
    kind: 'tiles',
    covers(_id, ll) {
      const set = usable();
      return !!set && !!ll && (!set.bounds || inBox(ll, set.bounds));
    },
    async station(id, ll, signal) {
      const set = usable();
      const known = find(id);
      if (known) return known;
      if (!set || !ll) return null;
      const t = tileOf(ll, set.zoom), key = keyOf(set, t);
      const promise = load(set, t, true);
      // (the caller gives up: the request goes on only while someone else waits for it)
      const release = () => { const p = pending.get(key); if (p && --p.held <= 0 && !wanted.has(key)) p.stop.abort(); };
      signal?.addEventListener('abort', release, { once: true });
      try { return inTile(await promise, id); } finally { signal?.removeEventListener('abort', release); }
    },
    stationNow(id, ll) {
      const known = find(id);
      if (known) return known;
      const set = usable();
      if (!set || !ll) return undefined;
      const tile = tiles.get(keyOf(set, tileOf(ll, set.zoom)));
      return tile ? inTile(tile, id) : undefined;
    },
    async area(box, signal) {
      const set = usable();
      if (!set) return [];
      const want = tilesOfBox(box, set.zoom);
      if (want.length > most) return [];
      wanted = new Set(want.map((t) => keyOf(set, t)));
      // the tiles the map has left: their requests end here (unless a station is waited for in one)
      for (const [key, p] of pending) if (!wanted.has(key) && p.held <= 0) p.stop.abort();
      const got = await Promise.all(want.map((t) => load(set, t, false).catch(() => null)));
      if (signal?.aborted) return [];
      return touching(got.filter((t): t is Tile => !!t), box);
    },
    areaNow(box) {
      const set = usable();
      if (!set) return { stations: [], complete: false };
      const want = tilesOfBox(box, set.zoom);
      if (want.length > most) return { stations: [], complete: false };
      const got = want.map((t) => tiles.get(keyOf(set, t)));
      for (const t of got) if (t) t.used = ++tick;
      return { stations: touching(got.filter((t): t is Tile => !!t), box), complete: got.every(Boolean) };
    },
    onLoaded(fn) { listeners.add(fn); return () => { listeners.delete(fn); }; },
    stats() {
      let stations = 0, edges = 0, keptBytes = 0;
      for (const t of tiles.values()) { stations += t.stations.length; keptBytes += t.bytes; for (const s of t.stations) edges += s.edges.length; }
      return { ...stats, tiles: tiles.size, stations, edges, keptBytes };
    },
    loaded: () => [...tiles.values()].flatMap((t) => t.stations),
    clear,
  };
}

/** Of the tiles' stations, those with an edge inside the box, or (without an edge) their own place in it. */
function touching(tiles: Tile[], box: Box): SourceStation[] {
  const out: SourceStation[] = [];
  for (const t of tiles) for (const s of t.stations) {
    if (s.edges.length ? s.edges.some((e) => inBox(e.ll, box)) : inBox(s.ll, box)) out.push(s);
  }
  return out;
}
