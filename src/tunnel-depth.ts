// Tunnel and bridge vertical height profiles for the tilted 3D map (docs/map-terrain.md)
import { distM } from './geo.ts';

export const GRADE = 0.04, DEPTH = 12, COVER = 8, RAMP = 300;
const clamp01 = (v: number) => Math.min(1, Math.max(0, v));

export function tunnelProfile(
  along: ArrayLike<number>, ground: ArrayLike<number | null>, mouthA: boolean, mouthB: boolean, zMouthA?: number | null, zMouthB?: number | null,
): (s: number, zs: number | null) => number | null {
  const n = along.length;
  const setA = mouthA && zMouthA != null && zMouthA > 0 ? zMouthA : 0;
  const setB = mouthB && zMouthB != null && zMouthB > 0 ? zMouthB : 0;
  const g = (i: number) => (i === 0 && setA ? setA : i === n - 1 && setB ? setB : ground[i] != null && ground[i]! > 0 ? ground[i]! : Infinity);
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
  const mA = g(0), mB = g(n - 1), okA = mouthA && Number.isFinite(mA), okB = mouthB && Number.isFinite(mB);
  const za = okA ? mA : envelope(along[0]), zb = okB ? mB : envelope(along[n - 1]), len = along[n - 1] - along[0];
  return (s, zs) => {
    const t = len > 0 ? clamp01((s - along[0]) / len) : 0;
    const dA = okA ? s - along[0] : Infinity, dB = okB ? along[n - 1] - s : Infinity;
    const ramp = clamp01(Math.min(dA, dB) / RAMP), grade = za + (zb - za) * t;
    let z = grade - ramp * Math.max(0, grade - envelope(s)) - ramp * DEPTH;
    const lift = (set: number, d: number) => (1 - clamp01(d / RAMP)) * Math.max(0, set - (zs ?? 0));
    if (zs != null && zs > 0) z = Math.min(z, zs - ramp * COVER + Math.max(lift(setA, dA), lift(setB, dB)));
    return z;
  };
}

export function bridgeProfile(len: number, zA: number | null, zB: number | null, solidA: boolean, solidB: boolean): ((s: number) => number) | null {
  const a = zA != null && zA > 0 ? zA : Infinity, b = zB != null && zB > 0 ? zB : Infinity;
  const okA = solidA && a < Infinity, okB = solidB && b < Infinity;
  if (okA && okB) return (s) => a + (b - a) * (len > 0 ? clamp01(s / len) : 0);
  const z = okA ? a : okB ? b : Math.min(a, b);
  return z < Infinity ? () => z : null;
}

export interface TunnelSpot {
  pts: ArrayLike<LngLat>; cum: ArrayLike<number>; level: ArrayLike<number>;
  from: number; to: number; mouthA: boolean; mouthB: boolean; bridge: boolean; km: number; road?: boolean;
}

export function tunnelSpot(pts: ArrayLike<LngLat>, cum: ArrayLike<number>, level: ArrayLike<number>, km: number, at?: number): TunnelSpot | null {
  const n = Math.min(pts.length, cum.length, level.length);
  if (n < 2) return null;
  let lo = at ?? 0, hi = n - 1;
  if (at == null) {
    while (lo < hi) { const mid = (lo + hi) >> 1; if (cum[mid] < km) lo = mid + 1; else hi = mid; }
    const prev = level[lo - 1];
    if (lo > 0 && km < cum[lo] && (prev === 1 || prev === 2) && prev !== level[lo]) lo--;
  }
  const v = level[lo];
  if (v !== 1 && v !== 2) return null;
  let i0 = lo, i1 = lo;
  while (i0 > 0 && level[i0 - 1] === v) i0--;
  while (i1 < n - 1 && level[i1 + 1] === v) i1++;
  return { pts, cum, level, from: Math.max(0, i0 - 1), to: Math.min(n - 1, i1 + 1), mouthA: i0 > 0, mouthB: i1 < n - 1, bridge: v === 2, km };
}

export function tunnelLine(coords: LngLat[], openStart: boolean, openEnd: boolean, ground: (p: LngLat) => number | null, step = 50): { pts: LngLat[]; z: (number | null)[] } {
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
  const g = pts.map(ground), height = tunnelProfile(along, g, !openStart, !openEnd);
  return { pts, z: pts.map((_, i) => height(along[i], g[i])) };
}
