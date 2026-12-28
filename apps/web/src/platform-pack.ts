// Binary columnar encoder/decoder ("PLF2") and lazy UIC-indexed lookup for platforms.bin (Node-safe).
import { platformKey } from './util.ts';
const MAGIC = 'PLF2',
  MODES: PlatformModeCode[] = ['t', 'm', 'b', 's', 'c'];
const COLUMNS = ['names', 'ids', 'modes', 'counts', 'xy', 'refs', 'bearings', 'recorded'] as const;
interface PackHead {
  date: string;
  refs: string[];
  levels: [number, number][];
  sizes: number[];
  sectors?: PlatformData['sectors'];
  tramMarks?: PlatformData['tramMarks'];
}
export interface PlatformPack {
  date: string;
  uic: Float64Array;
  modes: Uint8Array;
  names: string;
  nameAt: Uint32Array;
  first: Uint32Array;
  x: Int32Array;
  y: Int32Array;
  ref: Uint8Array;
  refNames: string[];
  bearing: Int16Array;
  recorded: Uint8Array;
  level: Map<number, number>;
  sectors?: PlatformData['sectors'];
  tramMarks?: PlatformData['tramMarks'];
}
export type PlatformMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
export interface PlatformEdge {
  ref: string;
  key: string;
  bearing: number | null;
  recordedBearing?: boolean;
  level: number | null;
  ll: LngLat;
}
export interface PlatformStop {
  name: string;
  mode: PlatformMode;
  edges: PlatformEdge[];
}
const zigzag = (v: number) => (v < 0 ? -2 * v - 1 : 2 * v),
  unzigzag = (v: number) => (v % 2 ? -(v + 1) / 2 : v / 2);
function varints(values: number[]): Uint8Array {
  const out: number[] = [];
  for (let v of values) {
    if (!(Number.isInteger(v) && v >= 0 && v <= Number.MAX_SAFE_INTEGER))
      throw new Error(`platforms: ${v} cannot be packed`);
    for (; v > 127; v = Math.floor(v / 128)) out.push((v % 128) | 128);
    out.push(v);
  }
  return Uint8Array.from(out);
}
function readVarints(bytes: Uint8Array) {
  let at = 0;
  return {
    finished: () => at === bytes.length,
    next() {
      let v = 0,
        scale = 1,
        b: number;
      do [v, scale] = [v + ((b = bytes[at++]) & 127) * scale, scale * 128];
      while (b & 128);
      return v;
    },
  };
}
export function packPlatforms(data: PlatformData): Uint8Array {
  const stops = Object.entries(data.stops).sort((a, b) => Number(a[0]) - Number(b[0]));
  const refs = [...new Set(stops.flatMap(([, [, , edges]]) => edges.map((e) => e[2] || '')))].sort();
  if (refs.length > 256) throw new Error(`platforms: ${refs.length} edge names, the format has room for 256`);
  const bad = stops.find(
    ([id, [name, mode, edges]]) => !/^\d+$/.test(id) || name.includes('\n') || !edges.length || !MODES.includes(mode),
  );
  if (bad) throw new Error(`platforms: stop ${bad[0]} cannot be packed`);
  const refIndex = new Map(refs.map((r, i) => [r, i])),
    xy: number[] = [],
    refCol: number[] = [],
    bearings: number[] = [],
    recorded: number[] = [],
    levels: [number, number][] = [];
  let lastX = 0,
    lastY = 0,
    edge = 0;
  for (const [id, [, , edges]] of stops)
    edges.forEach(([x, y, ref, bearing, level, src], i) => {
      const [px, py] = i === 0 ? [lastX, lastY] : edges[i - 1];
      if (bearing != null && !(Number.isInteger(bearing) && bearing >= 0 && bearing < 32767))
        throw new Error(`platforms: bearing ${bearing} of ${id}`);
      xy.push(zigzag(x - px), zigzag(y - py));
      if (i === 0) [lastX, lastY] = [x, y];
      refCol.push(refIndex.get(ref || '')!);
      bearings.push(bearing == null ? 0 : bearing + 1);
      recorded.push(bearing != null && !src ? 1 : 0);
      if (level != null) levels.push([edge, level]);
      edge++;
    });
  const enc = new TextEncoder(),
    columns = [
      enc.encode(stops.map(([, [n]]) => n).join('\n')),
      varints(stops.map(([id], i) => Number(id) - (i ? Number(stops[i - 1][0]) : 0))),
      Uint8Array.from(stops.map(([, [, m]]) => MODES.indexOf(m))),
      varints(stops.map(([, [, , e]]) => e.length)),
      varints(xy),
      Uint8Array.from(refCol),
      varints(bearings),
      Uint8Array.from(recorded),
    ];
  const headBytes = enc.encode(
    JSON.stringify({
      date: data.date,
      refs,
      levels,
      sizes: columns.map((c) => c.length),
      sectors: data.sectors,
      tramMarks: data.tramMarks,
    }),
  );
  const out = new Uint8Array(8 + headBytes.length + columns.reduce((s, c) => s + c.length, 0));
  out.set(enc.encode(MAGIC));
  new DataView(out.buffer).setUint32(4, headBytes.length, true);
  [headBytes, ...columns].reduce((at, c) => (out.set(c, at), at + c.length), 8);
  return out;
}
export function unpackPlatforms(bytes: Uint8Array): PlatformPack | null {
  try {
    const text = new TextDecoder();
    if (bytes.length < 8 || text.decode(bytes.subarray(0, 4)) !== MAGIC) return null;
    const headLength = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(4, true);
    const head = JSON.parse(text.decode(bytes.subarray(8, 8 + headLength))) as PackHead,
      col: Partial<Record<(typeof COLUMNS)[number], Uint8Array>> = {};
    let at = 8 + headLength;
    COLUMNS.forEach((name, i) => {
      col[name] = bytes.subarray(at, (at += head.sizes[i]));
    });
    const names = text.decode(col.names),
      starts = [0];
    for (let i = names.indexOf('\n'); i >= 0; i = names.indexOf('\n', i + 1)) starts.push(i + 1);
    starts.push(names.length + 1);
    const nameAt = Uint32Array.from(starts),
      n = starts.length - 1,
      uic = new Float64Array(n),
      first = new Uint32Array(n + 1);
    const idCol = readVarints(col.ids!),
      countCol = readVarints(col.counts!),
      modeCol = col.modes!;
    for (let s = 0, id = 0; s < n; s++) [uic[s], first[s + 1]] = [(id += idCol.next()), first[s] + countCol.next()];
    const edges = first[n],
      x = new Int32Array(edges),
      y = new Int32Array(edges),
      bearing = new Int16Array(edges);
    const refCol = col.refs!,
      xyCol = readVarints(col.xy!),
      bearingCol = readVarints(col.bearings!);
    for (let s = 0, lx = 0, ly = 0; s < n; s++, lx = x[first[s - 1]], ly = y[first[s - 1]])
      for (let e = first[s]; e < first[s + 1]; e++)
        [x[e], y[e], bearing[e]] = [
          (e === first[s] ? lx : x[e - 1]) + unzigzag(xyCol.next()),
          (e === first[s] ? ly : y[e - 1]) + unzigzag(xyCol.next()),
          bearingCol.next() - 1,
        ];
    if (
      at !== bytes.length ||
      modeCol.length !== n ||
      refCol.length !== edges ||
      col.recorded?.length !== edges ||
      ![idCol, countCol, xyCol, bearingCol].every((c) => c.finished()) ||
      modeCol.some((m) => m >= MODES.length) ||
      refCol.some((r) => r >= head.refs.length)
    )
      return null;
    return {
      date: head.date,
      uic,
      names,
      nameAt,
      modes: modeCol.slice(),
      first,
      x,
      y,
      ref: refCol.slice(),
      refNames: head.refs,
      bearing,
      recorded: col.recorded.slice(),
      level: new Map(head.levels),
      sectors: head.sectors,
      tramMarks: head.tramMarks,
    };
  } catch {
    return null;
  }
}
export const stopMode = (pack: PlatformPack, s: number): PlatformModeCode => MODES[pack.modes[s]];
export const stopName = (pack: PlatformPack, s: number): string =>
  pack.names.slice(pack.nameAt[s], pack.nameAt[s + 1] - 1);
const PLATFORM_MODES: Record<PlatformModeCode, PlatformMode> = {
  t: 'train',
  m: 'tram',
  b: 'bus',
  s: 'boat',
  c: 'cable',
};
const refKeys = new Map<string, string>(),
  keyOf = (ref: string) => refKeys.get(ref) ?? refKeys.set(ref, platformKey(ref)).get(ref)!;
const stopOf = (pack: PlatformPack, s: number): PlatformStop => ({
  name: stopName(pack, s),
  mode: PLATFORM_MODES[stopMode(pack, s)] || 'bus',
  edges: Array.from({ length: pack.first[s + 1] - pack.first[s] }, (_, k) =>
    ((e, ref) => ({
      ref,
      key: keyOf(ref),
      bearing: pack.bearing[e] < 0 ? null : pack.bearing[e],
      recordedBearing: pack.recorded[e] === 1,
      level: pack.level.get(e) ?? null,
      ll: [pack.x[e] / 1e5, pack.y[e] / 1e5],
    }))(pack.first[s] + k, pack.refNames[pack.ref[pack.first[s] + k]]),
  ),
});
export class PlatformIndex {
  #s = {
    pack: null as PlatformPack | null,
    stops: [] as (PlatformStop | undefined)[],
    all: null as Map<string, PlatformStop> | null,
  };
  load(pack: PlatformPack) {
    Object.assign(this.#s, { pack, stops: new Array(pack.uic.length), all: null });
  }
  get size(): number {
    return this.#s.pack ? this.#s.pack.uic.length : 0;
  }
  #find(id: string): number {
    const uic = this.#s.pack?.uic,
      n = Number(id);
    if (!uic || !(n >= 0) || String(n) !== id) return -1;
    for (let lo = 0, hi = uic.length - 1, mid: number; lo <= hi; )
      if (uic[(mid = (lo + hi) >> 1)] < n) lo = mid + 1;
      else if (uic[mid] > n) hi = mid - 1;
      else return mid;
    return -1;
  }
  #stop(s: number): PlatformStop {
    return (this.#s.stops[s] ||= stopOf(this.#s.pack!, s));
  }
  get(id: string): PlatformStop | undefined {
    return ((s) => (s < 0 ? undefined : this.#stop(s)))(this.#find(id));
  }
  has(id: string): boolean {
    return this.#find(id) >= 0;
  }
  *[Symbol.iterator](): IterableIterator<[string, PlatformStop]> {
    if (this.#s.all) return yield* this.#s.all.entries();
    const n = this.size,
      pack = this.#s.pack;
    for (let s = 0; s < n; s++) yield [String(pack!.uic[s]), this.#stop(s)];
    if (n && !this.#s.all && pack === this.#s.pack)
      this.#s.all = new Map(this.#s.stops.map((st, i) => [String(pack!.uic[i]), st!]));
  }
}
