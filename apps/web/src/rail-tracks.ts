// Surveyed Swiss railway tracks (rails.bin / z10 SNRT tiles) and known platform-to-track assignments (platform-tracks.bin).
// Port of apps/ios/Santiago/Map/Model/RailTracks.swift and PlatformTracks in TrainRun.swift.
import { inflate } from './inflate.ts';
import { mercX, mercY, type LngLat } from './geo.ts';

export const RAIL_KIND = {
  BRIDGE: 1,
  UNDER: 2,
  INSIDE: 4,
  TRAM: 8,
  RACK: 16,
  FUNICULAR: 32,
} as const;

export const RAIL_TILE_Z = 10;
const WIDE = 3000;
const TALL = 2000;
const RAD = Math.PI / 180;
const M_PER_UDEG = 0.11132;
const CELL_STRIDE = 65536;
const cellKey = (cx: number, cy: number) => cx * CELL_STRIDE + cy;

export interface RailPlace {
  line: number;
  point: number;
  t: number;
  away: number;
  towardX: number;
  towardY: number;
}

export interface RailRawData {
  lineIds: Int32Array;
  starts: Int32Array;
  kinds: Uint8Array;
  xs: Int32Array;
  ys: Int32Array;
  zs: Int32Array;
}

function u32le(b: Uint8Array, off: number): number {
  return (b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) >>> 0;
}

function i32le(b: Uint8Array, off: number): number {
  return (b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) | 0;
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
  if (broken || at !== end || end !== raw.length) return null;
  return { lineIds, starts, kinds, xs, ys, zs };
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

/** Encode a subset of rail lines into an uncompressed `SNRT` payload (caller deflates and prefixes the 12-byte header). */
export function encodeRailTileRaw(src: RailRawData, selectedLines: number[]): Uint8Array {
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

/** Surveyed railway tracks with a fast spatial grid. Supports either one full file (`SNRL`) or merged z10 tiles (`SNRT`). */
export class RailTracks {
  readonly lineIds: Int32Array;
  readonly starts: Int32Array;
  readonly kinds: Uint8Array;
  readonly xs: Int32Array;
  readonly ys: Int32Array;
  readonly zs: Int32Array;
  private readonly pointLine: Int32Array;
  private readonly byId = new Map<number, number>();
  private readonly cells = new Map<number, number[]>();

  private constructor(data: RailRawData) {
    this.lineIds = data.lineIds;
    this.starts = data.starts;
    this.kinds = data.kinds;
    this.xs = data.xs;
    this.ys = data.ys;
    this.zs = data.zs;
    const n = data.kinds.length;
    const m = data.xs.length;
    this.pointLine = new Int32Array(m);
    for (let l = 0; l < n; l++) {
      this.byId.set(data.lineIds[l], l);
      const s0 = data.starts[l];
      const s1 = data.starts[l + 1];
      for (let p = s0; p < s1; p++) this.pointLine[p] = l;
      for (let p = s0; p < s1 - 1; p++) {
        const ax = data.xs[p];
        const ay = data.ys[p];
        const bx = data.xs[p + 1];
        const by = data.ys[p + 1];
        const x0 = Math.floor(Math.min(ax, bx) / WIDE);
        const x1 = Math.floor(Math.max(ax, bx) / WIDE);
        const y0 = Math.floor(Math.min(ay, by) / TALL);
        const y1 = Math.floor(Math.max(ay, by) / TALL);
        for (let cx = x0; cx <= x1; cx++) {
          for (let cy = y0; cy <= y1; cy++) {
            const k = cellKey(cx, cy);
            let bucket = this.cells.get(k);
            if (!bucket) this.cells.set(k, (bucket = []));
            bucket.push(p);
          }
        }
      }
    }
  }

  get count(): number {
    return this.kinds.length;
  }

  get pointCount(): number {
    return this.xs.length;
  }

  static decode(file: Uint8Array): RailTracks | null {
    const data = decodeRailData(file);
    return data ? new RailTracks(data) : null;
  }

  /** Merge multiple decoded spatial tiles, deduplicating lines by original global `lineId`. */
  static merge(tiles: Iterable<RailRawData>): RailTracks | null {
    const seen = new Set<number>();
    const kept: { tile: RailRawData; line: number }[] = [];
    let totalPts = 0;
    for (const tile of tiles) {
      const n = tile.kinds.length;
      for (let l = 0; l < n; l++) {
        const id = tile.lineIds[l];
        if (seen.has(id)) continue;
        seen.add(id);
        kept.push({ tile, line: l });
        totalPts += tile.starts[l + 1] - tile.starts[l];
      }
    }
    if (!kept.length) return null;
    const n = kept.length;
    const lineIds = new Int32Array(n);
    const starts = new Int32Array(n + 1);
    const kinds = new Uint8Array(n);
    const xs = new Int32Array(totalPts);
    const ys = new Int32Array(totalPts);
    const zs = new Int32Array(totalPts);
    let pOff = 0;
    for (let i = 0; i < n; i++) {
      const { tile, line } = kept[i];
      const s0 = tile.starts[line];
      const s1 = tile.starts[line + 1];
      const cnt = s1 - s0;
      lineIds[i] = tile.lineIds[line];
      kinds[i] = tile.kinds[line];
      starts[i] = pOff;
      xs.set(tile.xs.subarray(s0, s1), pOff);
      ys.set(tile.ys.subarray(s0, s1), pOff);
      zs.set(tile.zs.subarray(s0, s1), pOff);
      pOff += cnt;
    }
    starts[n] = pOff;
    return new RailTracks({ lineIds, starts, kinds, xs, ys, zs });
  }

  kindOf(line: number): number {
    return this.kinds[line];
  }

  lineIdOf(line: number): number {
    return this.lineIds[line];
  }

  indexOfLineId(id: number): number {
    return this.byId.get(id) ?? -1;
  }

  /** Nearest place on each track within `room` metres of `c` (`[lng, lat]`), sorted nearest first. */
  places(c: LngLat, room: number): RailPlace[] {
    if (!(room >= 0 && room < 10_000) || Math.abs(c[1]) >= 80 || Math.abs(c[0]) >= 180) return [];
    const mx = Math.cos(c[1] * RAD) * M_PER_UDEG;
    const my = M_PER_UDEG;
    const qx = c[0] * 1e6;
    const qy = c[1] * 1e6;
    const rx = room / mx;
    const ry = room / my;
    const x0 = Math.floor((qx - rx) / WIDE);
    const x1 = Math.floor((qx + rx) / WIDE);
    const y0 = Math.floor((qy - ry) / TALL);
    const y1 = Math.floor((qy + ry) / TALL);

    const out: RailPlace[] = [];
    const byLine = new Map<number, number>();
    const { xs, ys, starts, pointLine, cells } = this;

    for (let cx = x0; cx <= x1; cx++) {
      for (let cy = y0; cy <= y1; cy++) {
        const bucket = cells.get(cellKey(cx, cy));
        if (!bucket) continue;
        for (let bi = 0; bi < bucket.length; bi++) {
          const p = bucket[bi];
          const ax = xs[p];
          const ay = ys[p];
          const bx = xs[p + 1];
          const by = ys[p + 1];
          const ux = (ax - qx) * mx;
          const uy = (ay - qy) * my;
          const dx = (bx - ax) * mx;
          const dy = (by - ay) * my;
          const l2 = dx * dx + dy * dy;
          if (!(l2 > 0)) continue;
          const t = Math.min(1, Math.max(0, -(ux * dx + uy * dy) / l2));
          const away = Math.hypot(ux + dx * t, uy + dy * t);
          if (away > room) continue;
          const line = pointLine[p];
          const invL = 1 / Math.sqrt(l2);
          const place: RailPlace = {
            line,
            point: p - starts[line],
            t,
            away,
            towardX: dx * invL,
            towardY: dy * invL,
          };
          const prevIdx = byLine.get(line);
          if (prevIdx !== undefined) {
            if (away < out[prevIdx].away) out[prevIdx] = place;
          } else {
            byLine.set(line, out.length);
            out.push(place);
          }
        }
      }
    }
    return out.sort((a, b) => a.away - b.away);
  }
}

const PLAT_STRIDE = 10_000_000;
const platKey = (x: number, y: number) => x * PLAT_STRIDE + y;
const NEIGHBOURS: readonly (readonly [number, number])[] = [
  [0, 0],
  [1, 0],
  [-1, 0],
  [0, 1],
  [0, -1],
  [1, 1],
  [1, -1],
  [-1, 1],
  [-1, -1],
];

/** Known platform-to-track assignments (`platform-tracks.bin`, `SNPT` v2). Stores global `rails.bin` line IDs. */
export class PlatformTracks {
  private readonly lines: Map<number, number[]>;
  readonly pointCount: number;

  private constructor(lines: Map<number, number[]>, pointCount: number) {
    this.lines = lines;
    this.pointCount = pointCount;
  }

  static decode(file: Uint8Array, expectedPointCount?: number): PlatformTracks | null {
    if (file.length <= 20) return null;
    if (String.fromCharCode(file[0], file[1], file[2], file[3]) !== 'SNPT') return null;
    const ver = i32le(file, 4);
    const pointCount = i32le(file, 8);
    const n = i32le(file, 12);
    const size = n * 16;
    if (ver !== 2 || n <= 0 || n >= 1 << 20) return null;
    if (expectedPointCount !== undefined && pointCount !== expectedPointCount) return null;
    let raw: Uint8Array;
    try {
      raw = inflate(file.subarray(20), size);
    } catch {
      return null;
    }
    if (raw.length !== size) return null;
    const lines = new Map<number, number[]>();
    let x = 0;
    let y = 0;
    for (let i = 0; i < n; i++) {
      x = (x + i32le(raw, i * 4)) | 0;
      y = (y + i32le(raw, (n + i) * 4)) | 0;
      const a = i32le(raw, (2 * n + i) * 4);
      const b = i32le(raw, (3 * n + i) * 4);
      const own: number[] = [];
      if (a >= 0) own.push(a);
      if (b >= 0) own.push(b);
      if (own.length) lines.set(platKey(x, y), own);
    }
    return new PlatformTracks(lines, pointCount);
  }

  /** Known global rail line IDs for a boarding point `[lng, lat]`. */
  get(c: LngLat): number[] {
    if (Math.abs(c[1]) >= 80 || Math.abs(c[0]) >= 180) return [];
    const px = Math.round(c[0] * 1e5);
    const py = Math.round(c[1] * 1e5);
    for (const [dx, dy] of NEIGHBOURS) {
      const hit = this.lines.get(platKey(px + dx, py + dy));
      if (hit) return hit;
    }
    return [];
  }
}
