// Static platform tiles ("pf1" protobuf, docs/engine-contract.md): wire decoder, Web Mercator grid (matching Rust tiles::tile_of), LRU tile cache, and Swiss platforms.bin source.
import { QuayPrecision } from './gen/kante/v1/engine_api.js';
import { tileLat, tileLng, tileOf as geoTileOf } from './geo.ts';
import type { PlatformIndex, PlatformStop } from './platform-index.ts';
import type { PlatformPack } from './platform-pack.ts';
import { Pbf } from './vector-lines.ts';
import { stationId, stationOfUic, uicOf, type StationId } from './station-id.ts';
import { platformKey } from './util.ts';
import { kindOfMode, type VehicleKind } from './vehicle-kind.ts';

export type Lng_Lat = readonly [lng: number, lat: number];
export type Box = readonly [west: number, south: number, east: number, north: number];
export interface TileKey { z: number; x: number; y: number }
export interface TileSetInfo { kind: string; path: string; zoom: number; format: string; bounds: Box | null }
export interface SourceEdge { ref: string; key: string; bearing: number | null; level: number | null; ll: Lng_Lat; id?: string; registry?: string; source?: string; placed?: boolean; sectors?: string }
export interface SourceStation { id: StationId; name: string; mode: VehicleKind; ll: Lng_Lat; edges: SourceEdge[] }
/** Sync (`*Now`, zero network) + async platform/edge lookup by station or area. */
export interface PlatformSource {
  readonly kind: 'file' | 'tiles';
  covers(id: StationId, ll: Lng_Lat | null): boolean;
  station(id: StationId, ll: Lng_Lat | null, signal?: AbortSignal): Promise<SourceStation | null>;
  stationNow(id: StationId, ll: Lng_Lat | null): SourceStation | null | undefined;
  area(box: Box, signal?: AbortSignal): Promise<SourceStation[]>;
  areaNow(box: Box): { stations: SourceStation[]; complete: boolean };
  onLoaded(fn: () => void): () => void;
}
export interface TileEdge { id: string; sloid: string; label: string; sectors: string; pos: [number, number]; bearing: number | null; level: number | null; precision: number; source: string; modes: number[] }
export interface TileStation { id: string; name: string; pos: [number, number]; modes: number[]; edges: TileEdge[] }

export const PLATFORM_TILE_FORMAT = 'pf1', STATION_REACH_M = 1000, DOT_CELL = 2000;
const MODE_RANK: VehicleKind[] = ['train', 'tram', 'cable', 'boat', 'bus'], RETRY_MS = 15_000;
const inBox = (ll: Lng_Lat, [w, s, e, n]: Box) => ll[0] >= w && ll[0] <= e && ll[1] >= s && ll[1] <= n;
/** First covering source (caller puts Swiss file before engine tiles so Swiss stations keep file data). */
export const sourceFor = (sources: readonly PlatformSource[], id: StationId, ll: Lng_Lat | null): PlatformSource | null => sources.find((s) => s.covers(id, ll)) ?? null;

// ---- Web Mercator tile grid (matches Rust tiles::tile_of) ----
export const tileOf = ([lng, lat]: Lng_Lat, z: number): TileKey => { const [x, y] = geoTileOf([lng, Math.max(-85.05112878, Math.min(85.05112878, lat))], z); return { z, x, y }; };
export const tileBox = ({ z, x, y }: TileKey): Box => [tileLng(x, z), tileLat(y + 1, z), tileLng(x + 1, z), tileLat(y, z)];
export function tilesOfBox([w, s, e, n]: Box, z: number, reachM = STATION_REACH_M): TileKey[] {
  const dLat = reachM / 111_320, dLng = reachM / (111_320 * Math.max(0.2, Math.cos((((s + n) / 2) * Math.PI) / 180)));
  const a = tileOf([w - dLng, n + dLat], z), b = tileOf([e + dLng, s - dLat], z), out: TileKey[] = [];
  for (let y = a.y; y <= b.y; y++) for (let x = a.x; x <= b.x; x++) out.push({ z, x, y });
  return out;
}
export const tileOfStation = (ll: Lng_Lat, set: TileSetInfo): TileKey => tileOf(ll, set.zoom);
export const tileUrl = (engine: string, set: TileSetInfo, t: TileKey): string => `${engine}${set.path}/${t.z}/${t.x}/${t.y}.${set.format}`;
export function platformTiles(meta: { tiles?: readonly { kind?: string; path?: string; zoom?: number; format?: string; bounds?: { southWest?: { latE7?: number; lonE7?: number }; northEast?: { latE7?: number; lonE7?: number } } }[] } | null | undefined): TileSetInfo | null {
  for (const t of meta?.tiles ?? []) {
    if (t.kind !== 'platforms' || t.format !== PLATFORM_TILE_FORMAT || !t.path || !/^\/[\w./-]+[^/]$/.test(t.path) || !(Number.isInteger(t.zoom) && t.zoom! >= 0 && t.zoom! <= 22)) continue;
    const sw = t.bounds?.southWest, ne = t.bounds?.northEast, b = [sw?.lonE7, sw?.latE7, ne?.lonE7, ne?.latE7].map((v) => (v ?? NaN) / 1e7);
    return { kind: 'platforms', path: t.path, zoom: t.zoom!, format: t.format, bounds: b.every(Number.isFinite) ? [b[0], b[1], b[2], b[3]] : null };
  }
  return null;
}

// ---- Hand-rolled pf1 protobuf decoder (loaded before @bufbuild/protobuf; skips unknown fields, throws on truncation) ----
// PlatformTile(1:stations) / PlatformStation(1:id 2:name 3:pos 4:modes 5:edges) / PlatformEdge(1:id 2:sloid 3:label 4:sectors 5:pos 6:bearing 7:level 8:precision 9:source 10:modes) / Coord(1:lat_e7 2:lon_e7)
function readCoord(r: Pbf): [number, number] {
  let lat = 0, lon = 0;
  r.read((f, w) => { if (w !== 5) return; if (f === 1) { lat = r.fixed32(); return true; } if (f === 2) { lon = r.fixed32(); return true; } });
  return [lon / 1e7, lat / 1e7];
}
function readModes(r: Pbf, wire: number, out: number[]): boolean {
  if (wire === 0) { out.push(r.varint()); return true; }
  if (wire === 2) { const p = r.sub(); while (p.pos < p.end) out.push(p.varint()); return true; }
  return false;
}
const EDGE_STR: Partial<Record<number, 'id' | 'sloid' | 'label' | 'sectors' | 'source'>> = { 1: 'id', 2: 'sloid', 3: 'label', 4: 'sectors', 9: 'source' };
function readEdge(r: Pbf): TileEdge {
  const e: TileEdge = { id: '', sloid: '', label: '', sectors: '', pos: [0, 0], bearing: null, level: null, precision: 0, source: '', modes: [] };
  r.read((f, w) => {
    const strKey = w === 2 ? EDGE_STR[f] : undefined;
    if (strKey) e[strKey] = r.string(); else if (w === 2 && f === 5) e.pos = readCoord(r.sub());
    else if (w === 5 && f === 6) e.bearing = r.float(); else if (w === 5 && f === 7) e.level = r.float();
    else if (w === 0 && f === 8) e.precision = r.varint(); else if (f === 10) return readModes(r, w, e.modes);
    else return false;
    return true;
  });
  return e;
}
function readStation(r: Pbf): TileStation {
  const s: TileStation = { id: '', name: '', pos: [0, 0], modes: [], edges: [] };
  r.read((f, w) => {
    if (w === 2 && f === 1) s.id = r.string(); else if (w === 2 && f === 2) s.name = r.string();
    else if (w === 2 && f === 3) s.pos = readCoord(r.sub()); else if (f === 4) return readModes(r, w, s.modes);
    else if (w === 2 && f === 5) s.edges.push(readEdge(r.sub())); else return false;
    return true;
  });
  return s;
}
export function readPlatformTile(bytes: Uint8Array): TileStation[] {
  const r = new Pbf(bytes), out: TileStation[] = [];
  r.read((f, w) => { if (f === 1 && w === 2) { out.push(readStation(r.sub())); return true; } });
  return out;
}
export const modeOf = (modes: readonly number[]): VehicleKind => { const have = new Set(modes.map(kindOfMode)); return MODE_RANK.find((m) => have.has(m)) ?? 'bus'; };
/** Convert TileEdge to SourceEdge, preserving EDGE_AT_STATION as `placed: false`. */
export function sourceEdge(e: TileEdge): SourceEdge {
  const out: SourceEdge = { ref: e.label, key: platformKey(e.label), ll: e.pos, id: e.id, level: e.level ? e.level : null, bearing: e.bearing == null || !Number.isFinite(e.bearing) ? null : ((e.bearing % 360) + 360) % 360 };
  if (e.sloid) out.registry = e.sloid; if (e.source) out.source = e.source;
  if (e.sectors) out.sectors = e.sectors; if (e.precision === QuayPrecision.EDGE_AT_STATION) out.placed = false;
  return out;
}
/** Decode tile into SourceStations (skipping non-`st:` ids and STATION-precision pseudo-edges). */
export const platformTileStations = (bytes: Uint8Array): SourceStation[] =>
  readPlatformTile(bytes).filter((s) => s.id.startsWith('st:')).map((s) => ({ id: s.id as StationId, name: s.name, mode: modeOf(s.modes), ll: s.pos, edges: s.edges.filter((e) => e.precision !== QuayPrecision.STATION).map(sourceEdge) }));
/** Collapse placed sector-split edges of a track into one map dot (preferring whole-track edge), collecting all quay `ids`. */
export function dotEdges(edges: readonly SourceEdge[]): { edge: SourceEdge; ids: string[] }[] {
  const split = new Set(edges.filter((e) => e.ref && e.sectors && e.placed !== false).map((e) => e.ref));
  const out: { edge: SourceEdge; ids: string[] }[] = [], at = new Map<string, number>();
  for (const e of edges) {
    if (e.placed === false) continue;
    const i = split.has(e.ref) ? at.get(e.ref) : undefined;
    if (i === undefined) { if (split.has(e.ref)) at.set(e.ref, out.length); out.push({ edge: e, ids: e.id ? [e.id] : [] }); }
    else { if (e.id) out[i].ids.push(e.id); if (out[i].edge.sectors && !e.sectors) out[i].edge = e; }
  }
  return out;
}
/** Find placed edge matching `name`: exact tile ref (e.g. "41/42") before platformKey match, whole track before sector parts. */
export function edgeNamed(st: { edges: readonly SourceEdge[] }, name: string): SourceEdge | null {
  const placed = st.edges.filter((e) => e.placed !== false), raw = name.trim().toUpperCase();
  const exact = raw ? placed.filter((e) => e.id && e.ref.trim().toUpperCase() === raw) : [];
  const pool = exact.length ? exact : placed.filter((e) => e.key === platformKey(name));
  return pool.find((e) => !e.sectors) ?? pool[0] ?? null;
}

// ---- Swiss file source (platforms.bin, DOM-free) ----
export interface PackPlaces { stopOf: Uint32Array; cells: Map<number, number[]> }
const cellOf = (x: number, y: number) => Math.floor(x / DOT_CELL) * 100000 + Math.floor(y / DOT_CELL);
const placesOf = new WeakMap<PlatformPack, PackPlaces>(), fileStations = new WeakMap<PlatformStop, SourceStation>();
export function packPlaces(pack: PlatformPack): PackPlaces {
  let p = placesOf.get(pack);
  if (p) return p;
  const stopOf = new Uint32Array(pack.x.length), cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++) { const c = cellOf(pack.x[e], pack.y[e]), list = cells.get(c); if (list) list.push(e); else cells.set(c, [e]); }
  placesOf.set(pack, p = { stopOf, cells });
  return p;
}
function scanEdgesIn(pack: PlatformPack, area: readonly number[], stopOnFirst: boolean): number[] {
  const { cells } = packPlaces(pack), inside: number[] = [];
  for (let gx = Math.floor(area[0] / DOT_CELL); gx <= Math.floor(area[2] / DOT_CELL); gx++)
    for (let gy = Math.floor(area[1] / DOT_CELL); gy <= Math.floor(area[3] / DOT_CELL); gy++)
      for (const e of cells.get(gx * 100000 + gy) || [])
        if (pack.x[e] >= area[0] && pack.x[e] <= area[2] && pack.y[e] >= area[1] && pack.y[e] <= area[3]) { inside.push(e); if (stopOnFirst) return inside; }
  return inside;
}
export const edgesIn = (pack: PlatformPack, area: readonly number[]): number[] => scanEdgesIn(pack, area, false).sort((p, q) => p - q);
export const anyEdgeIn = (pack: PlatformPack, area: readonly number[]): boolean => scanEdgesIn(pack, area, true).length > 0;
export interface FileSourceHost { index: PlatformIndex; pack(): PlatformPack | null; start(): void; ready: Promise<void> }
function fileStationOf(uic: string, stop: PlatformStop): SourceStation {
  let st = fileStations.get(stop);
  if (!st) {
    const n = stop.edges.length, ll = stop.edges.reduce<[number, number]>((s, e) => [s[0] + e.ll[0] / n, s[1] + e.ll[1] / n], [0, 0]);
    fileStations.set(stop, st = { id: stationOfUic(uic) as StationId, name: stop.name, mode: stop.mode, ll, edges: stop.edges });
  }
  return st;
}
export function filePlatformSource(host: FileSourceHost): PlatformSource {
  const listeners = new Set<() => void>();
  void host.ready.then(() => { for (const fn of [...listeners]) fn(); });
  const now = (id: StationId): SourceStation | null | undefined => {
    if (!host.pack()) return undefined;
    const uic = uicOf(id), stop = uic ? host.index.get(uic) : undefined;
    return stop ? fileStationOf(uic!, stop) : null;
  };
  const inArea = ([w, s, e, n]: Box): SourceStation[] => {
    const pack = host.pack(); if (!pack) return [];
    const { stopOf } = packPlaces(pack), seen = new Set<number>(), out: SourceStation[] = [];
    for (const edge of edgesIn(pack, [w * 1e5, s * 1e5, e * 1e5, n * 1e5])) {
      const stop = stopOf[edge];
      if (!seen.has(stop)) { seen.add(stop); const uic = String(pack.uic[stop]); out.push(fileStationOf(uic, host.index.get(uic)!)); }
    }
    return out;
  };
  return {
    kind: 'file', covers: (id) => { const uic = uicOf(id); return uic !== null && (!host.pack() || !!host.index.get(uic)); },
    async station(id) { host.start(); await host.ready; return now(id) ?? null; }, stationNow: now,
    async area(box) { host.start(); await host.ready; return inArea(box); }, areaNow: (box) => ({ stations: inArea(box), complete: !!host.pack() }),
    onLoaded: (fn) => { listeners.add(fn); return () => { listeners.delete(fn); }; },
  };
}

// ---- Bounded LRU tile cache (evicts LRU outside active viewport; cancels stale area requests; single meta refresh on 404/410) ----
export interface TileSourceHost {
  engine(): string | null; set(): TileSetInfo | null; refresh(): Promise<TileSetInfo | null>;
  fetch?: (url: string, init: { signal: AbortSignal }) => Promise<{ status: number; ok: boolean; arrayBuffer(): Promise<ArrayBuffer> }>;
  take?: (st: SourceStation) => boolean; keep?: number; most?: number;
}
interface Tile { key: string; stations: SourceStation[]; used: number }
interface Pending { promise: Promise<Tile>; stop: AbortController; held: number }

export function tilePlatformSource(host: TileSourceHost): PlatformSource & { loaded(): SourceStation[]; clear(): void } {
  const keep = host.keep ?? 48, most = host.most ?? 16, doFetch = host.fetch ?? ((url, init) => fetch(url, init));
  const tiles = new Map<string, Tile>(), pending = new Map<string, Pending>(), failedAt = new Map<string, number>();
  const byId = new Map<string, { st: SourceStation; tile: Tile }>(), listeners = new Set<() => void>();
  let wanted = new Set<string>(), tick = 0, told = false, refreshing: Promise<TileSetInfo | null> | null = null;
  const keyOf = (s: TileSetInfo, t: TileKey) => `${s.path}/${t.z}/${t.x}/${t.y}`;
  const usable = () => { const s = host.set(); return s && s.format === PLATFORM_TILE_FORMAT && host.engine() ? s : null; };
  const tell = () => { if (!told) { told = true; queueMicrotask(() => { told = false; for (const fn of [...listeners]) fn(); }); } };
  const drop = (k: string) => { const t = tiles.get(k); if (!t) return; tiles.delete(k); for (const st of t.stations) if (byId.get(st.id)?.st === st) byId.delete(st.id); };
  const put = (tile: Tile) => {
    tiles.set(tile.key, tile); for (const st of tile.stations) byId.set(st.id, { st, tile });
    if (tiles.size > keep) for (const t of [...tiles.values()].filter((x) => !wanted.has(x.key)).sort((a, b) => a.used - b.used).slice(0, tiles.size - keep)) drop(t.key);
  };
  function load(set: TileSetInfo, t: TileKey, hold: boolean, again = true): Promise<Tile> {
    const key = keyOf(set, t), have = tiles.get(key), going = pending.get(key);
    if (have) { have.used = ++tick; return Promise.resolve(have); }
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
            pending.delete(key); for (const k of [...tiles.keys()]) if (k.startsWith(set.path + '/')) drop(k);
            return await load(now, t, hold, false);
          }
          throw new Error('platform tile: ' + res.status);
        }
        if (!res.ok) throw new Error('platform tile: ' + res.status);
        const all = platformTileStations(new Uint8Array(await res.arrayBuffer()));
        return { key, stations: host.take ? all.filter(host.take) : all, used: ++tick };
      } catch (e) { if (!stop.signal.aborted) failedAt.set(key, Date.now()); throw e; }
      finally { if (pending.get(key) === entry) pending.delete(key); }
    })();
    pending.set(key, entry); entry.promise.then((tile) => { if (tile.key === key) { put(tile); tell(); } }, () => {});
    return entry.promise;
  }
  const find = (id: StationId) => { const at = byId.get(id) ?? byId.get(stationId(id) ?? id); if (at) at.tile.used = ++tick; return at?.st; };
  const inTile = (tile: Tile, id: StationId): SourceStation | null => tile.stations.find((s) => s.id === id) ?? tile.stations.find((s) => stationId(s.id) === stationId(id)) ?? null;
  const touching = (list: Tile[], box: Box): SourceStation[] => list.flatMap((t) => t.stations.filter((st) => (st.edges.length ? st.edges.some((e) => inBox(e.ll, box)) : inBox(st.ll, box))));
  return {
    kind: 'tiles', covers: (_id, ll) => { const s = usable(); return !!s && !!ll && (!s.bounds || inBox(ll, s.bounds)); },
    async station(id, ll, signal) {
      const known = find(id); if (known) return known;
      const set = usable(); if (!set || !ll) return null;
      const t = tileOf(ll, set.zoom), key = keyOf(set, t), promise = load(set, t, true);
      const release = () => { const g = pending.get(key); if (g && --g.held <= 0 && !wanted.has(key)) g.stop.abort(); };
      signal?.addEventListener('abort', release, { once: true });
      try { return inTile(await promise, id); } finally { signal?.removeEventListener('abort', release); }
    },
    stationNow(id, ll) {
      const known = find(id); if (known) return known;
      const set = usable(); if (!set || !ll) return undefined;
      const tile = tiles.get(keyOf(set, tileOf(ll, set.zoom)));
      return tile ? inTile(tile, id) : undefined;
    },
    async area(box, signal) {
      const set = usable(), want = set ? tilesOfBox(box, set.zoom) : null;
      if (!set || !want || want.length > most) return [];
      wanted = new Set(want.map((t) => keyOf(set, t)));
      for (const [k, p] of pending) if (!wanted.has(k) && p.held <= 0) p.stop.abort();
      const got = await Promise.all(want.map((t) => load(set, t, false).catch(() => null)));
      return signal?.aborted ? [] : touching(got.filter((t): t is Tile => !!t), box);
    },
    areaNow(box) {
      const set = usable(), want = set ? tilesOfBox(box, set.zoom) : null;
      if (!set || !want || want.length > most) return { stations: [], complete: false };
      const got = want.map((t) => tiles.get(keyOf(set, t))); for (const t of got) if (t) t.used = ++tick;
      return { stations: touching(got.filter((t): t is Tile => !!t), box), complete: got.every(Boolean) };
    },
    onLoaded: (fn) => { listeners.add(fn); return () => { listeners.delete(fn); }; },
    loaded: () => [...tiles.values()].flatMap((t) => t.stations),
    clear() { for (const p of pending.values()) p.stop.abort(); pending.clear(); tiles.clear(); byId.clear(); failedAt.clear(); wanted = new Set(); },
  };
}
