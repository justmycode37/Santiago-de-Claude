// ---------- Where the platforms and stop edges come from ----------
// The app has had one file with every Swiss stop's platforms and edges (platforms.bin: src/platform-pack.ts,
// src/platform-index.ts), by UIC number, loaded whole. For more than Switzerland the engine serves the same data
// as static tiles written by its build from its own stops (docs/dach/plan.md, 10): what the map shows is what the
// planner uses, and nothing lists a country. A PlatformSource is how the app asks either, by station or by map
// area; this file is the interface and the tiles' addresses (docs/dach/contracts.md, "Tiles"). The two sources
// are written against it: the Swiss file (stream H) and the engine's tiles (streams T and H).
//
// Until an engine lists platform tiles (Meta.tiles, kind "platforms"), the Swiss file is the only source; with
// tiles, the file stays the source for the stations it has, and the tiles are the source for all others.
import type { StationId } from './station-id.ts';

export type Lng_Lat = readonly [lng: number, lat: number];
/** West, south, east, north, in degrees. */
export type Box = readonly [west: number, south: number, east: number, north: number];

/** How a station is served, as PlatformMode (src/platform-index.ts). */
export type PlatformStationMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';

/** One platform or stop edge. The first five are PlatformEdge's (src/platform-index.ts): what the Swiss file has. */
export interface SourceEdge {
  /** Its name as signed: "7", "H"; '' when it has none. */
  ref: string;
  /** The comparable form of the name (platformKey()). */
  key: string;
  /** The compass direction the vehicles that stop there travel in; null when not known. */
  bearing: number | null;
  /** The floor when it is not at street level, else null. */
  level: number | null;
  ll: Lng_Lat;
  /** The engine's id of the boarding point (Quay.id); absent in the Swiss file. */
  id?: string;
  /** Its id in its country's registry (Quay.sloid: a SLOID, a DHID, an IFOPT); absent where it has none. */
  registry?: string;
  /** Who says where it is: 'atlas', 'zhv', 'feed', 'osm', 'override' (the engine's PosSource); absent: not said. */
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
  mode: PlatformStationMode;
  /** The station's own place (what a tile files it under). */
  ll: Lng_Lat;
  edges: SourceEdge[];
}

/**
 * Platforms and stop edges, by station or by area. A source answers from what it has loaded (the `…Now` calls, for
 * drawing: never a request) and loads what it lacks (the promises). A station is always whole: every edge it has.
 */
export interface PlatformSource {
  /** 'file' (the Swiss platforms.bin) or 'tiles' (the engine's). */
  readonly kind: string;
  /** Whether this source is one to ask for the station: the Swiss file for stations with a Swiss UIC number (once
   *  it has loaded: for those of them it has), the tiles for any station inside their set's bounds. Decided without
   *  loading anything. */
  covers(id: StationId, ll: Lng_Lat | null): boolean;
  /** The station's platforms, loaded if need be; null when the source has none for it. `ll` is where the station
   *  is (the engine gives it with every station): the tiles are found by it, the file does not need it. */
  station(id: StationId, ll: Lng_Lat | null, signal?: AbortSignal): Promise<SourceStation | null>;
  /** What is loaded of it now: the station, null (loaded: it has none), or undefined (not loaded). */
  stationNow(id: StationId, ll: Lng_Lat | null): SourceStation | null | undefined;
  /** Every station with an edge inside the box, loaded if need be. */
  area(box: Box, signal?: AbortSignal): Promise<SourceStation[]>;
  /** Those of them that are loaded now, and whether that is all of them. */
  areaNow(box: Box): { stations: SourceStation[]; complete: boolean };
  /** fn() is called when more has loaded (the map draws again); returns its remover. */
  onLoaded(fn: () => void): () => void;
}

/** The first of the sources that covers the station, or null. The order is the caller's: the Swiss file before the
 *  engine's tiles, so that a Swiss station is drawn from the file as it has always been (the file has what the tiles
 *  lack: bearings guessed from the road, one point per track, the sector signs: docs/dach/tiles.md) and the tiles
 *  are for every station the file has not. */
export function sourceFor(sources: readonly PlatformSource[], id: StationId, ll: Lng_Lat | null): PlatformSource | null {
  return sources.find((s) => s.covers(id, ll)) ?? null;
}

// ---------- the tiles' addresses (docs/dach/contracts.md, "Tiles") ----------

/** A set of static tiles as the engine's meta lists it (Meta.tiles, kante/proto: TileSet). */
export interface TileSetInfo {
  /** "platforms". */
  kind: string;
  /** "/tiles/platforms/5f3a9c0e1b7d4a26": under the engine's address, named by the set's content; no slash at the end. */
  path: string;
  /** The one zoom its tiles are at. */
  zoom: number;
  /** The tiles' file extension: their format and its version ("pf1"). */
  format: string;
  /** Where it has tiles; null: not said. */
  bounds: Box | null;
}

/** The format of platform tiles this app reads. A set of another format is not used (the file stays the source). */
export const PLATFORM_TILE_FORMAT = 'pf1';
/** How far beyond a box stations are asked for, in metres: a station is filed under its own place, and its edges
 *  may lie this far from it (the longest platforms, the widest bus stations). */
export const STATION_REACH_M = 1000;

export interface TileKey { z: number; x: number; y: number }

/** The tile of the web map's grid (Web Mercator, as the base map's) that holds the place at zoom z. */
export function tileOf([lng, lat]: Lng_Lat, z: number): TileKey {
  const n = 2 ** z;
  const clampLat = Math.max(-85.05112878, Math.min(85.05112878, lat));
  const rad = (clampLat * Math.PI) / 180;
  const x = Math.floor(((lng + 180) / 360) * n);
  const y = Math.floor(((1 - Math.log(Math.tan(rad) + 1 / Math.cos(rad)) / Math.PI) / 2) * n);
  return { z, x: Math.max(0, Math.min(n - 1, x)), y: Math.max(0, Math.min(n - 1, y)) };
}

/** The box of a tile. */
export function tileBox({ z, x, y }: TileKey): Box {
  const n = 2 ** z;
  const lat = (row: number) => (Math.atan(Math.sinh(Math.PI * (1 - (2 * row) / n))) * 180) / Math.PI;
  return [(x / n) * 360 - 180, lat(y + 1), ((x + 1) / n) * 360 - 180, lat(y)];
}

/** The tiles that may hold a station with an edge inside the box: those the box touches once it is widened by
 *  `reachM` (STATION_REACH_M), west to east, then north to south. */
export function tilesOfBox([w, s, e, n]: Box, z: number, reachM = STATION_REACH_M): TileKey[] {
  const dLat = reachM / 111_320, dLng = reachM / (111_320 * Math.max(0.2, Math.cos((((s + n) / 2) * Math.PI) / 180)));
  const a = tileOf([w - dLng, n + dLat], z), b = tileOf([e + dLng, s - dLat], z);
  const out: TileKey[] = [];
  for (let y = a.y; y <= b.y; y++) for (let x = a.x; x <= b.x; x++) out.push({ z, x, y });
  return out;
}

/** The tile a station is in: the one that holds its own place. */
export const tileOfStation = (ll: Lng_Lat, set: TileSetInfo): TileKey => tileOf(ll, set.zoom);

/** A tile's address: `<engine><path>/<z>/<x>/<y>.<format>`. `engine` is the engine's address without a slash at
 *  the end (KANTE.base). The address never changes what it gives (the path names the content): kept for good. */
export const tileUrl = (engine: string, set: TileSetInfo, t: TileKey): string => `${engine}${set.path}/${t.z}/${t.x}/${t.y}.${set.format}`;

/** The set of platform tiles a meta lists that this app can read, or null: the file is the source. */
export function platformTiles(meta: { tiles?: readonly { kind?: string; path?: string; zoom?: number; format?: string; bounds?: { southWest?: { latE7?: number; lonE7?: number }; northEast?: { latE7?: number; lonE7?: number } } }[] } | null | undefined): TileSetInfo | null {
  for (const t of meta?.tiles ?? []) {
    if (t.kind !== 'platforms' || t.format !== PLATFORM_TILE_FORMAT || !t.path || !/^\/[\w./-]+[^/]$/.test(t.path) || !(Number.isInteger(t.zoom) && t.zoom! >= 0 && t.zoom! <= 22)) continue;
    const sw = t.bounds?.southWest, ne = t.bounds?.northEast;
    const b = [sw?.lonE7, sw?.latE7, ne?.lonE7, ne?.latE7].map((v) => (v ?? NaN) / 1e7);
    return { kind: 'platforms', path: t.path, zoom: t.zoom!, format: t.format, bounds: b.every(Number.isFinite) ? [b[0], b[1], b[2], b[3]] : null };
  }
  return null;
}
