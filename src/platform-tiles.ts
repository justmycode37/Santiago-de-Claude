// Static platform tiles ("pf1" protobuf, docs/engine-contract.md): wire decoder, tile grid addressing, and LRU tile cache.
import { QuayPrecision } from './gen/kante/v1/engine_api.js';
import { tileLat, tileLng, tileOf as geoTileOf } from './geo.ts';
import { Pbf } from './pbf.ts';
import { stationId, type StationId } from './station-id.ts';
import { platformKey } from './util.ts';
import { kindOfMode, type VehicleKind } from './vehicle-kind.ts';

export type Lng_Lat = readonly [lng: number, lat: number];
export type Box = readonly [west: number, south: number, east: number, north: number];
export interface TileKey { z: number; x: number; y: number }
export interface TileSetInfo { kind: string; path: string; zoom: number; format: string; bounds: Box | null }
export interface SourceEdge {
  ref: string; key: string; bearing: number | null; level: number | null; ll: Lng_Lat;
  id?: string; registry?: string; source?: string; placed?: boolean; sectors?: string;
}
export interface SourceStation { id: StationId; name: string; mode: VehicleKind; ll: Lng_Lat; edges: SourceEdge[] }
export interface TileEdge { id: string; sloid: string; label: string; sectors: string; pos: [number, number]; bearing: number | null; level: number | null; precision: number; source: string; modes: number[] }
export interface TileStation { id: string; name: string; pos: [number, number]; modes: number[]; edges: TileEdge[] }

export const PLATFORM_TILE_FORMAT = 'pf1';
export const STATION_REACH_M = 1000;
const MODE_RANK: VehicleKind[] = ['train', 'tram', 'cable', 'boat', 'bus'];
const RETRY_MS = 15_000;
const inBox = (ll: Lng_Lat, [w, s, e, n]: Box) => ll[0] >= w && ll[0] <= e && ll[1] >= s && ll[1] <= n;

export function tileOf([lng, lat]: Lng_Lat, z: number): TileKey {
  const [x, y] = geoTileOf([lng, Math.max(-85.05112878, Math.min(85.05112878, lat))], z);
  return { z, x, y };
}
export const tileBox = ({ z, x, y }: TileKey): Box => [tileLng(x, z), tileLat(y + 1, z), tileLng(x + 1, z), tileLat(y, z)];
export function tilesOfBox([w, s, e, n]: Box, z: number, reachM = STATION_REACH_M): TileKey[] {
  const dLat = reachM / 111_320, dLng = reachM / (111_320 * Math.max(0.2, Math.cos((((s + n) / 2) * Math.PI) / 180)));
  const a = tileOf([w - dLng, n + dLat], z), b = tileOf([e + dLng, s - dLat], z), out: TileKey[] = [];
  for (let y = a.y; y <= b.y; y++) for (let x = a.x; x <= b.x; x++) out.push({ z, x, y });
  return out;
}
export const tileUrl = (engine: string, set: TileSetInfo, t: TileKey) => `${engine}${set.path}/${t.z}/${t.x}/${t.y}.${set.format}`;
export function platformTiles(meta: { tiles?: readonly { kind?: string; path?: string; zoom?: number; format?: string; bounds?: { southWest?: { latE7?: number; lonE7?: number }; northEast?: { latE7?: number; lonE7?: number } } }[] } | null | undefined): TileSetInfo | null {
  for (const t of meta?.tiles ?? []) {
    if (t.kind !== 'platforms' || t.format !== PLATFORM_TILE_FORMAT || !t.path || !/^\/[\w./-]+[^/]$/.test(t.path) || !(Number.isInteger(t.zoom) && t.zoom! >= 0 && t.zoom! <= 22)) continue;
    const sw = t.bounds?.southWest, ne = t.bounds?.northEast;
    const b = [sw?.lonE7, sw?.latE7, ne?.lonE7, ne?.latE7].map((v) => (v ?? NaN) / 1e7);
    return { kind: 'platforms', path: t.path, zoom: t.zoom!, format: t.format, bounds: b.every(Number.isFinite) ? [b[0], b[1], b[2], b[3]] : null };
  }
  return null;
}

// ---- pf1 wire decoder (hand-decoded to avoid loading @bufbuild/protobuf on first paint) ----
function readCoord(r: Pbf): [number, number] {
  let lat = 0, lon = 0;
  for (let t = r.tag(); t; t = r.tag()) {
    if (t[0] === 1 && t[1] === 5) lat = r.fixed32();
    else if (t[0] === 2 && t[1] === 5) lon = r.fixed32();
    else r.skip(t[1]);
  }
  return [lon / 1e7, lat / 1e7];
}
function readModes(r: Pbf, w: number, out: number[]) {
  if (w === 0) out.push(r.varint());
  else if (w === 2) { const p = r.sub(); while (p.pos < p.end) out.push(p.varint()); }
  else r.skip(w);
}
function readEdge(r: Pbf): TileEdge {
  const e: TileEdge = { id: '', sloid: '', label: '', sectors: '', pos: [0, 0], bearing: null, level: null, precision: 0, source: '', modes: [] };
  for (let t = r.tag(); t; t = r.tag()) {
    const [f, w] = t;
    if (f === 1 && w === 2) e.id = r.string();
    else if (f === 2 && w === 2) e.sloid = r.string();
    else if (f === 3 && w === 2) e.label = r.string();
    else if (f === 4 && w === 2) e.sectors = r.string();
    else if (f === 5 && w === 2) e.pos = readCoord(r.sub());
    else if (f === 6 && w === 5) e.bearing = r.float();
    else if (f === 7 && w === 5) e.level = r.float();
    else if (f === 8 && w === 0) e.precision = r.varint();
    else if (f === 9 && w === 2) e.source = r.string();
    else if (f === 10) readModes(r, w, e.modes);
    else r.skip(w);
  }
  return e;
}
function readStation(r: Pbf): TileStation {
  const s: TileStation = { id: '', name: '', pos: [0, 0], modes: [], edges: [] };
  for (let t = r.tag(); t; t = r.tag()) {
    const [f, w] = t;
    if (f === 1 && w === 2) s.id = r.string();
    else if (f === 2 && w === 2) s.name = r.string();
    else if (f === 3 && w === 2) s.pos = readCoord(r.sub());
    else if (f === 4) readModes(r, w, s.modes);
    else if (f === 5 && w === 2) s.edges.push(readEdge(r.sub()));
    else r.skip(w);
  }
  return s;
}
export function readPlatformTile(bytes: Uint8Array): TileStation[] {
  const r = new Pbf(bytes), out: TileStation[] = [];
  for (let t = r.tag(); t; t = r.tag()) {
    if (t[0] === 1 && t[1] === 2) out.push(readStation(r.sub()));
    else r.skip(t[1]);
  }
  return out;
}
export function modeOf(modes: readonly number[]): VehicleKind {
  const have = new Set(modes.map(kindOfMode));
  return MODE_RANK.find((m) => have.has(m)) ?? 'bus';
}
export function sourceEdge(e: TileEdge): SourceEdge {
  const out: SourceEdge = {
    ref: e.label, key: platformKey(e.label),
    bearing: e.bearing == null || !Number.isFinite(e.bearing) ? null : ((e.bearing % 360) + 360) % 360,
    level: e.level ? e.level : null, ll: e.pos, id: e.id,
  };
  if (e.sloid) out.registry = e.sloid;
  if (e.source) out.source = e.source;
  if (e.sectors) out.sectors = e.sectors;
  if (e.precision === QuayPrecision.EDGE_AT_STATION) out.placed = false;
  return out;
}
export const platformTileStations = (bytes: Uint8Array): SourceStation[] =>
  readPlatformTile(bytes).filter((s) => s.id.startsWith('st:')).map((s) => ({
    id: s.id as StationId, name: s.name, mode: modeOf(s.modes), ll: s.pos,
    edges: s.edges.filter((e) => e.precision !== QuayPrecision.STATION).map(sourceEdge),
  }));

/** Collapses sector-split tracks onto one map dot (whole-track edge preferred) while keeping distinct same-named bays. */
export function dotEdges(edges: readonly SourceEdge[]): { edge: SourceEdge; ids: string[] }[] {
  const split = new Set<string>();
  for (const e of edges) if (e.ref && e.sectors && e.placed !== false) split.add(e.ref);
  const out: { edge: SourceEdge; ids: string[] }[] = [], at = new Map<string, number>();
  for (const e of edges) {
    if (e.placed === false) continue;
    const i = split.has(e.ref) ? at.get(e.ref) : undefined;
    if (i === undefined) {
      if (split.has(e.ref)) at.set(e.ref, out.length);
      out.push({ edge: e, ids: e.id ? [e.id] : [] });
    } else {
      if (e.id) out[i].ids.push(e.id);
      if (out[i].edge.sectors && !e.sectors) out[i].edge = e;
    }
  }
  return out;
}
/** Matches a boarding point by exact timetable label ("41/42" before "41"), then platformKey; whole track before sector parts. */
export function edgeNamed(st: { edges: readonly SourceEdge[] }, name: string): SourceEdge | null {
  const placed = st.edges.filter((e) => e.placed !== false), raw = name.trim().toUpperCase();
  const exact = raw ? placed.filter((e) => e.id && e.ref.trim().toUpperCase() === raw) : [];
  const pool = exact.length ? exact : placed.filter((e) => e.key === platformKey(name));
  return pool.find((e) => !e.sectors) ?? pool[0] ?? null;
}

// ---- LRU tile cache ----
export interface TileSourceHost {
  engine(): string | null;
  set(): TileSetInfo | null;
  refresh(): Promise<TileSetInfo | null>;
  fetch?: (url: string, init: { signal: AbortSignal }) => Promise<{ status: number; ok: boolean; arrayBuffer(): Promise<ArrayBuffer> }>;
  take?: (st: SourceStation) => boolean;
  keep?: number;
  most?: number;
}
interface Tile { key: string; stations: SourceStation[]; used: number }
interface Pending { promise: Promise<Tile>; stop: AbortController; held: number }

export function tilePlatformSource(host: TileSourceHost) {
  const keep = host.keep ?? 48, most = host.most ?? 16;
  const tiles = new Map<string, Tile>(), pending = new Map<string, Pending>(), failedAt = new Map<string, number>();
  const byId = new Map<string, { st: SourceStation; tile: Tile }>(), listeners = new Set<() => void>();
  let wanted = new Set<string>(), tick = 0, told = false, refreshing: Promise<TileSetInfo | null> | null = null;
  const doFetch = host.fetch ?? ((url, init) => fetch(url, init));
  const keyOf = (set: TileSetInfo, t: TileKey) => `${set.path}/${t.z}/${t.x}/${t.y}`;
  const usable = () => { const s = host.set(); return s && s.format === PLATFORM_TILE_FORMAT && host.engine() ? s : null; };
  const tell = () => { if (!told) { told = true; queueMicrotask(() => { told = false; for (const fn of [...listeners]) fn(); }); } };
  const dropTile = (k: string) => { const t = tiles.get(k); if (!t) return; tiles.delete(k); for (const st of t.stations) if (byId.get(st.id)?.st === st) byId.delete(st.id); };

  function put(tile: Tile) {
    tiles.set(tile.key, tile);
    for (const st of tile.stations) byId.set(st.id, { st, tile });
    if (tiles.size > keep) {
      const old = [...tiles.values()].filter((t) => !wanted.has(t.key)).sort((a, b) => a.used - b.used);
      for (const t of old.slice(0, tiles.size - keep)) dropTile(t.key);
    }
  }
  function load(set: TileSetInfo, t: TileKey, hold: boolean, again = true): Promise<Tile> {
    const key = keyOf(set, t), have = tiles.get(key);
    if (have) { have.used = ++tick; return Promise.resolve(have); }
    const going = pending.get(key);
    if (going) { if (hold) going.held++; return going.promise; }
    if (Date.now() - (failedAt.get(key) ?? -Infinity) < RETRY_MS) return Promise.reject(new Error('platform tile: failed a moment ago'));
    const stop = new AbortController(), entry: Pending = { stop, held: hold ? 1 : 0, promise: null as unknown as Promise<Tile> };
    entry.promise = (async (): Promise<Tile> => {
      try {
        const res = await doFetch(tileUrl(host.engine()!, set, t), { signal: stop.signal });
        if (res.status === 204) return { key, stations: [], used: ++tick };
        if (res.status === 404 || res.status === 410) {
          const now = again ? await (refreshing ||= host.refresh().finally(() => { refreshing = null; })) : null;
          if (now && now.format === PLATFORM_TILE_FORMAT && now.path !== set.path) {
            pending.delete(key);
            for (const k of [...tiles.keys()]) if (k.startsWith(set.path + '/')) dropTile(k);
            return await load(now, t, hold, false);
          }
          throw new Error('platform tile: ' + res.status);
        }
        if (!res.ok) throw new Error('platform tile: ' + res.status);
        const all = platformTileStations(new Uint8Array(await res.arrayBuffer()));
        return { key, stations: host.take ? all.filter(host.take) : all, used: ++tick };
      } catch (e) {
        if (!stop.signal.aborted) failedAt.set(key, Date.now());
        throw e;
      } finally { if (pending.get(key) === entry) pending.delete(key); }
    })();
    pending.set(key, entry);
    entry.promise.then((tile) => { if (tile.key === key) { put(tile); tell(); } }, () => {});
    return entry.promise;
  }
  const find = (id: StationId) => { const at = byId.get(id) ?? byId.get(stationId(id) ?? id); if (at) at.tile.used = ++tick; return at?.st; };
  const inTile = (tile: Tile, id: StationId) => tile.stations.find((s) => s.id === id) ?? tile.stations.find((s) => stationId(s.id) === stationId(id)) ?? null;
  const touching = (list: Tile[], box: Box) => list.flatMap((t) => t.stations.filter((s) => (s.edges.length ? s.edges.some((e) => inBox(e.ll, box)) : inBox(s.ll, box))));

  return {
    covers: (_id: StationId, ll: Lng_Lat | null) => { const s = usable(); return !!s && !!ll && (!s.bounds || inBox(ll, s.bounds)); },
    async station(id: StationId, ll: Lng_Lat | null, signal?: AbortSignal): Promise<SourceStation | null> {
      const known = find(id), set = usable();
      if (known) return known;
      if (!set || !ll) return null;
      const t = tileOf(ll, set.zoom), key = keyOf(set, t), promise = load(set, t, true);
      const release = () => { const p = pending.get(key); if (p && --p.held <= 0 && !wanted.has(key)) p.stop.abort(); };
      signal?.addEventListener('abort', release, { once: true });
      try { return inTile(await promise, id); } finally { signal?.removeEventListener('abort', release); }
    },
    stationNow(id: StationId, ll: Lng_Lat | null): SourceStation | null | undefined {
      const known = find(id);
      if (known) return known;
      const set = usable();
      if (!set || !ll) return undefined;
      const tile = tiles.get(keyOf(set, tileOf(ll, set.zoom)));
      return tile ? inTile(tile, id) : undefined;
    },
    async area(box: Box, signal?: AbortSignal): Promise<SourceStation[]> {
      const set = usable();
      if (!set) return [];
      const want = tilesOfBox(box, set.zoom);
      if (want.length > most) return [];
      wanted = new Set(want.map((t) => keyOf(set, t)));
      for (const [key, p] of pending) if (!wanted.has(key) && p.held <= 0) p.stop.abort();
      const got = await Promise.all(want.map((t) => load(set, t, false).catch(() => null)));
      return signal?.aborted ? [] : touching(got.filter((t): t is Tile => !!t), box);
    },
    areaNow(box: Box): { stations: SourceStation[]; complete: boolean } {
      const set = usable();
      if (!set) return { stations: [], complete: false };
      const want = tilesOfBox(box, set.zoom);
      if (want.length > most) return { stations: [], complete: false };
      const got = want.map((t) => tiles.get(keyOf(set, t)));
      for (const t of got) if (t) t.used = ++tick;
      return { stations: touching(got.filter((t): t is Tile => !!t), box), complete: got.every(Boolean) };
    },
    onLoaded: (fn: () => void) => { listeners.add(fn); return () => { listeners.delete(fn); }; },
    loaded: () => [...tiles.values()].flatMap((t) => t.stations),
    clear() { for (const p of pending.values()) p.stop.abort(); pending.clear(); tiles.clear(); byId.clear(); failedAt.clear(); wanted = new Set(); },
  };
}
