import { clamp, distKm, kxAt, lerpLL, M_PER_DEG, tileKey, tileLat, tileLng } from './geo.ts';
export interface TileLine {
  cls: string;
  tunnel: boolean;
  bridge: boolean;
  /** Not on the ground, or steps. */
  apart: boolean;
  pts: LngLat[];
}
type Seg = [ax: number, ay: number, bx: number, by: number, flags: number];
type Cand = { o: number; lvl: number; d: number };
const CELL = 0.0005,
  STEP_M = 5,
  RAIL_SNAP_M = 4,
  MIN_COS = Math.cos((35 * Math.PI) / 180);
const NONE_COST = 10,
  SWITCH = 2.5,
  LEVEL = 30,
  BRIDGE_LEVEL = 5;
const cellKey = (x: number, y: number) => x * 65536 + y,
  cellOf = (p: LngLat) => cellKey(Math.floor(p[0] / CELL), Math.floor(p[1] / CELL));
const pushCell = <T>(m: Map<number, T[]>, k: number, v: T) => (m.get(k) ?? m.set(k, []).get(k)!).push(v);
function nearCells<T>(
  m: Map<number, T[]>,
  p: LngLat,
  f: (v: T) => boolean | void,
  cx = Math.floor(p[0] / CELL),
  cy = Math.floor(p[1] / CELL),
): boolean {
  for (let x = cx - 1; x <= cx + 1; x++)
    for (let y = cy - 1; y <= cy + 1; y++) for (const v of m.get(cellKey(x, y)) || []) if (f(v)) return true;
  return false;
}
function segOffset(
  p: LngLat,
  ax: number,
  ay: number,
  bx: number,
  by: number,
  kx: number,
  dx: number,
  dy: number,
  dl: number,
  minCos: number,
) {
  const sx = (bx - ax) * kx,
    sy = (by - ay) * M_PER_DEG,
    l2 = sx * sx + sy * sy;
  if (dl > 0 && (!l2 || Math.abs(sx * dx + sy * dy) < minCos * Math.sqrt(l2) * dl)) return null;
  const u = l2 ? clamp(((p[0] - ax) * kx * sx + (p[1] - ay) * M_PER_DEG * sy) / l2, 0, 1) : 0;
  const ex = (ax - p[0]) * kx + u * sx,
    ey = (ay - p[1]) * M_PER_DEG + u * sy;
  return { ex, ey, d: Math.hypot(ex, ey) };
}
export const ROAD_HALF: Record<string, number> = {
  motorway: 3.6,
  trunk: 3.5,
  primary: 3.2,
  secondary: 3.0,
  tertiary: 2.8,
  minor: 2.55,
  service: 2.55,
  busway: 2.55,
  track: 1.2,
  path: 1.2,
  footway: 1.2,
};
export const ROAD_CLASSES = new Set(Object.keys(ROAD_HALF)),
  RAIL_CLASSES = new Set(['rail', 'transit']);
export class DrawnLines {
  private cells = new Map<number, number[]>();
  private segs: Seg[] = [];
  readonly tiles = new Map<string, [from: number, to: number]>();
  get size() {
    return this.segs.length;
  }
  add(tile: string, lines: TileLine[]) {
    if (this.tiles.has(tile)) return;
    this.fill(
      tile,
      lines.flatMap(({ tunnel, bridge, pts }) =>
        pts.slice(1).map((b, k): Seg => [pts[k][0], pts[k][1], b[0], b[1], (tunnel ? 1 : 0) | (bridge ? 2 : 0)]),
      ),
    );
  }
  without(tiles: string[]): DrawnLines {
    const kept = new DrawnLines();
    for (const [t, r] of this.tiles) if (!tiles.includes(t)) kept.fill(t, this.segs.slice(...r));
    return kept;
  }
  private fill(tile: string, segs: Seg[]) {
    const from = this.segs.length;
    for (const seg of segs) {
      const a: LngLat = [seg[0], seg[1]],
        b: LngLat = [seg[2], seg[3]],
        i = this.segs.length;
      const steps = Math.max(1, Math.ceil((Math.max(Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1])) / CELL) * 2));
      if (a[0] === b[0] && a[1] === b[1]) continue;
      this.segs.push(seg);
      for (let s = 0, last = NaN, key = 0; s <= steps; s++)
        if ((key = cellOf(lerpLL(a, b, s / steps))) !== last) pushCell(this.cells, (last = key), i);
    }
    this.tiles.set(tile, [from, this.segs.length]);
  }
  covers(p: LngLat) {
    return this.tiles.has(tileKey(p, 14));
  }
  near(p: LngLat, f: (...s: Seg) => void) {
    nearCells(this.cells, p, (i) => void f(...this.segs[i]));
  }
  tunnelAt(p: LngLat, a: LngLat, b: LngLat, within = 8): boolean {
    const kx = kxAt(p[1]),
      dx = (b[0] - a[0]) * kx,
      dy = (b[1] - a[1]) * M_PER_DEG,
      dl = Math.hypot(dx, dy);
    let best = within,
      tunnel = false;
    this.near(p, (ax, ay, bx, by, fl) =>
      ((r) => r && r.d < best && ([best, tunnel] = [r.d, (fl & 1) !== 0]))(
        segOffset(p, ax, ay, bx, by, kx, dx, dy, dl, 0.7),
      ),
    );
    return tunnel;
  }
}
/** Where a train's way is on a bridge (2). Its tunnels are the shared rules' (engine/rust/crates/tunnel). */
export function railBridges(raw: LngLat[], lines: DrawnLines) {
  const { cum, picked, complete } = match(raw, lines);
  return { cum, tunnel: Uint8Array.from(picked, (c) => (c?.lvl === 2 ? 2 : 0)), complete };
}
function match(raw: LngLat[], lines: DrawnLines) {
  const kx = kxAt(raw[0][1]),
    pts: LngLat[] = [raw[0]],
    cum = [0];
  raw.slice(1).forEach((b, k) => {
    const a = raw[k],
      len = distKm(a, b),
      m = Math.max(1, Math.ceil((len * 1000) / STEP_M));
    for (let s = 1; s <= m; s++) {
      pts.push(s === m ? b : lerpLL(a, b, s / m));
      cum.push(cum.at(-1)! + len / m);
    }
  });
  const n = pts.length,
    nx = new Float64Array(n),
    ny = new Float64Array(n);
  let complete = true;
  const cand = pts.map((q, k) => {
    const p0 = pts[Math.max(0, k - 1)],
      p1 = pts[Math.min(n - 1, k + 1)],
      dx = (p1[0] - p0[0]) * kx,
      dy = (p1[1] - p0[1]) * M_PER_DEG,
      dl = Math.hypot(dx, dy);
    const list: Cand[] = [];
    if (dl > 0) {
      [nx[k], ny[k]] = [dy / dl, -dx / dl];
      if (complete && (k % 20 === 0 || k === n - 1) && !lines.covers(q)) complete = false;
      lines.near(q, (ax, ay, bx, by, fl) => {
        const r = segOffset(q, ax, ay, bx, by, kx, dx, dy, dl, MIN_COS);
        if (!r || r.d > RAIL_SNAP_M) return;
        const item: Cand = {
          o: r.ex * nx[k] + r.ey * ny[k],
          lvl: fl & 1 ? 1 : fl & 2 ? 2 : 0,
          d: r.d,
        };
        const same = list.find((c) => Math.abs(c.o - item.o) < 0.5 && c.lvl === item.lvl);
        if (!same) list.push(item);
        else if (r.d < same.d) Object.assign(same, item);
      });
    } else if (k) [nx[k], ny[k]] = [nx[k - 1], ny[k - 1]];
    return list.sort((a, b) => a.d - b.d).slice(0, 4);
  });
  const from: Int8Array[] = [],
    picked: (Cand | undefined)[] = new Array(n);
  let prev = Float64Array.from({ length: cand[0].length + 1 }, (_, j) =>
    cand[0][j] ? 0.5 * Math.abs(cand[0][j].o) : NONE_COST,
  );
  for (let k = 1; k < n; k++) {
    const ck = cand[k],
      cp = cand[k - 1],
      m = ck.length + 1,
      cur = new Float64Array(m).fill(Infinity),
      f = new Int8Array(m);
    for (let j = 0; j < m; j++) {
      const cj = ck[j],
        oj = cj ? cj.o : 0,
        lj = cj?.lvl ?? 0;
      for (let i = 0; i < prev.length; i++) {
        const ci = cp[i],
          jump = Math.abs(oj - (ci ? ci.o : 0)),
          li = ci?.lvl ?? 0;
        const x =
          prev[i] +
          jump +
          (jump > 0.75 || !ci !== !cj ? SWITCH : 0) +
          (lj === li ? 0 : lj === 1 || li === 1 ? LEVEL : BRIDGE_LEVEL);
        if (x < cur[j]) [cur[j], f[j]] = [x, i];
      }
      cur[j] += cj ? 0.5 * Math.abs(cj.o) : NONE_COST;
    }
    [prev, from[k]] = [cur, f];
  }
  let j = prev.reduce((b, v, i) => (v < prev[b] ? i : b), 0);
  for (let k = n - 1; k >= 0; k--) [picked[k], j] = [cand[k][j], k ? from[k][j] : 0];
  return { cum, picked, complete };
}
type Pt2 = [number, number];
const utf8 = new TextDecoder(),
  zigzag = (n: number) => (n >>> 1) ^ -(n & 1);
export function tileLines(
  buf: Uint8Array,
  z: number,
  x: number,
  y: number,
  layer: string,
  classes: Set<string>,
  cut = true,
): TileLine[] {
  const out: TileLine[] = [];
  let pos = 0;
  const varint = (r = 0) => {
    for (let s = 1, b = 0x80; b >= 0x80; s *= 128) r += ((b = buf[pos++]) & 0x7f) * s;
    return r;
  };
  const span = (n = varint()): Pt2 => [pos, (pos += n)],
    str = () => utf8.decode(buf.subarray(...span()));
  const skip = (w: number) => {
    if (w === 0) varint();
    else if (w === 1 || w === 2 || w === 5) pos += w === 2 ? varint() : w === 1 ? 8 : 4;
    else throw new Error('pbf: wire type ' + w);
  };
  const scan = (s: number, e: number, fn: (f: number, w: number) => unknown) => {
    for (pos = s; pos < e; ) {
      const t = varint(),
        r = fn(t >> 3, t & 7);
      if (r === 'stop') break;
      if (r === undefined) skip(t & 7);
    }
    return (pos = e);
  };
  scan(0, buf.length, (tf, tw) => {
    if (tf !== 3 || tw !== 2) return;
    const [ls, le] = span(),
      keys: string[] = [],
      values: unknown[] = [],
      feats: Pt2[] = [];
    let name = '',
      extent = 4096;
    scan(ls, le, (f) => {
      if (f !== 4)
        return f === 1
          ? (name = str()) === layer || 'stop'
          : f === 2
            ? feats.push(span())
            : f === 3
              ? keys.push(str())
              : f === 5
                ? (extent = varint())
                : undefined;
      const i = values.push(null) - 1;
      return scan(...span(), (vf) =>
        vf === 1 || (vf >= 4 && vf <= 7)
          ? (values[i] = vf === 1 ? str() : vf === 6 ? zigzag(varint()) : vf === 7 ? !!varint() : varint())
          : undefined,
      );
    });
    if (name !== layer) return 1;
    const tagKeys = ['class', 'brunnel', 'subclass', 'layer'].map((k) => keys.indexOf(k)),
      box: [number, number, number, number] = [0, 0, extent, extent];
    for (const [fs, fe] of feats) {
      let type = 0,
        gp: Pt2 | null = null;
      const tv: Record<number, unknown> = {};
      scan(fs, fe, (f, w) => {
        if (f !== 2 || w !== 2) return f === 3 ? (type = varint()) : f === 4 && w === 2 ? (gp = span()) : undefined;
        for (const te = varint() + pos; pos < te; ) tv[tagKeys.indexOf(varint())] = values[varint()];
        return 1;
      });
      if (type !== 2 || !gp || !classes.has(String(tv[0] ?? ''))) continue;
      const [gs, ge] = gp as Pt2,
        props = {
          cls: String(tv[0]),
          tunnel: tv[1] === 'tunnel',
          bridge: tv[1] === 'bridge',
          apart: !!tv[1] || tv[2] === 'steps' || !!Number(tv[3]),
        },
        lines: Pt2[][] = [];
      for (let cx = 0, cy = 0, cur = [] as Pt2[], c = (pos = gs); pos < ge; )
        if (((c = varint()) & 7) !== 7)
          for (let n = c >> 3; n--; ) {
            if ((c & 7) === 1 || !cur.length) lines.push((cur = []));
            cur.push([(cx += zigzag(varint())), (cy += zigzag(varint()))]);
          }
      for (const l of lines)
        if (l.length > 1)
          for (const part of cut ? clipToBox(l, box) : [l])
            out.push({ ...props, pts: part.map(([a, b]) => [tileLng(x + a / extent, z), tileLat(y + b / extent, z)]) });
    }
    return (pos = le);
  });
  return out;
}
export function clipToBox(line: Pt2[], [x0, y0, x1, y1]: [number, number, number, number]): Pt2[][] {
  const parts: Pt2[][] = [];
  for (let k = 1, cur = [] as Pt2[]; k < line.length; k++) {
    const [ax, ay] = line[k - 1],
      dx = line[k][0] - ax,
      dy = line[k][1] - ay;
    let t0 = 0,
      t1 = 1;
    for (const [p, q] of [
      [-dx, ax - x0],
      [dx, x1 - ax],
      [-dy, ay - y0],
      [dy, y1 - ay],
    ])
      if (p) p < 0 ? (t0 = Math.max(t0, q / p)) : (t1 = Math.min(t1, q / p));
      else if (q < 0) t1 = -1;
    if (t1 <= t0) cur = [];
    else {
      const p0: Pt2 = [ax + dx * t0, ay + dy * t0],
        last = cur.at(-1);
      if (!last || last[0] !== p0[0] || last[1] !== p0[1]) parts.push((cur = [p0]));
      cur.push([ax + dx * t1, ay + dy * t1]);
    }
  }
  return parts;
}
