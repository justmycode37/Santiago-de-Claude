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
//
// A train on a bridge is at the deck's height, from the ground at its ends on solid ground (bridgeProfile); a tunnel's
// mouth at a bridge starts at the deck's height.

import { distM } from './geo.ts';

/** The steepest a tunnel climbs (4 %: the steepest Swiss main lines; metre-gauge ones are steeper, rarely in tunnels). */
export const GRADE = 0.04;
/** How far (m) a tunnel runs under its grade line, once RAMP from its mouths. */
export const DEPTH = 12;
/** The least ground (m) over a tunnel, once RAMP from its mouths. */
export const COVER = 8;
/** How far (m) from a mouth a tunnel takes to reach its depth (a 4 % grade for DEPTH). */
export const RAMP = 300;

/** A tunnel's height (m, as the map draws the ground) along it: `along` (m from its first end) and the ground `ground`
 *  there (null, or 0 or less: unknown; the map has no terrain there yet, and Switzerland lies higher) at its points,
 *  first end to last, and whether each end is a mouth (`zMouthA`, `zMouthB`: its height, where known otherwise: at a
 *  bridge, the deck's). Gives the height at a distance along it, with the ground over that point; null where nothing is
 *  known. */
export function tunnelProfile(along: ArrayLike<number>, ground: ArrayLike<number | null>, mouthA: boolean, mouthB: boolean,
  zMouthA?: number | null, zMouthB?: number | null): (s: number, zs: number | null) => number | null {
  const n = along.length;
  const setA = mouthA && zMouthA != null && zMouthA > 0 ? zMouthA : 0, setB = mouthB && zMouthB != null && zMouthB > 0 ? zMouthB : 0;
  // (a mouth set at a bridge's deck: that height, not the valley's under the bridge, so the envelope is not pulled down)
  const g = (i: number) => {
    if (i === 0 && setA) return setA;
    if (i === n - 1 && setB) return setB;
    const z = ground[i];
    return z != null && z > 0 ? z : Infinity;
  };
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
  const mA = g(0), mB = g(n - 1);
  const okA = mouthA && Number.isFinite(mA), okB = mouthB && Number.isFinite(mB);
  const za = okA ? mA : envelope(along[0]), zb = okB ? mB : envelope(along[n - 1]);
  const len = along[n - 1] - along[0];
  return (s, zs) => {
    const t = len > 0 ? Math.min(1, Math.max(0, (s - along[0]) / len)) : 0;
    const dA = okA ? s - along[0] : Infinity, dB = okB ? along[n - 1] - s : Infinity;
    const ramp = Math.min(1, Math.max(0, Math.min(dA, dB) / RAMP));
    // the grade line, held under the envelope once away from a mouth: at a mouth it is at the ground there, even where
    // the ground just inside lies lower
    const grade = za + (zb - za) * t;
    let z = grade - ramp * Math.max(0, grade - envelope(s)) - ramp * DEPTH;
    // under the ground, but leaving a mouth set over it (a bridge's deck over a valley) from that height, not the ground's
    // (each mouth's lift fades over RAMP from it: no step half way along a short tunnel)
    const lift = (set: number, d: number) => (1 - Math.min(1, Math.max(0, d) / RAMP)) * Math.max(0, set - (zs ?? 0));
    if (zs != null && zs > 0) z = Math.min(z, zs - ramp * COVER + Math.max(lift(setA, dA), lift(setB, dB)));
    return z;
  };
}

/** A bridge's deck height `s` m from its end A, over its length `len`, from the ground at its ends (`zA`, `zB`; null, or
 *  0 or less: unknown) and whether each end lies on solid ground (`solidA`, `solidB`; else at a tunnel or the way's
 *  end). Null where nothing is known. */
export function bridgeProfile(len: number, zA: number | null, zB: number | null, solidA: boolean, solidB: boolean): ((s: number) => number) | null {
  const a = zA != null && zA > 0 ? zA : Infinity, b = zB != null && zB > 0 ? zB : Infinity;
  const okA = solidA && a < Infinity, okB = solidB && b < Infinity;
  if (okA && okB) return (s) => a + (b - a) * (len > 0 ? Math.min(1, Math.max(0, s / len)) : 0);
  // one end on solid ground: flat from it (by a tunnel the coarse terrain reads the cliff over it); none: the lower end
  const z = okA ? a : okB ? b : Math.min(a, b);
  return z < Infinity ? () => z : null;
}

/** Where a point of a way lies in its tunnel or on its bridge (`bridge`): the way's points and km along it, its level
 *  per point (`level`), the run of them from `from` to `to` (its ends, where it has them: `mouthA`, `mouthB`; else the
 *  way's end), and the point's km along the way. */
export interface TunnelSpot {
  pts: ArrayLike<LngLat>; cum: ArrayLike<number>; level: ArrayLike<number>; from: number; to: number; mouthA: boolean; mouthB: boolean; bridge: boolean; km: number;
  /** A road's way (a bus's), not a railway's: on the tilted map it is on a road bridge, not a railway's. */
  road?: boolean;
}
/** The point km along a way (`pts`, km along it `cum`, each point's level `level`: 0 on the ground, 1 in a tunnel, 2 on
 *  a bridge) in its tunnel or on its bridge; null on the ground. `at`: the point itself, where known. */
export function tunnelSpot(pts: ArrayLike<LngLat>, cum: ArrayLike<number>, level: ArrayLike<number>, km: number, at?: number): TunnelSpot | null {
  const n = Math.min(pts.length, cum.length, level.length);
  if (n < 2) return null;
  let lo = at ?? 0, hi = n - 1;
  if (at == null) {
    while (lo < hi) { const mid = (lo + hi) >> 1; if (cum[mid] < km) lo = mid + 1; else hi = mid; }
    // between the last point of a run and the first of the next (or on the ground): still the run's (its heights reach
    // to that point), so where one run meets another both give the same height
    const prev = level[lo - 1];
    if (lo > 0 && km < cum[lo] && (prev === 1 || prev === 2) && prev !== level[lo]) lo--;
  }
  const v = level[lo];
  if (v !== 1 && v !== 2) return null;
  let i0 = lo, i1 = lo;
  while (i0 > 0 && level[i0 - 1] === v) i0--;
  while (i1 < n - 1 && level[i1 + 1] === v) i1++;
  // its ends: the last point out of the run before it, the first after it (none at the way's ends)
  return { pts, cum, level, from: Math.max(0, i0 - 1), to: Math.min(n - 1, i1 + 1), mouthA: i0 > 0, mouthB: i1 < n - 1, bridge: v === 2, km };
}


/** A stretch of a way in a tunnel, in 3D: its points `coords` (from its mouth behind to its mouth ahead; `openStart`,
 *  `openEnd`: no mouth known there), with a point every `step` m between, each with its height (null where nothing is
 *  known). `ground` gives the ground's height at a point (null: unknown). */
export function tunnelLine(coords: LngLat[], openStart: boolean, openEnd: boolean, ground: (p: LngLat) => number | null,
  step = 50): { pts: LngLat[]; z: (number | null)[] } {
  const pts: LngLat[] = [], along: number[] = [];
  let d = 0;
  coords.forEach((p, i) => {
    if (i) {
      const q = coords[i - 1], len = distM(q, p), n = Math.floor(len / step);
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
