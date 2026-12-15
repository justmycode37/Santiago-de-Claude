// Static platform tiles ("pf1" protobuf, docs/engine-contract.md, "Platform tiles"): wire decoder, Web Mercator grid
// addressing matching Rust kante/engine/crates/tiles/src/lib.rs, LRU tile cache, and Swiss file platform source.
// Until an engine lists platform tiles (Meta.tiles, kind "platforms"), the Swiss file (platforms.bin) is the only
// source; with tiles, the file stays the source for the stations it has, and the tiles are the source for all others.
// What is loaded stays bounded (LRU eviction, cancelling requests for tiles the map has left, 204 for empty tiles,
// single meta refresh on 404/410 when the engine has a new build). Pure: fetch and host state are handed in.
import { QuayPrecision } from './gen/kante/v1/engine_api.js';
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
export interface SourceEdge {
  ref: string;
  key: string;
  bearing: number | null;
  level: number | null;
  ll: Lng_Lat;
  id?: string;
  registry?: string;
  source?: string;
  /** False when the edge is named but placed at its station (QuayPrecision EDGE_AT_STATION); absent: its own place. */
  placed?: boolean;
  /** "AB": the sectors of the platform this boarding point is; absent: none, or not said (the Swiss file). */
  sectors?: string;
}
/** A station with its edges: at least one in the Swiss file; none in a tile where the engine knows nothing but the
 *  station (a stop of a feed without boarding points): the station is then its own point, `ll`. */
export interface SourceStation {
  id: StationId;
  name: string;
  mode: VehicleKind;
  /** The station's own place (what a tile files it under). */
  ll: Lng_Lat;
  edges: SourceEdge[];
}
/**
 * Platforms and stop edges, by station or by area. A source answers from what it has loaded (the `…Now` calls, for
 * drawing: never a request) and loads what it lacks (the promises). A station is always whole: every edge it has.
 */
export interface PlatformSource {
  readonly kind: 'file' | 'tiles';
  /** Decided without loading anything (the Swiss file for Swiss UIC numbers, once loaded only those it has; tiles inside bounds). */
  covers(id: StationId, ll: Lng_Lat | null): boolean;
  station(id: StationId, ll: Lng_Lat | null, signal?: AbortSignal): Promise<SourceStation | null>;
  stationNow(id: StationId, ll: Lng_Lat | null): SourceStation | null | undefined;
  area(box: Box, signal?: AbortSignal): Promise<SourceStation[]>;
  areaNow(box: Box): { stations: SourceStation[]; complete: boolean };
  onLoaded(fn: () => void): () => void;
}
export interface TileEdge {
  id: string; sloid: string; label: string; sectors: string; pos: [number, number];
  bearing: number | null; level: number | null; precision: number; source: string; modes: number[];
}
export interface TileStation { id: string; name: string; pos: [number, number]; modes: number[]; edges: TileEdge[] }

/** The format of platform tiles this app reads. A set of another format is not used (the file stays the source). */
export const PLATFORM_TILE_FORMAT = 'pf1';
/** How far beyond a box stations are asked for, in metres: a station is filed under its own place, and its edges
 *  may lie this far from it (the longest platforms, the widest bus stations). */
export const STATION_REACH_M = 1000;
/** A station served in several ways is said by the first of these it has (a railway station with buses is a station). */
const MODE_RANK: VehicleKind[] = ['train', 'tram', 'cable', 'boat', 'bus'];
/** After a failed tile (not 204, not a path gone): how long until it is asked for again. */
const RETRY_MS = 15_000;
const inBox = (ll: Lng_Lat, [w, s, e, n]: Box) => ll[0] >= w && ll[0] <= e && ll[1] >= s && ll[1] <= n;

/** The first of the sources that covers the station, or null. The order is the caller's: the Swiss file before the
 *  engine's tiles, so that a Swiss station is drawn from the file as it has always been (the file has what the tiles
 *  lack: bearings guessed from the road, one point per track, the sector signs: docs/stop-positions.md, "Platforms from the engine's tiles") and the tiles
 *  are for every station the file has not. */
export function sourceFor(sources: readonly PlatformSource[], id: StationId, ll: Lng_Lat | null): PlatformSource | null {
  return sources.find((s) => s.covers(id, ll)) ?? null;
}

// ---- Web Mercator tile grid (matches Rust tiles::tile_of operation-for-operation) ----
export function tileOf([lng, lat]: Lng_Lat, z: number): TileKey {
  const n = 2 ** z;
  const clampLat = Math.max(-85.05112878, Math.min(85.05112878, lat));
  const rad = (clampLat * Math.PI) / 180;
  const x = Math.floor(((lng + 180) / 360) * n);
  const y = Math.floor(((1 - Math.log(Math.tan(rad) + 1 / Math.cos(rad)) / Math.PI) / 2) * n);
  return { z, x: Math.max(0, Math.min(n - 1, x)), y: Math.max(0, Math.min(n - 1, y)) };
}

export function tileBox({ z, x, y }: TileKey): Box {
  const n = 2 ** z;
  const lat = (row: number) => (Math.atan(Math.sinh(Math.PI * (1 - (2 * row) / n))) * 180) / Math.PI;
  return [(x / n) * 360 - 180, lat(y + 1), ((x + 1) / n) * 360 - 180, lat(y)];
}

export function tilesOfBox([w, s, e, n]: Box, z: number, reachM = STATION_REACH_M): TileKey[] {
  const dLat = reachM / 111_320;
  const dLng = reachM / (111_320 * Math.max(0.2, Math.cos((((s + n) / 2) * Math.PI) / 180)));
  const a = tileOf([w - dLng, n + dLat], z);
  const b = tileOf([e + dLng, s - dLat], z);
  const out: TileKey[] = [];
  for (let y = a.y; y <= b.y; y++) {
    for (let x = a.x; x <= b.x; x++) out.push({ z, x, y });
  }
  return out;
}

export const tileOfStation = (ll: Lng_Lat, set: TileSetInfo): TileKey => tileOf(ll, set.zoom);
/** A tile's address: `<engine><path>/<z>/<x>/<y>.<format>`. The address never changes what it gives (the path names the content): kept for good. */
export const tileUrl = (engine: string, set: TileSetInfo, t: TileKey): string => `${engine}${set.path}/${t.z}/${t.x}/${t.y}.${set.format}`;

export function platformTiles(meta: {
  tiles?: readonly {
    kind?: string; path?: string; zoom?: number; format?: string;
    bounds?: { southWest?: { latE7?: number; lonE7?: number }; northEast?: { latE7?: number; lonE7?: number } };
  }[];
} | null | undefined): TileSetInfo | null {
  for (const t of meta?.tiles ?? []) {
    if (t.kind !== 'platforms' || t.format !== PLATFORM_TILE_FORMAT) continue;
    if (!t.path || !/^\/[\w./-]+[^/]$/.test(t.path)) continue;
    if (!(Number.isInteger(t.zoom) && t.zoom! >= 0 && t.zoom! <= 22)) continue;
    const sw = t.bounds?.southWest;
    const ne = t.bounds?.northEast;
    const b = [sw?.lonE7, sw?.latE7, ne?.lonE7, ne?.latE7].map((v) => (v ?? NaN) / 1e7);
    return { kind: 'platforms', path: t.path, zoom: t.zoom!, format: t.format, bounds: b.every(Number.isFinite) ? [b[0], b[1], b[2], b[3]] : null };
  }
  return null;
}

// ---- pf1 wire decoder (PlatformTile in kante/proto/kante/v1/engine.proto) ----
// Read by hand, not with the generated code: the platform dots are among the first things a zoomed-in map draws, and
// the API's runtime (src/gen, @bufbuild/protobuf) is loaded with the engine's client, after the first view. A field
// this reader does not know is passed over, as protobuf asks; a tile cut short or not a message throws (src/vector-lines.ts).
//   PlatformTile     1 stations: repeated PlatformStation
//   PlatformStation  1 id   2 name   3 pos: Coord   4 modes: repeated Mode   5 edges: repeated PlatformEdge
//   PlatformEdge     1 id (Quay.id)   2 sloid   3 label   4 sectors   5 pos: Coord   6 bearing: optional float
//                    7 level: optional float   8 precision: QuayPrecision   9 source   10 modes: repeated Mode
//   Coord            1 lat_e7: sfixed32   2 lon_e7: sfixed32
function readCoord(r: Pbf): [number, number] {
  let lat = 0, lon = 0;
  for (let t = r.tag(); t; t = r.tag()) {
    if (t[0] === 1 && t[1] === 5) lat = r.fixed32();
    else if (t[0] === 2 && t[1] === 5) lon = r.fixed32();
    else r.skip(t[1]);
  }
  return [lon / 1e7, lat / 1e7];
}

function readModes(r: Pbf, wire: number, out: number[]) {
  // (one by one, or packed: both are the same field)
  if (wire === 0) out.push(r.varint());
  else if (wire === 2) {
    const p = r.sub();
    while (p.pos < p.end) out.push(p.varint());
  } else {
    r.skip(wire);
  }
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
  const r = new Pbf(bytes);
  const out: TileStation[] = [];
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

/** A boarding point as the app's edge: the engine's precision kept (an edge named but placed at its station is not
 *  put on the map as if it had a place of its own: "placed" false). */
export function sourceEdge(e: TileEdge): SourceEdge {
  const out: SourceEdge = {
    ref: e.label,
    key: platformKey(e.label),
    bearing: e.bearing == null || !Number.isFinite(e.bearing) ? null : ((e.bearing % 360) + 360) % 360,
    level: e.level ? e.level : null,
    ll: e.pos,
    id: e.id,
  };
  if (e.sloid) out.registry = e.sloid;
  if (e.source) out.source = e.source;
  if (e.sectors) out.sectors = e.sectors;
  if (e.precision === QuayPrecision.EDGE_AT_STATION) out.placed = false;
  return out;
}

/** A tile's stations as the app reads them (those without an id left out: nothing could ask for them). Its edges are
 *  its boarding points that are more than the station itself: one the timetable knows only as the stop (precision
 *  STATION) is none, so a station of which nothing else is known has no edge, and is its own point. */
export function platformTileStations(bytes: Uint8Array): SourceStation[] {
  const out: SourceStation[] = [];
  for (const s of readPlatformTile(bytes)) {
    if (!s.id.startsWith('st:')) continue;
    out.push({
      id: s.id as StationId,
      name: s.name,
      mode: modeOf(s.modes),
      ll: s.pos,
      edges: s.edges.filter((e) => e.precision !== QuayPrecision.STATION).map(sourceEdge),
    });
  }
  return out;
}

// ---- What the timetable's boarding points ask of who draws them (docs/stop-positions.md, "Platforms from the engine's tiles") ----
/** A station's edges as the dots of the map: one for each that has a place of its own, and one for a track the
 *  timetable has in the parts trains stop at (the same name with sectors "A-C", "D-F": each at the middle of its
 *  sectors). Such a track is one dot: the part without sectors (the track as a whole), else the first. `ids`: the
 *  engine's ids of every boarding point the dot stands for, by which a departure finds its dot. Edges of one name that
 *  are no parts of each other (a bay "A" on either side of a street) stay a dot each, as in the Swiss file. In the
 *  order of the station's edges. */
export function dotEdges(edges: readonly SourceEdge[]): { edge: SourceEdge; ids: string[] }[] {
  const split = new Set<string>();
  for (const e of edges) if (e.ref && e.sectors && e.placed !== false) split.add(e.ref);
  const out: { edge: SourceEdge; ids: string[] }[] = [];
  const at = new Map<string, number>();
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

/** The edge of a station that a name means ("7", "41/42"): of a station of the tiles the one named exactly so, the
 *  timetable's own name (Zürich HB's "41/42" has the key of a "41"), before those of the same key; of several the
 *  track as a whole before its sector parts. Of a station of the Swiss file the first of that key, as ever. Null:
 *  none that has a place of its own. */
export function edgeNamed(st: { edges: readonly SourceEdge[] }, name: string): SourceEdge | null {
  const placed = st.edges.filter((e) => e.placed !== false);
  const raw = name.trim().toUpperCase();
  const exact = raw ? placed.filter((e) => e.id && e.ref.trim().toUpperCase() === raw) : [];
  const key = platformKey(name);
  const pool = exact.length ? exact : placed.filter((e) => e.key === key);
  return pool.find((e) => !e.sectors) ?? pool[0] ?? null;
}

// ---- Swiss file source (platforms.bin, DOM-free so tests can exercise it directly) ----
export const DOT_CELL = 2000;
export interface PackPlaces { stopOf: Uint32Array; cells: Map<number, number[]> }
const cellOf = (x: number, y: number) => Math.floor(x / DOT_CELL) * 100000 + Math.floor(y / DOT_CELL);
const placesOf = new WeakMap<PlatformPack, PackPlaces>();

/** Per edge its stop (by their places in the data), and the edges by square: made the first time they are needed (not
 *  when the data comes, which is when the page is busiest). */
export function packPlaces(pack: PlatformPack): PackPlaces {
  let p = placesOf.get(pack);
  if (p) return p;
  const stopOf = new Uint32Array(pack.x.length);
  const cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++) {
    const cell = cellOf(pack.x[e], pack.y[e]);
    const list = cells.get(cell);
    if (list) list.push(e);
    else cells.set(cell, [e]);
  }
  placesOf.set(pack, p = { stopOf, cells });
  return p;
}

export function edgesIn(pack: PlatformPack, area: readonly number[]): number[] {
  const { cells } = packPlaces(pack);
  const inside: number[] = [];
  for (let gx = Math.floor(area[0] / DOT_CELL); gx <= Math.floor(area[2] / DOT_CELL); gx++) {
    for (let gy = Math.floor(area[1] / DOT_CELL); gy <= Math.floor(area[3] / DOT_CELL); gy++) {
      for (const e of cells.get(gx * 100000 + gy) || []) {
        if (pack.x[e] >= area[0] && pack.x[e] <= area[2] && pack.y[e] >= area[1] && pack.y[e] <= area[3]) inside.push(e);
      }
    }
  }
  return inside.sort((p, q) => p - q);
}

export function anyEdgeIn(pack: PlatformPack, area: readonly number[]): boolean {
  const { cells } = packPlaces(pack);
  for (let gx = Math.floor(area[0] / DOT_CELL); gx <= Math.floor(area[2] / DOT_CELL); gx++) {
    for (let gy = Math.floor(area[1] / DOT_CELL); gy <= Math.floor(area[3] / DOT_CELL); gy++) {
      for (const e of cells.get(gx * 100000 + gy) || []) {
        if (pack.x[e] >= area[0] && pack.x[e] <= area[2] && pack.y[e] >= area[1] && pack.y[e] <= area[3]) return true;
      }
    }
  }
  return false;
}

export interface FileSourceHost {
  index: PlatformIndex;
  pack(): PlatformPack | null;
  start(): void;
  ready: Promise<void>;
}

const fileStations = new WeakMap<PlatformStop, SourceStation>();
function fileStationOf(uic: string, stop: PlatformStop): SourceStation {
  let st = fileStations.get(stop);
  if (!st) {
    const n = stop.edges.length;
    const ll = stop.edges.reduce<[number, number]>((s, e) => [s[0] + e.ll[0] / n, s[1] + e.ll[1] / n], [0, 0]);
    fileStations.set(stop, st = { id: stationOfUic(uic) as StationId, name: stop.name, mode: stop.mode, ll, edges: stop.edges });
  }
  return st;
}

export function filePlatformSource(host: FileSourceHost): PlatformSource {
  const listeners = new Set<() => void>();
  void host.ready.then(() => { for (const fn of [...listeners]) fn(); });
  const now = (id: StationId): SourceStation | null | undefined => {
    if (!host.pack()) return undefined;
    const uic = uicOf(id);
    const stop = uic ? host.index.get(uic) : undefined;
    return stop ? fileStationOf(uic!, stop) : null;
  };
  const inArea = ([w, s, e, n]: Box): SourceStation[] => {
    const pack = host.pack();
    if (!pack) return [];
    const { stopOf } = packPlaces(pack);
    const seen = new Set<number>();
    const out: SourceStation[] = [];
    for (const edge of edgesIn(pack, [w * 1e5, s * 1e5, e * 1e5, n * 1e5])) {
      const stop = stopOf[edge];
      if (seen.has(stop)) continue;
      seen.add(stop);
      const uic = String(pack.uic[stop]);
      out.push(fileStationOf(uic, host.index.get(uic)!));
    }
    return out;
  };
  return {
    kind: 'file',
    // (a Swiss number: the file's, and once the file is here, only those it has)
    covers: (id) => { const uic = uicOf(id); return uic !== null && (!host.pack() || !!host.index.get(uic)); },
    async station(id) { host.start(); await host.ready; return now(id) ?? null; },
    stationNow: (id) => now(id),
    async area(box) { host.start(); await host.ready; return inArea(box); },
    areaNow: (box) => ({ stations: inArea(box), complete: !!host.pack() }),
    onLoaded(fn) { listeners.add(fn); return () => { listeners.delete(fn); }; },
  };
}

// ---- LRU tile cache ----
export interface TileSourceHost {
  engine(): string | null;
  set(): TileSetInfo | null;
  /** Asks the engine's meta again and answers the set it lists now (a path gave 404: the engine has another build). */
  refresh(): Promise<TileSetInfo | null>;
  fetch?: (url: string, init: { signal: AbortSignal }) => Promise<{ status: number; ok: boolean; arrayBuffer(): Promise<ArrayBuffer> }>;
  /** Which of a tile's stations are kept as it is read (default: all). The app leaves out those its Swiss file has:
   *  they are never read from a tile, and a Swiss view's tiles would hold hundreds of them for nothing. */
  take?: (st: SourceStation) => boolean;
  /** How many tiles are kept (default 48: at zoom 12 a phone's view of a town is 1 to 4 of them). */
  keep?: number;
  /** How many tiles one area may ask for (default 16); a larger area (the map zoomed out) is not asked for at all. */
  most?: number;
}
interface Tile { key: string; stations: SourceStation[]; used: number }
interface Pending { promise: Promise<Tile>; stop: AbortController; /** asked for by station(): not cancelled when the map moves on */ held: number }

export function tilePlatformSource(host: TileSourceHost): PlatformSource & { loaded(): SourceStation[]; clear(): void } {
  const keep = host.keep ?? 48;
  const most = host.most ?? 16;
  const doFetch = host.fetch ?? ((url, init) => fetch(url, init));
  const tiles = new Map<string, Tile>();
  const pending = new Map<string, Pending>();
  const failedAt = new Map<string, number>();
  const byId = new Map<string, { st: SourceStation; tile: Tile }>();
  const listeners = new Set<() => void>();
  /** The tiles of the area last asked for: never dropped, and the only ones whose requests go on. */
  let wanted = new Set<string>();
  let tick = 0;
  let told = false;
  let refreshing: Promise<TileSetInfo | null> | null = null;

  const keyOf = (s: TileSetInfo, t: TileKey) => `${s.path}/${t.z}/${t.x}/${t.y}`;
  const usable = () => {
    const s = host.set();
    return s && s.format === PLATFORM_TILE_FORMAT && host.engine() ? s : null;
  };
  const tell = () => {
    if (told) return;
    told = true;
    queueMicrotask(() => {
      told = false;
      for (const fn of [...listeners]) fn();
    });
  };
  const drop = (k: string) => {
    const t = tiles.get(k);
    if (!t) return;
    tiles.delete(k);
    for (const st of t.stations) {
      if (byId.get(st.id)?.st === st) byId.delete(st.id);
    }
  };

  function put(tile: Tile) {
    tiles.set(tile.key, tile);
    for (const st of tile.stations) byId.set(st.id, { st, tile });
    // too many: the least recently used go, never those of the area on show
    if (tiles.size > keep) {
      const old = [...tiles.values()].filter((t) => !wanted.has(t.key)).sort((a, b) => a.used - b.used);
      for (const t of old.slice(0, tiles.size - keep)) drop(t.key);
    }
  }

  function load(set: TileSetInfo, t: TileKey, hold: boolean, again = true): Promise<Tile> {
    const key = keyOf(set, t);
    const have = tiles.get(key);
    if (have) {
      have.used = ++tick;
      return Promise.resolve(have);
    }
    const going = pending.get(key);
    if (going) {
      if (hold) going.held++;
      return going.promise;
    }
    if (Date.now() - (failedAt.get(key) ?? -Infinity) < RETRY_MS) {
      return Promise.reject(new Error('platform tile: failed a moment ago'));
    }
    const stop = new AbortController();
    const entry: Pending = { stop, held: hold ? 1 : 0, promise: null as unknown as Promise<Tile> };
    entry.promise = (async (): Promise<Tile> => {
      try {
        const res = await doFetch(tileUrl(host.engine()!, set, t), { signal: stop.signal });
        if (res.status === 204) return { key, stations: [], used: ++tick };
        if (res.status === 404 || res.status === 410) {
          // the path is gone: the engine's meta says where the tiles are now (asked once for all the tiles that find it so)
          const now = again ? await (refreshing ||= host.refresh().finally(() => { refreshing = null; })) : null;
          if (now && now.format === PLATFORM_TILE_FORMAT && now.path !== set.path) {
            pending.delete(key);
            for (const k of [...tiles.keys()]) if (k.startsWith(set.path + '/')) drop(k);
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
      } finally {
        if (pending.get(key) === entry) pending.delete(key);
      }
    })();
    pending.set(key, entry);
    entry.promise.then((tile) => {
      if (tile.key === key) {
        put(tile);
        tell();
      }
    }, () => {});
    return entry.promise;
  }

  function find(id: StationId) {
    const at = byId.get(id) ?? byId.get(stationId(id) ?? id);
    if (at) at.tile.used = ++tick;
    return at?.st;
  }

  function inTile(tile: Tile, id: StationId): SourceStation | null {
    return tile.stations.find((s) => s.id === id) ?? tile.stations.find((s) => stationId(s.id) === stationId(id)) ?? null;
  }

  function touching(list: Tile[], box: Box): SourceStation[] {
    const out: SourceStation[] = [];
    for (const tile of list) {
      for (const st of tile.stations) {
        if (st.edges.length ? st.edges.some((e) => inBox(e.ll, box)) : inBox(st.ll, box)) out.push(st);
      }
    }
    return out;
  }

  return {
    kind: 'tiles',
    covers: (_id, ll) => {
      const s = usable();
      return !!s && !!ll && (!s.bounds || inBox(ll, s.bounds));
    },
    async station(id, ll, signal) {
      const known = find(id);
      if (known) return known;
      const set = usable();
      if (!set || !ll) return null;
      const t = tileOf(ll, set.zoom);
      const key = keyOf(set, t);
      const promise = load(set, t, true);
      // (the caller gives up: the request goes on only while someone else waits for it)
      const release = () => {
        const g = pending.get(key);
        if (g && --g.held <= 0 && !wanted.has(key)) g.stop.abort();
      };
      signal?.addEventListener('abort', release, { once: true });
      try {
        return inTile(await promise, id);
      } finally {
        signal?.removeEventListener('abort', release);
      }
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
      for (const [k, p] of pending) {
        if (!wanted.has(k) && p.held <= 0) p.stop.abort();
      }
      const got = await Promise.all(want.map((t) => load(set, t, false).catch(() => null)));
      return signal?.aborted ? [] : touching(got.filter((t): t is Tile => !!t), box);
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
    onLoaded: (fn) => {
      listeners.add(fn);
      return () => { listeners.delete(fn); };
    },
    loaded: () => [...tiles.values()].flatMap((t) => t.stations),
    clear() {
      for (const p of pending.values()) p.stop.abort();
      pending.clear();
      tiles.clear();
      byId.clear();
      failedAt.clear();
      wanted = new Set();
    },
  };
}
