// The engine in the browser gets ready before a trip is asked for: around here, and around the first place found.
import { KanteJourney } from '../engine-journey.ts';
import { distM } from '../geo.ts';
import { hereNow, onFix } from './location.ts';

/** On a ride every minute has other surroundings: not while somebody is quicker than on foot. */
const MOVED_M = 300,
  SETTLED_MS = 250,
  ON_FOOT_MPS = 3;
let last: LngLat | null = null,
  before: { at: number; here: LngLat } | null = null,
  timer: ReturnType<typeof setTimeout> | undefined;

onFix(() => {
  const here = hereNow(),
    at = performance.now();
  if (!here) return;
  const rides = !!before && distM(before.here, here) > ON_FOOT_MPS * Math.max(1, (at - before.at) / 1000);
  before = { at, here };
  if (rides || (last && distM(last, here) < MOVED_M) || document.hidden) return;
  last = here;
  KanteJourney.prepare({ lngLat: here }, null);
});
/** `found` is on top of the list for this end of the trip. */
export function likely(end: string, found: { lngLat?: LngLat | null; kanteId?: string } | undefined) {
  clearTimeout(timer);
  if (found?.lngLat && end !== 'via')
    timer = setTimeout(
      () => (end === 'from' ? KanteJourney.prepare(found, null) : KanteJourney.prepare(null, found)),
      SETTLED_MS,
    );
}
