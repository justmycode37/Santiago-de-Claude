// ---------- The base map's bridges, whole, for the tilted map (docs/map-terrain.md) ----------
// The map's tiles hold a bridge in pieces: cut at each tile's edge, and wherever its data splits it (a switch, a change
// of name). Tilted, a bridge is drawn in 3D at its deck's height, worked out from the ground at its ends; so its pieces
// are joined into the whole bridge first, end to end, and each end is known to lie on solid ground or not (at a
// tunnel's mouth, or where the map's data stops: its height there is not the ground's). Pure: Node tests use it.

import { distM, kxAt, M_PER_DEG } from './geo.ts';
export { clipToBox } from './vector-lines.ts';

/** A whole bridge of the base map: its class, its points [lon, lat] from end A to end B, metres along it at each point,
 *  whether each end lies on solid ground (else at a tunnel's mouth, or where the map's data stops), and its box [w, s, e, n]. */
export interface Bridge { cls: string; pts: LngLat[]; along: number[]; solidA: boolean; solidB: boolean; box: [number, number, number, number] }

const JOIN_M = 1; // pieces whose ends are this close (m) are one bridge (cut at a tile's edge, they meet exactly)
const PORTAL_M = 3; // a bridge's end this close (m) to a tunnel's end is at its mouth
const CELL = 0.00005; // the cells the ends are kept in (degrees: some 4 m, more than PORTAL_M)

const dedupe = (pts: LngLat[]) => pts.filter((p, i) => !i || p[0] !== pts[i - 1][0] || p[1] !== pts[i - 1][1]);

/** The bridges from the pieces of them the map's tiles have (`pieces`: cut at tile edges, and where the data splits a
 *  bridge), the ends of tunnels (`tunnelEnds`), and `openAt` (whether a point is where the map's data stops: a tile
 *  edge with no tile beyond it). An end where another bridge's piece ends too (a switch, a ramp, a change of class on
 *  the bridge) is no solid ground either: the ground there is the valley's under the deck. */
export function bridgeChains(pieces: { cls: string; pts: LngLat[] }[], tunnelEnds: LngLat[], openAt: (p: LngLat) => boolean): Bridge[] {
  // the pieces' ends (piece × 2 + 0 at its first, + 1 at its last) and the tunnels' ends, by cells of about 4 m (a city's
  // hundreds of pieces: not each against each)
  const cells = new Map<number, number[]>(), tunnels = new Map<number, LngLat[]>();
  const key = (x: number, y: number) => x * 4194304 + y;
  const add = <T>(m: Map<number, T[]>, p: LngLat, v: T) => {
    const k = key(Math.floor(p[0] / CELL), Math.floor(p[1] / CELL)), l = m.get(k);
    if (l) l.push(v); else m.set(k, [v]);
  };
  const around = <T>(m: Map<number, T[]>, p: LngLat, f: (v: T) => void) => {
    const cx = Math.floor(p[0] / CELL), cy = Math.floor(p[1] / CELL);
    for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) m.get(key(x, y))?.forEach(f);
  };
  // a piece along a tile's edge is in the tiles on both sides: kept once (shortcut: only a piece the same in both,
  // not one that runs on into one of them; upgrade if half-drawn doubles show up)
  const same = (a: LngLat[], b: LngLat[]) => a.length === b.length &&
    (a.every((p, k) => distM(p, b[k]) <= JOIN_M) || a.every((p, k) => distM(p, b[b.length - 1 - k]) <= JOIN_M));
  const ps: { cls: string; pts: LngLat[] }[] = [], firsts = new Map<number, number[]>();
  for (const p of pieces) {
    const q = { cls: p.cls, pts: dedupe(p.pts) };
    if (q.pts.length < 2) continue;
    let twice = false;
    for (const end of [q.pts[0], q.pts[q.pts.length - 1]]) around(firsts, end, (j) => { twice ||= ps[j].cls === q.cls && same(ps[j].pts, q.pts); });
    if (twice) continue;
    add(firsts, q.pts[0], ps.length);
    ps.push(q);
  }
  const used = ps.map(() => false);
  const endOf = (e: number) => { const q = ps[e >> 1].pts; return e & 1 ? q[q.length - 1] : q[0]; };
  ps.forEach((q, i) => { add(cells, q.pts[0], 2 * i); add(cells, q.pts[q.pts.length - 1], 2 * i + 1); });
  for (const t of tunnelEnds) add(tunnels, t, t);
  /** How many pieces' ends (of class cls, or any) lie at p, other than piece i's. */
  const ends = (p: LngLat, i: number, cls?: string) => {
    let n = 0;
    around(cells, p, (e) => { if (e >> 1 !== i && (!cls || ps[e >> 1].cls === cls) && distM(endOf(e), p) <= JOIN_M) n++; });
    return n;
  };
  /** An unused piece of class cls with an end at p (its nearest), its points from that end on (marked used); or null. */
  const next = (cls: string, p: LngLat) => {
    let best = -1, bd = JOIN_M;
    around(cells, p, (e) => {
      const d = distM(endOf(e), p);
      if (!used[e >> 1] && ps[e >> 1].cls === cls && d <= bd) { best = e; bd = d; }
    });
    if (best < 0) return null;
    used[best >> 1] = true;
    const q = ps[best >> 1].pts.slice();
    return best & 1 ? q.reverse() : q;
  };
  // start at a piece with an end that joins nothing (from that end), so a chain is walked from one of its ends
  const starts = ps.map((q, i) => ({ i, a: !ends(q.pts[0], i, q.cls), b: !ends(q.pts[q.pts.length - 1], i, q.cls) }));
  starts.sort((x, y) => +(y.a || y.b) - +(x.a || x.b));
  const out: Bridge[] = [];
  for (const { i, a, b } of starts) {
    if (used[i]) continue;
    used[i] = true;
    const { cls } = ps[i];
    let pts = !a && b ? ps[i].pts.slice().reverse() : ps[i].pts.slice();
    for (let n; (n = next(cls, pts[pts.length - 1])); ) pts.push(...n);
    for (let n; (n = next(cls, pts[0])); ) pts.unshift(...n.reverse());
    pts = dedupe(pts);
    const along = [0];
    for (let k = 1; k < pts.length; k++) along.push(along[k - 1] + distM(pts[k - 1], pts[k]));
    const solid = (p: LngLat) => {
      if (openAt(p) || ends(p, -1) > 1) return false;
      let tunnel = false;
      around(tunnels, p, (t) => { tunnel ||= distM(t, p) <= PORTAL_M; });
      return !tunnel;
    };
    const xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]);
    out.push({ cls, pts, along, solidA: solid(pts[0]), solidB: solid(pts[pts.length - 1]),
      box: [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)] });
  }
  return out;
}

/** The bridge nearest p within `within` m whose piece there runs the way from a to b (within 45°: not one it crosses),
 *  and how far (m) along it p lies (its projection onto that piece, clamped to the bridge). Null: none. */
export function nearestBridge(bridges: Bridge[], p: LngLat, a: LngLat, b: LngLat, within = 8): { bridge: Bridge; s: number } | null {
  const kx = kxAt(p[1]), ky = M_PER_DEG;
  const dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * ky, dl = Math.hypot(dx, dy);
  const padX = within / kx, padY = within / ky;
  let best = within, found: { bridge: Bridge; s: number } | null = null;
  for (const bridge of bridges) {
    const [w, s, e, n] = bridge.box;
    if (p[0] < w - padX || p[0] > e + padX || p[1] < s - padY || p[1] > n + padY) continue;
    const { pts, along } = bridge;
    for (let k = 1; k < pts.length; k++) {
      const [ax, ay] = pts[k - 1], [bx, by] = pts[k];
      const sx = (bx - ax) * kx, sy = (by - ay) * ky, l2 = sx * sx + sy * sy;
      if (dl > 0 && l2 > 0 && Math.abs(sx * dx + sy * dy) < 0.7 * Math.sqrt(l2) * dl) continue;
      const u = l2 ? Math.max(0, Math.min(1, ((p[0] - ax) * kx * sx + (p[1] - ay) * ky * sy) / l2)) : 0;
      const d = Math.hypot((ax - p[0]) * kx + u * sx, (ay - p[1]) * ky + u * sy);
      if (d < best) { best = d; found = { bridge, s: along[k - 1] + u * (along[k] - along[k - 1]) }; }
    }
  }
  return found;
}
