import {
  clamp,
  cumKm,
  cumOf,
  distKm,
  kxAt,
  lerpLL,
  M_PER_DEG,
  mercX,
  mercY,
  pointAtKm,
  tileKey,
  tileLat,
  tileLng,
} from './geo.ts';
export interface TileLine {
  cls: string;
  tunnel: boolean;
  bridge: boolean;
  oneway: boolean;
  pts: LngLat[];
}
type Seg = [ax: number, ay: number, bx: number, by: number, half: number, flags: number];
type Cand = { o: number; lane: number; lvl: number; d: number };
const CELL = 0.0005,
  STEP_M = 5,
  SNAP_M = 6,
  RAIL_SNAP_M = 4,
  MIN_COS = Math.cos((35 * Math.PI) / 180);
const NONE_COST = 10,
  SWITCH = 2.5,
  LEVEL = 30,
  BRIDGE_LEVEL = 5,
  SLOPE = 0.25;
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
  RAIL_CLASSES = new Set(['rail', 'transit']),
  FILL_KM = 3;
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
      lines.flatMap(({ cls, tunnel, oneway, bridge, pts }) =>
        pts
          .slice(1)
          .map(
            (b, k): Seg => [
              pts[k][0],
              pts[k][1],
              b[0],
              b[1],
              ROAD_HALF[cls] || 0,
              (tunnel ? 1 : 0) | (oneway ? 2 : 0) | (bridge ? 4 : 0),
            ],
          ),
      ),
    );
  }
  only(tiles: string[]): DrawnLines {
    const kept = new DrawnLines();
    for (const t of tiles) ((r) => r && kept.fill(t, this.segs.slice(...r)))(this.tiles.get(t));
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
    this.near(p, (ax, ay, bx, by, _h, fl) =>
      ((r) => r && r.d < best && ([best, tunnel] = [r.d, (fl & 1) !== 0]))(
        segOffset(p, ax, ay, bx, by, kx, dx, dy, dl, 0.7),
      ),
    );
    return tunnel;
  }
}
export const MAX_TILES = 24;
const RETRY_MS = 20000,
  HELD_LEAD = 0.5;
/** Which z14 tiles to ask for. `state`: Infinity loaded, -1 asked for, else when it failed. `keep`: with too many held, the loaded ones to go on with. */
export function lineTiles(
  view: string[],
  centre: LngLat,
  state: ReadonlyMap<string, number>,
  now: number,
): { ask: string[]; keep: string[] | null } {
  const held = (t: string) => ((st) => st === Infinity || st === -1)(state.get(t)),
    cx = mercX(centre[0]) * 2 ** 14,
    cy = mercY(centre[1]) * 2 ** 14;
  // A held tile counts as half a tile nearer, so a small pan does not swap two that are about as far.
  const far = (t: string) =>
    (([x, y]) => Math.hypot(x + 0.5 - cx, y + 0.5 - cy) - (held(t) ? HELD_LEAD : 0))(t.split('/').map(Number));
  const need = view
    .map((t) => [far(t), t] as const)
    .sort((a, b) => a[0] - b[0])
    .slice(0, MAX_TILES)
    .map((x) => x[1]);
  const want = need.filter((t) =>
    ((st) => st == null || (st > 0 && st < Infinity && now - st >= RETRY_MS))(state.get(t)),
  );
  if (!want.length || [...state.keys()].filter(held).length + want.length <= MAX_TILES)
    return { ask: want, keep: null };
  return {
    ask: need.filter((t) => want.includes(t) || state.get(t) === -1),
    keep: need.filter((t) => state.get(t) === Infinity),
  };
}
export function layRoad(raw: LngLat[], lines: DrawnLines) {
  const { pts, cum, nx, ny, kx, picked, complete } = match(raw, lines, false),
    n = pts.length;
  if (!picked.some(Boolean)) return { pts: raw, cum: cumKm(raw), tunnel: null, complete };
  const fw = Float64Array.from(picked, (c) => (c ? c.o + c.lane : 0)),
    bw = fw.slice(),
    tunnel = Uint8Array.from(picked, (c) => c?.lvl ?? 0);
  for (let k = 1; k < n; k++) {
    const sf = (cum[k] - cum[k - 1]) * 1000 * SLOPE,
      j = n - 1 - k,
      sb = (cum[j + 1] - cum[j]) * 1000 * SLOPE;
    [fw[k], bw[j]] = [clamp(fw[k], fw[k - 1] - sf, fw[k - 1] + sf), clamp(bw[j], bw[j + 1] - sb, bw[j + 1] + sb)];
  }
  const out: LngLat[] = pts.map((q, k) => [
    q[0] + (nx[k] * (fw[k] + bw[k])) / (2 * kx),
    q[1] + (ny[k] * (fw[k] + bw[k])) / (2 * M_PER_DEG),
  ]);
  for (let pass = 0; n >= 3 && pass < 2; pass++)
    for (let k = 1, [px, py] = out[0]; k < n - 1; k++)
      [out[k], px, py] = [
        [(px + 2 * out[k][0] + out[k + 1][0]) / 4, (py + 2 * out[k][1] + out[k + 1][1]) / 4],
        out[k][0],
        out[k][1],
      ];
  return { pts: out, cum, tunnel: tunnel.some(Boolean) ? tunnel : null, complete };
}
export function railTunnels(raw: LngLat[], lines: DrawnLines) {
  const { cum, picked, complete } = match(raw, lines, true);
  return { cum, tunnel: Uint8Array.from(picked, (c) => c?.lvl ?? 0), complete };
}
export function railPortals(tracks: TileLine[]): LngLat[] {
  const open = new Map<number, LngLat[]>(),
    ends = (t: TileLine) => [t.pts[0], t.pts[t.pts.length - 1]];
  tracks.forEach((t) => !t.tunnel && ends(t).forEach((p) => pushCell(open, cellOf(p), p)));
  return tracks
    .filter((t) => t.tunnel)
    .flatMap((t) => ends(t).filter((p) => nearCells(open, p, (q) => distKm(p, q) < 0.001)));
}
export function rideTunnelParts(
  path: LngLat[],
  lines: Pick<DrawnLines, 'covers' | 'near'>,
  box: number[],
  portals: LngLat[],
  snapM = RAIL_SNAP_M,
) {
  const parts: { coords: LngLat[]; under: boolean; portal: boolean; unknown?: boolean }[] = [];
  if (!path.length) return parts;
  let part: (typeof parts)[number] = { coords: [path[0]], under: false, portal: false, unknown: true };
  const change = (at: LngLat, under: boolean, portal: boolean) => {
    if (part.under === under) return;
    if (part.coords.length > 1 || part.coords[0][0] !== at[0] || part.coords[0][1] !== at[1])
      parts.push({ ...part, coords: [...part.coords, at] });
    part = under ? { coords: [at], under, portal } : { coords: [at], under, portal, unknown: true };
  };
  const inView = (a: LngLat, b: LngLat) =>
    Math.max(a[0], b[0]) >= box[0] &&
    Math.min(a[0], b[0]) <= box[2] &&
    Math.max(a[1], b[1]) >= box[1] &&
    Math.min(a[1], b[1]) <= box[3];
  for (let i = 1; i < path.length; )
    if (!inView(path[i - 1], path[i])) {
      change(path[i - 1], false, false);
      part.coords.push(path[i++]);
    } else {
      const first = i - 1;
      while (i < path.length && inView(path[i - 1], path[i])) i++;
      const { pts, cand, picked } = match(path.slice(first, i), lines, true, snapM),
        open = (j: number) => cand[j].some((c) => c.lvl !== 1);
      const flags = picked.map((c) => (c ? c.lvl === 1 : undefined));
      for (let j = 1, e = 1; j < flags.length; j = e + 1) {
        for (e = j; e < flags.length && flags[e] == null && !open(e); ) e++;
        if (e > j && e < flags.length && flags[j - 1] && flags[e] && (e - j) * STEP_M <= FILL_KM * 1000)
          flags.fill(true, j, e);
      }
      for (let j = 0, prev: boolean | undefined, vertex = first; j < pts.length; prev = flags[j++]) {
        const flag = flags[j],
          q = pts[j],
          at = lerpLL(j ? pts[j - 1] : q, q, 0.5);
        if (part.under !== !!flag)
          change(at, !!flag, prev != null && flag != null && portals.some((p) => distKm(p, at) < 0.009));
        if (flag === false || open(j)) delete part.unknown;
        if (q === path[vertex] && vertex++ > first) part.coords.push(q);
      }
    }
  return (part.coords.length > 1 ? [...parts, part] : parts).map((p) =>
    p.under || !p.unknown ? { coords: p.coords, under: p.under, portal: p.portal } : p,
  );
}
function match(raw: LngLat[], lines: Pick<DrawnLines, 'covers' | 'near'>, rail: boolean, railSnapM = RAIL_SNAP_M) {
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
    ny = new Float64Array(n),
    scale = rail ? RAIL_SNAP_M / railSnapM : 1;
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
      lines.near(q, (ax, ay, bx, by, half, fl) => {
        const r = !half === rail ? segOffset(q, ax, ay, bx, by, kx, dx, dy, dl, MIN_COS) : null;
        if (!r || r.d > (rail ? railSnapM : SNAP_M)) return;
        const item: Cand = {
          o: r.ex * nx[k] + r.ey * ny[k],
          lane: fl & 2 || !half ? 0 : clamp(half - 1.525, 0, 1),
          lvl: fl & 1 ? 1 : fl & 4 ? 2 : 0,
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
    cand[0][j] ? 0.5 * Math.abs(cand[0][j].o) * scale : NONE_COST,
  );
  for (let k = 1; k < n; k++) {
    const ck = cand[k],
      cp = cand[k - 1],
      m = ck.length + 1,
      cur = new Float64Array(m).fill(Infinity),
      f = new Int8Array(m);
    for (let j = 0; j < m; j++) {
      const cj = ck[j],
        oj = cj ? cj.o * scale : 0,
        lj = cj?.lvl ?? 0;
      for (let i = 0; i < prev.length; i++) {
        const ci = cp[i],
          jump = Math.abs(oj - (ci ? ci.o * scale : 0)),
          li = ci?.lvl ?? 0;
        const x =
          prev[i] +
          jump +
          (jump > 0.75 || !ci !== !cj ? SWITCH : 0) +
          (!rail || lj === li ? 0 : lj === 1 || li === 1 ? LEVEL : BRIDGE_LEVEL);
        if (x < cur[j]) [cur[j], f[j]] = [x, i];
      }
      cur[j] += cj ? 0.5 * Math.abs(cj.o) * scale : NONE_COST;
    }
    [prev, from[k]] = [cur, f];
  }
  let j = prev.reduce((b, v, i) => (v < prev[b] ? i : b), 0);
  for (let k = n - 1; k >= 0; k--) [picked[k], j] = [cand[k][j], k ? from[k][j] : 0];
  return { pts, cum, nx, ny, kx, cand, picked, complete };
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
    const tagKeys = [keys.indexOf('class'), keys.indexOf('brunnel'), keys.indexOf('oneway')],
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
        props = { cls: String(tv[0]), tunnel: tv[1] === 'tunnel', bridge: tv[1] === 'bridge', oneway: tv[2] === 1 },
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
/** Metres from a portal over which a ride in a tunnel turns from the full surface line into its pale, soft tone (iOS `LineRide.turns`). */
export const TUNNEL_RAMP_M = 40;
const TUNNEL_RAMP_STEPS = 8; // (5 m each: MapLibre leaves out of a tile what is shorter than 0.8 px, 2.6 m at zoom 14)
const smoothstep = (x: number) => ((t) => t * t * (3 - 2 * t))(clamp(x, 0, 1));
/** From this zoom on the slices are drawn; further out they would be left out of the tiles, so there the stretch is one piece. */
export const SLICES_FROM_ZOOM = 14;
/** A ride's stretch in a tunnel for the flat map: with a portal at either end, one piece for afar and the slices for near by. */
export function tunnelPieces(
  coords: LngLat[],
  fromPortal: boolean,
  toPortal: boolean,
): { coords: LngLat[]; deep: number; tier?: 'far' | 'near' }[] {
  const slices = tunnelRampSlices(coords, fromPortal, toPortal);
  return slices.length < 2
    ? slices
    : [
        { coords, deep: Math.max(...slices.map((s) => s.deep)), tier: 'far' },
        ...slices.map((s) => ({ ...s, tier: 'near' as const })),
      ];
}
/** Splits an underground ride stretch into short portal fade slices (0 < deep < 1) and an interior stretch (deep = 1). */
export function tunnelRampSlices(
  coords: LngLat[],
  fromPortal: boolean,
  toPortal: boolean,
): { coords: LngLat[]; deep: number }[] {
  if (coords.length < 2 || (!fromPortal && !toPortal)) return [{ coords, deep: 1 }];
  const cum = cumOf(coords),
    totalKm = cum.at(-1)!;
  if (!(totalKm > 0)) return [{ coords, deep: 1 }];
  const rampKm = TUNNEL_RAMP_M / 1000,
    maxEach = fromPortal && toPortal ? totalKm / 2 : totalKm,
    cuts = [0];
  if (fromPortal) {
    const end = Math.min(rampKm, maxEach),
      steps = Math.max(1, Math.round((end / rampKm) * TUNNEL_RAMP_STEPS));
    for (let k = 1; k <= steps; k++) cuts.push((end * k) / steps);
  }
  if (toPortal) {
    const span = Math.min(rampKm, maxEach),
      start = totalKm - span,
      steps = Math.max(1, Math.round((span / rampKm) * TUNNEL_RAMP_STEPS));
    for (let k = 0; k < steps; k++) {
      const km = start + (span * k) / steps;
      if (km > cuts.at(-1)! + 1e-6) cuts.push(km);
    }
  }
  if (totalKm > cuts.at(-1)! + 1e-6) cuts.push(totalKm);
  else cuts[cuts.length - 1] = totalKm;
  const out: { coords: LngLat[]; deep: number }[] = [];
  for (let s = 0; s + 1 < cuts.length; s++) {
    const a = cuts[s],
      b = cuts[s + 1];
    if (b - a < 1e-7) continue;
    const pA = a <= 0 ? coords[0] : pointAtKm(coords, cum, a),
      pB = b >= totalKm ? coords.at(-1)! : pointAtKm(coords, cum, b);
    const slice: LngLat[] = [pA];
    let idx = 1;
    while (idx < coords.length - 1 && cum[idx] <= a + 1e-7) idx++;
    while (idx < coords.length - 1 && cum[idx] < b - 1e-7) slice.push(coords[idx++]);
    if (slice.at(-1)![0] !== pB[0] || slice.at(-1)![1] !== pB[1]) slice.push(pB);
    if (slice.length < 2) continue;
    const mid = (a + b) / 2,
      near = Math.min(fromPortal ? mid : Infinity, toPortal ? totalKm - mid : Infinity);
    const deep = near >= rampKm ? 1 : Math.round(smoothstep(near / rampKm) * 1000) / 1000;
    out.push({ coords: slice, deep });
  }
  return out.length ? out : [{ coords, deep: 1 }];
}
