// A link with the timetable in it: the planned rides, for whoever has no way to look them up (docs/shared-trips.md).
import type { Leg, StopCall } from './kante-api.ts';
import { rulesNow } from './rules.ts';
import { linkTrip, type LinkTrip, type SharedJourney } from './shared-journey.ts';

interface SentStop {
  name: string;
  platform: string;
  /** Latitude and longitude, in 1e-5 degrees: where the stop is, not which platform. */
  pos: [number, number] | null;
}
export interface SentRide {
  from: SentStop;
  to: SentStop;
  dep: number;
  arr: number;
  line: string;
  towards: string;
  stay: boolean;
}
export interface SentTimetable {
  trip: LinkTrip;
  schedule: {
    from: string;
    to: string;
    rides: SentRide[];
  };
}

const stop = ({ quay: q, plannedLabel }: StopCall): SentStop => ({
  name: q?.stationName || '',
  platform: plannedLabel ?? q?.label ?? '',
  pos: q?.pos ? [Math.round(q.pos.latE7 / 100), Math.round(q.pos.lonE7 / 100)] : null,
});
/** What stands after the "#" of it. Null: there are no rides to say, or it cannot be said. */
export function timetableLink(s: SharedJourney, legs: readonly Leg[]): string | null {
  const rides = legs.flatMap(({ kind }): SentRide[] => {
    const r = kind.case === 'ride' ? kind.value : null;
    if (!r?.from || !r.to) return [];
    return [
      {
        from: stop(r.from),
        to: stop(r.to),
        dep: r.from.aimedDep ?? 0,
        arr: r.to.aimedArr ?? 0,
        line: r.line?.name || r.line?.category || '',
        towards: r.headsign,
        stay: r.stayOnBoard,
      },
    ];
  });
  if (!rides.length) return null;
  const schedule: SentTimetable['schedule'] = { from: s.from.title, to: s.to.title, rides };
  return rulesNow()?.<string | null>('share', { pack: { trip: linkTrip(s), schedule } }) ?? null;
}
/** `link`: what stands after the "#". Null: there is no timetable in it, or it is not whole any more. */
export const timetableIn = (link: string): SentTimetable | null =>
  (link.startsWith('j1.') && rulesNow()?.<SentTimetable | null>('share', { open: { link } })) || null;
