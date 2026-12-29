// The shared Now rules choose a ride. The app supplies Swiss calendar dates and pages of running journeys.
import { KanteJourney, rideLegs, runs, type Journey } from './engine-journey.ts';
import { nowMs } from './now.ts';
import { loadRules, rulesNow } from './rules.ts';
import { fromSwiss, nextDay, swissParts } from './swiss-time.ts';

export interface LastConnection {
  last: Journey | null;
  walk: Journey | null;
}
interface Hours {
  evening: number | null;
  end: string;
  arriveBy: string;
}
interface Choice {
  index?: number;
  earlier?: boolean;
}

export async function lastConnection(
  from: LngLat,
  to: { lngLat: LngLat; kanteId?: string },
  date: string,
): Promise<LastConnection> {
  const ask = await loadRules(),
    hours = ask<Hours>('now', { hours: {} }),
    tomorrow = nextDay(date, 1),
    [start, end] = [date, tomorrow].map((d) => fromSwiss(d, hours.end) / 1000),
    o = await KanteJourney.plans(from, to, { mode: 'arr', date: tomorrow, time: hours.arriveBy });
  if (!o) return { last: null, walk: null };
  for (let page = 0; ; page++) {
    const going = o.list.filter(runs),
      ways = going.map((j) => {
        const ride = rideLegs(j)[0];
        return { leave: j.dep, arrive: j.arr, changes: j.transfers, ride: ride && (ride.from?.dep ?? j.dep) };
      }),
      choice = ask<Choice>('now', { pick: { now: Math.floor(nowMs() / 1000), ways, night: { start, end, page } } });
    if (choice.index != null) return { last: going[choice.index], walk: o.walk };
    if (!choice.earlier || !o.earlier || !o.list.length || !(await KanteJourney.more(o, 'earlier')))
      return { last: null, walk: o.walk };
  }
}

/** The home card checks again on its next tick if the rules are still loading. */
export function eveningOf(ms: number): string | null {
  const ask = rulesNow();
  if (!ask) {
    void loadRules().catch(() => {});
    return null;
  }
  const { hour, date } = swissParts(ms),
    { evening } = ask<Hours>('now', { hours: { hour } });
  return evening == null ? null : nextDay(date, evening);
}
