// The last sensible connection from one place to another on the evening of a day (docs/journeys.md, "The last way home").
import { KanteJourney, runs, type Journey } from './engine-journey.ts';
import { fromSwiss, nextDay, swissParts } from './swiss-time.ts';
/** `last`: null when none leaves that day. `walk`: walking all the way, where the engine offers it (short ways only). */
export interface LastConnection { last: Journey | null; walk: Journey | null }
const EVENING_H = 17, NIGHT_H = 4, DAY_ENDS = '04:00', HOME_BY = '05:00', LONGER_S = 3600;
/** The last of `list` that leaves from `from` until before `until` (s), goes, and takes at most an hour longer than the quickest. */
export function lastSensible(list: readonly Journey[], from: number, until: number): Journey | null {
  const going = list.filter(runs), takes = (j: Journey) => j.arr - j.dep, quickest = Math.min(...going.map(takes));
  return going.filter((j) => j.dep >= from && j.dep < until && takes(j) <= quickest + LONGER_S)
    .reduce<Journey | null>((a, b) => (!a || b.dep > a.dep || (b.dep === a.dep && b.transfers < a.transfers) ? b : a), null);
}
/** On the evening of the Swiss day `date` ("2027-01-15"), which goes on to 04:00. One request, seldom two. Throws as KanteJourney.plans(). */
export async function lastConnection(from: LngLat, to: { lngLat: LngLat; kanteId?: string }, date: string): Promise<LastConnection> {
  const [start, end] = [date, nextDay(date, 1)].map((d) => fromSwiss(d, DAY_ENDS) / 1000);
  const o = await KanteJourney.plans(from, to, { mode: 'arr', date: nextDay(date, 1), time: HOME_BY });
  if (!o) return { last: null, walk: null };
  let last = lastSensible(o.list, start, end);
  // (only the first ones of the next morning: the page before them)
  if (!last && o.earlier && o.list.some((j) => j.dep >= end) && await KanteJourney.more(o, 'earlier')) last = lastSensible(o.list, start, end);
  return { last, walk: o.walk };
}
/** The day whose evening it is: from 17:00 on to 04:00 the next morning; else null. */
export function eveningOf(ms: number): string | null {
  const { hour, date } = swissParts(ms);
  return hour >= EVENING_H ? date : hour < NIGHT_H ? nextDay(date, -1) : null;
}
