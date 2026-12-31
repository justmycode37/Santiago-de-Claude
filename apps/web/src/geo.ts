// Geographic distance, bearing, local metre frames, polyline projection, and Web Mercator tile math.
export type Ll = readonly [lng: number, lat: number, ...rest: unknown[]] | readonly number[];
export type LngLat = [lng: number, lat: number];
export interface Frame {
  readonly origin: readonly [number, number];
  readonly kx: number;
  readonly ky: number;
  toXY(p: Ll): [number, number];
  toLL(x: number, y: number): LngLat;
}
const RAD = Math.PI / 180,
  SAME_M = 25;
export const EARTH_R_M = 6371000,
  M_PER_DEG = EARTH_R_M * RAD,
  EQUATOR_M = 40075016.686,
  STATION_M_PER_DEG = { lng: 111320, lat: 110540 } as const;
export const clamp = (x: number, lo: number, hi: number) => Math.max(lo, Math.min(hi, x));
/** A place as the shared rules take it. */
export function latLon(p: LngLat): { lat: number; lon: number };
export function latLon(p?: LngLat | null): { lat: number; lon: number } | undefined;
export function latLon(p?: LngLat | null) {
  return p ? { lat: p[1], lon: p[0] } : undefined;
}
export const lerpLL = (a: Ll, b: Ll, t: number): LngLat => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
export const kxAt = (lat: number) => M_PER_DEG * Math.cos(lat * RAD);
export const distM = (a: Ll, b: Ll) => Math.hypot((b[0] - a[0]) * kxAt((a[1] + b[1]) / 2), (b[1] - a[1]) * M_PER_DEG);
export const offset = (p: Ll, east: number, north: number): LngLat => [
  p[0] + east / kxAt(p[1]),
  p[1] + north / M_PER_DEG,
];
export const bearingDeg = (a: Ll, b: Ll) =>
  (Math.atan2((b[0] - a[0]) * Math.cos(((a[1] + b[1]) / 2) * RAD), b[1] - a[1]) / RAD + 360) % 360;
export const distKm = (a: Ll, b: Ll) =>
  2 *
  (EARTH_R_M / 1000) *
  Math.asin(
    Math.min(
      1,
      Math.sqrt(
        Math.sin(((b[1] - a[1]) * RAD) / 2) ** 2 +
          Math.cos(a[1] * RAD) * Math.cos(b[1] * RAD) * Math.sin(((b[0] - a[0]) * RAD) / 2) ** 2,
      ),
    ),
  );
export const boxAround = (p: Ll, half: number): [w: number, s: number, e: number, n: number] =>
  ((dx, dy) => [p[0] - dx, p[1] - dy, p[0] + dx, p[1] + dy])(half / kxAt(p[1]), half / M_PER_DEG);
export const inBox = (p: Ll, [w, s, e, n]: readonly number[]) => p[0] >= w && p[0] <= e && p[1] >= s && p[1] <= n;
export const localFrame = (origin: Ll, lngM = M_PER_DEG, latM = M_PER_DEG): Frame =>
  ((o: [number, number], kx: number) => ({
    origin: o,
    kx,
    ky: latM,
    toXY: (p) => [(p[0] - o[0]) * kx, (p[1] - o[1]) * latM],
    toLL: (x, y) => [o[0] + x / kx, o[1] + y / latM],
  }))([origin[0], origin[1]], lngM * Math.cos(origin[1] * RAD));
export const stationFrame = (origin: Ll): Frame => localFrame(origin, STATION_M_PER_DEG.lng, STATION_M_PER_DEG.lat);
export function cumKm(pts: readonly Ll[]): number[] {
  let s = 0;
  return pts.length ? pts.map((p, k) => (k ? (s += distKm(pts[k - 1], p)) : 0)) : [0];
}
const cums = new WeakMap<readonly Ll[], number[]>();
/** `cumKm()` of a line asked about again and again, and never changed: kept. */
export const cumOf = (pts: readonly Ll[]): number[] => cums.get(pts) ?? cums.set(pts, cumKm(pts)).get(pts)!;
export const lengthKm = (pts: readonly Ll[]) => pts.reduce((km, p, k) => km + (k ? distKm(pts[k - 1], p) : 0), 0);
export function segAt(cum: ArrayLike<number>, km: number): number {
  let lo = 1,
    hi = cum.length - 1;
  for (let m: number; lo < hi; ) cum[(m = (lo + hi) >> 1)] < km ? (lo = m + 1) : (hi = m);
  return lo;
}
export const pointAtKm = (pts: ArrayLike<Ll>, cum: ArrayLike<number>, km: number): LngLat =>
  pts.length < 2
    ? [pts[0][0], pts[0][1]]
    : ((k) =>
        ((l) => lerpLL(pts[k - 1], pts[k], l > 0 && km > cum[k - 1] ? Math.min(1, (km - cum[k - 1]) / l) : 0))(
          cum[k] - cum[k - 1],
        ))(segAt(cum, km));
export const splitAtKm = (
  pts: readonly Ll[],
  cum: ArrayLike<number>,
  km: number,
): [before: LngLat[], after: LngLat[], at: LngLat] =>
  ((ll, at, k) =>
    pts.length < 2 ? [[at], [at], at] : [[...pts.slice(0, k).map(ll), at], [at, ...pts.slice(k).map(ll)], at])(
    (p: Ll): LngLat => [p[0], p[1]],
    pointAtKm(pts, cum, km),
    pts.length < 2 ? 0 : segAt(cum, km),
  );
const segT = (ax: number, ay: number, dx: number, dy: number, minT = 0) =>
  clamp(dx * dx + dy * dy ? -(ax * dx + ay * dy) / (dx * dx + dy * dy) : 0, minT, 1);
/** `kx`: for many segments and one `p`, worked out once. */
export function projectOnSeg(p: Ll, a: Ll, b: Ll, kx = kxAt(p[1])): { d: number; t: number } {
  const ax = (a[0] - p[0]) * kx,
    ay = (a[1] - p[1]) * M_PER_DEG,
    dx = (b[0] - a[0]) * kx,
    dy = (b[1] - a[1]) * M_PER_DEG,
    t = segT(ax, ay, dx, dy);
  return { d: Math.hypot(ax + dx * t, ay + dy * t), t };
}
export const BLOCK = 32;
const boxes = new WeakMap<readonly Ll[], Float64Array>();
/** West, south, east, north of a line asked about again and again, and never changed, then (from 4 + j / 8) of the BLOCK segments from each j-th: kept. */
export function boxesOf(pts: readonly Ll[]): Float64Array {
  const had = boxes.get(pts);
  if (had) return had;
  const b = new Float64Array(4 + 4 * Math.ceil((pts.length - 1) / BLOCK));
  const box = (at: number, i0: number, i1: number) => {
    let w = Infinity,
      s = Infinity,
      e = -Infinity,
      n = -Infinity;
    for (let i = i0; i <= i1; i++)
      [w, s, e, n] = [Math.min(w, pts[i][0]), Math.min(s, pts[i][1]), Math.max(e, pts[i][0]), Math.max(n, pts[i][1])];
    b.set([w, s, e, n], at);
  };
  box(0, 0, pts.length - 1);
  for (let k = 4, i = 0; k < b.length; k += 4, i += BLOCK) box(k, i, Math.min(i + BLOCK, pts.length - 1));
  return boxes.set(pts, b).get(pts)!;
}
/** The square of the metres from `p` to the box at `at`: nothing in it is nearer. */
export function boxD2(b: Float64Array, at: number, p: Ll, kx: number): number {
  const x = Math.max(b[at] - p[0], p[0] - b[at + 2], 0) * kx,
    y = Math.max(b[at + 1] - p[1], p[1] - b[at + 3], 0) * M_PER_DEG;
  return x * x + y * y;
}
/** `near`: `boxesOf(pts)`, for a line asked about often. The same answer, without measuring the blocks too far to hold it. */
export function projectOnto(
  pts: readonly Ll[],
  cum: ArrayLike<number>,
  p: Ll,
  from = -Infinity,
  near?: Float64Array,
): { km: number; d: number; i: number } | null {
  if (pts.length === 1) return from <= 0 ? { km: 0, d: distM(p, pts[0]), i: 0 } : null;
  const kx = kxAt(p[1]),
    last = pts.length - 1,
    skips = near && cum[last] >= 0; // (not with a point that is no place)
  let km = 0,
    d = 0,
    i = -1,
    far = Infinity;
  if (skips) {
    for (let j = BLOCK; j < last + BLOCK; j += BLOCK) {
      // no further than the nearest of the blocks' ends
      const q = pts[Math.min(j, last)],
        x = (q[0] - p[0]) * kx,
        y = (q[1] - p[1]) * M_PER_DEG;
      if (cum[Math.min(j, last)] >= from) far = Math.min(far, x * x + y * y);
    }
    far = (Math.sqrt(far) + 1e-6 + last * 1e-9) ** 2; // (each may be passed over for being only 1e-9 nearer)
  }
  for (let j = 0; j < last; j++) {
    if (skips && j % BLOCK === 0 && (cum[Math.min(j + BLOCK, last)] < from || boxD2(near, 4 + j / 8, p, kx) > far)) {
      j += BLOCK - 1;
      continue;
    }
    if (cum[j + 1] < from) continue;
    const a = pts[j],
      b = pts[j + 1],
      ax = (a[0] - p[0]) * kx,
      ay = (a[1] - p[1]) * M_PER_DEG,
      dx = (b[0] - a[0]) * kx,
      dy = (b[1] - a[1]) * M_PER_DEG;
    const span = cum[j + 1] - cum[j],
      t = segT(ax, ay, dx, dy, from > cum[j] && span > 0 ? (from - cum[j]) / span : 0),
      x = ax + dx * t,
      y = ay + dy * t;
    if (x * x + y * y > far) continue; // (hypot is slow: only for one that may be nearer)
    const m = Math.hypot(x, y);
    if (i < 0 || m < d - 1e-9) [km, d, i, far] = [Math.max(from, cum[j] + t * span), m, j, m * m * (1 + 1e-9)];
  }
  return i < 0 ? null : { km, d, i };
}
export const mercX = (lng: number) => (lng + 180) / 360;
export const mercY = (lat: number) => ((s) => 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI))(Math.sin(lat * RAD));
export const tileOf = (p: Ll, z: number): [x: number, y: number] =>
  ((n) => [clamp(Math.floor(mercX(p[0]) * n), 0, n - 1), clamp(Math.floor(mercY(p[1]) * n), 0, n - 1)])(2 ** z);
export const tileKey = (p: Ll, z: number) => tileOf(p, z).join('/');
export const tilesInBox = (box: readonly [number, number, number, number], z: number): string[] =>
  (([x0, y0], [x1, y1]) =>
    Array.from({ length: x1 - x0 + 1 }, (_, dx) =>
      Array.from({ length: y1 - y0 + 1 }, (_, dy) => `${x0 + dx}/${y0 + dy}`),
    ).flat())(tileOf([box[0], box[3]], z), tileOf([box[2], box[1]], z));
export const tileLng = (x: number, z: number) => (x / 2 ** z) * 360 - 180;
export const tileLat = (y: number, z: number) => Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / 2 ** z))) / RAD;
export const metresPerPixel = (lat: number, zoom: number, tileSize = 512) =>
  (EQUATOR_M * Math.cos(lat * RAD)) / (tileSize * 2 ** zoom);
type Place = { title?: string; lngLat: Ll; kanteId?: string };
export const sameEnds = (a: Place | null | undefined, b: Place | null | undefined) =>
  !a || !b
    ? false
    : a.kanteId?.startsWith('st:') && b.kanteId?.startsWith('st:')
      ? a.kanteId === b.kanteId
      : (!!a.kanteId && a.kanteId === b.kanteId) || distKm(a.lngLat, b.lngLat) * 1000 < SAME_M;
export const rideStopLabel = (from: string, to: string, name = to) =>
  ((c) =>
    c > 0 && to.startsWith(from.slice(0, c + 2)) && name.startsWith(from.slice(0, c + 2)) ? name.slice(c + 2) : name)(
    from.indexOf(', '),
  );
export const TWIST_DEG = 20,
  MIN_ARC_PX = 25,
  ZOOM_LOCK = 0.35,
  LOCK_DEG = 10;
export interface FingerVector {
  x: number;
  y: number;
}
export interface Twist {
  start: FingerVector;
  zoomed: boolean;
  turned?: boolean;
}
export const turnDeg = (a: FingerVector, b: FingerVector): number =>
  (Math.atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y) * 180) / Math.PI;
export const needDeg = (px: number): number => Math.min(90, Math.max(TWIST_DEG, (MIN_ARC_PX / (Math.PI * px)) * 360));
export function twistStarts(t: Twist, now: FingerVector): boolean {
  const was = Math.hypot(t.start.x, t.start.y),
    is = Math.hypot(now.x, now.y);
  if (t.zoomed || !(was > 0) || !(is > 0)) return false;
  const angle = Math.abs(turnDeg(t.start, now));
  if (angle >= needDeg(is)) return true;
  if (angle >= LOCK_DEG) t.turned = true;
  else if (!t.turned && Math.abs(Math.log2(is / was)) >= ZOOM_LOCK) t.zoomed = true;
  return false;
}
/** Metres from a place to a box round it; in it 0. */
export const boxDistance = (b: { west: number; south: number; east: number; north: number }, at: LngLat) =>
  Math.hypot(
    Math.max(b.west - at[0], 0, at[0] - b.east) * (EQUATOR_M / 360) * Math.cos(at[1] * RAD),
    Math.max(b.south - at[1], 0, at[1] - b.north) * (EQUATOR_M / 360),
  );
/** Metres east and north of a place in the measure of the map there, and back. */
export const mercatorMetres = (
  origin: LngLat,
  p: LngLat,
  m = EQUATOR_M * Math.cos(origin[1] * RAD),
): [number, number] => [(mercX(p[0]) - mercX(origin[0])) * m, -(mercY(p[1]) - mercY(origin[1])) * m];
export const mercatorLngLat = (
  origin: LngLat,
  x: number,
  y: number,
  m = EQUATOR_M * Math.cos(origin[1] * RAD),
): LngLat => [
  (mercX(origin[0]) + x / m) * 360 - 180,
  Math.atan(Math.sinh(Math.PI * (1 - 2 * (mercY(origin[1]) - y / m)))) / RAD,
];
