import { fold } from '../../search-history.ts';
import {
  DEFAULT_PREFS,
  distM,
  inBox,
  lengthM,
  outOfService,
  RIDE_DOWN,
  REACH_M,
  skiReach,
  type Box,
  type LngLat,
  type SkiArea,
} from './route.ts';
/** A lift's valley station worth going to: `km` and `lifts` (indexes) of the area it reaches on skis. */
export interface Valley {
  lift: number;
  name: string;
  ll: LngLat;
  km: number;
  lifts: number[];
}
export interface Trip {
  dep: number;
  arr: number;
  changes: number;
}
/** How many stations are planned to (one request each), how near one a stop must be, how much later you must be able to leave for a station that reaches less, or takes more changes, to win, and how near your start one is on foot. */
export const MAX_PLANS = 5,
  STOP_M = 800,
  DOWN_KM = 1.5,
  CLOSE_MS = 10 * 60_000,
  NEAR_M = 1500;
/** What no stop in an area is named after, by the area's id: a valley, and a village a little way off. */
const ENGADIN = 'Engadin Engadine Engadina',
  ALSO: Record<string, string> = {
    'corviglia-corvatsch-furtschellas': ENGADIN,
    'diavolezza-lagalb': `${ENGADIN} Pontresina`,
    'scuol-motta-naluns': ENGADIN,
    'st-moritz-zuoz': ENGADIN,
  };
/** "St. Moritz" and "st moritz", "Hoch-Ybrig" and "Hochybrig" are the same. */
export const plain = (s: string) => fold(s).replace(/[^a-z0-9]+/g, '');
/** The areas with `text` in their name, then those with a stop whose name starts with it (Davos: Parsenn, Jakobshorn…). `stops`: their names, `plain`. */
export function findAreas<A extends { id: string; n: string; b: Box }>(
  areas: A[],
  text: string,
  stops: { n: string; at: LngLat[] }[],
): A[] {
  const q = plain(text),
    named = areas.filter((a) => plain(a.n + (ALSO[a.id] ?? '')).includes(q));
  const there = q.length < 3 ? [] : stops.flatMap((s) => (s.n.startsWith(q) ? s.at : []));
  return [...named, ...areas.filter((a) => !named.includes(a) && there.some((p) => inBox(p, a.b, 0.01)))];
}
const SURFACE = new Set(['rope_tow', 'magic_carpet']),
  DRAG = new Set(['drag_lift', 't-bar', 'j-bar', 'platter']);
const rank = (k: string) => (RIDE_DOWN.has(k) ? 0 : DRAG.has(k) ? 2 : 1);
/**
 * The stations to plan to: a lift's foot with a bus or train stop near (`stopAt`: the nearest, null: not known; none has one, as in Braunwald, up a funicular: all), that reaches at least
 * a quarter of the km of runs the best one does (a small part on its own is left out), and from which no run leads on down (unless none is left),
 * gondolas before chairs before drag lifts, those by a train station first, then the longest; the last gives way to the first one on foot from `start` when none is.
 */
export function valleys(
  area: SkiArea,
  stopAt: (p: LngLat) => { m: number; train: boolean } | null,
  max = MAX_PLANS,
  start: LngLat | null = null,
): Valley[] {
  const all = area.lifts.flatMap((l, i) =>
    l.j || SURFACE.has(l.k) || l.c.length < 2 || outOfService(l) ? [] : [{ i, l, stop: stopAt(l.c[0]) }],
  );
  const near = all.filter((x) => !x.stop || x.stop.m <= STOP_M),
    feet = near.length ? near : all;
  const reach = skiReach(
      area,
      feet.map((x) => x.l.c[0]),
      DEFAULT_PREFS,
    ),
    most = Math.max(0, ...reach.map((r) => r.km));
  const main = feet.map((x, k) => ({ ...x, ...reach[k] })).filter((x) => x.km > 0 && x.km >= most / 4),
    low = main.filter((x) => x.downKm <= DOWN_KM);
  const order = (low.length ? low : main).sort(
    (a, b) => rank(a.l.k) - rank(b.l.k) || +!!b.stop?.train - +!!a.stop?.train || lengthM(b.l.c) - lengthM(a.l.c),
  );
  const out: Valley[] = [];
  for (const { i, l, km, lifts } of order) {
    if (!out.some((o) => distM(o.ll, l.c[0]) < REACH_M)) out.push({ lift: i, name: l.n || '', ll: l.c[0], km, lifts });
  }
  const walkable = start ? out.findIndex((v) => distM(start, v.ll) <= NEAR_M) : -1;
  if (walkable >= max) out.splice(max - 1, 0, out[walkable]);
  return out.slice(0, max);
}
/** Best first: leaving latest (`soonest`: there first); of those within 10 minutes of it, the one that reaches clearly more, then with fewer changes. */
export function rankTrips<T extends { v: Valley; trip: Trip }>(list: T[], soonest = false): T[] {
  const late = (x: T) => (soonest ? x.trip.arr : -x.trip.dep),
    byTime = [...list].sort((a, b) => late(a) - late(b) || a.trip.arr - b.trip.arr);
  if (!byTime.length) return [];
  const close = byTime.filter((x) => late(x) - late(byTime[0]) <= CLOSE_MS),
    most = Math.max(...close.map((x) => x.v.km));
  const less = (x: T) => +(x.v.km < most * 0.9),
    best = [...close].sort((a, b) => less(a) - less(b) || a.trip.changes - b.trip.changes)[0];
  return [best, ...byTime.filter((x) => x !== best)];
}
/** No lift known to go up from there: its own is closed, and none as big within reach (Le Châble has two gondolas) is open. */
export const shutAt = (area: SkiArea, v: Valley, open: (boolean | null)[]): boolean =>
  open[v.lift] === false &&
  !area.lifts.some(
    (l, i) => open[i] && !l.j && rank(l.k) <= rank(area.lifts[v.lift].k) && distM(l.c[0], v.ll) <= REACH_M,
  );
type Going = { dep: number; arr: number; transfers: number };
/** The one to take (s): leaving last to be there by `by`, but not before `from` (the morning, or now); `soonest`: there first (`by`: the day's end). `walkS`: walking all the way. */
export function pickTrip<J extends Going>(
  list: readonly J[],
  walkS: number | null,
  from: number,
  by: number,
  soonest = false,
): { j: J | null; trip: Trip } | null {
  const all = list.map((j) => ({ j: j as J | null, dep: j.dep, arr: j.arr, changes: j.transfers }));
  if (walkS != null)
    all.push({ j: null, dep: soonest ? from : by - walkS, arr: soonest ? from + walkS : by, changes: 0 });
  const best = all
    .filter((x) => x.dep >= from && x.arr <= by)
    .sort((a, b) => (soonest ? a.arr - b.arr || b.dep - a.dep : b.dep - a.dep || a.arr - b.arr))[0];
  return best ? { j: best.j, trip: { dep: best.dep * 1000, arr: best.arr * 1000, changes: best.changes } } : null;
}
