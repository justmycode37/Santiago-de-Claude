// ---------- platforms.bin: the platforms and stop edges, packed ----------
// platforms.js (tools/build_platforms.py) is a 2.5 MB script, 840 kB zipped. The page loads the same data as
// platforms.bin, which the build makes from it (scripts/build.mts; published as platforms-<hash>.bin, by its content):
// about half the bytes, and nothing for the browser to parse as JavaScript. The file is zipped by the build (gzip;
// the page unzips it with DecompressionStream), since a server sends a file of unknown type as it is.
//
// Unzipped, it is:
//   "PLF2", the length of the head (4 bytes, little-endian), the head (JSON), then the columns the head lists,
//   one after the other: per stop in the order of their UIC numbers (the order platforms.js has them in) and per
//   edge in the order of the stops and then of their edges.
//   names     the stops' names, UTF-8, with a line break between two
//   ids       the UIC numbers: each one less the one before (varint)
//   modes     one byte per stop: its place in MODES
//   counts    how many edges each stop has (varint)
//   xy        longitude and latitude × 100 000: a stop's first edge less the first edge of the stop before, each
//             other edge less the edge before it (zigzag varints, longitude first)
//   refs      one byte per edge: its name's place in head.refs
//   bearings  0 when the data has none, else the bearing + 1 (varint)
//   recorded  1 for a bearing recorded at this ATLAS point, 0 for an estimate or a missing direction
// The head has the day the data was built, the edges' names (head.refs), the few edges with a floor
// (head.levels: [edge, level], edge as its place among all edges), and the tables platforms.js has besides the
// stops (sectors, tramMarks) as they are.
//
// The format's name is its first four bytes: a page that gets a file of another format (one of another deploy) does
// without it, like without the file.

const MAGIC = 'PLF2';
const MODES: PlatformModeCode[] = ['t', 'm', 'b', 's', 'c'];
const COLUMNS = ['names', 'ids', 'modes', 'counts', 'xy', 'refs', 'bearings', 'recorded'] as const;

interface PackHead {
  date: string;
  refs: string[];
  levels: [edge: number, level: number][];
  /** The byte length of each column, in the order of COLUMNS. */
  sizes: number[];
  sectors?: PlatformData['sectors'];
  tramMarks?: PlatformData['tramMarks'];
}

/** platforms.bin, unzipped and read: per stop and per edge, in columns. */
export interface PlatformPack {
  date: string;
  /** Per stop: its UIC number (8507000; ascending), and its mode as its place in MODES (stopMode()); its name:
   *  stopName(). */
  uic: Float64Array;
  modes: Uint8Array;
  /** The stops' names, a line break between two (as in the file), and where each starts in that text: one more entry
   *  than stops, the last is the text's length + 1. One string and a column move to the page from a worker at once;
   *  27,000 strings would take it longer than reading the file. */
  names: string;
  nameAt: Uint32Array;
  /** Where each stop's edges start among all edges; one more entry than stops, the last is the number of edges. */
  first: Uint32Array;
  /** Per edge: longitude and latitude × 100 000, its name (a place in refNames), the bearing (-1: none), and its floor
   *  (null: street level). */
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

/** platforms.js's data as platforms.bin, before it is zipped. The same data gives the same bytes. */
export function packPlatforms(data: PlatformData): Uint8Array {
  const stops = Object.entries(data.stops).sort((a, b) => Number(a[0]) - Number(b[0]));
  const refs = [...new Set(stops.flatMap(([, [, , edges]]) => edges.map((e) => e[2] || '')))].sort();
  if (refs.length > 256) throw new Error(`platforms: ${refs.length} edge names, the format has room for 256`);
  const refIndex = new Map(refs.map((r, i) => [r, i]));
  const names: string[] = [], ids: number[] = [], modes: number[] = [], counts: number[] = [];
  const xy: number[] = [], refCol: number[] = [], bearings: number[] = [], recorded: number[] = [], levels: [number, number][] = [];
  let lastId = 0, lastX = 0, lastY = 0, edge = 0;
  for (const [id, [name, mode, edges]] of stops) {
    if (!/^\d+$/.test(id) || name.includes('\n') || !edges.length || !MODES.includes(mode)) throw new Error(`platforms: stop ${id} cannot be packed`);
    names.push(name);
    ids.push(Number(id) - lastId);
    lastId = Number(id);
    modes.push(MODES.indexOf(mode));
    counts.push(edges.length);
    edges.forEach(([x, y, ref, bearing, level, src], i) => {
      if (i === 0) { xy.push(zigzag(x - lastX), zigzag(y - lastY)); lastX = x; lastY = y; }
      else { const [px, py] = edges[i - 1]; xy.push(zigzag(x - px), zigzag(y - py)); }
      refCol.push(refIndex.get(ref || '')!);
      if (bearing != null && !(Number.isInteger(bearing) && bearing >= 0 && bearing < 32767)) throw new Error(`platforms: bearing ${bearing} of ${id}`);
      bearings.push(bearing == null ? 0 : bearing + 1);
      recorded.push(bearing != null && !src ? 1 : 0);
      if (level != null) levels.push([edge, level]);
      edge++;
    });
  }
  const columns = [
    new TextEncoder().encode(names.join('\n')), varints(ids), Uint8Array.from(modes), varints(counts),
    varints(xy), Uint8Array.from(refCol), varints(bearings), Uint8Array.from(recorded),
  ];
  const head: PackHead = { date: data.date, refs, levels, sizes: columns.map((c) => c.length), sectors: data.sectors, tramMarks: data.tramMarks };
  const headBytes = new TextEncoder().encode(JSON.stringify(head));
  const out = new Uint8Array(8 + headBytes.length + columns.reduce((s, c) => s + c.length, 0));
  out.set(new TextEncoder().encode(MAGIC));
  new DataView(out.buffer).setUint32(4, headBytes.length, true);
  out.set(headBytes, 8);
  let at = 8 + headBytes.length;
  for (const c of columns) { out.set(c, at); at += c.length; }
  return out;
}

/** Reads platforms.bin (unzipped); null when it is not of this format, or not whole. */
export function unpackPlatforms(bytes: Uint8Array): PlatformPack | null {
  try {
    return unpack(bytes);
  } catch {
    return null; // a head that is not JSON
  }
}
function unpack(bytes: Uint8Array): PlatformPack | null {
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
  const nameAt = Uint32Array.from(starts), n = starts.length - 1;
  const uic = new Float64Array(n), first = new Uint32Array(n + 1);
  const idCol = new Varints(col.ids!), countCol = new Varints(col.counts!), modeCol = col.modes!;
  let id = 0;
  for (let s = 0; s < n; s++) {
    id += idCol.next();
    uic[s] = id;
    first[s + 1] = first[s] + countCol.next();
  }
  const edges = first[n];
  const x = new Int32Array(edges), y = new Int32Array(edges), bearing = new Int16Array(edges);
  const refCol = col.refs!, xyCol = new Varints(col.xy!), bearingCol = new Varints(col.bearings!);
  let lastX = 0, lastY = 0;
  for (let s = 0; s < n; s++) {
    for (let e = first[s]; e < first[s + 1]; e++) {
      const fromX = e === first[s] ? lastX : x[e - 1], fromY = e === first[s] ? lastY : y[e - 1];
      x[e] = fromX + unzigzag(xyCol.next());
      y[e] = fromY + unzigzag(xyCol.next());
      bearing[e] = bearingCol.next() - 1;
    }
    lastX = x[first[s]]; lastY = y[first[s]];
  }
  // every column read to its end, and the columns to the end of the file: else it is not what the head says
  if (at !== bytes.length || modeCol.length !== n || refCol.length !== edges || col.recorded?.length !== edges || ![idCol, countCol, xyCol, bearingCol].every((c) => c.finished())
    || modeCol.some((m) => m >= MODES.length) || refCol.some((r) => r >= head.refs.length)) return null;
  return { date: head.date, uic, names, nameAt, modes: modeCol.slice(), first, x, y, ref: refCol.slice(), refNames: head.refs, bearing, recorded: col.recorded.slice(), level: new Map(head.levels),
    sectors: head.sectors, tramMarks: head.tramMarks };
}

/** The mode of the stop at s (its place in the data). */
export const stopMode = (pack: PlatformPack, s: number): PlatformModeCode => MODES[pack.modes[s]];
/** The name of the stop at s. */
export const stopName = (pack: PlatformPack, s: number): string => pack.names.slice(pack.nameAt[s], pack.nameAt[s + 1] - 1);

const zigzag = (v: number) => (v < 0 ? -2 * v - 1 : 2 * v);
const unzigzag = (v: number) => (v % 2 ? -(v + 1) / 2 : v / 2);

/** Numbers of 0 and up, 7 bits a byte, the lowest first; the high bit says another byte follows. */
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
  /** Whether all of the bytes have been read, and no more. */
  finished(): boolean { return this.at === this.bytes.length; }
  next(): number {
    let v = 0, scale = 1, b: number;
    do { b = this.bytes[this.at++]; v += (b & 127) * scale; scale *= 128; } while (b & 128);
    return v;
  }
}
