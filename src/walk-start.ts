// A reference the rider can actually see before getting off. The road beside
// a stop can run either way. Only a recorded platform direction can tell us
// which end is the front, and the specific service must agree on both sides.
import { angDiff } from './compass.ts';
import { bearingDeg, cumKm, distM, offset, pointAtKm, projectOnSeg, type LngLat } from './geo.ts';
import type { Fix } from './gps-filter.ts';
import { ll, Mode, QuayPrecision, type StopCall, type Trip } from './kante-api.ts';
import type { PlatformEdge } from './platform-index.ts';

interface Footpath {
  coords: LngLat[];
  net?: boolean;
  levels?: (number | null)[];
  approx?: boolean;
  noPath?: boolean;
  approxTo?: number | null;
  approxFrom?: number | null;
}

// Sample by distance, independent of the routing engine's vertex spacing.
// A straight connector, stairs or a missing section cannot give a street direction.
function startOf(path: Footpath, metres: number) {
  if (!path.net || path.noPath || path.approx || path.approxTo || path.coords.length < 2) return null;
  const points: LngLat[] = [path.coords[0]];
  let length = 0;
  if (path.levels?.[0]) return null;
  for (let i = 1; i <= (path.approxFrom ?? path.coords.length - 1) && i < path.coords.length; i++) {
    if (path.levels?.[i]) return null;
    const p = path.coords[i];
    length += distM(points[points.length - 1], p);
    points.push(p);
    if (length >= metres) {
      const km = cumKm(points);
      return (m: number) => pointAtKm(points, km, m / 1000);
    }
  }
  return null;
}

export function busExit(trip: Trip, arrival: StopCall, edges: PlatformEdge[], path: Footpath): 'front' | 'back' | null {
  if (trip.cancelled || trip.line?.mode !== Mode.BUS || arrival.skipped || arrival.plannedLabel) return null;
  const q = arrival.quay;
  if (!q?.id || q.precision !== QuayPrecision.EDGE || !q.pos || q.level) return null;
  const i = trip.calls.findIndex(c => c.seq === arrival.seq);
  const before = trip.calls[i - 1], at = trip.calls[i], after = trip.calls[i + 1];
  if (!before?.quay?.pos || !after?.quay?.pos || before.skipped || after.skipped ||
      at.skipped || at.plannedLabel || at.quay?.id !== q.id || at.quay.precision !== QuayPrecision.EDGE || !at.quay.pos) return null;
  const stop = ll(q.pos);
  const nearby = edges.filter(e => distM(e.ll, stop) <= 5);
  if (nearby.length !== 1 || distM(ll(at.quay.pos), stop) > 3) return null;
  const edge = nearby[0], bearing = edge.bearing;
  if (!edge.recordedBearing || bearing == null || !(bearing >= 0 && bearing < 360) || edge.level || (edge.ref && q.label && edge.ref !== q.label)) return null;
  const prev = ll(before.quay.pos), next = ll(after.quay.pos);
  if (distM(prev, stop) <= 40 || distM(stop, next) <= 40 ||
      Math.abs(angDiff(bearingDeg(prev, stop), bearing)) > 45 ||
      Math.abs(angDiff(bearingDeg(stop, next), bearing)) > 45) return null;

  const point = startOf(path, 17);
  if (!point || distM(edge.ll, point(0)) > 8 || distM(point(0), point(17)) < 13 || distM(point(0), point(7)) < 5) return null;
  const early = bearingDeg(point(0), point(7)), later = bearingDeg(point(0), point(17));
  const front = Math.abs(angDiff(bearing, later)) < 90;
  const axis = front ? bearing : bearing + 180;
  // Check the direction from the pole too. A small offset between the
  // recorded boarding point and the pavement can put the first turn behind us.
  if (Math.abs(angDiff(axis, bearingDeg(stop, point(7)))) > 45 ||
      Math.abs(angDiff(axis, early)) > 35 || Math.abs(angDiff(axis, later)) > 25 ||
      Math.abs(angDiff(early, later)) > 28) return null;
  return front ? 'front' : 'back';
}

// Confirm a start only after movement beyond the GPS uncertainty. Check raw
// fixes against the walk: a dot snapped onto the route cannot confirm itself.
export function continuingStraight(path: Footpath, metres: number, fixes: Fix[], now: number): boolean {
  if (metres < 12 || metres > 35 || fixes.length < 3) return false;
  const point = startOf(path, metres + 15);
  if (!point) return false;
  const z = fixes[fixes.length - 1];
  if (now - z.t > 5000 || now < z.t || distM(z.ll, point(metres)) > 7) return false;
  const course = bearingDeg(point(0), point(metres));
  for (const m of [7, metres, metres + 7, metres + 15]) {
    const a = point(Math.max(0, m - 7)), b = point(m);
    if (distM(a, b) < 6 || Math.abs(angDiff(course, bearingDeg(a, b))) > 20) return false;
  }
  let middle = false, lastDistance = 0;
  for (let i = fixes.length - 1; i >= 0; i--) {
    const f = fixes[i], age = (z.t - f.t) / 1000;
    if (age > 30 || !(f.acc > 0 && f.acc <= 10) || (f.speed != null && f.speed > 3)) return false;
    const d = distM(f.ll, z.ll);
    if (d < lastDistance - 3 || distM(f.ll, point(Math.max(0, metres - d))) > 7) return false;
    lastDistance = Math.max(lastDistance, d);
    if (d >= 4 && d <= metres - 4) { middle = true; continue; }
    if (!middle || age < 5 || d < Math.max(12, f.acc + z.acc) || distM(f.ll, point(0)) > 7) continue;
    return d / age <= 2.8 && Math.abs(angDiff(course, bearingDeg(f.ll, z.ll))) <= 25 &&
      (z.speed == null || z.speed >= .6) && (z.course == null || Math.abs(angDiff(course, z.course)) <= 35);
  }
  return false;
}

export interface StreetSegment { a: LngLat; b: LngLat; separated: boolean }
export type HillCue = 'Walk uphill' | 'Walk downhill';

// Only on an unambiguous stretch of street. Check both sides of the GPS
// estimate, including a possible start a little behind the route's first point.
// Terrain is the ground below a bridge or above a tunnel, not the walking surface.
export function hillStart(path: Footpath, height: (p: LngLat) => number, streets: () => StreetSegment[]): HillCue | null {
  const point = startOf(path, 65);
  if (!point) return null;
  const origin = point(0), course = bearingDeg(origin, point(30)), rad = course * Math.PI / 180;
  const east = Math.sin(rad), north = Math.cos(rad);
  const along = (m: number) => m < 0 ? offset(origin, m * east, m * north) : point(m);
  for (let m = 0; m < 30; m += 5) {
    const a = point(m), b = point(m + 10);
    if (distM(a, b) < 8 || Math.abs(angDiff(bearingDeg(a, b), course)) > 30) return null;
  }

  // A pronounced grade over 30 m, already evident at 17 m and still
  // going the same way at 50 m. A side slope beside a flat path doesn't count.
  const sign = Math.sign(height(point(30)) - height(origin));
  if (!sign) return null;
  for (let m = -15; m <= 15; m += 5) {
    for (const side of [0, -3, 3]) {
      const at = (d: number) => height(offset(along(m + d), side * north, -side * east));
      const h = at(0);
      if (!(sign * (at(30) - h) >= 2.4 && sign * (at(17) - h) >= .68 && sign * (at(50) - h) >= 1.5)) return null;
    }
  }

  // Require a matching street through the possible start positions and veto
  // a fork, crossing or separate level nearby, even if one arm slopes more.
  const checks = Array.from({ length: 11 }, (_, i) => along(i * 5 - 15));
  const covered = new Set<number>();
  for (const { a, b, separated } of streets()) {
    const d = projectOnSeg(origin, a, b).d;
    if (d > 73) continue;
    const angle = Math.abs(angDiff(course, bearingDeg(a, b)));
    const aligned = Math.min(angle, 180 - angle) <= 30;
    if (d <= 20 && (separated || !aligned)) return null;
    if (!aligned && !separated) continue;
    for (const [i, p] of checks.entries()) {
      if (projectOnSeg(p, a, b).d > 7) continue;
      if (separated) return null;
      covered.add(i);
    }
  }
  return covered.size === checks.length ? sign > 0 ? 'Walk uphill' : 'Walk downhill' : null;
}
