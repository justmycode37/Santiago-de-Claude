// Departures near you on opening (Settings › "Departures near you on opening", docs/journeys.md): the decisions, as
// pure functions so that Node tests them (tools/test_nearby_open.mts). main.ts openNearbyOnOpening() acts on them.
import { sharedIn } from './shared-place.ts';

/** The farthest a stop may be from you for its board to open by itself (m): a walk of about eight minutes. */
export const NEARBY_OPEN_M = 600;

/** A plain open of the app: no link, shortcut or shared place in the address, no demonstration walk, no trip resumed
 *  (the Android app started again, '?resume=1'), and a new visit: not a reload or Back into the page, which come back
 *  to what was on screen (a board closed before a reload stays closed). Taken from the address as the page was opened
 *  with it, and the browser's navigation type (PerformanceNavigationTiming.type; none when it cannot tell). */
export function plainOpen(hash: string, search: string, navigation?: string | null): boolean {
  if (navigation === 'reload' || navigation === 'back_forward') return false;
  if (hash && hash !== '#') return false;
  if (sharedIn(hash, search)) return false;
  const q = new URLSearchParams(search);
  return !q.has('walk') && !q.has('resume');
}

/** What the board opening by itself waits on, as it stands once the first fix has come (or the wait ran out). */
export interface NearbyState {
  /** The switch in Settings. */
  enabled: boolean;
  /** The introduction was seen to its end (and is not on screen). */
  introDone: boolean;
  /** Any layer is open: a search being typed, a stop, a trip, Settings… */
  layerOpen: boolean;
  /** The browser's answer for location: 'granted' | 'denied' | 'prompt' (none when it cannot tell). */
  permission: string | null;
  /** A recent, usable GPS fix inside Switzerland (location.ts gpsOn()). */
  located: boolean;
  online: boolean;
  /** The engine answers (KANTE.available()): down or switched off, there would only be an error card to show. */
  engineUp: boolean;
  /** You did something meanwhile: tapped, typed, moved the map, or an app link came. That wins, even when it left
   *  nothing open (a search opened and closed again). */
  touched: boolean;
}

/** Whether the nearest stop's board opens now. Location is never asked for here: only an allowance already given. */
export function shouldShowNearby(s: NearbyState): boolean {
  return s.enabled && s.introDone && !s.layerOpen && !s.touched && s.permission === 'granted' && s.located && s.online && s.engineUp;
}
