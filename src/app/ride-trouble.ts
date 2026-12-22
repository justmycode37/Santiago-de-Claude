// What live data takes from a ride since it was planned: the ride itself, or your stop on it (the header, the ride's card, alarms, notices, spoken news).
import type { JourneyRide } from '../engine-journey.ts';
import type { Trip } from '../kante-api.ts';
import { nowMs } from '../now.ts';
import { journey, tracking } from './state.ts';

export type RideTrouble = 'cancelled' | 'from' | 'to';
/** On it: by GPS (a fix of the last 20 s), or else by its departure time. */
function aboard(s: JourneyRide) {
  const i = journey.steps.findIndex((st) => st.type === 'ride' && st.s === s), t = tracking.track;
  if (i < 0 || nowMs() < (journey.steps[i].t0 ?? 0)) return false;
  return !t || t.off || Date.now() - tracking.fixAt > 20000 || t.i > i || (t.i === i && t.kmIn >= 0.05);
}
/** Your stop on it that is left out now: where you get on (not once you are on board), else where you get off. */
export const skippedStop = (s: JourneyRide): 'from' | 'to' | null => (s.from.skipped && !aboard(s) ? 'from' : s.to.skipped ? 'to' : null);
export const rideTrouble = (s: JourneyRide, trip: (n: number) => Trip | null | undefined = (n) => s.live[n]?.trip): RideTrouble | null =>
  (s.legs.some((l, n) => l.cancelled || trip(n)?.cancelled) ? 'cancelled' : skippedStop(s));
