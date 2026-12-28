// The engine in the browser gets ready before a trip is asked for: around here, and around the first place found.
import { KanteJourney } from '../engine-journey.ts';
import { distM } from '../geo.ts';
import { hereNow, onFix } from './location.ts';

const MOVED_M = 300, SETTLED_MS = 250;
let last: LngLat | null = null, timer: ReturnType<typeof setTimeout> | undefined;

onFix(() => {
  const here = hereNow();
  if (!here || (last && distM(last, here) < MOVED_M) || document.hidden) return;
  last = here;
  KanteJourney.prepare(here, null);
});
/** `found` is on top of the list for this end of the trip. */
export function likely(end: string, found: { lngLat?: LngLat | null; kanteId?: string } | undefined) {
  clearTimeout(timer);
  if (found?.lngLat && end !== 'via') timer = setTimeout(() => (end === 'from' ? KanteJourney.prepare(found.lngLat, null) : KanteJourney.prepare(null, found)), SETTLED_MS);
}
