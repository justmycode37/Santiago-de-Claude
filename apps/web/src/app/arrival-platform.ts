// Getting off a long train: its line ends at one point of the platform, the walk starts there, and your coach may stand 150 m further along. On that
// platform you are on the way (`toPlatform()` in tracking.ts has the same for the one a ride leaves from).
import type { JourneyRide } from '../engine-journey.ts';
import { cumOf, distKm, pointAtKm, projectOnto } from '../geo.ts';
import { AT_STOP_KM, modeOf, type JourneyStep } from './journey-steps.ts';
import { journey, tracking } from './state.ts';
import { stepLine, tripLayout, walkedPoints, type TripSnap } from './tracking.ts';

/** So far (km) past the end of its line a train's platform is taken to go on, and so near (m) its axis a walk is still on the platform. */
const AHEAD_KM = 0.2,
  SIDE_M = 30;
/** From this long before the train is there until this long after you were last on it; and so far (km) along the walk past the platform you have left it. */
const ALIGHT_MS = 5 * 60000,
  LEFT_KM = 0.03;
const rodeAt = new WeakMap<JourneyRide, number>(),
  leftIt = new WeakSet<JourneyRide>();

/** The platform a train arrives at: its axis, the last of the train's line and as far straight on, and where on it the line ends (km). A bus is no longer than what a position may be off. */
function arrivalOf(st: JourneyStep): { axis: LngLat[]; endKm: number } | null {
  if (st.type !== 'ride' || modeOf(st.s.line.category) !== 'train') return null;
  const line = stepLine(st),
    cum = cumOf(line),
    len = cum.at(-1) ?? 0,
    first = Math.max(0, len - AHEAD_KM),
    end = line.at(-1);
  const near = end && pointAtKm(line, cum, Math.max(0, len - AHEAD_KM / 2)),
    l = near ? distKm(near, end) : 0;
  if (!end || !near || l <= 0.001) return null;
  const on = AHEAD_KM / l;
  return {
    axis: [
      pointAtKm(line, cum, first)!,
      ...line.filter((_, k) => cum[k] > first),
      [end[0] + (end[0] - near[0]) * on, end[1] + (end[1] - near[1]) * on],
    ],
    endKm: len - first,
  };
}
/** The first part of the walk after it that is on its platform: the first and last of the line's points, which may be the same. */
function platformPart(walk: JourneyStep | undefined, axis: LngLat[]): [number, number] | null {
  const line = walk && (walk.type === 'walk' || walk.type === 'change') ? stepLine(walk) : [];
  if (!line.length) return null;
  const first = Math.min(walkedPoints(walk!), line.length - 1);
  let last = first;
  while (last + 1 < line.length && (projectOnto(axis, cumOf(axis), line[last + 1])?.d ?? Infinity) <= SIDE_M) last++;
  return [first, last];
}
const isFlat = (st: JourneyStep) =>
  !st.floors?.length &&
  !st.walks?.some(
    ({ facts: f, floors }) => !!floors?.length || (!!f && f.stairsUp + f.stairsDown + f.escalators + f.lifts > 0),
  );
/** You stand on the platform your train has come to, further along than its line or your walk says; null: you do not, or have been on your way from it
 *  already. `snap`: on the walk where that is nearest along the platform, once the train is due; null: there is none yet. `same`: the next train leaves
 *  from this platform too, and you are as good as at it (`AT_STOP_KM`); `flat`: no stairs or lift on the walk. */
export function onArrivalPlatform(
  s: TripSnap,
  here: LngLat,
  tol: number,
  now: number,
): { snap: TripSnap | null; d: number; same?: boolean; flat?: boolean } | null {
  const { steps } = journey,
    r = steps[s.i].type === 'ride' ? s.i : s.i - 1,
    st = steps[r];
  // (on the walk already, you do not go back to the train as you come along the platform past the end of its line)
  const isOff = s.i === r && tracking.track?.i === r + 1;
  if (
    !(s.d > 30 || isOff) ||
    st?.type !== 'ride' ||
    leftIt.has(st.s) ||
    st.t1 == null ||
    now < st.t1 - ALIGHT_MS ||
    now > Math.max(st.t1, rodeAt.get(st.s) ?? 0) + ALIGHT_MS
  )
    return null;
  const a = arrivalOf(st),
    q = a && projectOnto(a.axis, cumOf(a.axis), here, isOff ? 0 : a.endKm);
  if (!q || q.d > tol) return null;
  const part = now >= st.t1 ? platformPart(steps[r + 1], a.axis) : null;
  if (!part) return { snap: null, d: q.d };
  const line = stepLine(steps[r + 1]),
    cum = cumOf(line),
    pts = line.slice(part[0], part[1] + 1),
    on = projectOnto(pts, cumOf(pts), here)!,
    kmIn = cum[part[0]] + on.km;
  const flat = isFlat(steps[r + 1]),
    next = steps[r + 2];
  const same =
    flat &&
    part[1] === line.length - 1 &&
    next?.type === 'ride' &&
    modeOf(next.s.line.category) === 'train' &&
    cum[part[1]] - kmIn <= AT_STOP_KM;
  return { snap: { cost: on.d, d: on.d, i: r + 1, kmIn, km: tripLayout().km0[r + 1] + kmIn }, d: q.d, same, flat };
}
/** A fix on the way: when you were last on the train, and whether you have left its platform by your walk. */
export function noteArrival(s: TripSnap, now: number) {
  const { steps } = journey,
    here = steps[s.i],
    st = steps[s.i - 1];
  if (here.type === 'ride') return void rodeAt.set(here.s, now);
  if (st?.type !== 'ride' || leftIt.has(st.s)) return;
  const a = arrivalOf(st),
    part = a && platformPart(here, a.axis);
  if (part && s.kmIn > cumOf(stepLine(here))[part[1]] + LEFT_KM) leftIt.add(st.s);
}
