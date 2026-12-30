// What live data takes from a ride since it was planned: the ride itself, or your stop on it (the header, the ride's card, alarms, notices, spoken news).
import type { JourneyRide } from '../engine-journey.ts';
import { saidOf } from '../said.ts';
import { isOff } from './journey-notes.ts';

export type RideTrouble = 'cancelled' | 'from' | 'to';
/** Confirmed by the follower. Keep the evidence across temporary loss of GPS. */
export const ridden = new WeakSet<JourneyRide>();
/** Your stop on it that is left out now: where you get on (not once you are on board), else where you get off. */
export const skippedStop = (s: JourneyRide, said = saidOf(s)): 'from' | 'to' | null =>
  !ridden.has(s) && said?.board?.leftOut ? 'from' : said?.alight?.leftOut ? 'to' : null;
/** By what was heard last, however long ago (`isOff`), without a signal too. */
export const rideTrouble = (s: JourneyRide): RideTrouble | null => (isOff(s) ? 'cancelled' : skippedStop(s));
