// Which bike area a route is planned in, and from where (index.ts's plan()), and which journeys its rows take a bike
// on; apart from the page, to be tested.
import { inBox, type LngLat } from './route.ts';
import { Bikes } from '../../kante-api.ts';

export type End = { title: string; ll: LngLat; area?: string };

/** Of the areas loaded at the end (`near`, best first), the first with a way there, those holding the start (else
 *  your position) before the others. A start picked is the start: only the areas holding it are tried, never your
 *  position in its place. → null when there is no way there and an area that failed to load (`lost`) holds the
 *  start, or none loaded: the connection is to blame, not the trails. */
export function pickArea<A extends { b: [number, number, number, number] }, R>(near: A[], lost: A[], start: End | null,
  you: LngLat | null, m: number, route: (a: A, from: LngLat) => R[]): { area: A; from: End | null; options: R[] } | null {
  const begin = start?.ll ?? you;
  const holds = (a: A) => !!begin && inBox(begin, a.b, m);
  const tries = start ? near.filter(holds) : [...near.filter(holds), ...near.filter((a) => !holds(a))];
  let best = { area: tries[0] ?? near[0], from: start, options: [] as R[] };
  for (const a of tries) {
    const f = start ?? (you && inBox(you, a.b, m) ? { title: 'your position', ll: you } : null);
    const options = f ? route(a, f.ll) : [];
    if (a === tries[0] || options.length) best = { area: a, from: f, options };
    if (options.length) return best;
  }
  return !near.length || lost.some(holds) ? null : best;
}

/** A journey's parts as these read them (engine-journey.ts's Journey, whose module the tests do not load). */
type Parts = { parts: ({ type: 'walk' } | { type: 'ride'; legs: { bikes: Bikes }[] })[] };
/** What the timetable says about bikes on each of a journey's rides (each trip as a whole: Bikes). */
const bikes = (c: Parts) => c.parts.flatMap((p) => (p.type === 'ride' ? p.legs.map((l) => l.bikes) : []));
/** No ride the timetable marks as taking no bikes (on foot all the way: none to mark). */
export const bikesOk = (c: Parts) => !bikes(c).includes(Bikes.NONE);
/** A ride takes bikes only with a reservation. */
export const bikeReservation = (c: Parts) => bikes(c).includes(Bikes.RESERVATION);
