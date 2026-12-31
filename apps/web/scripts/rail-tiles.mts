// Offline packaging of the national survey into the web map's z10 tiles.
import zlib from 'node:zlib';
import { inflate } from '../src/inflate.ts';
import { mercX, mercY } from '../src/geo.ts';
import { RAIL_TILE_Z } from '../src/rail-tracks.ts';
export { RAIL_TILE_Z };

export interface RailRawData {
  lineIds: Int32Array;
  starts: Int32Array;
  kinds: Uint8Array;
  xs: Int32Array;
  ys: Int32Array;
  zs: Int32Array;
  /** How fast trains may go at each point, in steps of 5 km/h; 0: not known (`rail-speeds.bin`). */
  speeds?: Uint8Array;
}

function u32le(b: Uint8Array, off: number): number {
  return (b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) >>> 0;
}

function decodeColumns(raw: Uint8Array, hasIds: boolean): RailRawData | null {
  if (raw.length < 8) return null;
  const n = u32le(raw, 0);
  const m = u32le(raw, 4);
  if (n <= 0 || n >= 1 << 20 || m < 2 * n || m >= 1 << 23) return null;
  let at = 8;
  let end = 8;
  let broken = false;
  const next = () => {
    if (at !== end || end + 4 > raw.length) {
      broken = true;
      at = end;
      return;
    }
    const len = u32le(raw, end);
    if (end + 4 + len > raw.length) {
      broken = true;
      at = end;
      return;
    }
    at = end + 4;
    end = at + len;
  };
  const uvarint = (): number => {
    let out = 0;
    let shift = 0;
    for (;;) {
      if (at >= end || shift > 35) {
        broken = true;
        return 0;
      }
      const b = raw[at++];
      out += (b & 127) * 2 ** shift;
      shift += 7;
      if (b < 128) return out;
    }
  };
  const svarint = (): number => {
    const v = uvarint();
    return v % 2 ? -(v + 1) / 2 : v / 2;
  };

  const lineIds = new Int32Array(n);
  if (hasIds) {
    next();
    if (broken) return null;
    let id = 0;
    for (let i = 0; i < n; i++) {
      id += svarint();
      if (id < 0 || id >= 1 << 20) return null;
      lineIds[i] = id;
    }
  } else {
    for (let i = 0; i < n; i++) lineIds[i] = i;
  }

  next();
  if (broken) return null;
  const starts = new Int32Array(n + 1);
  for (let i = 0; i < n; i++) {
    const k = hasIds ? uvarint() : svarint();
    if (k <= 1 || k > m - starts[i]) return null;
    starts[i + 1] = starts[i] + k;
  }
  if (starts[n] !== m) return null;

  next();
  if (broken || end - at !== n) return null;
  const kinds = raw.slice(at, end);
  at = end;

  const xs = new Int32Array(m);
  const ys = new Int32Array(m);
  const zs = new Int32Array(m);
  const axes: [Int32Array, number, number][] = [
    [xs, 5_000_000, 12_000_000],
    [ys, 45_000_000, 48_500_000],
    [zs, 0, 100_000],
  ];
  for (const [arr, lo, hi] of axes) {
    next();
    if (broken) return null;
    let v = 0;
    for (let i = 0; i < m; i++) {
      v += svarint();
      if (v < lo || v > hi) return null;
      arr[i] = v;
    }
  }
  let speeds: Uint8Array | undefined;
  if (hasIds && end !== raw.length) {
    next();
    if (broken || end - at !== m) return null;
    speeds = raw.slice(at, end);
    at = end;
  }
  if (broken || at !== end || end !== raw.length) return null;
  return { lineIds, starts, kinds, xs, ys, zs, speeds };
}

/** Decode either a full `rails.bin` (`SNRL`) or a z10 spatial rail tile (`SNRT`). */
export function decodeRailData(file: Uint8Array): RailRawData | null {
  if (file.length <= 12) return null;
  const magic = String.fromCharCode(file[0], file[1], file[2], file[3]);
  if (magic !== 'SNRL' && magic !== 'SNRT') return null;
  if (u32le(file, 4) !== 1) return null;
  const size = u32le(file, 8);
  if (size <= 8 || size >= 64 << 20) return null;
  try {
    const raw = inflate(file.subarray(12), size);
    if (raw.length !== size) return null;
    return decodeColumns(raw, magic === 'SNRT');
  } catch {
    return null;
  }
}

/** The speed limits of the points of `rails.bin` (`SNRV`). */
export function decodeRailSpeeds(file: Uint8Array, points: number): Uint8Array {
  const magic = String.fromCharCode(...file.subarray(0, 4));
  if (magic !== 'SNRV' || [1, points, points].some((n, i) => u32le(file, 4 + 4 * i) !== n))
    throw new Error('rail-speeds.bin is of other tracks');
  return inflate(file.subarray(16), points);
}

/** A `SNRT` file of some of the lines, or of all of them. */
export function railTile(src: RailRawData, lines = Array.from(src.kinds.keys()), level = 6): Uint8Array {
  const payload = encodeRailTileRaw(src, lines),
    head = Buffer.alloc(12);
  head.write('SNRT');
  head.writeUInt32LE(1, 4);
  head.writeUInt32LE(payload.length, 8);
  return new Uint8Array(Buffer.concat([head, zlib.deflateRawSync(payload, { level })]));
}

/** Encode a subset of rail lines into an uncompressed `SNRT` payload. */
function encodeRailTileRaw(src: RailRawData, selectedLines: number[]): Uint8Array {
  const n = selectedLines.length;
  let m = 0;
  for (const l of selectedLines) m += src.starts[l + 1] - src.starts[l];
  const chunks: Uint8Array[] = [];
  const head = new Uint8Array(8);
  const dv = new DataView(head.buffer);
  dv.setUint32(0, n, true);
  dv.setUint32(4, m, true);
  chunks.push(head);

  const pushCol = (bytes: Uint8Array) => {
    const h = new Uint8Array(4);
    new DataView(h.buffer).setUint32(0, bytes.length, true);
    chunks.push(h, bytes);
  };
  const writeUVarint = (buf: number[], v: number) => {
    let x = v;
    while (x >= 128) {
      buf.push((x & 127) | 128);
      x = Math.floor(x / 128);
    }
    buf.push(x);
  };
  const writeSVarint = (buf: number[], v: number) => writeUVarint(buf, v < 0 ? -2 * v - 1 : 2 * v);

  const idBytes: number[] = [];
  let prevId = 0;
  for (const l of selectedLines) {
    const id = src.lineIds[l];
    writeSVarint(idBytes, id - prevId);
    prevId = id;
  }
  pushCol(Uint8Array.from(idBytes));

  const cntBytes: number[] = [];
  const kinds = new Uint8Array(n);
  for (let i = 0; i < n; i++) {
    const l = selectedLines[i];
    writeUVarint(cntBytes, src.starts[l + 1] - src.starts[l]);
    kinds[i] = src.kinds[l];
  }
  pushCol(Uint8Array.from(cntBytes));
  pushCol(kinds);

  for (const arr of [src.xs, src.ys, src.zs]) {
    const col: number[] = [];
    let prev = 0;
    for (const l of selectedLines) {
      for (let p = src.starts[l]; p < src.starts[l + 1]; p++) {
        const v = arr[p];
        writeSVarint(col, v - prev);
        prev = v;
      }
    }
    pushCol(Uint8Array.from(col));
  }
  const { speeds, starts } = src;
  if (speeds) pushCol(Buffer.concat(selectedLines.map((l) => speeds.subarray(starts[l], starts[l + 1]))));

  let total = 0;
  for (const c of chunks) total += c.length;
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.length;
  }
  return out;
}

/** Group lines from `rails.bin` by zoom-10 web-Mercator tile key (`x-y`). Lines crossing boundaries appear in each overlapping tile. */
export function partitionRailLines(src: RailRawData, z = RAIL_TILE_Z): Map<string, number[]> {
  const s = 1 << z;
  const tiles = new Map<string, number[]>();
  const n = src.kinds.length;
  for (let l = 0; l < n; l++) {
    let minX = 1e9;
    let maxX = -1e9;
    let minY = 1e9;
    let maxY = -1e9;
    for (let p = src.starts[l]; p < src.starts[l + 1]; p++) {
      const tx = Math.floor(mercX(src.xs[p] / 1e6) * s);
      const ty = Math.floor(mercY(src.ys[p] / 1e6) * s);
      if (tx < minX) minX = tx;
      if (tx > maxX) maxX = tx;
      if (ty < minY) minY = ty;
      if (ty > maxY) maxY = ty;
    }
    for (let tx = minX; tx <= maxX; tx++) {
      for (let ty = minY; ty <= maxY; ty++) {
        const key = `${tx}-${ty}`;
        let list = tiles.get(key);
        if (!list) tiles.set(key, (list = []));
        list.push(l);
      }
    }
  }
  return tiles;
}
