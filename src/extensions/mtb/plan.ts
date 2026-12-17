// Which bike area a route is planned in, and from where (index.ts's plan(), and the ski add-on's), and which journeys
// its rows take a bike on; apart from the page, to be tested. (inBox: the ski router's, the same as ours: ski/index.ts
// does not load the bike router for it.)
import { inBox, type LngLat } from '../ski/route.ts';
import { Bikes } from '../../kante-api.ts';
import { sameEnds } from '../../geo.ts';

export type End = { title: string; ll: LngLat; area?: string };

/** The journeys to a lift's top station `top` (Ski there's, Ride there's rows): through the trip's via, as the list's
 *  go, unless it is at that station itself (sameEnds()), which the engine takes for the destination and refuses; then
 *  without it, its stay (`stayS`) added to the arrival there, as Ski there and Ride there do once tapped. */
export function viaToTop<V extends { lngLat: LngLat; kanteId?: string; stayS: number }>(via: V | null, top: LngLat): { via: V | null; stayS: number } {
  return via && sameEnds(via, { lngLat: top }) ? { via: null, stayS: via.stayS } : { via, stayS: 0 };
}
/** Whether the journeys to `stop`, a stop the journeys to a top station get off at (a platform can be 100 m from the
 *  lift's top), go through the via that station's journeys were planned without (viaToTop(): `dropped`): tapped, Ski
 *  there and Ride there plan to the stop itself, and set the via aside only when it is at that stop (sameEnds()). */
export const viaPastStop = (via: { lngLat: LngLat; kanteId?: string } | null, dropped: boolean, stop: LngLat) =>
  dropped && !!via && !sameEnds(via, { lngLat: stop });
type Box = [number, number, number, number];

/** The areas a route is planned in, once those named (`named`) have been asked for: `near`, those loaded (`has`, the
 *  cache now: one loaded by a retry meanwhile counts) of the ones holding the end (`at`, best first), the one tapped
 *  first (also where its box misses the end); `lost`, those not loaded. */
export function loadedThere<A>(named: A[], has: (a: A) => boolean, at: A[], tapped?: A): { near: A[]; lost: A[] } {
  const near = [tapped, ...at.filter((a) => a !== tapped)].filter((a): a is A => !!a && has(a));
  return { near, lost: named.filter((a) => !has(a)) };
}

/** The areas of `near` pickArea tries, in turn: with a start picked, those holding it alone; else those holding your
 *  position first. */
export function triedIn<A extends { b: Box }>(near: A[], start: End | null, you: LngLat | null, m: number): A[] {
  const begin = start?.ll ?? you;
  const holds = (a: A) => !!begin && inBox(begin, a.b, m);
  return start ? near.filter(holds) : [...near.filter(holds), ...near.filter((a) => !holds(a))];
}

/** For a card's button and a long press to agree with pickArea: where a route asked now starts (the start picked,
 *  else a trip's start picked in the search, else you) is `outside` the areas there (`list`, any holding it counts):
 *  the journey there; on the slopes (`on`) only from a start picked in them, or you in them with no trip from outside. */
export function startOn(list: { b: Box }[], start: LngLat | null, tripStart: LngLat | null, you: LngLat | null, m: number) {
  const held = (p: LngLat | null) => !!p && list.some((a) => inBox(p, a.b, m));
  const from = start ?? tripStart ?? you, outside = !!from && !held(from);
  return { outside, on: !outside && held(start ?? you) };
}

/** Of the areas loaded at the end (`near`, best first), the first with a way there, those holding the start (else
 *  your position) before the others. A start picked is the start: only the areas holding it are tried, never your
 *  position in its place. → null when there is no way there and an area that failed to load (`lost`) holds the
 *  start, or none loaded: the connection is to blame, not the trails. */
export function pickArea<A extends { b: Box }, R>(near: A[], lost: A[], start: End | null,
  you: LngLat | null, m: number, route: (a: A, from: LngLat) => R[]): { area: A; from: End | null; options: R[] } | null {
  const begin = start?.ll ?? you;
  const holds = (a: A) => !!begin && inBox(begin, a.b, m);
  const tries = triedIn(near, start, you, m);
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
