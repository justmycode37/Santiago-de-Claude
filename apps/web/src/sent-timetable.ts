// A link with the timetable in it: the planned rides, for whoever has no way to look them up (docs/shared-trips.md).
import { rulesNow } from './rules.ts';
import type { LinkTrip } from './shared-journey.ts';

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

/** `link`: what stands after the "#". Null: there is no timetable in it, or it is not whole any more. */
export const timetableIn = (link: string): SentTimetable | null =>
  (link.startsWith('j1.') && rulesNow()?.<SentTimetable | null>('share', { open: { link } })) || null;
