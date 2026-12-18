// Geometry on the map: points as [lng, lat]. Distances, bearings, a line measured along its length, a flat local
// frame in metres, and the slippy-map tile maths. Pure, no page: the page, its workers, the add-ons and the tests in
// Node all use it. Flat (x, y) geometry with no latitude in it is in geom2d.ts.
//
// One Earth: a sphere of 6371 km. distKm() measures great circles on it; everything flat measures a degree of latitude
// as M_PER_DEG and a degree of longitude as M_PER_DEG × cos(lat). Over the few kilometres these are used for that is
// within 0.3 % of the WGS84 ellipsoid across Switzerland. Two other conventions remain, each named for what it is:
//   - the station models' frame (stations3d/SCHEMA.md), whose data was written with 111 320 × cos(lat0) m east and
//     110 540 m north a degree: stationFrame();
//   - Web Mercator, whose metres are those of the equator (EQUATOR_M): mercX(), mercY(), tileOf(), metresPerPixel().

/** [lng, lat], and whatever comes after them (a height, a level…). */
export type Ll = readonly [lng: number, lat: number, ...rest: unknown[]] | readonly number[];
export type LngLat = [lng: number, lat: number];

const RAD = Math.PI / 180;
/** The Earth's radius (m) on the sphere every distance here is measured on. */
export const EARTH_R_M = 6371000;
/** Metres a degree of latitude (and of longitude at the equator) on that sphere: 111 195. */
export const M_PER_DEG = EARTH_R_M * RAD;
/** The equator's length in Web Mercator's metres (the map's tiles and zoom levels are made of these). */
export const EQUATOR_M = 40075016.686;

/** Metres a degree of longitude at a latitude. */
export const kxAt = (lat: number) => M_PER_DEG * Math.cos(lat * RAD);

/** Great-circle km between two points. */
export function distKm(a: Ll, b: Ll) {
  const dLat = (b[1] - a[1]) * RAD, dLng = (b[0] - a[0]) * RAD;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a[1] * RAD) * Math.cos(b[1] * RAD) * Math.sin(dLng / 2) ** 2;
  return 2 * (EARTH_R_M / 1000) * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Metres between two points near each other (flat, at their mean latitude). */
export function distM(a: Ll, b: Ll) {
  return Math.hypot((b[0] - a[0]) * kxAt((a[1] + b[1]) / 2), (b[1] - a[1]) * M_PER_DEG);
}

/** Which way b lies from a: degrees clockwise from north, 0 ≤ deg < 360 (flat; 0 for the same point). */
export function bearingDeg(a: Ll, b: Ll) {
  const deg = Math.atan2((b[0] - a[0]) * Math.cos((a[1] + b[1]) / 2 * RAD), b[1] - a[1]) / RAD;
  return (deg + 360) % 360;
}

/** Which way a path runs at its start (atEnd: its end), over its first (last) `m` metres: a train's way at the
 *  platform, where the line through the stops can run off across it. Null for fewer than two distinct points. */
export function pathBearing(p: readonly Ll[], atEnd: boolean, m = 40): number | null {
  const n = p.length, q = (i: number) => p[atEnd ? n - 1 - i : i];
  // to the point m metres along it (or its far end), not past a bend beyond m to a far vertex
  let to: Ll | undefined, run = 0;
  for (let i = 1; i < n; i++) {
    const a = q(i - 1), b = q(i), d = distM(a, b);
    if (d > 0 && run + d >= m) { const t = (m - run) / d; to = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]; break; }
    run += d; to = b;
  }
  if (!to || !(distM(q(0), to) >= 1e-6)) return null;
  const b = bearingDeg(q(0), to);
  return atEnd ? (b + 180) % 360 : b;
}

/** The point `east` and `north` metres from p (flat). */
export function offset(p: Ll, east: number, north: number): LngLat {
  return [p[0] + east / kxAt(p[1]), p[1] + north / M_PER_DEG];
}

/** The box [west, south, east, north] reaching `half` metres from p each way. */
export function boxAround(p: Ll, half: number): [w: number, s: number, e: number, n: number] {
  const dx = half / kxAt(p[1]), dy = half / M_PER_DEG;
  return [p[0] - dx, p[1] - dy, p[0] + dx, p[1] + dy];
}

// ---------------------------------------------------------------- a flat local frame

/** Metres east (x) and north (y) of an origin, and back. */
export interface Frame {
  readonly origin: readonly [number, number];
  /** Metres a degree east and north. */
  readonly kx: number;
  readonly ky: number;
  toXY(p: Ll): [x: number, y: number];
  toLL(x: number, y: number): LngLat;
}

/** The flat frame around `origin`: metres a degree east `lngM` × cos(lat0), north `latM` (by default the sphere's);
 *  east before north, as everywhere here. */
export function localFrame(origin: Ll, lngM = M_PER_DEG, latM = M_PER_DEG): Frame {
  const o: [number, number] = [origin[0], origin[1]], kx = lngM * Math.cos(o[1] * RAD), ky = latM;
  return {
    origin: o, kx, ky,
    toXY: (p) => [(p[0] - o[0]) * kx, (p[1] - o[1]) * ky],
    toLL: (x, y) => [o[0] + x / kx, o[1] + y / ky],
  };
}

/** The station models' convention (stations3d/SCHEMA.md, tools/build_platforms.py): metres a degree east at the
 *  equator, and north. Their x/y data were written with these, so they are read with them too. */
export const STATION_M_PER_DEG = { lng: 111320, lat: 110540 } as const;
/** A station model's frame around its `origin`: x = (lng − lng0) × 111 320 × cos(lat0), y = (lat − lat0) × 110 540. */
export const stationFrame = (origin: Ll): Frame => localFrame(origin, STATION_M_PER_DEG.lng, STATION_M_PER_DEG.lat);

// ---------------------------------------------------------------- a line measured along its length (km)

/** A line's cumulative lengths (km): cum[k] from its start to point k ([0] for a line with no points, so its last
 *  entry is always the length). */
export function cumKm(pts: readonly Ll[]): number[] {
  const out = [0];
  for (let k = 1; k < pts.length; k++) out.push(out[k - 1] + distKm(pts[k - 1], pts[k]));
  return out;
}

/** A line's length (km). */
export function lengthKm(pts: readonly Ll[]) {
  let km = 0;
  for (let k = 1; k < pts.length; k++) km += distKm(pts[k - 1], pts[k]);
  return km;
}

/** The segment (from point k − 1 to k, 1 ≤ k ≤ n − 1) holding km along a line measured as `cum`: the first that
 *  reaches it (binary search; the first or last segment where km lies before or past the line). */
export function segAt(cum: ArrayLike<number>, km: number): number {
  let lo = 1, hi = cum.length - 1;
  while (lo < hi) { const mid = (lo + hi) >> 1; if (cum[mid] < km) lo = mid + 1; else hi = mid; }
  return lo;
}

/** The point km along a line measured as `cum` (clamped to the line). The line must have a point. */
export function pointAtKm(pts: ArrayLike<Ll>, cum: ArrayLike<number>, km: number): LngLat {
  if (pts.length < 2) return [pts[0][0], pts[0][1]];
  const k = segAt(cum, km), a = pts[k - 1], b = pts[k], l = cum[k] - cum[k - 1];
  const t = l > 0 && km > cum[k - 1] ? Math.min(1, (km - cum[k - 1]) / l) : 0; // (NaN: the start)
  return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
}

/** A line cut at km along it (clamped): the part before, ending at the cut, and the part after, starting there. The
 *  line must have a point. */
export function splitAtKm(pts: readonly Ll[], cum: ArrayLike<number>, km: number): [before: LngLat[], after: LngLat[], at: LngLat] {
  const ll = (p: Ll): LngLat => [p[0], p[1]];
  if (pts.length < 2) { const p = ll(pts[0]); return [[p], [p], p]; }
  const k = segAt(cum, km), at = pointAtKm(pts, cum, km);
  return [[...pts.slice(0, k).map(ll), at], [at, ...pts.slice(k).map(ll)], at];
}

/** Where p lies off the segment a→b: metres from it, and how far along it (0…1) its nearest point is (flat, in
 *  metres at p's latitude). */
export function projectOnSeg(p: Ll, a: Ll, b: Ll): { d: number; t: number } {
  const kx = kxAt(p[1]), ky = M_PER_DEG;
  const ax = (a[0] - p[0]) * kx, ay = (a[1] - p[1]) * ky, dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * ky;
  const l2 = dx * dx + dy * dy, t = l2 ? Math.min(1, Math.max(0, -(ax * dx + ay * dy) / l2)) : 0;
  return { d: Math.hypot(ax + dx * t, ay + dy * t), t };
}

/** Where p lies along a line measured as `cum`: km along it and metres off it, at its nearest point; i: that point's
 *  segment (from point i to i + 1). Only from km `from` on, when given (a line that passes the same place twice).
 *  null for a line with no points. */
export function projectOnto(pts: readonly Ll[], cum: ArrayLike<number>, p: Ll, from = -Infinity): { km: number; d: number; i: number } | null {
  if (pts.length === 1) return from <= 0 ? { km: 0, d: distM(p, pts[0]), i: 0 } : null;
  let best: { km: number; d: number; i: number } | null = null;
  const kx = kxAt(p[1]), ky = M_PER_DEG;
  for (let j = 0; j < pts.length - 1; j++) {
    if (cum[j + 1] < from) continue;
    const a = pts[j], b = pts[j + 1];
    const ax = (a[0] - p[0]) * kx, ay = (a[1] - p[1]) * ky, dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * ky;
    const l2 = dx * dx + dy * dy;
    let t = l2 ? Math.min(1, Math.max(0, -(ax * dx + ay * dy) / l2)) : 0, km = cum[j] + t * (cum[j + 1] - cum[j]);
    if (km < from) { km = from; t = cum[j + 1] > cum[j] ? (from - cum[j]) / (cum[j + 1] - cum[j]) : 0; }
    const d = Math.hypot(ax + dx * t, ay + dy * t);
    if (!best || d < best.d - 1e-9) best = { km, d, i: j };
  }
  return best;
}

// ---------------------------------------------------------------- Web Mercator and its tiles

/** A longitude's and a latitude's place across the Web Mercator world, 0…1 (west to east, north to south). */
export const mercX = (lng: number) => (lng + 180) / 360;
export function mercY(lat: number) {
  const s = Math.sin(lat * RAD);
  return 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI);
}

/** The tile (x, y) at zoom z a point is in. */
export function tileOf(p: Ll, z: number): [x: number, y: number] {
  const n = 2 ** z;
  const x = Math.floor(mercX(p[0]) * n), y = Math.floor(mercY(p[1]) * n);
  return [Math.min(n - 1, Math.max(0, x)), Math.min(n - 1, Math.max(0, y))];
}

/** The tile at zoom z a point is in, as "x/y". */
export const tileKey = (p: Ll, z: number) => tileOf(p, z).join('/');

/** The tiles at zoom z a box [west, south, east, north] touches, as "x/y". */
export function tilesInBox(box: readonly [number, number, number, number], z: number): string[] {
  const [x0, y0] = tileOf([box[0], box[3]], z), [x1, y1] = tileOf([box[2], box[1]], z), out: string[] = [];
  for (let x = x0; x <= x1; x++) for (let y = y0; y <= y1; y++) out.push(x + '/' + y);
  return out;
}

/** The west edge's longitude and the north edge's latitude of tile column x and row y at zoom z. */
export const tileLng = (x: number, z: number) => x / 2 ** z * 360 - 180;
export const tileLat = (y: number, z: number) => Math.atan(Math.sinh(Math.PI * (1 - 2 * y / 2 ** z))) / RAD;

/** Metres a screen pixel covers at a latitude, at a map zoom (`tileSize`: the tiles' pixels, MapLibre's are 512). */
export function metresPerPixel(lat: number, zoom: number, tileSize = 512) {
  return EQUATOR_M * Math.cos(lat * RAD) / (tileSize * 2 ** zoom);
}

// The same place at both ends makes no trip (trip-ends.ts, a '#r=' link: shared-journey.ts, the add-ons' lift tops):
// the same stop or place of the engine, or two points a few metres apart (two stations by their ids alone: two of
// them side by side are two places, as the engine has them)
const SAME_M = 25;
type Place = { title?: string; lngLat: Ll; kanteId?: string };
export function sameEnds(a: Place | null | undefined, b: Place | null | undefined) {
  if (!a || !b) return false;
  if (a.kanteId?.startsWith('st:') && b.kanteId?.startsWith('st:')) return a.kanteId === b.kanteId;
  return (!!a.kanteId && a.kanteId === b.kanteId) || distKm(a.lngLat, b.lngLat) * 1000 < SAME_M;
}
/** The very same place: the same stop or place of the engine, or the same point (a link's 6 decimals apart at most),
 *  not one a few metres off (across a fence, a place beside it). A station is that station alone, by its id (two
 *  stations may share a point: a lift's valley and top station). */
export function samePlace(a: Place | null | undefined, b: Place | null | undefined) {
  if (!a || !b) return false;
  if (a.kanteId?.startsWith('st:') || b.kanteId?.startsWith('st:')) return a.kanteId === b.kanteId;
  return (!!a.kanteId && a.kanteId === b.kanteId) || distKm(a.lngLat, b.lngLat) < 0.0005;
}
