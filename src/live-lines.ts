// The lines the base map draws (swisstopo's rails and roads, src/vector-lines.ts), for the live vehicles on the map:
// a bus is laid onto the road the map draws (its way from the engine runs within a metre or two of it, OpenStreetMap
// against swisstopo's own survey) and keeps to its lane there; a vehicle on rails is drawn dashed where its track
// runs in a tunnel. Pure (no DOM): Node tests and tools use it as the page does.
//
// Laying a way onto the drawn roads (layRoad): every few metres along it, the drawn roads beside it running its way
// are candidates, each as a sideways offset; one is chosen for the whole way at once (as a map matcher does: Viterbi
// over the samples), so the bus stays on the road it is on and changes only where that road ends or turns off; and
// where it does change, it moves across gradually (a lane change over some 20 m), never in a step. The laid way keeps
// the engine's way's length as its measure, so a vehicle a share of the way along is as far along on it as on the
// engine's way, whichever part of the way was sent (`hopSpan`).
import type { TileLine } from './vector-lines.ts';

/** A way as drawn: its points and, per point, km along the engine's way; per point, whether it is in a tunnel. */
export interface LaidLine { pts: LngLat[]; cum: number[]; tunnel: Uint8Array | null; complete: boolean }

const CELL = 0.0005; // about 38 × 55 m
const cellKey = (x: number, y: number) => x * 65536 + y;
/** The road classes a bus is laid onto, and half their drawn width (metres, as the base map draws them at zoom 18). */
export const ROAD_HALF: Record<string, number> = {
  motorway: 3.6, trunk: 3.5, primary: 3.2, secondary: 3.0, tertiary: 2.8, minor: 2.55, service: 2.55, busway: 2.55,
  track: 1.2, path: 1.2, footway: 1.2,
};
export const ROAD_CLASSES = new Set(Object.keys(ROAD_HALF));
export const RAIL_CLASSES = new Set(['rail', 'transit']);

/** The drawn lines of some tiles, by cells: segments as [lon, lat] pairs, each with its class, tunnel and one way. */
export class DrawnLines {
  private cells = new Map<number, number[]>();
  private xy: number[] = []; // ax, ay, bx, by per segment
  private half: number[] = []; // per segment: half the drawn width (roads), 0 on rails
  private flags: number[] = []; // per segment: 1 tunnel, 2 one way
  /** Tiles taken in ("x/y" at zoom 14). */
  readonly tiles = new Set<string>();
  get size() { return this.half.length; }
  /** Takes in a tile's lines (once per tile). */
  add(tile: string, lines: TileLine[]) {
    if (this.tiles.has(tile)) return;
    this.tiles.add(tile);
    for (const l of lines) {
      const half = ROAD_HALF[l.cls] || 0, fl = (l.tunnel ? 1 : 0) | (l.oneway ? 2 : 0);
      for (let k = 1; k < l.pts.length; k++) {
        const a = l.pts[k - 1], b = l.pts[k], i = this.half.length;
        if (a[0] === b[0] && a[1] === b[1]) continue;
        this.xy.push(a[0], a[1], b[0], b[1]);
        this.half.push(half);
        this.flags.push(fl);
        // the cells along it, half a cell at a time (near() looks in those round a point too): not all of its box, which
        // for a long straight piece of a coarser tile (a tunnel kilometres long) would be tens of thousands of cells
        const steps = Math.max(1, Math.ceil((Math.max(Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1])) / CELL) * 2));
        let last = NaN;
        for (let s = 0; s <= steps; s++) {
          const key = cellKey(Math.floor((a[0] + ((b[0] - a[0]) * s) / steps) / CELL), Math.floor((a[1] + ((b[1] - a[1]) * s) / steps) / CELL));
          if (key === last) continue;
          last = key;
          const list = this.cells.get(key);
          if (list) list.push(i); else this.cells.set(key, [i]);
        }
      }
    }
  }
  /** Whether the tile with point p (zoom 14) has been taken in. */
  covers(p: LngLat): boolean { return this.tiles.has(tileKey(p)); }
  /** Calls f with each segment in the cells around p (a segment can come more than once). */
  near(p: LngLat, f: (ax: number, ay: number, bx: number, by: number, half: number, flags: number) => void) {
    const cx = Math.floor(p[0] / CELL), cy = Math.floor(p[1] / CELL), xy = this.xy;
    for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) {
      const list = this.cells.get(cellKey(x, y));
      if (list) for (const i of list) f(xy[4 * i], xy[4 * i + 1], xy[4 * i + 2], xy[4 * i + 3], this.half[i], this.flags[i]);
    }
  }
  /**
   * Whether the drawn line nearest p (within `within` metres) running the way from `a` to `b` (within 45°: not one it
   * crosses, over or under it) runs in a tunnel.
   */
  tunnelAt(p: LngLat, a: LngLat, b: LngLat, within = 8): boolean {
    const kx = 111320 * Math.cos((p[1] * Math.PI) / 180), ky = 110540;
    const dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * ky, dl = Math.hypot(dx, dy);
    let best = within, tunnel = false;
    this.near(p, (ax, ay, bx, by, _h, fl) => {
      const sx = (bx - ax) * kx, sy = (by - ay) * ky, l2 = sx * sx + sy * sy;
      if (dl > 0 && l2 > 0 && Math.abs(sx * dx + sy * dy) < 0.7 * Math.sqrt(l2) * dl) return;
      const u = l2 ? Math.max(0, Math.min(1, ((p[0] - ax) * kx * sx + (p[1] - ay) * ky * sy) / l2)) : 0;
      const d = Math.hypot((ax - p[0]) * kx + u * sx, (ay - p[1]) * ky + u * sy);
      if (d < best) { best = d; tunnel = (fl & 1) !== 0; }
    });
    return tunnel;
  }
}
/** The zoom 14 tile with point p, as "x/y". */
export function tileKey(p: LngLat): string {
  const n = 16384, s = Math.sin((p[1] * Math.PI) / 180);
  return Math.floor(((p[0] + 180) / 360) * n) + '/' + Math.floor((0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)) * n);
}

function distKm(a: LngLat, b: LngLat) {
  const R = 6371, r = Math.PI / 180, dLat = (b[1] - a[1]) * r, dLng = (b[0] - a[0]) * r;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a[1] * r) * Math.cos(b[1] * r) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}

const STEP_M = 5; // a sample every 5 m along the way
const SNAP_M = 6; // drawn roads further off than this are not the one it is on
const RAIL_SNAP_M = 4; // …drawn rails (the engine's run within 1.3 m of them, nearly always)
/** The longest stretch (km) by no drawn track between two in a tunnel that is taken to be in the tunnel too. */
export const FILL_KM = 3;
const MIN_COS = Math.cos((35 * Math.PI) / 180); // …nor one crossing it
const NONE_COST = 10; // staying on the engine's way where a drawn road is near: only to stay on the road it is on
const SWITCH = 2.5; // changing to another road (or off the drawn ones)
const LEVEL = 30; // a way on rails going into or out of a tunnel (as dear as some 60 m on a track 1 m further off)
const SLOPE = 0.25; // moving across at most 25 cm per metre along (a lane's width over some 12 m)
const BUS_HALF_W = 1.275, LANE_MARGIN = 0.25, LANE_MAX = 1.0;
/**
 * How far right of a drawn road's middle a bus keeps: to its side (two passing each other on a wide road do not overlap),
 * well within what is drawn; in the middle of a one-way road.
 */
const laneOf = (half: number, flags: number) => ((flags & 2) || !half ? 0 : Math.max(0, Math.min(LANE_MAX, half - BUS_HALF_W - LANE_MARGIN)));

/**
 * A road vehicle's way (the engine's, [lon, lat]) laid onto the drawn roads, in its lane. `complete`: every tile it
 * crosses was in `lines` (else lay it again when they are).
 */
export function layRoad(raw: LngLat[], lines: DrawnLines): LaidLine {
  const { pts, cum, nx, ny, kx, ky, cand, pick, complete } = match(raw, lines, false);
  const n = pts.length;
  // the offset to draw at each sample: the road's middle plus its lane; changes spread over SLOPE (forwards and
  // backwards, averaged: centred on where it changes)
  const want = new Float64Array(n), tunnel = new Uint8Array(n);
  let any = false;
  for (let k = 0; k < n; k++) {
    const c = cand[k][pick[k]];
    if (c) { want[k] = c.o + c.lane; tunnel[k] = c.tunnel ? 1 : 0; any = true; }
  }
  if (!any) return { pts: raw, cum: rawCum(raw), tunnel: null, complete };
  const fw = new Float64Array(n), bw = new Float64Array(n);
  for (let k = 0; k < n; k++) {
    const step = k ? (cum[k] - cum[k - 1]) * 1000 * SLOPE : 0;
    fw[k] = k ? Math.max(fw[k - 1] - step, Math.min(fw[k - 1] + step, want[k])) : want[k];
  }
  for (let k = n - 1; k >= 0; k--) {
    const step = k < n - 1 ? (cum[k + 1] - cum[k]) * 1000 * SLOPE : 0;
    bw[k] = k < n - 1 ? Math.max(bw[k + 1] - step, Math.min(bw[k + 1] + step, want[k])) : want[k];
  }
  const out: LngLat[] = pts.map((q, k) => {
    const o = (fw[k] + bw[k]) / 2;
    return [q[0] + (nx[k] * o) / kx, q[1] + (ny[k] * o) / ky];
  });
  roundCorners(out);
  return { pts: out, cum, tunnel: tunnel.some((x) => x) ? tunnel : null, complete };
}

/**
 * Where a way on rails (the engine's) runs in a tunnel, by the drawn rails it runs on: per sample (km along it, every
 * 5 m), the tunnel flag of the drawn track it is matched to as a whole (Viterbi: it stays on one track, so a tunnel
 * beside or under it does not make it flicker). `complete` as for layRoad.
 */
export function railTunnels(raw: LngLat[], lines: DrawnLines): { cum: number[]; tunnel: Uint8Array; complete: boolean } {
  const { cum, cand, pick, complete } = match(raw, lines, true);
  const tunnel = new Uint8Array(cum.length);
  for (let k = 0; k < cum.length; k++) { const c = cand[k][pick[k]]; tunnel[k] = c && c.tunnel ? 1 : 0; }
  return { cum, tunnel, complete };
}

/** Ends where the map joins an open track to a tunnel. The two ends can differ by a
 *  tile coordinate after quantization (about a decimetre at Stettbach). */
export function railPortals(tracks: TileLine[]): LngLat[] {
  const open = new Map<number, LngLat[]>();
  for (const t of tracks) if (!t.tunnel) for (const p of [t.pts[0], t.pts[t.pts.length - 1]]) {
    const key = cellKey(Math.floor(p[0] / CELL), Math.floor(p[1] / CELL)), ends = open.get(key);
    if (ends) ends.push(p); else open.set(key, [p]);
  }
  const joined = (p: LngLat) => {
    const cx = Math.floor(p[0] / CELL), cy = Math.floor(p[1] / CELL);
    for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) {
      if (open.get(cellKey(x, y))?.some(q => distKm(p, q) < .001)) return true;
    }
    return false;
  };
  return tracks.filter(t => t.tunnel).flatMap(t => [t.pts[0], t.pts[t.pts.length - 1]].filter(joined));
}

/** The selected ride, in the loaded part of the base map. An unmatched sample can end the
 *  shading, but only a change between two matched tracks can put a portal on the map. */
export function rideTunnelParts(path: LngLat[], lines: Pick<DrawnLines, 'covers' | 'near'>, box: number[], portals: LngLat[], snapM = RAIL_SNAP_M) {
  // (`unknown`: a part out of a tunnel only because none of it lies by a drawn track: none matched, or out of the
  // tiles; journey-map.ts puts one between two parts in a tunnel into the tunnel)
  const parts: { coords: LngLat[]; under: boolean; portal: boolean; unknown?: boolean }[] = [];
  if (!path.length) return parts;
  let part: (typeof parts)[number] = { coords: [path[0]], under: false, portal: false, unknown: true };
  const change = (at: LngLat, under: boolean, portal: boolean) => {
    if (part.under === under) return;
    const start = part.coords[0];
    if (part.coords.length > 1 || start[0] !== at[0] || start[1] !== at[1]) {
      part.coords.push(at); parts.push(part);
    }
    part = under ? { coords: [at], under, portal } : { coords: [at], under, portal, unknown: true };
  };
  const inView = (a: LngLat, b: LngLat) => Math.max(a[0], b[0]) >= box[0] && Math.min(a[0], b[0]) <= box[2]
    && Math.max(a[1], b[1]) >= box[1] && Math.min(a[1], b[1]) <= box[3];
  for (let i = 1; i < path.length;) {
    if (!inView(path[i - 1], path[i])) { change(path[i - 1], false, false); part.coords.push(path[i++]); continue; }
    const first = i - 1;
    while (i < path.length && inView(path[i - 1], path[i])) i++;
    const { pts, cand, pick } = match(path.slice(first, i), lines, true, snapM);
    // samples by no drawn track (none near, or only tunnels) between two in a tunnel, for up to FILL_KM, are in it
    // too: a coarser tile's line (zoom 11–13, for a tilted view from afar) strays from the way, and a tunnel cut in two
    // would come up to the land in between. Not where a track out of a tunnel is near: that is a stretch out of it
    const flags = pts.map((_, j) => cand[j][pick[j]]?.tunnel);
    const open = (j: number) => flags[j] == null && !cand[j].some((c) => !c.tunnel);
    for (let j = 1; j < flags.length; j++) {
      if (!open(j)) continue;
      let e = j;
      while (e < flags.length && open(e)) e++;
      if (e < flags.length && flags[j - 1] && flags[e] && (e - j) * STEP_M <= FILL_KM * 1000) flags.fill(true, j, e);
      j = e;
    }
    let previous: boolean | undefined;
    let vertex = first;
    for (let j = 0; j < pts.length; j++) {
      const flag = flags[j], q = pts[j];
      if (part.under !== !!flag) {
        const a = j ? pts[j - 1] : q;
        const at: LngLat = [(a[0] + q[0]) / 2, (a[1] + q[1]) / 2];
        change(at, !!flag, previous != null && flag != null && portals.some(p => distKm(p, at) < .009));
      }
      if (flag === false || cand[j].some((c) => !c.tunnel)) delete part.unknown;
      // match retains the original vertices; keep only these and the boundaries.
      if (q === path[vertex]) { if (vertex > first) part.coords.push(q); vertex++; }
      previous = flag;
    }
  }
  if (part.coords.length > 1) parts.push(part);
  for (const p of parts) if (p.under || !p.unknown) delete p.unknown;
  return parts;
}

// A way matched to the drawn lines (roads, or rails: those with no width): its samples, their normals, the candidates
// at each (offsets to the right of the way) and the one chosen for each (Viterbi; past the last candidate: none)
function match(raw: LngLat[], lines: Pick<DrawnLines, 'covers' | 'near'>, rail: boolean, railSnapM = RAIL_SNAP_M) {
  // the samples: the way's points, and every STEP_M between; km along it
  const kx = 111320 * Math.cos((raw[0][1] * Math.PI) / 180), ky = 110540;
  const pts: LngLat[] = [raw[0]], cum = [0];
  for (let k = 1; k < raw.length; k++) {
    const a = raw[k - 1], b = raw[k], len = distKm(a, b), n = Math.max(1, Math.ceil((len * 1000) / STEP_M));
    for (let s = 1; s <= n; s++) {
      pts.push(s === n ? b : [a[0] + ((b[0] - a[0]) * s) / n, a[1] + ((b[1] - a[1]) * s) / n]);
      cum.push(cum[cum.length - 1] + len / n);
    }
  }
  const n = pts.length;
  // per sample: its right-hand normal (planar metres, x east, y north) and the candidates as offsets along it
  const nx = new Float64Array(n), ny = new Float64Array(n);
  const cand: { o: number; lane: number; tunnel: boolean }[][] = [];
  let complete = true;
  for (let k = 0; k < n; k++) {
    const p0 = pts[Math.max(0, k - 1)], p1 = pts[Math.min(n - 1, k + 1)], q = pts[k];
    const dx = (p1[0] - p0[0]) * kx, dy = (p1[1] - p0[1]) * ky, dl = Math.hypot(dx, dy);
    const list: { o: number; lane: number; tunnel: boolean; d: number }[] = [];
    if (dl > 0) {
      nx[k] = dy / dl; ny[k] = -dx / dl;
      if (complete && (k % 20 === 0 || k === n - 1) && !lines.covers(q)) complete = false; // (every 100 m: a tile is 1.6 km)
      lines.near(q, (ax, ay, bx, by, half, fl) => {
        if (!half !== rail) return;
        const sx = (bx - ax) * kx, sy = (by - ay) * ky, sl = Math.hypot(sx, sy);
        if (!sl || Math.abs((sx * dx + sy * dy) / (sl * dl)) < MIN_COS) return;
        const t = Math.max(0, Math.min(1, ((q[0] - ax) * kx * sx + (q[1] - ay) * ky * sy) / (sl * sl)));
        const ex = (ax - q[0]) * kx + t * sx, ey = (ay - q[1]) * ky + t * sy, d = Math.hypot(ex, ey);
        if (d > (rail ? railSnapM : SNAP_M)) return;
        // the road's middle as an offset to the right of the way (along it, the nearest point is beside the sample)
        const o = ex * nx[k] + ey * ny[k];
        // one way roads drawn twice (a carriageway each way) come once, the same line from two tiles once
        // (not a tunnel under a track or road: kept apart from it)
        const same = list.find((c) => Math.abs(c.o - o) < 0.5 && c.tunnel === ((fl & 1) !== 0));
        const lane = laneOf(half, fl);
        if (!same) list.push({ o, lane, tunnel: (fl & 1) !== 0, d });
        else if (d < same.d) Object.assign(same, { o, lane, tunnel: (fl & 1) !== 0, d });
      });
    } else if (k) { nx[k] = nx[k - 1]; ny[k] = ny[k - 1]; }
    list.sort((a, b) => a.d - b.d);
    cand.push(list.slice(0, 4));
  }
  // Viterbi: state j < cand[k].length is that road, the last state the engine's way (offset 0)
  const cost: Float64Array[] = [], from: Int8Array[] = [];
  // (offsets counted against the snap: a coarser tile's track 25 m off with a snap of 30 m is as near as one 3 m off
  // with the usual 4 m)
  const scale = rail ? RAIL_SNAP_M / railSnapM : 1;
  const emit = (k: number, j: number) => (j < cand[k].length ? 0.5 * Math.abs(cand[k][j].o) * scale : NONE_COST);
  const off = (k: number, j: number) => (j < cand[k].length ? cand[k][j].o * scale : 0);
  const under = (k: number, j: number) => j < cand[k].length && cand[k][j].tunnel;
  for (let k = 0; k < n; k++) {
    const m = cand[k].length + 1, c = new Float64Array(m), f = new Int8Array(m);
    for (let j = 0; j < m; j++) {
      if (!k) { c[j] = emit(k, j); continue; }
      const prev = cost[k - 1], pm = prev.length;
      let best = Infinity, bi = 0;
      for (let i = 0; i < pm; i++) {
        const jump = Math.abs(off(k, j) - off(k - 1, i)), noneSwap = (i === pm - 1) !== (j === m - 1);
        // (into or out of a tunnel: only where the track it is on does: a tunnel under or beside it is not taken)
        const level = rail && under(k, j) !== under(k - 1, i) ? LEVEL : 0;
        const x = prev[i] + jump + (jump > 0.75 || noneSwap ? SWITCH : 0) + level;
        if (x < best) { best = x; bi = i; }
      }
      c[j] = best + emit(k, j);
      f[j] = bi;
    }
    cost.push(c);
    from.push(f);
  }
  const pick = new Int8Array(n);
  {
    const last = cost[n - 1];
    let j = 0;
    for (let i = 1; i < last.length; i++) if (last[i] < last[j]) j = i;
    for (let k = n - 1; k >= 0; k--) { pick[k] = j; j = from[k][j]; }
  }
  return { pts, cum, nx, ny, kx, ky, cand, pick, complete };
}
/**
 * A road's corners as a bus drives them: rounded (a way turning at one point, as mapped, turns over some metres), so
 * its rigid parts swing round the corner instead of across it. In place; the ends stay.
 */
const ROUND_PASSES = 2;
function roundCorners(pts: LngLat[]) {
  const n = pts.length;
  if (n < 3) return;
  const x = pts.map((p) => p[0]), y = pts.map((p) => p[1]);
  for (let pass = 0; pass < ROUND_PASSES; pass++) {
    let px = x[0], py = y[0];
    for (let k = 1; k < n - 1; k++) {
      const cx = x[k], cy = y[k];
      x[k] = (px + 2 * cx + x[k + 1]) / 4;
      y[k] = (py + 2 * cy + y[k + 1]) / 4;
      px = cx; py = cy;
    }
  }
  for (let k = 1; k < n - 1; k++) pts[k] = [x[k], y[k]];
}
function rawCum(pts: LngLat[]): number[] {
  const cum = [0];
  for (let k = 1; k < pts.length; k++) cum.push(cum[k - 1] + distKm(pts[k - 1], pts[k]));
  return cum;
}
