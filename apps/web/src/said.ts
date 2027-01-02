// What the engine says of a journey by the times known last (docs/journeys.md, "The engine says it"). Whatever shows a ride or a change asks here:
// nobody else works out what is cancelled, left out, tight or missed. Nothing is said of a journey put together here, or of another vehicle than planned, until the engine is asked.
import type { Journey, JourneyRide } from './engine-journey.ts';
import type { JourneySaid, SaidChange, SaidRide } from './kante-api.ts';

const OF = new WeakMap<object, { of: Journey; rides: JourneyRide[]; n: number }>();
/** `j` says this now: from the plan, or brought up to date. */
export function hear(j: Journey): Journey {
  const rides = j.parts.filter((p): p is JourneyRide => p.type === 'ride');
  if (j.said?.leave) rides.forEach((r, n) => OF.set(r, { of: j, rides, n }));
  return j;
}
/** So many milliseconds later than planned one leaves for this ride, the first (less than 0: earlier). undefined: not said. */
export const saidLeaveBy = (r: object): number | undefined =>
  ((o) => (o?.of.said ? o.of.said.leave * 1000 - o.of.t0 : undefined))(OF.get(r));
/** All of the journey this ride is in. */
export const saidWith = (r: object | null | undefined): JourneySaid | undefined => (r ? OF.get(r)?.of.said : undefined);
/** Nothing is said of a vehicle that they are on instead of the planned one, until the engine has been asked again. */
export const saidOf = (r: object): SaidRide | undefined =>
  saidWith(r)?.rides.find((x) => x.firstLeg === (r as JourneyRide).first);
/** The change to this ride from the one before. */
export const saidChange = (r: object): SaidChange | undefined => {
  const o = OF.get(r);
  if (!o?.n || !saidOf(r) || !saidOf(o.rides[o.n - 1])) return;
  const c = o.of.said!.changes[o.n - 1];
  return c?.level ? c : undefined; // (none: nothing is known of it yet)
};
/** The first ride's delay where it is worth a word in a list, in minutes (less than 0: early), else 0. */
export const saidLate = (r: object | null | undefined): number => saidWith(r)?.lateMin ?? 0;
