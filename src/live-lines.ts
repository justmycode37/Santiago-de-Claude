import { cumKm, distKm, kxAt, M_PER_DEG, tileKey } from './geo.ts';
import type { TileLine } from './vector-lines.ts';

interface LaidLine { pts: LngLat[]; cum: number[]; tunnel: Uint8Array | null; complete: boolean }

const CELL = 0.0005, STEP_M = 5, SNAP_M = 6, RAIL_SNAP_M = 4, MIN_COS = Math.cos((35 * Math.PI) / 180);
const NONE_COST = 10, SWITCH = 2.5, LEVEL = 30, BRIDGE_LEVEL = 5, SLOPE = 0.25;
const cellKey = (x: number, y: number) => x * 65536 + y;
const cellOf = (p: LngLat) => cellKey(Math.floor(p[0] / CELL), Math.floor(p[1] / CELL));
const levelOf = (c: { tunnel: boolean; bridge: boolean }) => (c.tunnel ? 1 : c.bridge ? 2 : 0);
const laneOf = (half: number, fl: number) => ((fl & 2) || !half ? 0 : Math.max(0, Math.min(1, half - 1.525)));

export const ROAD_HALF: Record<string, number> = {
  motorway: 3.6, trunk: 3.5, primary: 3.2, secondary: 3.0, tertiary: 2.8,
  minor: 2.55, service: 2.55, busway: 2.55, track: 1.2, path: 1.2, footway: 1.2,
};
export const ROAD_CLASSES = new Set(Object.keys(ROAD_HALF));
export const RAIL_CLASSES = new Set(['rail', 'transit']);
export const FILL_KM = 3;

function segOffset(p: LngLat, ax: number, ay: number, bx: number, by: number, kx: number, dx: number, dy: number, dl: number, minCos: number) {
  const sx = (bx - ax) * kx, sy = (by - ay) * M_PER_DEG, l2 = sx * sx + sy * sy;
  if (dl > 0 && (!l2 || Math.abs(sx * dx + sy * dy) < minCos * Math.sqrt(l2) * dl)) return null;
  const u = l2 ? Math.max(0, Math.min(1, ((p[0] - ax) * kx * sx + (p[1] - ay) * M_PER_DEG * sy) / l2)) : 0;
  const ex = (ax - p[0]) * kx + u * sx, ey = (ay - p[1]) * M_PER_DEG + u * sy;
  return { ex, ey, d: Math.hypot(ex, ey) };
}

export class DrawnLines {
  private cells = new Map<number, number[]>();
  private xy: number[] = [];
  private half: number[] = [];
  private flags: number[] = [];
  readonly tiles = new Set<string>();
  get size() { return this.half.length; }
  add(tile: string, lines: TileLine[]) {
    if (this.tiles.has(tile)) return;
    this.tiles.add(tile);
    for (const l of lines) {
      const half = ROAD_HALF[l.cls] || 0, fl = (l.tunnel ? 1 : 0) | (l.oneway ? 2 : 0) | (l.bridge ? 4 : 0);
      for (let k = 1; k < l.pts.length; k++) {
        const a = l.pts[k - 1], b = l.pts[k], i = this.half.length;
        if (a[0] === b[0] && a[1] === b[1]) continue;
        this.xy.push(a[0], a[1], b[0], b[1]); this.half.push(half); this.flags.push(fl);
        const steps = Math.max(1, Math.ceil((Math.max(Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1])) / CELL) * 2));
        for (let s = 0, last = NaN; s <= steps; s++) {
          const key = cellKey(Math.floor((a[0] + ((b[0] - a[0]) * s) / steps) / CELL), Math.floor((a[1] + ((b[1] - a[1]) * s) / steps) / CELL));
          if (key === last) continue;
          last = key;
          (this.cells.get(key) || this.cells.set(key, []).get(key)!).push(i);
        }
      }
    }
  }
  covers(p: LngLat): boolean { return this.tiles.has(tileKey(p, 14)); }
  near(p: LngLat, f: (ax: number, ay: number, bx: number, by: number, half: number, flags: number) => void) {
    const cx = Math.floor(p[0] / CELL), cy = Math.floor(p[1] / CELL), xy = this.xy;
    for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) {
      const list = this.cells.get(cellKey(x, y));
      if (list) for (const i of list) f(xy[4 * i], xy[4 * i + 1], xy[4 * i + 2], xy[4 * i + 3], this.half[i], this.flags[i]);
    }
  }
  tunnelAt(p: LngLat, a: LngLat, b: LngLat, within = 8): boolean {
    const kx = kxAt(p[1]), dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * M_PER_DEG, dl = Math.hypot(dx, dy);
    let best = within, tunnel = false;
    this.near(p, (ax, ay, bx, by, _h, fl) => {
      const r = segOffset(p, ax, ay, bx, by, kx, dx, dy, dl, 0.7);
      if (r && r.d < best) { best = r.d; tunnel = (fl & 1) !== 0; }
    });
    return tunnel;
  }
}

export function layRoad(raw: LngLat[], lines: DrawnLines): LaidLine {
  const { pts, cum, nx, ny, kx, cand, pick, complete } = match(raw, lines, false), n = pts.length;
  const want = new Float64Array(n), tunnel = new Uint8Array(n);
  let any = false;
  for (let k = 0; k < n; k++) {
    const c = cand[k][pick[k]];
    if (c) { want[k] = c.o + c.lane; tunnel[k] = levelOf(c); any = true; }
  }
  if (!any) return { pts: raw, cum: cumKm(raw), tunnel: null, complete };
  const fw = new Float64Array(n), bw = new Float64Array(n);
  fw[0] = want[0]; bw[n - 1] = want[n - 1];
  for (let k = 1; k < n; k++) {
    const sf = (cum[k] - cum[k - 1]) * 1000 * SLOPE, j = n - 1 - k, sb = (cum[j + 1] - cum[j]) * 1000 * SLOPE;
    fw[k] = Math.max(fw[k - 1] - sf, Math.min(fw[k - 1] + sf, want[k]));
    bw[j] = Math.max(bw[j + 1] - sb, Math.min(bw[j + 1] + sb, want[j]));
  }
  const out: LngLat[] = pts.map((q, k) => { const o = (fw[k] + bw[k]) / 2; return [q[0] + (nx[k] * o) / kx, q[1] + (ny[k] * o) / M_PER_DEG]; });
  if (n >= 3) {
    const x = out.map((p) => p[0]), y = out.map((p) => p[1]);
    for (let pass = 0; pass < 2; pass++) {
      for (let k = 1, px = x[0], py = y[0]; k < n - 1; k++) {
        const cx = x[k], cy = y[k];
        x[k] = (px + 2 * cx + x[k + 1]) / 4; y[k] = (py + 2 * cy + y[k + 1]) / 4;
        px = cx; py = cy;
      }
    }
    for (let k = 1; k < n - 1; k++) out[k] = [x[k], y[k]];
  }
  return { pts: out, cum, tunnel: tunnel.some(Boolean) ? tunnel : null, complete };
}

export function railTunnels(raw: LngLat[], lines: DrawnLines): { cum: number[]; tunnel: Uint8Array; complete: boolean } {
  const { cum, cand, pick, complete } = match(raw, lines, true);
  return { cum, tunnel: Uint8Array.from(cum, (_, k) => (cand[k][pick[k]] ? levelOf(cand[k][pick[k]]) : 0)), complete };
}

export function railPortals(tracks: TileLine[]): LngLat[] {
  const open = new Map<number, LngLat[]>();
  for (const t of tracks) if (!t.tunnel) for (const p of [t.pts[0], t.pts[t.pts.length - 1]]) {
    const key = cellOf(p);
    (open.get(key) || open.set(key, []).get(key)!).push(p);
  }
  const joined = (p: LngLat) => {
    const cx = Math.floor(p[0] / CELL), cy = Math.floor(p[1] / CELL);
    for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) {
      if (open.get(cellKey(x, y))?.some((q) => distKm(p, q) < 0.001)) return true;
    }
    return false;
  };
  return tracks.filter((t) => t.tunnel).flatMap((t) => [t.pts[0], t.pts[t.pts.length - 1]].filter(joined));
}

export function rideTunnelParts(path: LngLat[], lines: Pick<DrawnLines, 'covers' | 'near'>, box: number[], portals: LngLat[], snapM = RAIL_SNAP_M) {
  const parts: { coords: LngLat[]; under: boolean; portal: boolean; unknown?: boolean }[] = [];
  if (!path.length) return parts;
  let part: (typeof parts)[number] = { coords: [path[0]], under: false, portal: false, unknown: true };
  const change = (at: LngLat, under: boolean, portal: boolean) => {
    if (part.under === under) return;
    if (part.coords.length > 1 || part.coords[0][0] !== at[0] || part.coords[0][1] !== at[1]) { part.coords.push(at); parts.push(part); }
    part = under ? { coords: [at], under, portal } : { coords: [at], under, portal, unknown: true };
  };
  const inView = (a: LngLat, b: LngLat) => Math.max(a[0], b[0]) >= box[0] && Math.min(a[0], b[0]) <= box[2] && Math.max(a[1], b[1]) >= box[1] && Math.min(a[1], b[1]) <= box[3];
  for (let i = 1; i < path.length;) {
    if (!inView(path[i - 1], path[i])) { change(path[i - 1], false, false); part.coords.push(path[i++]); continue; }
    const first = i - 1;
    while (i < path.length && inView(path[i - 1], path[i])) i++;
    const { pts, cand, pick } = match(path.slice(first, i), lines, true, snapM);
    const flags = pts.map((_, j) => cand[j][pick[j]]?.tunnel);
    const gap = (j: number) => flags[j] == null && !cand[j].some((c) => !c.tunnel);
    for (let j = 1; j < flags.length; j++) {
      if (!gap(j)) continue;
      let e = j;
      while (e < flags.length && gap(e)) e++;
      if (e < flags.length && flags[j - 1] && flags[e] && (e - j) * STEP_M <= FILL_KM * 1000) flags.fill(true, j, e);
      j = e;
    }
    for (let j = 0, prev: boolean | undefined, vertex = first; j < pts.length; j++) {
      const flag = flags[j], q = pts[j];
      if (part.under !== !!flag) {
        const a = j ? pts[j - 1] : q, at: LngLat = [(a[0] + q[0]) / 2, (a[1] + q[1]) / 2];
        change(at, !!flag, prev != null && flag != null && portals.some((p) => distKm(p, at) < 0.009));
      }
      if (flag === false || cand[j].some((c) => !c.tunnel)) delete part.unknown;
      if (q === path[vertex]) { if (vertex > first) part.coords.push(q); vertex++; }
      prev = flag;
    }
  }
  if (part.coords.length > 1) parts.push(part);
  for (const p of parts) if (p.under || !p.unknown) delete p.unknown;
  return parts;
}

function match(raw: LngLat[], lines: Pick<DrawnLines, 'covers' | 'near'>, rail: boolean, railSnapM = RAIL_SNAP_M) {
  const kx = kxAt(raw[0][1]), pts: LngLat[] = [raw[0]], cum = [0];
  for (let k = 1; k < raw.length; k++) {
    const a = raw[k - 1], b = raw[k], len = distKm(a, b), n = Math.max(1, Math.ceil((len * 1000) / STEP_M));
    for (let s = 1; s <= n; s++) {
      pts.push(s === n ? b : [a[0] + ((b[0] - a[0]) * s) / n, a[1] + ((b[1] - a[1]) * s) / n]);
      cum.push(cum[cum.length - 1] + len / n);
    }
  }
  const n = pts.length, nx = new Float64Array(n), ny = new Float64Array(n);
  const cand: { o: number; lane: number; tunnel: boolean; bridge: boolean }[][] = [];
  let complete = true;
  for (let k = 0; k < n; k++) {
    const p0 = pts[Math.max(0, k - 1)], p1 = pts[Math.min(n - 1, k + 1)], q = pts[k];
    const dx = (p1[0] - p0[0]) * kx, dy = (p1[1] - p0[1]) * M_PER_DEG, dl = Math.hypot(dx, dy);
    const list: { o: number; lane: number; tunnel: boolean; bridge: boolean; d: number }[] = [];
    if (dl > 0) {
      nx[k] = dy / dl; ny[k] = -dx / dl;
      if (complete && (k % 20 === 0 || k === n - 1) && !lines.covers(q)) complete = false;
      lines.near(q, (ax, ay, bx, by, half, fl) => {
        if (!half !== rail) return;
        const r = segOffset(q, ax, ay, bx, by, kx, dx, dy, dl, MIN_COS);
        if (!r || r.d > (rail ? railSnapM : SNAP_M)) return;
        const o = r.ex * nx[k] + r.ey * ny[k], tunnel = (fl & 1) !== 0, bridge = (fl & 4) !== 0, lane = laneOf(half, fl);
        const same = list.find((c) => Math.abs(c.o - o) < 0.5 && c.tunnel === tunnel && c.bridge === bridge);
        if (!same) list.push({ o, lane, tunnel, bridge, d: r.d });
        else if (r.d < same.d) Object.assign(same, { o, lane, tunnel, bridge, d: r.d });
      });
    } else if (k) { nx[k] = nx[k - 1]; ny[k] = ny[k - 1]; }
    cand.push(list.sort((a, b) => a.d - b.d).slice(0, 4));
  }
  const cost: Float64Array[] = [], from: Int8Array[] = [], scale = rail ? RAIL_SNAP_M / railSnapM : 1;
  for (let k = 0; k < n; k++) {
    const ck = cand[k], m = ck.length + 1, c = new Float64Array(m), f = new Int8Array(m);
    for (let j = 0; j < m; j++) {
      const cj = ck[j], emit = cj ? 0.5 * Math.abs(cj.o) * scale : NONE_COST;
      if (!k) { c[j] = emit; continue; }
      const prev = cost[k - 1], cp = cand[k - 1], pm = prev.length, oj = cj ? cj.o * scale : 0, lj = cj ? levelOf(cj) : 0;
      let best = Infinity, bi = 0;
      for (let i = 0; i < pm; i++) {
        const ci = cp[i], jump = Math.abs(oj - (ci ? ci.o * scale : 0)), li = ci ? levelOf(ci) : 0;
        const climb = !rail || lj === li ? 0 : lj === 1 || li === 1 ? LEVEL : BRIDGE_LEVEL;
        const x = prev[i] + jump + (jump > 0.75 || (i === pm - 1) !== (j === m - 1) ? SWITCH : 0) + climb;
        if (x < best) { best = x; bi = i; }
      }
      c[j] = best + emit; f[j] = bi;
    }
    cost.push(c); from.push(f);
  }
  const pick = new Int8Array(n), last = cost[n - 1];
  let best = 0;
  for (let i = 1; i < last.length; i++) if (last[i] < last[best]) best = i;
  for (let k = n - 1, j = best; k >= 0; k--) { pick[k] = j; j = from[k][j]; }
  return { pts, cum, nx, ny, kx, cand, pick, complete };
}
