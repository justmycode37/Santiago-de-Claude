// What the page Now says of a journey you saved, which of them it shows and when it asks for their live times (SavedCard.swift of the iPhone app). Nothing of the
// page in here; times are Unix seconds.
import { distM } from '../geo.ts';
import type { SavedJourney } from '../saved-places.ts';
import { GRACE_S, minutesTo, otherDay } from './now-rules.ts';
/** A ride as the engine knows it now: `rides` of a saved journey names it. */
export interface RideAsk {
  id: string;
  date: string;
  from: number;
  to: number;
}
export type RideOff = 'cancelled' | 'from' | 'to';
export interface SavedRide {
  label: string;
  from: string;
  to: string;
  dep: number;
  arr: number;
  late: number;
  category?: string;
  quay?: string;
  planned?: string;
  off?: RideOff;
}
/** `rides`: as they were heard at `at`, null for one the engine does not know (any more). */
export interface Heard {
  rides: (SavedRide | null)[];
  at: number;
}

/** The rides to ask for; none of a journey that came with a short link, which has only their sum. */
export const ridesIn = (rides: string): RideAsk[] =>
  rides.split(' ').flatMap((r) => {
    const f = r.split('|'),
      [to, from] = [Number(f.pop()), Number(f.pop())],
      date = f.pop();
    return date && f.length && Number.isInteger(from) && Number.isInteger(to)
      ? [{ id: f.join('|'), date, from, to }]
      : [];
  });
const hm = (s: string) => {
  const m = /(\d\d?):(\d\d)/.exec(s);
  return m ? +m[1] * 3600 + +m[2] * 60 : null;
};
/** From one time of day to a later one, over midnight too. */
const gap = (a: number | null, b: number | null) =>
  a == null || b == null ? 0 : (((b - a) % 86_400) + 86_400) % 86_400;
/** What was written down as it was saved ("14:05 – 15:10 · IC 8", then a line a ride): its rides, and how long the walks to the first and from the last take. */
export function writtenOf({ j, dep }: Pick<SavedJourney, 'j' | 'dep'>): {
  rides: SavedRide[];
  before: number;
  after: number;
} {
  const [head = '', ...lines] = (j.description ?? '').split('\n'),
    [start, end] = head.split(' – ').map(hm);
  const rides = lines.flatMap((line): SavedRide[] => {
    const m = /^(\d\d?:\d\d) (.*) → (\d\d?:\d\d) (.*) · (.*)$/.exec(line);
    if (!m) return [];
    const at = dep + gap(start, hm(m[1]));
    return [{ label: m[5], from: m[2], to: m[4], dep: at, arr: at + gap(hm(m[1]), hm(m[3])), late: 0 }];
  });
  const last = lines.length ? /→ (\d\d?:\d\d) /.exec(lines[lines.length - 1]) : null;
  const before = rides.length ? gap(start, hm(lines[0])) : 0;
  // (a minute is none: the ride was a little late as it was saved)
  return { rides, before: before < 120 ? 0 : before, after: last ? gap(hm(last[1]), end) : 0 };
}

export type SavedSays = {
  /** `walk`: it begins on foot, so it is you who leaves. `gone`: its first ride has left. `there`: it has arrived. */
  is: 'ahead' | 'gone' | 'there';
  walk: boolean;
  leave: number;
  arrive: number;
  rides: SavedRide[];
  /** What it cannot be made for any more. */
  off: { why: RideOff; ride: SavedRide } | { why: 'missed'; ride: SavedRide } | null;
};
export function saysOf(s: SavedJourney, heard: Heard | null, now: number): SavedSays {
  const w = writtenOf(s),
    n = Math.max(w.rides.length, heard?.rides.length ?? 0),
    rides = Array.from({ length: n }, (_, i) => {
      const told = heard?.rides[i],
        was = w.rides[i];
      // (a vehicle's trip may only say "S": the line keeps the name it was saved with)
      return told ? { ...told, label: was?.label || told.label } : was;
    }).filter((r) => !!r);
  const first: SavedRide | undefined = rides[0],
    last = rides[rides.length - 1];
  const leave = rides.length ? first.dep - w.before : s.dep,
    arrive = heard?.rides.length && heard.rides[n - 1] ? last.arr + w.after : Math.max(s.arr, leave);
  // (a ride that has left took them along, whatever is heard of it now; where they get off matters until then)
  const off = rides.find((r) => r.off && (r.off === 'to' ? r.arr : r.dep + GRACE_S) > now),
    at = rides.findIndex((r, i) => i > 0 && !r.off && r.dep > now && r.dep < rides[i - 1].arr);
  return {
    is: arrive <= now ? 'there' : (first?.dep ?? leave) <= now - GRACE_S ? 'gone' : 'ahead',
    walk: w.before > 0,
    leave,
    arrive,
    rides,
    off: arrive <= now ? null : off ? { why: off.off!, ride: off } : at > 0 ? { why: 'missed', ride: rides[at] } : null,
  };
}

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
