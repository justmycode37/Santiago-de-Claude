// Placement, presentation and refresh intervals for saved journeys on Now. Times are Unix seconds.
import { distM } from '../geo.ts';
import type { SavedJourney } from '../saved-places.ts';
import { GRACE_S, minutesTo, otherDay } from './now-rules.ts';

export interface SavedRide {
  label: string;
  from: string;
  to: string;
  dep: number;
  late: number;
  category: string;
  quay?: string;
  planned?: string;
}
export type SavedSays = {
  is: 'ahead' | 'gone' | 'there';
  walk: boolean;
  leave: number;
  arrive: number;
  rides: SavedRide[];
  off: { why: 'missed' | 'cancelled' | 'from' | 'to'; ride: SavedRide } | null;
  tight: boolean;
};
/** How many there are without "Show all", and from when before it leaves one stands above Home and Work: before that they are what the page is opened for. */
export const MOST = 3,
  SOON_S = 3 * 3600;
export interface SavedCard {
  s: SavedJourney;
  says: SavedSays;
  pinned: boolean;
}
/** Above the places: the pinned ones and what leaves soon or is under way. Below them the others, those that have arrived last. Never more than three together, but
    for pinned ones, which are never left out. `more`: how many are not shown. */
export function placed(
  cards: readonly SavedCard[],
  now: number,
  all = false,
): { above: SavedCard[]; below: SavedCard[]; more: number } {
  const pinned = cards.filter((c) => c.pinned),
    rest = cards.filter((c) => !c.pinned),
    order = [...rest.filter((c) => c.says.is !== 'there'), ...rest.filter((c) => c.says.is === 'there')];
  const shown = all ? order : order.slice(0, Math.max(0, MOST - pinned.length)),
    soon = (c: SavedCard) => c.says.is !== 'there' && c.says.leave - now < SOON_S;
  return {
    above: [...pinned, ...shown.filter(soon)],
    below: shown.filter((c) => !soon(c)),
    more: order.length - shown.length,
  };
}

/** After how long the live times are asked for again: often only where they matter, and long before once is enough for the platform. */
export function restOf({ is, leave }: Pick<SavedSays, 'is' | 'leave'>, now: number): number {
  const left = leave - now;
  return is === 'there' ? Infinity : left < 3600 ? 90 : left < 6 * 3600 ? 600 : left < 36 * 3600 ? 3600 : Infinity;
}
const TRY_S = 20;
/** `asked`: when it was last heard of, `tried`: when it was last asked for. */
export const isDue = (says: SavedSays, { asked, tried }: { asked: number | null; tried: number | null }, now: number) =>
  says.is !== 'there' &&
  (tried == null || Math.abs(now - tried) >= TRY_S) &&
  (asked == null || Math.abs(now - asked) >= restOf(says, now));
/** Its live times are of a while ago, and matter by now: that is said. */
export const isOld = (says: SavedSays, asked: number | null, now: number) =>
  asked != null && says.is === 'ahead' && says.leave - now < 3600 && Math.abs(now - asked) > 180;

/** "Leaves in 12 min", an hour or more before "Leaves at 14:05", on another day with its name; "Left at", and at the end "Arrived". */
export function whenOf(v: SavedSays, now: number): { word: string; min?: number; at?: number; day?: string | null } {
  if (v.is === 'there') return { word: 'Arrived', at: v.arrive };
  if (v.is === 'gone') return { word: 'Left at', at: v.rides[0]?.dep ?? v.leave };
  // (one that cannot be made is not counted down to)
  const min = v.off ? null : minutesTo(v.leave, now);
  return min == null
    ? { word: v.walk ? 'Leave at' : 'Leaves at', at: v.leave, day: otherDay(v.leave, now) }
    : { word: v.walk ? 'Leave in' : 'Leaves in', min };
}
/** The next moment a card says something else by itself. */
export const goesOf = (v: SavedSays) => [v.leave - SOON_S, (v.rides[0]?.dep ?? v.leave) + GRACE_S, v.arrive];
/** Where it goes, for the cards of places: one that is there for the same place says the same thing twice. */
export const goesTo = (s: SavedJourney, ll: LngLat, id?: string) =>
  (!!id && id === s.j.to.kanteId) || distM(s.j.to.lngLat, ll) < 150;
