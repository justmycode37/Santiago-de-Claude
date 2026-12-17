// Binary columnar encoder/decoder ("PLF1") for platforms.bin.
const MAGIC = 'PLF1';
const MODES: PlatformModeCode[] = ['t', 'm', 'b', 's', 'c'];
const COLUMNS = ['names', 'ids', 'modes', 'counts', 'xy', 'refs', 'bearings'] as const;

interface PackHead {
  date: string;
  refs: string[];
  levels: [edge: number, level: number][];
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
  level: Map<number, number>;
  sectors?: PlatformData['sectors'];
  tramMarks?: PlatformData['tramMarks'];
}

const zigzag = (v: number) => (v < 0 ? -2 * v - 1 : 2 * v);
const unzigzag = (v: number) => (v % 2 ? -(v + 1) / 2 : v / 2);

function varints(values: number[]): Uint8Array {
  const out: number[] = [];
  for (let v of values) {
    if (!(Number.isInteger(v) && v >= 0 && v <= Number.MAX_SAFE_INTEGER)) throw new Error(`platforms: ${v} cannot be packed`);
    while (v > 127) { out.push((v % 128) | 128); v = Math.floor(v / 128); }
    out.push(v);
  }
  return Uint8Array.from(out);
}

class Varints {
  private at = 0;
  private bytes: Uint8Array;
  constructor(bytes: Uint8Array) { this.bytes = bytes; }
  finished(): boolean { return this.at === this.bytes.length; }
  next(): number {
    let v = 0;
    let scale = 1;
    let b: number;
    do { b = this.bytes[this.at++]; v += (b & 127) * scale; scale *= 128; } while (b & 128);
    return v;
  }
}

export function packPlatforms(data: PlatformData): Uint8Array {
  const stops = Object.entries(data.stops).sort((a, b) => Number(a[0]) - Number(b[0]));
  const refs = [...new Set(stops.flatMap(([, [, , edges]]) => edges.map((e) => e[2] || '')))].sort();
  if (refs.length > 256) throw new Error(`platforms: ${refs.length} edge names, the format has room for 256`);
  const refIndex = new Map(refs.map((r, i) => [r, i]));
  const names: string[] = [];
  const ids: number[] = [];
  const modes: number[] = [];
  const counts: number[] = [];
  const xy: number[] = [];
  const refCol: number[] = [];
  const bearings: number[] = [];
  const levels: [number, number][] = [];
  let lastId = 0;
  let lastX = 0;
  let lastY = 0;
  let edge = 0;
  for (const [id, [name, mode, edges]] of stops) {
    if (!/^\d+$/.test(id) || name.includes('\n') || !edges.length || !MODES.includes(mode)) throw new Error(`platforms: stop ${id} cannot be packed`);
    names.push(name);
    ids.push(Number(id) - lastId);
    lastId = Number(id);
    modes.push(MODES.indexOf(mode));
    counts.push(edges.length);
    edges.forEach(([x, y, ref, bearing, level], i) => {
      if (i === 0) { xy.push(zigzag(x - lastX), zigzag(y - lastY)); lastX = x; lastY = y; }
      else { const [px, py] = edges[i - 1]; xy.push(zigzag(x - px), zigzag(y - py)); }
      refCol.push(refIndex.get(ref || '')!);
      if (bearing != null && !(Number.isInteger(bearing) && bearing >= 0 && bearing < 32767)) throw new Error(`platforms: bearing ${bearing} of ${id}`);
      bearings.push(bearing == null ? 0 : bearing + 1);
      if (level != null) levels.push([edge, level]);
      edge++;
    });
  }
  const enc = new TextEncoder();
  const columns = [enc.encode(names.join('\n')), varints(ids), Uint8Array.from(modes), varints(counts), varints(xy), Uint8Array.from(refCol), varints(bearings)];
  const head: PackHead = { date: data.date, refs, levels, sizes: columns.map((c) => c.length), sectors: data.sectors, tramMarks: data.tramMarks };
  const headBytes = enc.encode(JSON.stringify(head));
  const out = new Uint8Array(8 + headBytes.length + columns.reduce((s, c) => s + c.length, 0));
  out.set(enc.encode(MAGIC));
  new DataView(out.buffer).setUint32(4, headBytes.length, true);
  out.set(headBytes, 8);
  let at = 8 + headBytes.length;
  for (const c of columns) { out.set(c, at); at += c.length; }
  return out;
}

export function unpackPlatforms(bytes: Uint8Array): PlatformPack | null {
  try {
    const text = new TextDecoder();
    if (bytes.length < 8 || text.decode(bytes.subarray(0, 4)) !== MAGIC) return null;
    const headLength = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(4, true);
    const head = JSON.parse(text.decode(bytes.subarray(8, 8 + headLength))) as PackHead;
    const col: Partial<Record<(typeof COLUMNS)[number], Uint8Array>> = {};
    let at = 8 + headLength;
    COLUMNS.forEach((name, i) => { col[name] = bytes.subarray(at, at + head.sizes[i]); at += head.sizes[i]; });
    const names = text.decode(col.names);
    const starts = [0];
    for (let i = names.indexOf('\n'); i >= 0; i = names.indexOf('\n', i + 1)) starts.push(i + 1);
    starts.push(names.length + 1);
    const nameAt = Uint32Array.from(starts);
    const n = starts.length - 1;
    const uic = new Float64Array(n);
    const first = new Uint32Array(n + 1);
    const idCol = new Varints(col.ids!);
    const countCol = new Varints(col.counts!);
    const modeCol = col.modes!;
    let id = 0;
    for (let s = 0; s < n; s++) {
      id += idCol.next();
      uic[s] = id;
      first[s + 1] = first[s] + countCol.next();
    }
    const edges = first[n];
    const x = new Int32Array(edges);
    const y = new Int32Array(edges);
    const bearing = new Int16Array(edges);
    const refCol = col.refs!;
    const xyCol = new Varints(col.xy!);
    const bearingCol = new Varints(col.bearings!);
    let lastX = 0;
    let lastY = 0;
    for (let s = 0; s < n; s++) {
      for (let e = first[s]; e < first[s + 1]; e++) {
        const fromX = e === first[s] ? lastX : x[e - 1];
        const fromY = e === first[s] ? lastY : y[e - 1];
        x[e] = fromX + unzigzag(xyCol.next());
        y[e] = fromY + unzigzag(xyCol.next());
        bearing[e] = bearingCol.next() - 1;
      }
      lastX = x[first[s]];
      lastY = y[first[s]];
    }
    if (at !== bytes.length || modeCol.length !== n || refCol.length !== edges || ![idCol, countCol, xyCol, bearingCol].every((c) => c.finished())
      || modeCol.some((m) => m >= MODES.length) || refCol.some((r) => r >= head.refs.length)) return null;
    return {
      date: head.date, uic, names, nameAt, modes: modeCol.slice(), first, x, y,
      ref: refCol.slice(), refNames: head.refs, bearing, level: new Map(head.levels),
      sectors: head.sectors, tramMarks: head.tramMarks,
    };
  } catch {
    return null;
  }
}

export const stopMode = (pack: PlatformPack, s: number): PlatformModeCode => MODES[pack.modes[s]];
export const stopName = (pack: PlatformPack, s: number): string => pack.names.slice(pack.nameAt[s], pack.nameAt[s + 1] - 1);
