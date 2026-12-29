// What "Good for today" is chosen by, as in the iPhone app (docs/explore.md): the same question has the same answer.
import { distM } from '../geo.ts';
import { fold } from '../search-history.ts';
import { fromSwiss, nextDay, swissDate, swissParts, swissWallDate } from '../swiss-time.ts';
/** What one rides (src/app/journey-steps.ts's, without its whole module). */
export type LineMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
import { invitation, type Data, type Trip } from './data.ts';
import { rulesNow } from '../rules.ts';
import { openingHours, type Visit } from './visit.ts';
export type Kind = 'event' | 'ski' | 'bike' | 'hike' | 'trip';
export const KINDS: Kind[] = ['event', 'ski', 'bike', 'hike', 'trip'];
/** What the engine is asked: when to leave, or to be there; `at` null: now. */
export interface When {
  arrive: boolean;
  at: number | null;
}
export const NOW: When = { arrive: false, at: null };
/** How long it takes to get somewhere from here. `by`: what one rides the longest; null: on foot all the way. `leave`: when to go for it; null: now, on foot, else not known. 'none': no way there. */
export interface Takes {
  minutes: number;
  arrival: number;
  by: LineMode | null;
  leave: number | null;
}
export type Travel = Takes | 'none';
export interface Plan {
  minutes: number;
  departure: number;
  arrival: number;
  by: LineMode | null;
  runs: boolean;
}
/** So long after its time one may still catch it. */
const GRACE = 60_000,
  MIN = 60_000;
export const takes = (t: Travel | null | undefined): Takes | null => (t && t !== 'none' ? t : null);
/** When to leave for it has gone by: how long it takes still holds, the time does not. */
export const isGone = (t: Travel | null | undefined, now: number) =>
  ((x) => !!x && x.leave !== null && x.leave < now - GRACE)(takes(t));
/** One leaves now or within half an hour: where one is and how late things run counts. */
export const isSoon = (t: Travel | null | undefined, now: number) =>
  ((x) => !!x && (x.leave === null ? x.by === null : x.leave < now + 30 * MIN))(takes(t));
export const withoutTime = (t: Travel): Travel => (t === 'none' ? t : { ...t, leave: null });
/** When to set out on foot; null: now. */
export const walkAt = (minutes: number, q: When, now = -Infinity) =>
  q.at === null ? null : ((at) => (at < now ? null : at))(q.arrive ? q.at - minutes * MIN : q.at);
const travelOf = (p: Plan, q: When, now: number): Takes => ({
  minutes: p.minutes,
  arrival: p.arrival,
  by: p.by,
  leave: p.by === null ? walkAt(p.minutes, q, now) : p.departure,
});
/** The way the engine plans, where one can still go it. One that is cancelled or misses a change is none. To be there in time one may have had to leave already: then the next one counts. */
export async function askTravel(q: When, now: number, plan: (q: When) => Promise<Plan | null>): Promise<Travel> {
  const hasLeft = (p: Plan) => p.by !== null && p.departure < now - GRACE;
  let best = await plan(q);
  if (q.arrive && best && hasLeft(best)) best = await plan((q = NOW));
  return best && best.runs && !hasLeft(best) ? travelOf(best, q, now) : 'none';
}

/** What makes it good for today. `lifts.open` null: not known, and the usual hours count. `check`: whether it is open cannot be said. `sight`: in the open, by day. */
export type Why =
  | { is: 'event'; start: number; end: number | null; venue: string }
  | { is: 'lifts'; open: number | null; all: number }
  | { is: 'trails'; km: number; lifts: number }
  | { is: 'hike'; minutes: number; light: number }
  | ({ is: 'visit'; kind: string } & Visit)
  | { is: 'check'; kind: string }
  | { is: 'sight'; kind: string };
/** `id` "ski:adelboden-lenk"; `km` as the crow flies; `travel` null: nobody has said yet; `isAsked`: whether it stays is being asked; `day`: the morning it is for, where that was another day. */
export interface Suggestion {
  id: string;
  kind: Kind;
  name: string;
  why: Why;
  at: LngLat;
  km: number;
  travel: Travel | null;
  isAsked?: boolean;
  day?: number;
  target?: When;
}
export const keyOf = (s: Suggestion) => s.id.slice(s.kind.length + 1);
/** Not where its hours have to be looked up first. */
export const isSure = (s: Suggestion) => s.why.is !== 'check';
export const minutesOf = (s: Suggestion) => takes(s.travel)?.minutes;
/** The day it is for, as long as that is not today. */
export const otherDay = (s: Suggestion, now: number) =>
  s.day !== undefined && swissDate(s.day) !== swissDate(now) ? s.day : null;
const clock = (ms: number, time: string) => fromSwiss(swissDate(ms), time);
/** Keep the suggested time only as long as it is still in the future. */
export function whenFor(s: Suggestion, start: number | null, now: number): When {
  const from = start ?? now,
    w = s.why;
  if (s.target?.at != null && s.target.at > from) return s.target;
  const at = w.is === 'event' ? w.start : w.is === 'visit' && w.from ? clock(from, w.from) : null;
  return at !== null && at > from ? { arrive: true, at } : { arrive: false, at: start };
}
/** What "Directions" asks: the very journey that was promised, or once that has left, from now on; else what the promise was asked with. */
export function directions(s: Suggestion, now: number): When {
  const t = takes(s.travel);
  if (t?.leave != null) return isGone(t, now) ? NOW : { arrive: false, at: t.leave };
  // (a ride without its time is one that has left)
  return t?.by ? NOW : whenFor(s, s.day !== undefined && s.day > now ? s.day : null, now);
}

export interface Happening {
  id: string;
  title: string;
  at: LngLat;
  venue: string;
  tags: string[];
  start: number | null;
  end: number | null;
  areaOnly: boolean;
}
/** `kinds`: those whose add-on is on; `tags`: the kinds of events the traveller chose; `openLifts` by ski area; `isFree`: only ways and places signed as free of barriers; `travel`: what the
 * engine said, by suggestion; `kept`: those shown already today, which stay as long as they are true; `beside`: no day trip beside one of these; `last`: these kinds after the others;
 * `pictured`: the day trips that have a photo, null: that does not matter; only those, or with `isPlain` only the others; `own`: what has a photo of its very own, which comes before what
 * has none or only an example (null: that does not matter); `isFar`: a day trip may be somewhat further away. */
export interface Question {
  now: number;
  here: LngLat;
  kinds: Set<Kind>;
  data: Data;
  events: Happening[];
  tags: Set<string>;
  openLifts: Map<string, number>;
  isFree: boolean;
  travel: Map<string, Travel>;
  kept: string[];
  without: Set<string>;
  beside: LngLat[];
  last: Set<Kind>;
  pictured: Set<string> | null;
  isPlain: boolean;
  own: Set<string> | null;
  isFar: boolean;
}
export const question = (q: Partial<Question> & Pick<Question, 'now' | 'here' | 'data'>): Question => ({
  kinds: new Set(KINDS),
  events: [],
  tags: new Set(),
  openLifts: new Map(),
  isFree: false,
  travel: new Map(),
  kept: [],
  without: new Set(),
  beside: [],
  last: new Set(),
  pictured: null,
  isPlain: false,
  own: null,
  isFar: false,
  ...q,
});
export const MOST = 4;
interface Season {
  winter: boolean;
  snow: number;
}
const seasons = new Map<number, Season>();
function season(ms: number) {
  const month = swissParts(ms).month,
    known = seasons.get(month);
  if (known) return known;
  const value = rulesNow()?.<Season>('explore', { season: month });
  if (value) seasons.set(month, value);
  return value;
}
export const isSkiSeason = (ms: number) => season(ms)?.winter ?? false;
export const snowFree = (ms: number) => season(ms)?.snow ?? Infinity;

const categories = new Map<string, string>();
export function sortOf(t: Trip) {
  const known = categories.get(t.kind);
  if (known) return known;
  const sort = rulesNow()?.<string[]>('explore', { categories: [t.kind] })[0];
  if (sort) categories.set(t.kind, sort);
  return sort;
}

interface Idea {
  id: string;
  at: number;
  arrive: boolean;
  check: boolean;
  sight: boolean;
  closes?: number;
  sunset?: number;
}
const hm = (minutes: number) => new Date(minutes * MIN).toISOString().slice(11, 16);

/** The catalogue and travel answers stay on this device. Send only distances from here. */
export function choose(q: Question, count = MOST): Suggestion[] {
  const ask = rulesNow();
  if (!ask || count <= 0) return [];
  const p = swissParts(q.now),
    midnight = Date.parse(p.date),
    noon = fromSwiss(p.date, '12:00'),
    minute = (ms: number) => Math.floor((swissWallDate(ms).getTime() - midnight) / MIN);
  const rows: object[] = [],
    cards = new Map<string, (idea: Idea) => Suggestion>();
  function add(kind: Kind, key: string, at: LngLat, name: string, facts: object, why: (idea: Idea) => Why) {
    const id = kind + ':' + key,
      travel = q.travel.get(id) ?? null;
    if (travel === 'none' || q.without.has(id)) return;
    const km = distM(q.here, at) / 1000;
    rows.push({
      id,
      kind: kind === 'bike' ? 'mtb' : kind,
      lat: at[1],
      lon: at[0],
      km,
      travel: travel && [travel.minutes, minute(travel.arrival)],
      ...facts,
    });
    cards.set(id, (idea) => ({
      id,
      kind,
      at,
      name,
      km,
      travel,
      why: why(idea),
      ...((idea.check || idea.sight) && idea.at > p.hour * 60 + p.minute
        ? { target: { arrive: idea.arrive, at: fromSwiss(p.date, hm(idea.at)) } }
        : {}),
    }));
  }
  if (!q.isPlain) {
    if (q.kinds.has('ski'))
      for (const a of q.data.ski) {
        const open = q.openLifts.get(a.id) ?? null;
        if (a.door && open !== 0)
          add('ski', a.id, a.door, a.name, { lifts: a.lifts }, () => ({ is: 'lifts', open, all: a.lifts }));
      }
    if (q.kinds.has('bike'))
      for (const a of q.data.mtb) {
        if (a.door)
          add('bike', a.id, a.door, a.name, { lifts: a.lifts, length: a.km }, () => ({
            is: 'trails',
            km: a.km,
            lifts: a.lifts,
          }));
      }
    if (q.kinds.has('hike'))
      for (const h of q.data.hikes) {
        add(
          'hike',
          h.id,
          h.start,
          invitation(h),
          {
            minutes: h.minutes,
            top: h.top,
            level: h.level,
            accessible: h.isFree,
            stops: h.hasStops,
            ends: [h.from, h.to].sort().join('|'),
          },
          (idea) => ({ is: 'hike', minutes: h.minutes, light: noon + (idea.sunset! - 720) * MIN }),
        );
      }
    if (q.kinds.has('event'))
      for (const e of q.events) {
        const { start, end } = e;
        if (start === null || e.areaOnly || swissDate(start) !== p.date) continue;
        add(
          'event',
          e.id,
          e.at,
          e.title,
          {
            date: midnight / 864e5,
            start: minute(start),
            end: end === null ? null : minute(end),
            title: fold(e.title),
            tags: e.tags,
            preferred: e.tags.some((t) => q.tags.has(t)),
          },
          () => ({ is: 'event', start, end, venue: e.venue.split(', ')[0] }),
        );
      }
  }
  const trips = q.kinds.has('trip')
    ? q.data.trips.filter((t) => !q.pictured || q.pictured.has('trip:' + t.id) !== q.isPlain)
    : [];
  for (const t of trips) {
    const kind = t.kind;
    add(
      'trip',
      t.id,
      t.at,
      t.name,
      { category: kind, outside: t.isOutside, air: t.isOpenAir, top: t.top, accessible: t.wheelchair === 'yes' },
      (i) =>
        i.check
          ? { is: 'check', kind }
          : i.sight
            ? { is: 'sight', kind }
            : {
                is: 'visit',
                kind,
                ...(i.arrive ? { from: hm(i.at) } : {}),
                ...(i.closes != null ? { until: hm(i.closes) } : {}),
              },
    );
  }
  const day = {
    date: midnight / 864e5,
    month: p.month,
    offset: 720 + (midnight - noon) / MIN,
    now: p.hour * 60 + p.minute,
    hours: openingHours(trips, p.date),
    photos: q.own ? [...q.own] : null,
    count,
    kept: q.kept,
    beside: q.beside,
    last: [...q.last].map((k) => (k === 'bike' ? 'mtb' : k)),
    far: q.isFar,
  };
  return ask<Idea[]>('explore', { rows, days: [day], stepFree: q.isFree }).map((i) => cards.get(i.id)!(i));
}
/** So many days on, at that time. */
export const morning = (days: number, now: number, time = '08:00') => fromSwiss(nextDay(swissDate(now), days), time);
