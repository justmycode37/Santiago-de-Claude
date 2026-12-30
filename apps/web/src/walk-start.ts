import { platformChanged, platformKey } from './station-identity.ts';
import { angDiff } from './compass.ts';
import { bearingDeg, cumKm, distM, pointAtKm, type LngLat } from './geo.ts';
import { rulesNow } from './rules.ts';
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
    platformChanged(arrival.plannedLabel, q?.label) ||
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
    platformChanged(at.plannedLabel, at.quay?.label) ||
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
    (edge.ref && q.label && platformKey(edge.ref) !== platformKey(q.label))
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
interface HillPath extends Footpath {
  facts?: { stairsUp: number; stairsDown: number; lifts: number; escalators: number; approximate: boolean };
  covered?: unknown[];
  floors?: unknown[];
}
type Hill = 'up' | 'down';
export function hillStart(
  path: HillPath,
  height: (p: LngLat) => number,
  streets: () => StreetSegment[],
): HillCue | null {
  const ask = rulesNow(),
    { coords, levels, approxTo, approxFrom, facts } = path;
  if (!ask || !facts) return null;
  const plan = ask<{ points: LngLat[]; checks: LngLat[]; bounds: [LngLat, LngLat] } | null>('slope', {
    sample: {
      coords,
      levels,
      approxTo,
      approxFrom,
      ...facts,
      mapped: !!path.net && !path.noPath && !path.approx && !facts.approximate,
      covered: !!path.covered?.length,
      floors: !!path.floors?.length,
    },
  });
  if (!plan) return null;
  const rise = ask<Hill | null>('slope', { rise: plan.points.map((p) => height(p)) });
  if (!rise) return null;
  const [[w, s], [e, n]] = plan.bounds,
    nearby = streets().filter(
      ({ a, b }) =>
        Math.min(a[0], b[0]) <= e &&
        Math.max(a[0], b[0]) >= w &&
        Math.min(a[1], b[1]) <= n &&
        Math.max(a[1], b[1]) >= s,
    ),
    cue = ask<Hill | null>('slope', { cue: { rise, checks: plan.checks, streets: nearby } });
  return cue === 'up' ? 'Walk uphill' : cue === 'down' ? 'Walk downhill' : null;
}
