// ---------- How deep a tunnel runs, for the tilted map (docs/map-terrain.md) ----------
// The map's data says only where a track or a road is in a tunnel, not how deep. Tilted, a train or a ride's route in
// a tunnel is drawn under the land, at a height worked out from the ground over the tunnel and at its mouths:
//
// - A railway (or road) climbs no steeper than GRADE. So the tunnel is nowhere higher than the ground anywhere along
//   it plus GRADE times the distance from there (its envelope): through a mountain it stays near the valley floors at
//   its ends, never following the land's shape.
// - It runs at an even grade from one end to the other: at a mouth (a portal), at the ground there; at an end that is
//   no known mouth (it runs on past the way known: an underground station at the end of a line, or past the map's
//   tiles), as high as its envelope lets it.
// - Leaving a mouth, it goes down to DEPTH under that over RAMP (a city's tunnel or underground station, with both
//   mouths at street level, lies DEPTH under the street), and it keeps COVER of ground over it (under a valley).

/** The steepest a tunnel climbs (4 %: the steepest Swiss main lines; metre-gauge ones are steeper, rarely in tunnels). */
export const GRADE = 0.04;
/** How far (m) a tunnel runs under its grade line, once RAMP from its mouths. */
export const DEPTH = 12;
/** The least ground (m) over a tunnel, once RAMP from its mouths. */
export const COVER = 8;
/** How far (m) from a mouth a tunnel takes to reach its depth (a 4 % grade for DEPTH). */
export const RAMP = 300;

/**
 * A tunnel's height (m, as the map draws the ground) along it: `along` (m from its first end) and the ground `ground`
 * there (null, or 0 or less: unknown; the map has no terrain there yet, and Switzerland lies higher) at its points,
 * first end to last, and whether each end is a mouth. Gives the height at a distance along it, with the ground over
 * that point; null where nothing is known.
 */
export function tunnelProfile(along: ArrayLike<number>, ground: ArrayLike<number | null>, mouthA: boolean, mouthB: boolean): (s: number, zs: number | null) => number | null {
  const n = along.length;
  const g = (i: number) => { const z = ground[i]; return z != null && z > 0 ? z : Infinity; };
  // the envelope at each point, from those behind it (fwd) and ahead of it (bwd): between two points, the least of the
  // two carried on at GRADE (once, not over every point for every lookup)
  const fwd = new Float64Array(n), bwd = new Float64Array(n);
  for (let i = 0; i < n; i++) fwd[i] = Math.min(g(i), i ? fwd[i - 1] + GRADE * (along[i] - along[i - 1]) : Infinity);
  for (let i = n - 1; i >= 0; i--) bwd[i] = Math.min(g(i), i < n - 1 ? bwd[i + 1] + GRADE * (along[i + 1] - along[i]) : Infinity);
  if (!n || !Number.isFinite(fwd[n - 1])) return () => null;
  const envelope = (s: number) => {
    if (s <= along[0]) return bwd[0] + GRADE * (along[0] - s);
    if (s >= along[n - 1]) return fwd[n - 1] + GRADE * (s - along[n - 1]);
    let lo = 0, hi = n - 1;
    while (hi - lo > 1) { const mid = (lo + hi) >> 1; if (along[mid] <= s) lo = mid; else hi = mid; }
    return Math.min(fwd[lo] + GRADE * (s - along[lo]), bwd[hi] + GRADE * (along[hi] - s));
  };
  const okA = mouthA && Number.isFinite(g(0)), okB = mouthB && Number.isFinite(g(n - 1));
  const za = okA ? g(0) : envelope(along[0]), zb = okB ? g(n - 1) : envelope(along[n - 1]);
  const len = along[n - 1] - along[0];
  return (s, zs) => {
    const t = len > 0 ? Math.min(1, Math.max(0, (s - along[0]) / len)) : 0;
    const near = Math.min(okA ? s - along[0] : Infinity, okB ? along[n - 1] - s : Infinity);
    const ramp = Math.min(1, Math.max(0, near / RAMP));
    // the grade line, held under the envelope once away from a mouth: at a mouth it is at the ground there, even where
    // the ground just inside lies lower
    const grade = za + (zb - za) * t;
    let z = grade - ramp * Math.max(0, grade - envelope(s)) - ramp * DEPTH;
    if (zs != null && zs > 0) z = Math.min(z, zs - ramp * COVER);
    return z;
  };
}

/** Where a point of a way lies in its tunnel: the way's points and km along it, the tunnel's run of them from `from` to
 *  `to` (its mouths, where it has them: `mouthA`, `mouthB`; else the way's end), and the point's km along the way. */
export interface TunnelSpot { pts: ArrayLike<LngLat>; cum: ArrayLike<number>; from: number; to: number; mouthA: boolean; mouthB: boolean; km: number }
/** The point km along a way (`pts`, km along it `cum`, which points are in a tunnel: `tunnel`) in its tunnel; null
 *  out of one. */
export function tunnelSpot(pts: ArrayLike<LngLat>, cum: ArrayLike<number>, tunnel: ArrayLike<number>, km: number): TunnelSpot | null {
  const n = Math.min(pts.length, cum.length, tunnel.length);
  if (n < 2) return null;
  let lo = 0, hi = n - 1;
  while (lo < hi) { const mid = (lo + hi) >> 1; if (cum[mid] < km) lo = mid + 1; else hi = mid; }
  if (tunnel[lo] !== 1) return null;
  let i0 = lo, i1 = lo;
  while (i0 > 0 && tunnel[i0 - 1] === 1) i0--;
  while (i1 < n - 1 && tunnel[i1 + 1] === 1) i1++;
  // its mouths: the last point out of the tunnel before it, the first after it (none at the way's ends)
  return { pts, cum, from: Math.max(0, i0 - 1), to: Math.min(n - 1, i1 + 1), mouthA: i0 > 0, mouthB: i1 < n - 1, km };
}

/** Metres between two points (near enough for a tunnel's length). */
export function metres(p: LngLat, q: LngLat): number {
  const kx = 111320 * Math.cos(((p[1] + q[1]) / 2) * Math.PI / 180);
  return Math.hypot((q[0] - p[0]) * kx, (q[1] - p[1]) * 110540);
}

/**
 * A stretch of a way in a tunnel, in 3D: its points `coords` (from its mouth behind to its mouth ahead; `openStart`,
 * `openEnd`: no mouth known there), with a point every `step` m between, each with its height (null where nothing is
 * known). `ground` gives the ground's height at a point (null: unknown).
 */
export function tunnelLine(coords: LngLat[], openStart: boolean, openEnd: boolean, ground: (p: LngLat) => number | null,
  step = 50): { pts: LngLat[]; z: (number | null)[] } {
  const pts: LngLat[] = [], along: number[] = [];
  let d = 0;
  coords.forEach((p, i) => {
    if (i) {
      const q = coords[i - 1], len = metres(q, p), n = Math.floor(len / step);
      for (let k = 1; k <= n; k++) {
        const t = (k * step) / len;
        if (t >= 1 - 1e-6) break;
        pts.push([q[0] + (p[0] - q[0]) * t, q[1] + (p[1] - q[1]) * t]);
        along.push(d + k * step);
      }
      d += len;
    }
    pts.push(p);
    along.push(d);
  });
  const g = pts.map(ground);
  const height = tunnelProfile(along, g, !openStart, !openEnd);
  return { pts, z: pts.map((_, i) => height(along[i], g[i])) };
}
