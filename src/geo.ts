// Geographic distance, bearing, local metre frames, polyline projection, and Web Mercator tile math.
export type Ll = readonly [lng: number, lat: number, ...rest: unknown[]] | readonly number[];
export type LngLat = [lng: number, lat: number];

const RAD = Math.PI / 180;
export const EARTH_R_M = 6371000;
export const M_PER_DEG = EARTH_R_M * RAD;
export const EQUATOR_M = 40075016.686;
export const STATION_M_PER_DEG = { lng: 111320, lat: 110540 } as const;

export const kxAt = (lat: number) => M_PER_DEG * Math.cos(lat * RAD);

export function distKm(a: Ll, b: Ll) {
  const dLat = (b[1] - a[1]) * RAD;
  const dLng = (b[0] - a[0]) * RAD;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a[1] * RAD) * Math.cos(b[1] * RAD) * Math.sin(dLng / 2) ** 2;
  return 2 * (EARTH_R_M / 1000) * Math.asin(Math.min(1, Math.sqrt(h)));
}

export const distM = (a: Ll, b: Ll) => Math.hypot((b[0] - a[0]) * kxAt((a[1] + b[1]) / 2), (b[1] - a[1]) * M_PER_DEG);

export function bearingDeg(a: Ll, b: Ll) {
  const deg = Math.atan2((b[0] - a[0]) * Math.cos(((a[1] + b[1]) / 2) * RAD), b[1] - a[1]) / RAD;
  return (deg + 360) % 360;
}

export function pathBearing(p: readonly Ll[], atEnd: boolean, m = 40): number | null {
  const n = p.length;
  const q = (i: number) => p[atEnd ? n - 1 - i : i];
  let to: Ll | undefined;
  let run = 0;
  for (let i = 1; i < n; i++) {
    const a = q(i - 1);
    const b = q(i);
    const d = distM(a, b);
    if (d > 0 && run + d >= m) {
      const t = (m - run) / d;
      to = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
      break;
    }
    run += d;
    to = b;
  }
  if (!to || !(distM(q(0), to) >= 1e-6)) return null;
  const b = bearingDeg(q(0), to);
  return atEnd ? (b + 180) % 360 : b;
}

export const offset = (p: Ll, east: number, north: number): LngLat => [p[0] + east / kxAt(p[1]), p[1] + north / M_PER_DEG];

export function boxAround(p: Ll, half: number): [w: number, s: number, e: number, n: number] {
  const dx = half / kxAt(p[1]);
  const dy = half / M_PER_DEG;
  return [p[0] - dx, p[1] - dy, p[0] + dx, p[1] + dy];
}

export interface Frame {
  readonly origin: readonly [number, number];
  readonly kx: number;
  readonly ky: number;
  toXY(p: Ll): [x: number, y: number];
  toLL(x: number, y: number): LngLat;
}

export function localFrame(origin: Ll, lngM = M_PER_DEG, latM = M_PER_DEG): Frame {
  const o: [number, number] = [origin[0], origin[1]];
  const kx = lngM * Math.cos(o[1] * RAD);
  const ky = latM;
  return { origin: o, kx, ky, toXY: (p) => [(p[0] - o[0]) * kx, (p[1] - o[1]) * ky], toLL: (x, y) => [o[0] + x / kx, o[1] + y / ky] };
}

export const stationFrame = (origin: Ll): Frame => localFrame(origin, STATION_M_PER_DEG.lng, STATION_M_PER_DEG.lat);

export function cumKm(pts: readonly Ll[]): number[] {
  const out = [0];
  for (let k = 1; k < pts.length; k++) out.push(out[k - 1] + distKm(pts[k - 1], pts[k]));
  return out;
}

export function lengthKm(pts: readonly Ll[]) {
  let km = 0;
  for (let k = 1; k < pts.length; k++) km += distKm(pts[k - 1], pts[k]);
  return km;
}

export function segAt(cum: ArrayLike<number>, km: number): number {
  let lo = 1;
  let hi = cum.length - 1;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (cum[mid] < km) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

export function pointAtKm(pts: ArrayLike<Ll>, cum: ArrayLike<number>, km: number): LngLat {
  if (pts.length < 2) return [pts[0][0], pts[0][1]];
  const k = segAt(cum, km);
  const a = pts[k - 1];
  const b = pts[k];
  const l = cum[k] - cum[k - 1];
  const t = l > 0 && km > cum[k - 1] ? Math.min(1, (km - cum[k - 1]) / l) : 0;
  return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
}

export function splitAtKm(pts: readonly Ll[], cum: ArrayLike<number>, km: number): [before: LngLat[], after: LngLat[], at: LngLat] {
  const ll = (p: Ll): LngLat => [p[0], p[1]];
  if (pts.length < 2) { const p = ll(pts[0]); return [[p], [p], p]; }
  const k = segAt(cum, km);
  const at = pointAtKm(pts, cum, km);
  return [[...pts.slice(0, k).map(ll), at], [at, ...pts.slice(k).map(ll)], at];
}

export function projectOnSeg(p: Ll, a: Ll, b: Ll): { d: number; t: number } {
  const kx = kxAt(p[1]);
  const ax = (a[0] - p[0]) * kx;
  const ay = (a[1] - p[1]) * M_PER_DEG;
  const dx = (b[0] - a[0]) * kx;
  const dy = (b[1] - a[1]) * M_PER_DEG;
  const l2 = dx * dx + dy * dy;
  const t = l2 ? Math.min(1, Math.max(0, -(ax * dx + ay * dy) / l2)) : 0;
  return { d: Math.hypot(ax + dx * t, ay + dy * t), t };
}

export function projectOnto(pts: readonly Ll[], cum: ArrayLike<number>, p: Ll, from = -Infinity): { km: number; d: number; i: number } | null {
  if (pts.length === 1) return from <= 0 ? { km: 0, d: distM(p, pts[0]), i: 0 } : null;
  let best: { km: number; d: number; i: number } | null = null;
  const kx = kxAt(p[1]);
  for (let j = 0; j < pts.length - 1; j++) {
    if (cum[j + 1] < from) continue;
    const a = pts[j];
    const b = pts[j + 1];
    const ax = (a[0] - p[0]) * kx;
    const ay = (a[1] - p[1]) * M_PER_DEG;
    const dx = (b[0] - a[0]) * kx;
    const dy = (b[1] - a[1]) * M_PER_DEG;
    const l2 = dx * dx + dy * dy;
    let t = l2 ? Math.min(1, Math.max(0, -(ax * dx + ay * dy) / l2)) : 0;
    let km = cum[j] + t * (cum[j + 1] - cum[j]);
    if (km < from) { km = from; t = cum[j + 1] > cum[j] ? (from - cum[j]) / (cum[j + 1] - cum[j]) : 0; }
    const d = Math.hypot(ax + dx * t, ay + dy * t);
    if (!best || d < best.d - 1e-9) best = { km, d, i: j };
  }
  return best;
}

export const mercX = (lng: number) => (lng + 180) / 360;
export function mercY(lat: number) {
  const s = Math.sin(lat * RAD);
  return 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI);
}

export function tileOf(p: Ll, z: number): [x: number, y: number] {
  const n = 2 ** z;
  return [Math.min(n - 1, Math.max(0, Math.floor(mercX(p[0]) * n))), Math.min(n - 1, Math.max(0, Math.floor(mercY(p[1]) * n)))];
}

export const tileKey = (p: Ll, z: number) => tileOf(p, z).join('/');

export function tilesInBox(box: readonly [number, number, number, number], z: number): string[] {
  const [x0, y0] = tileOf([box[0], box[3]], z);
  const [x1, y1] = tileOf([box[2], box[1]], z);
  const out: string[] = [];
  for (let x = x0; x <= x1; x++) for (let y = y0; y <= y1; y++) out.push(`${x}/${y}`);
  return out;
}

export const tileLng = (x: number, z: number) => (x / 2 ** z) * 360 - 180;
export const tileLat = (y: number, z: number) => Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / 2 ** z))) / RAD;
export const metresPerPixel = (lat: number, zoom: number, tileSize = 512) => (EQUATOR_M * Math.cos(lat * RAD)) / (tileSize * 2 ** zoom);
