// Tunnel and bridge vertical height profiles for the tilted 3D map (docs/map-terrain.md)
import { distM, segAt } from './geo.ts';
export const GRADE = 0.04, DEPTH = 12, COVER = 8, RAMP = 300;
const clamp01 = (v: number) => Math.min(1, Math.max(0, v)), pos = (v?: number | null) => (v != null && v > 0 ? v : 0);
export function tunnelProfile(along: ArrayLike<number>, ground: ArrayLike<number | null>, mouthA: boolean, mouthB: boolean,
  zMouthA?: number | null, zMouthB?: number | null): (s: number, zs: number | null) => number | null {
  const n = along.length, setA = mouthA ? pos(zMouthA) : 0, setB = mouthB ? pos(zMouthB) : 0;
  const g = (i: number) => (!i && setA) || (i === n - 1 && setB) || pos(ground[i]) || Infinity;
  const fwd = new Float64Array(n), bwd = new Float64Array(n);
  for (let i = 0; i < n; i++) fwd[i] = Math.min(g(i), i ? fwd[i - 1] + GRADE * (along[i] - along[i - 1]) : Infinity);
  for (let i = n - 1; i >= 0; i--) bwd[i] = Math.min(g(i), i < n - 1 ? bwd[i + 1] + GRADE * (along[i + 1] - along[i]) : Infinity);
  if (!n || !Number.isFinite(fwd[n - 1])) return () => null;
  const env = (s: number, hi = s > along[0] && s < along[n - 1] ? segAt(along, s) : 1) =>
    s <= along[0] ? bwd[0] + GRADE * (along[0] - s) : s >= along[n - 1] ? fwd[n - 1] + GRADE * (s - along[n - 1])
      : Math.min(fwd[hi - 1] + GRADE * (s - along[hi - 1]), bwd[hi] + GRADE * (along[hi] - s));
  const mA = g(0), mB = g(n - 1), okA = mouthA && Number.isFinite(mA), okB = mouthB && Number.isFinite(mB);
  const za = okA ? mA : env(along[0]), zb = okB ? mB : env(along[n - 1]), len = along[n - 1] - along[0];
  return (s, zs) => {
    const dA = okA ? s - along[0] : Infinity, dB = okB ? along[n - 1] - s : Infinity, ramp = clamp01(Math.min(dA, dB) / RAMP);
    const grade = za + (zb - za) * (len > 0 ? clamp01((s - along[0]) / len) : 0), z = grade - ramp * (Math.max(0, grade - env(s)) + DEPTH);
    return zs != null && zs > 0 ? Math.min(z, zs - ramp * COVER
      + Math.max((1 - clamp01(dA / RAMP)) * Math.max(0, setA - zs), (1 - clamp01(dB / RAMP)) * Math.max(0, setB - zs))) : z;
  };
}
export function bridgeProfile(len: number, zA: number | null, zB: number | null, solidA: boolean, solidB: boolean): ((s: number) => number) | null {
  const a = pos(zA) || Infinity, b = pos(zB) || Infinity, okA = solidA && a < Infinity, okB = solidB && b < Infinity;
  const z = okA ? a : okB ? b : Math.min(a, b);
  return okA && okB ? (s) => a + (b - a) * (len > 0 ? clamp01(s / len) : 0) : z < Infinity ? () => z : null;
}
export interface TunnelSpot { pts: ArrayLike<LngLat>; cum: ArrayLike<number>; level: ArrayLike<number>;
  from: number; to: number; mouthA: boolean; mouthB: boolean; bridge: boolean; km: number; road?: boolean; }
export function tunnelSpot(pts: ArrayLike<LngLat>, cum: ArrayLike<number>, level: ArrayLike<number>, km: number, at?: number): TunnelSpot | null {
  const n = Math.min(pts.length, cum.length, level.length);
  if (n < 2) return null;
  let lo = at ?? (km <= cum[0] ? 0 : Math.min(n - 1, segAt(cum, km)));
  if (at == null && lo > 0 && km < cum[lo] && (level[lo - 1] === 1 || level[lo - 1] === 2) && level[lo - 1] !== level[lo]) lo--;
  const v = level[lo];
  if (v !== 1 && v !== 2) return null;
  let i0 = lo, i1 = lo;
  while (i0 > 0 && level[i0 - 1] === v) i0--;
  while (i1 < n - 1 && level[i1 + 1] === v) i1++;
  return { pts, cum, level, from: Math.max(0, i0 - 1), to: Math.min(n - 1, i1 + 1), mouthA: i0 > 0, mouthB: i1 < n - 1, bridge: v === 2, km };
}
export function tunnelLine(coords: LngLat[], openStart: boolean, openEnd: boolean, ground: (p: LngLat) => number | null, step = 50): { pts: LngLat[]; z: (number | null)[] } {
  const pts: LngLat[] = [], along: number[] = [];
  for (let i = 0, d = 0; i < coords.length; i++) {
    const p = coords[i], q = coords[i - 1], len = i ? distM(q, p) : 0;
    for (let k = 1, t; len && (t = (k * step) / len) < 1 - 1e-6; k++)
      pts.push([q[0] + (p[0] - q[0]) * t, q[1] + (p[1] - q[1]) * t]) && along.push(d + k * step);
    pts.push(p) && along.push((d += len));
  }
  const g = pts.map(ground), height = tunnelProfile(along, g, !openStart, !openEnd);
  return { pts, z: pts.map((_, i) => height(along[i], g[i])) };
}
