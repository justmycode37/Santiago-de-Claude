// ---------- The platforms from the Swiss file ----------
// One of the two sources of platforms (src/platform-source.ts): platforms.bin (src/platform-pack.ts), every Swiss
// stop's platforms and edges by UIC number, loaded whole, as the app has always had it. The page loads the file
// (src/app/platforms.ts: after the first view, in a worker) and hands it in; this module answers from it by station
// and by area, and keeps the index of its edges by place that the map's dots are drawn from.
import type { PlatformIndex, PlatformStop } from './platform-index.ts';
import type { PlatformPack } from './platform-pack.ts';
import type { Box, PlatformSource, SourceStation } from './platform-source.ts';
import { stationOfUic, uicOf, type StationId } from './station-id.ts';

/** The edges by square of DOT_CELL (degrees × 100 000) they are in: their places among all edges (pack.x, pack.y). */
export const DOT_CELL = 2000;
export interface PackPlaces { stopOf: Uint32Array; cells: Map<number, number[]> }
const cellOf = (x: number, y: number) => Math.floor(x / DOT_CELL) * 100000 + Math.floor(y / DOT_CELL);
const placesOf = new WeakMap<PlatformPack, PackPlaces>();
/** Per edge its stop (by their places in the data), and the edges by square: made the first time they are needed (not
 *  when the data comes, which is when the page is busiest). */
export function packPlaces(pack: PlatformPack): PackPlaces {
  let p = placesOf.get(pack);
  if (p) return p;
  const stopOf = new Uint32Array(pack.x.length), cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++) {
    const cell = cellOf(pack.x[e], pack.y[e]);
    const list = cells.get(cell);
    if (list) list.push(e); else cells.set(cell, [e]);
  }
  placesOf.set(pack, p = { stopOf, cells });
  return p;
}
/** The edges inside an area (west, south, east, north in degrees × 100 000), in the order of the data. */
export function edgesIn(pack: PlatformPack, area: readonly number[]): number[] {
  const { cells } = packPlaces(pack), inside: number[] = [];
  for (let gx = Math.floor(area[0] / DOT_CELL); gx <= Math.floor(area[2] / DOT_CELL); gx++) {
    for (let gy = Math.floor(area[1] / DOT_CELL); gy <= Math.floor(area[3] / DOT_CELL); gy++) {
      for (const e of cells.get(gx * 100000 + gy) || []) {
        if (pack.x[e] >= area[0] && pack.x[e] <= area[2] && pack.y[e] >= area[1] && pack.y[e] <= area[3]) inside.push(e);
      }
    }
  }
  return inside.sort((p, q) => p - q);
}

/** Whether the file has an edge inside an area (as edgesIn()). */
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
  /** The stops by UIC number (PLATFORMS). */
  index: PlatformIndex;
  /** The file's columns, once it has come; null before, and when it could not be loaded. */
  pack(): PlatformPack | null;
  /** Starts loading the file if that has not started. */
  start(): void;
  /** Settles when the file has come, or will not. */
  ready: Promise<void>;
}

/** A stop of the file as a station of a source: its edges are the file's own objects. */
const stations = new WeakMap<PlatformStop, SourceStation>();
function stationOf(uic: string, stop: PlatformStop): SourceStation {
  let st = stations.get(stop);
  if (!st) {
    const n = stop.edges.length;
    const ll = stop.edges.reduce<[number, number]>((s, e) => [s[0] + e.ll[0] / n, s[1] + e.ll[1] / n], [0, 0]);
    stations.set(stop, st = { id: stationOfUic(uic) as StationId, name: stop.name, mode: stop.mode, ll, edges: stop.edges });
  }
  return st;
}

export function filePlatformSource(host: FileSourceHost): PlatformSource {
  const listeners = new Set<() => void>();
  void host.ready.then(() => { for (const fn of [...listeners]) fn(); });
  const now = (id: StationId): SourceStation | null | undefined => {
    if (!host.pack()) return undefined;
    const uic = uicOf(id), stop = uic ? host.index.get(uic) : undefined;
    return stop ? stationOf(uic!, stop) : null;
  };
  const inArea = ([w, s, e, n]: Box): SourceStation[] => {
    const pack = host.pack();
    if (!pack) return [];
    const { stopOf } = packPlaces(pack), seen = new Set<number>(), out: SourceStation[] = [];
    for (const edge of edgesIn(pack, [w * 1e5, s * 1e5, e * 1e5, n * 1e5])) {
      const stop = stopOf[edge];
      if (seen.has(stop)) continue;
      seen.add(stop);
      const uic = String(pack.uic[stop]);
      out.push(stationOf(uic, host.index.get(uic)!));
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
