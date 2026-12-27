// What live data takes from a ride since it was planned: the ride itself, or your stop on it (the header, the ride's card, alarms, notices, spoken news).
import type { JourneyRide } from '../engine-journey.ts';
import { nowMs } from '../now.ts';
import { movedOff } from './journey-steps.ts';
import { journey, tracking } from './state.ts';

export type RideTrouble = 'cancelled' | 'from' | 'to';
const ridden = new WeakSet<JourneyRide>();
/** On it: a fresh fix has shown you past the stop you get on (kept when GPS is lost later); its departure time alone proves nothing. */
function aboard(s: JourneyRide) {
  const i = journey.steps.findIndex((st) => st.type === 'ride' && st.s === s), st = journey.steps[i], t = tracking.track;
  if (st?.type === 'ride' && t && !t.off && nowMs() >= (st.t0 ?? 0) && Date.now() - tracking.fixAt <= 20000 && (t.i > i || (t.i === i && movedOff(st, t.kmIn)))) ridden.add(s);
  return ridden.has(s);
}
/** Your stop on it that is left out now: where you get on (not once you are on board), else where you get off. */
export const skippedStop = (s: JourneyRide): 'from' | 'to' | null => (!aboard(s) && s.from.skipped ? 'from' : s.to.skipped ? 'to' : null);
/** By what was heard last, however long ago: a cancellation stays until a newer answer says otherwise, without a signal too. */
export const rideTrouble = (s: JourneyRide): RideTrouble | null =>
  (s.legs.some((l, n) => l.cancelled || s.live[n]?.trip?.cancelled) ? 'cancelled' : skippedStop(s));
