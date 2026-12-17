import { platformKey } from './util.ts';
import { stopMode, stopName, type PlatformPack } from './platform-pack.ts';

export type PlatformMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
export interface PlatformEdge { ref: string; key: string; bearing: number | null; level: number | null; ll: LngLat }
export interface PlatformStop { name: string; mode: PlatformMode; edges: PlatformEdge[] }

const PLATFORM_MODES: Record<PlatformModeCode, PlatformMode> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
const refKeys = new Map<string, string>();
const keyOf = (ref: string) => { let k = refKeys.get(ref); if (k == null) refKeys.set(ref, k = platformKey(ref)); return k; };

function stopOf(pack: PlatformPack, s: number): PlatformStop {
  const edges: PlatformEdge[] = [];
  for (let e = pack.first[s]; e < pack.first[s + 1]; e++) {
    const ref = pack.refNames[pack.ref[e]];
    edges.push({ ref, key: keyOf(ref), bearing: pack.bearing[e] < 0 ? null : pack.bearing[e], level: pack.level.get(e) ?? null, ll: [pack.x[e] / 1e5, pack.y[e] / 1e5] });
  }
  return { name: stopName(pack, s), mode: PLATFORM_MODES[stopMode(pack, s)] || 'bus', edges };
}

export class PlatformIndex {
  #pack: PlatformPack | null = null;
  #stops: (PlatformStop | undefined)[] = [];
  #all: Map<string, PlatformStop> | null = null;
  load(pack: PlatformPack) { this.#pack = pack; this.#stops = new Array(pack.uic.length); this.#all = null; }
  get size(): number { return this.#pack ? this.#pack.uic.length : 0; }
  #find(id: string): number {
    const uic = this.#pack?.uic, n = Number(id);
    if (!uic || !(n >= 0) || String(n) !== id) return -1;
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
