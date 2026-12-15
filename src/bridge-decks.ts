// ---------- The base map's bridges, whole, for the tilted map (docs/map-terrain.md) ----------
// The map's tiles hold a bridge in pieces: cut at each tile's edge, and wherever its data splits it (a switch, a change
// of name). Tilted, a bridge is drawn in 3D at its deck's height, worked out from the ground at its ends; so its pieces
// are joined into the whole bridge first, end to end, and each end is known to lie on solid ground or not (at a
// tunnel's mouth, or where the map's data stops: its height there is not the ground's). Pure: Node tests use it.

import { distM, kxAt, M_PER_DEG } from './geo.ts';
export { clipToBox } from './vector-lines.ts';

/** A whole bridge of the base map: its class, its points [lon, lat] from end A to end B, metres along it at each point,
 *  whether each end lies on solid ground (else at a tunnel's mouth, or where the map's data stops), and its box [w, s, e, n]. */
export interface Bridge {
  cls: string; pts: LngLat[]; along: number[]; solidA: boolean; solidB: boolean; box: [number, number, number, number];
  /** Its deck's real height at each point (m, about over the sea, as swissTLM3D's 3D tiles give it: bridges/), where known. */
  real?: Float64Array | null;
  /** How it is built (OpenStreetMap's bridge:structure, by way of bridges/), where known. */
  structure?: Structure;
  /** The group of bridges it is one deck with (groupBridges: its carriageways, tram tracks and footways side by side),
   *  only where there are two or more: its longest (the spine, whose deck they all take), all of them, and the
   *  structure most of those known have. */
  group?: { spine: Bridge; members: Bridge[]; structure?: Structure };
  /** Grouped: metres its deck is widened on each side, so it meets its nearest neighbour. */
  widen?: number;
}
/** How a bridge is built: over arches, on beams (and piers), a truss, hung from cables over towers, or stayed by them. */
export type Structure = 'arch' | 'beam' | 'truss' | 'suspension' | 'cable-stayed';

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

/** A line nearestBridge can look along: its points, metres along it at each, its box [w, s, e, n]. */
type Line = { pts: LngLat[]; along: number[]; box: [number, number, number, number] };

/** The bridge (or real bridge) nearest p within `within` m whose piece there runs the way from a to b (within 45°: not one it crosses),
 *  and how far (m) along it p lies (its projection onto that piece, clamped to the bridge). Null: none. */
export function nearestBridge<B extends Line>(bridges: B[], p: LngLat, a: LngLat, b: LngLat, within = 8): { bridge: B; s: number } | null {
  const kx = kxAt(p[1]), ky = M_PER_DEG;
  const dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * ky, dl = Math.hypot(dx, dy);
  const padX = within / kx, padY = within / ky;
  let best = within, found: { bridge: B; s: number } | null = null;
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

// ---- Real deck heights (bridges/, tools/build_bridges.py) ----

/** A bridge of bridges/: its id, its class (rail, road, other), how it is built where known, its deck's centre line on
 *  top (pts, and metres along it), its deck's height there (h, m, about over the sea), and its box. */
export interface RealBridge extends Line { i: number; c: string; s?: Structure; h: number[] }
/** A tile file of bridges/ (12-<x>-<y>.json): each bridge's points as ints, the first lon·1e6, lat·1e6, h·10, each
 *  further point as the differences of those three from the one before. */
export interface RealBridgeFile { bridges: { i: number; c: string; s?: Structure; p: number[] }[] }

/** The real bridges of a tile file of bridges/ (those with fewer than 2 points left out). */
export function decodeBridges(file: RealBridgeFile): RealBridge[] {
  const out: RealBridge[] = [];
  for (const { i, c, s, p } of file.bridges) {
    const pts: LngLat[] = [], h: number[] = [], along = [0];
    let x = 0, y = 0, z = 0;
    for (let k = 0; k + 2 < p.length; k += 3) {
      x += p[k]; y += p[k + 1]; z += p[k + 2];
      pts.push([x / 1e6, y / 1e6]); h.push(z / 10);
      if (pts.length > 1) along.push(along[along.length - 1] + distM(pts[pts.length - 2], pts[pts.length - 1]));
    }
    if (pts.length < 2) continue;
    const xs = pts.map((q) => q[0]), ys = pts.map((q) => q[1]);
    out.push({ i, c, ...(s ? { s } : {}), pts, h, along, box: [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)] });
  }
  return out;
}

const MATCH_M = 6; // a point of a bridge this close (m) to a real bridge running its way is on it
const MATCH_SHARE = 0.7; // the share of a bridge's points (its ends counted) that must be on real ones for it to take their heights

/** y at x along (xs ascending), clamped to its ends. */
export function interp(xs: ArrayLike<number>, ys: ArrayLike<number>, x: number): number {
  const n = xs.length - 1;
  if (x <= xs[0]) return ys[0];
  if (x >= xs[n]) return ys[n];
  let k = 1;
  while (xs[k] < x) k++;
  const t = xs[k] > xs[k - 1] ? (x - xs[k - 1]) / (xs[k] - xs[k - 1]) : 0;
  return ys[k - 1] + (ys[k] - ys[k - 1]) * t;
}

/** Gives a bridge of the base map its real deck heights (`real`, per point) and how it is built (`structure`), from
 *  the real bridges near it: each of its points takes the height of the nearest real bridge within MATCH_M running
 *  its way there; if at least MATCH_SHARE of its points do, the others take theirs from those along it (past the last
 *  one, its height), else it gets none (real null). Its structure: the one the real bridges under at least half its
 *  points share, if any. */
export function matchReal(bridge: Bridge, reals: RealBridge[]): void {
  const { pts, along } = bridge, n = pts.length - 1;
  const at: number[] = [], hs: number[] = [], by = new Map<Structure, number>();
  // (a railway's bridge is not a road's, nor a road's a railway's; a tram's may be either)
  const rail = bridge.cls === 'rail';
  if (bridge.cls !== 'transit') reals = reals.filter((r) => (r.c === 'rail') === rail);
  for (let k = 0; k <= n; k++) {
    const hit = reals.length ? nearestBridge(reals, pts[k], pts[Math.max(0, k - 1)], pts[Math.min(n, k + 1)], MATCH_M) : null;
    if (!hit) continue;
    at.push(along[k]); hs.push(interp(hit.bridge.along, hit.bridge.h, hit.s));
    if (hit.bridge.s) by.set(hit.bridge.s, (by.get(hit.bridge.s) ?? 0) + 1);
  }
  if (at.length < MATCH_SHARE * (n + 1)) { bridge.real = null; bridge.structure = undefined; return; }
  bridge.real = Float64Array.from(along, (s) => interp(at, hs, s));
  bridge.structure = [...by].find(([, c]) => c >= (n + 1) / 2)?.[0];
}
