import { angDiff } from './compass.ts';
import { bearingDeg, cumKm, distM, offset, pointAtKm, projectOnSeg, type LngLat } from './geo.ts';
import type { Fix } from './gps-filter.ts';
import { ll, Mode, QuayPrecision, type StopCall, type Trip } from './kante-api.ts';
import type { PlatformEdge } from './platform-pack.ts';
interface Footpath {
  coords: LngLat[];
  net?: boolean;
  levels?: (number | null)[];
  approx?: boolean;
  noPath?: boolean;
  approxTo?: number | null;
  approxFrom?: number | null;
}
export interface StreetSegment {
  a: LngLat;
  b: LngLat;
  separated: boolean;
}
export type HillCue = 'Walk uphill' | 'Walk downhill';
const degDiff = (a: number, b: number) => Math.abs(angDiff(a, b));
function startOf(path: Footpath, metres: number) {
  if (!path.net || path.noPath || path.approx || path.approxTo || path.coords.length < 2 || path.levels?.[0])
    return null;
  const pts: LngLat[] = [path.coords[0]],
    last = Math.min(path.approxFrom ?? path.coords.length - 1, path.coords.length - 1);
  for (let i = 1, length = 0; i <= last; i++) {
    if (path.levels?.[i]) return null;
    length += distM(pts.at(-1)!, path.coords[i]);
    pts.push(path.coords[i]);
    if (length >= metres)
      return (
        (km) => (m: number) =>
          pointAtKm(pts, km, m / 1000)
      )(cumKm(pts));
  }
  return null;
}
export function busExit(trip: Trip, arrival: StopCall, edges: PlatformEdge[], path: Footpath): 'front' | 'back' | null {
  const q = arrival.quay;
  if (
    trip.cancelled ||
    trip.line?.mode !== Mode.BUS ||
    arrival.skipped ||
    arrival.plannedLabel ||
    !q?.id ||
    q.precision !== QuayPrecision.EDGE ||
    !q.pos ||
    q.level
  )
    return null;
  const i = trip.calls.findIndex((c) => c.seq === arrival.seq),
    before = trip.calls[i - 1],
    at = trip.calls[i],
    after = trip.calls[i + 1];
  if (
    !before?.quay?.pos ||
    !after?.quay?.pos ||
    before.skipped ||
    after.skipped ||
    at.skipped ||
    at.plannedLabel ||
    at.quay?.id !== q.id ||
    at.quay.precision !== QuayPrecision.EDGE ||
    !at.quay.pos
  )
    return null;
  const stop = ll(q.pos),
    nearby = edges.filter((e) => distM(e.ll, stop) <= 5);
  if (nearby.length !== 1 || distM(ll(at.quay.pos), stop) > 3) return null;
  const [edge] = nearby,
    bearing = edge.bearing;
  if (
    !edge.recordedBearing ||
    bearing == null ||
    !(bearing >= 0 && bearing < 360) ||
    edge.level ||
    (edge.ref && q.label && edge.ref !== q.label)
  )
    return null;
  const prev = ll(before.quay.pos),
    next = ll(after.quay.pos);
  if (
    distM(prev, stop) <= 40 ||
    distM(stop, next) <= 40 ||
    degDiff(bearingDeg(prev, stop), bearing) > 45 ||
    degDiff(bearingDeg(stop, next), bearing) > 45
  )
    return null;
  const point = startOf(path, 17);
  if (!point) return null;
  const p0 = point(0),
    p7 = point(7),
    p17 = point(17);
  if (distM(edge.ll, p0) > 8 || distM(p0, p17) < 13 || distM(p0, p7) < 5) return null;
  const early = bearingDeg(p0, p7),
    later = bearingDeg(p0, p17),
    front = degDiff(bearing, later) < 90,
    axis = front ? bearing : bearing + 180;
  if (
    degDiff(axis, bearingDeg(stop, p7)) > 45 ||
    degDiff(axis, early) > 35 ||
    degDiff(axis, later) > 25 ||
    degDiff(early, later) > 28
  )
    return null;
  return front ? 'front' : 'back';
}
export function continuingStraight(path: Footpath, metres: number, fixes: Fix[], now: number): boolean {
  if (metres < 12 || metres > 35 || fixes.length < 3) return false;
  const point = startOf(path, metres + 15),
    z = fixes.at(-1)!;
  if (!point || now - z.t > 5000 || now < z.t || distM(z.ll, point(metres)) > 7) return false;
  const course = bearingDeg(point(0), point(metres));
  for (const m of [7, metres, metres + 7, metres + 15]) {
    const a = point(Math.max(0, m - 7)),
      b = point(m);
    if (distM(a, b) < 6 || degDiff(course, bearingDeg(a, b)) > 20) return false;
  }
  let middle = false,
    lastDistance = 0;
  for (let i = fixes.length - 1; i >= 0; i--) {
    const f = fixes[i],
      age = (z.t - f.t) / 1000,
      d = distM(f.ll, z.ll);
    if (
      age > 30 ||
      !(f.acc > 0 && f.acc <= 10) ||
      (f.speed != null && f.speed > 3) ||
      d < lastDistance - 3 ||
      distM(f.ll, point(Math.max(0, metres - d))) > 7
    )
      return false;
    lastDistance = Math.max(lastDistance, d);
    if (d >= 4 && d <= metres - 4) middle = true;
    else if (middle && age >= 5 && d >= Math.max(12, f.acc + z.acc) && distM(f.ll, point(0)) <= 7)
      return (
        d / age <= 2.8 &&
        degDiff(course, bearingDeg(f.ll, z.ll)) <= 25 &&
        (z.speed == null || z.speed >= 0.6) &&
        (z.course == null || degDiff(course, z.course) <= 35)
      );
  }
  return false;
}
export function hillStart(
  path: Footpath,
  height: (p: LngLat) => number,
  streets: () => StreetSegment[],
): HillCue | null {
  const point = startOf(path, 65);
  if (!point) return null;
  const origin = point(0),
    course = bearingDeg(origin, point(30)),
    rad = (course * Math.PI) / 180,
    east = Math.sin(rad),
    north = Math.cos(rad);
  const along = (m: number) => (m < 0 ? offset(origin, m * east, m * north) : point(m));
  for (let m = 0; m < 30; m += 5)
    if (distM(point(m), point(m + 10)) < 8 || degDiff(bearingDeg(point(m), point(m + 10)), course) > 30) return null;
  const sign = Math.sign(height(point(30)) - height(origin));
  if (!sign) return null;
  for (let m = -15; m <= 15; m += 5)
    for (const side of [0, -3, 3]) {
      const at = (d: number) => height(offset(along(m + d), side * north, -side * east)),
        h = at(0);
      if (!(sign * (at(30) - h) >= 2.4 && sign * (at(17) - h) >= 0.68 && sign * (at(50) - h) >= 1.5)) return null;
    }
  const checks = Array.from({ length: 11 }, (_, i) => along(i * 5 - 15)),
    covered = new Set<number>();
  for (const { a, b, separated } of streets()) {
    const d = projectOnSeg(origin, a, b).d;
    if (d > 73) continue;
    const angle = degDiff(course, bearingDeg(a, b)),
      aligned = Math.min(angle, 180 - angle) <= 30;
    if (d <= 20 && (separated || !aligned)) return null;
    if (aligned || separated)
      for (const [i, p] of checks.entries())
        if (projectOnSeg(p, a, b).d <= 7) {
          if (separated) return null;
          covered.add(i);
        }
  }
  return covered.size === checks.length ? (sign > 0 ? 'Walk uphill' : 'Walk downhill') : null;
}
