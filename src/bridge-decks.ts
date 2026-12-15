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

const dedupe = (pts: LngLat[]) => pts.filter((p, i) => !i || p[0] !== pts[i - 1][0] || p[1] !== pts[i - 1][1]);

/** The bridges from the pieces of them the map's tiles have (`pieces`: cut at tile edges, and where the data splits a
 *  bridge), the ends of tunnels (`tunnelEnds`), and `openAt` (whether a point is where the map's data stops: a tile
 *  edge with no tile beyond it). */
export function bridgeChains(pieces: { cls: string; pts: LngLat[] }[], tunnelEnds: LngLat[], openAt: (p: LngLat) => boolean): Bridge[] {
  const ps = pieces.map((p) => ({ cls: p.cls, pts: dedupe(p.pts) })).filter((p) => p.pts.length > 1);
  const used = ps.map(() => false);
  const meets = (q: LngLat[], p: LngLat) => distM(q[0], p) <= JOIN_M || distM(q[q.length - 1], p) <= JOIN_M;
  /** Whether piece i's end p joins no other piece. */
  const free = (i: number, p: LngLat) => ps.every((q, j) => j === i || q.cls !== ps[i].cls || !meets(q.pts, p));
  /** An unused piece of class cls with an end at p, its points from that end on (marked used); or null. */
  const next = (cls: string, p: LngLat) => {
    for (let j = 0; j < ps.length; j++) {
      if (used[j] || ps[j].cls !== cls) continue;
      const q = ps[j].pts;
      if (distM(q[0], p) <= JOIN_M) { used[j] = true; return q.slice(); }
      if (distM(q[q.length - 1], p) <= JOIN_M) { used[j] = true; return q.slice().reverse(); }
    }
    return null;
  };
  // start at a piece with an end that joins nothing (from that end), so a chain is walked from one of its ends
  const starts = ps.map((q, i) => ({ i, a: free(i, q.pts[0]), b: free(i, q.pts[q.pts.length - 1]) }));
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
    const solid = (p: LngLat) => !openAt(p) && !tunnelEnds.some((t) => distM(t, p) <= PORTAL_M);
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
