// ---------- PLATFORMS: every stop and its edges, from the platform data ----------
// src/app/platforms.ts loads platforms.bin (src/platform-pack.ts) and hands it to PLATFORMS, which the page reads like a
// Map. Here, without the page around it, so the tests can check it against platforms.js.
import { platformKey } from './util.ts';
import { stopMode, stopName, type PlatformPack } from './platform-pack.ts';
import type { VehicleKind } from './vehicle-kind.ts';

/** One platform or stop edge of a stop. */
export interface PlatformEdge {
  /** Its name as signed: "7", "H"; '' when it has none. */
  ref: string;
  /** The comparable form of the name (platformKey()): "7A-D" → "7", "Kante H" → "H"; '' when it has none. */
  key: string;
  /** The compass direction the vehicles that stop there travel in; null when the data does not say. */
  bearing: number | null;
  /** The floor when it is not at street level, else null. */
  level: number | null;
  ll: LngLat;
  /** The engine's id of the boarding point (a station of its tiles; the Swiss file has none). */
  id?: string;
  /** Every boarding point the edge stands for (a track and its sector parts: src/platform-tiles.ts dotEdges()). */
  ids?: string[];
}
/** A stop with its edges, as the page draws and opens it: one of PLATFORMS (by UIC number, "8507000"; at least one
 *  edge), a station of the engine's tiles, or one the engine's answer describes (KANTE_BOARD.station(): no edge, its
 *  own place). ll: its own place, which a stop without an edge is shown at. */
export interface PlatformStop { name: string; mode: VehicleKind; edges: PlatformEdge[]; ll?: LngLat }
/** How a stop is served, as platforms.js has it in a letter (PlatformModeCode). */
const PLATFORM_MODES: Record<PlatformModeCode, VehicleKind> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
const refKeys = new Map<string, string>(); // the edges have few names (~100)
const keyOf = (ref: string) => { let k = refKeys.get(ref); if (k == null) refKeys.set(ref, k = platformKey(ref)); return k; };
/** A stop of PLATFORMS, with its edges: a plain object, made the first time the stop is asked for. */
function stopOf(pack: PlatformPack, s: number): PlatformStop {
  const edges: PlatformEdge[] = [];
  for (let e = pack.first[s]; e < pack.first[s + 1]; e++) {
    const ref = pack.refNames[pack.ref[e]];
    edges.push({ ref, key: keyOf(ref), bearing: pack.bearing[e] < 0 ? null : pack.bearing[e], level: pack.level.get(e) ?? null, ll: [pack.x[e] / 1e5, pack.y[e] / 1e5] });
  }
  return { name: stopName(pack, s), mode: PLATFORM_MODES[stopMode(pack, s)] || 'bus', edges };
}
/**
 * Every stop by UIC number ("8507000"), read as a Map is (get, has, size, for…of in the order of the numbers), straight
 * from the platform data's columns: a stop is found by its number (they are in order) and made the first time it is
 * asked for. Putting all 27,000 into a Map when the data came was the longest task of the page's thread then.
 */
export class PlatformIndex {
  #pack: PlatformPack | null = null;
  #stops: (PlatformStop | undefined)[] = [];
  #all: Map<string, PlatformStop> | null = null; // every stop, once one pass has made them all (Scan makes one every 3 s)
  load(pack: PlatformPack) { this.#pack = pack; this.#stops = new Array(pack.uic.length); this.#all = null; }
  get size(): number { return this.#pack ? this.#pack.uic.length : 0; }
  /** The stop's place in the data; -1 when there is none. */
  #find(id: string): number {
    const uic = this.#pack?.uic, n = Number(id);
    if (!uic || !(n >= 0) || String(n) !== id) return -1; // only the number as written: not "08507000", "8507000.0"
    let lo = 0, hi = uic.length - 1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (uic[mid] < n) lo = mid + 1; else if (uic[mid] > n) hi = mid - 1; else return mid;
    }
    return -1;
  }
  #stop(s: number): PlatformStop { return this.#stops[s] ||= stopOf(this.#pack!, s); }
  get(id: string): PlatformStop | undefined { const s = this.#find(id); return s < 0 ? undefined : this.#stop(s); }
  has(id: string): boolean { return this.#find(id) >= 0; }
  [Symbol.iterator](): IterableIterator<[string, PlatformStop]> {
    if (this.#all) return this.#all.entries();
    const n = this.size, pack = this.#pack;
    let s = 0;
    // the first pass makes every stop, and then a Map of them that the passes after go through
    return {
      next: (): IteratorResult<[string, PlatformStop]> => {
        if (s < n) return { value: [String(pack!.uic[s]), this.#stop(s++)], done: false };
        if (n && !this.#all && pack === this.#pack) this.#all = new Map(this.#stops.map((st, i) => [String(pack!.uic[i]), st!]));
        return { value: undefined, done: true };
      },
      [Symbol.iterator]() { return this; },
    };
  }
}
