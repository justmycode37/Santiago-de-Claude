// The last sensible connection from one place to another on the evening of a day (docs/journeys.md, "The last way home").
import { KanteJourney, rideLegs, runs, type Journey } from './engine-journey.ts';
import { fromSwiss, nextDay, swissParts } from './swiss-time.ts';
/** `last`: null when none leaves that day. `walk`: walking all the way, where the engine offers it (short ways only). */
export interface LastConnection {
  last: Journey | null;
  walk: Journey | null;
}
const EVENING_H = 17,
  NIGHT_H = 4,
  DAY_ENDS = '04:00',
  HOME_BY = '05:00',
  LONGER_S = 3600;
/** When its first ride leaves (s): a walk begun before 04:00 to the first train of the morning is no way home. */
const rides = (j: Journey) => rideLegs(j)[0]?.from?.dep ?? j.dep;
/** The last of `list` whose first ride leaves from `from` until before `until` (s), goes, and takes at most an hour longer than the quickest. */
export function lastSensible(list: readonly Journey[], from: number, until: number): Journey | null {
  const going = list.filter(runs),
    takes = (j: Journey) => j.arr - j.dep,
    quickest = Math.min(...going.map(takes));
  return going
    .filter((j) => rides(j) >= from && rides(j) < until && takes(j) <= quickest + LONGER_S)
    .reduce<Journey | null>(
      (a, b) => (!a || b.dep > a.dep || (b.dep === a.dep && b.transfers < a.transfers) ? b : a),
      null,
    );
}
/** On the evening of the Swiss day `date` ("2027-01-15"), which goes on to 04:00. One request, seldom more. Throws as KanteJourney.plans(). */
export async function lastConnection(
  from: LngLat,
  to: { lngLat: LngLat; kanteId?: string },
  date: string,
): Promise<LastConnection> {
  const [start, end] = [date, nextDay(date, 1)].map((d) => fromSwiss(d, DAY_ENDS) / 1000);
  const o = await KanteJourney.plans(from, to, { mode: 'arr', date: nextDay(date, 1), time: HOME_BY });
  if (!o) return { last: null, walk: null };
  let last = lastSensible(o.list, start, end);
  // (only cancelled ones or the first ones of the next morning: the pages before them)
  for (
    let page = 0;
    !last && page < 3 && o.earlier && o.list[0] && rides(o.list[0]) >= start && (await KanteJourney.more(o, 'earlier'));
    page++
  )
    last = lastSensible(o.list, start, end);
  return { last, walk: o.walk };
}
/** The day whose evening it is: from 17:00 on to 04:00 the next morning; else null. */
export function eveningOf(ms: number): string | null {
  const { hour, date } = swissParts(ms);
  return hour >= EVENING_H ? date : hour < NIGHT_H ? nextDay(date, -1) : null;
}
