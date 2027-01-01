// The last connection of an evening, and which evening it is: both are worked out by the shared rules.
import { KanteJourney, type Journey } from './engine-journey.ts';
import { loadRules, rulesNow } from './rules.ts';
import { nextDay, swissParts } from './swiss-time.ts';

export interface LastConnection {
  last: Journey | null;
  walk: Journey | null;
}
export const lastConnection = (
  from: LngLat,
  to: { lngLat: LngLat; kanteId?: string },
  date: string,
): Promise<LastConnection> => KanteJourney.last(from, to, date);

/** The home card checks again on its next tick if the rules are still loading. */
export function eveningOf(ms: number): string | null {
  const ask = rulesNow();
  if (!ask) {
    void loadRules().catch(() => {});
    return null;
  }
  const { hour, date } = swissParts(ms),
    { evening } = ask<{ evening: number | null }>('now', { hours: { hour } });
  return evening == null ? null : nextDay(date, evening);
}
