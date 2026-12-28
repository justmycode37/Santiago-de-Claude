// What "Good for today" is chosen by, as in the iPhone app (docs/explore.md): the same question has the same answer.
import { distM } from '../geo.ts';
import { fold } from '../search-history.ts';
import { fromSwiss, nextDay, swissDate, swissHm, swissParts } from '../swiss-time.ts';
/** What one rides (src/app/journey-steps.ts's, without its whole module). */
export type LineMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
import { invitation, type Data, type Hike, type Trip } from './data.ts';
import { daylight, type Daylight } from './daylight.ts';
import { askVisit, type Visit } from './visit.ts';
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
}
export const keyOf = (s: Suggestion) => s.id.slice(s.kind.length + 1);
/** Not where its hours have to be looked up first. */
export const isSure = (s: Suggestion) => s.why.is !== 'check';
export const minutesOf = (s: Suggestion) => takes(s.travel)?.minutes;
/** The day it is for, as long as that is not today. */
export const otherDay = (s: Suggestion, now: number) =>
  s.day !== undefined && swissDate(s.day) !== swissDate(now) ? s.day : null;
const clock = (ms: number, time: string) => fromSwiss(swissDate(ms), time);
/** The day begins for what lies in the open; what has a door has mostly opened an hour later. So near (km) one is there within the hour before. */
const NEAR_KM = 10;
/** What to ask the engine: to be there as it begins or opens, else to leave at `start` (null: now). */
export function whenFor(s: Suggestion, start: number | null, now: number): When {
  const from = start ?? now,
    w = s.why,
    be = (at: number): When | null => (at > from ? { arrive: true, at } : null);
  const said =
    w.is === 'event'
      ? be(w.start)
      : w.is === 'visit'
        ? w.from && be(clock(from, w.from))
        : w.is === 'check'
          ? be(clock(from, '10:00'))
          : // (nobody waits there: further away one gets there later rather than leaving at seven)
            w.is === 'sight'
            ? s.km < NEAR_KM
              ? be(clock(from, '09:00'))
              : ((at) => (at > from ? { arrive: false, at } : null))(clock(from, '08:00'))
            : null;
  return said || { arrive: false, at: start };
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
/** At most so many, and so many of one kind (where there is no other kind, more). Of so many near ones the day picks (another day, others). A trip is one from here on (km); a town may be nearer. */
export const MOST = 4,
  POOL = 8;
const OF_A_KIND = 2,
  OF_ONE_KIND = 4,
  FAR_KM = 80,
  FURTHER_KM = 110,
  TRIP_KM = 8,
  SIGHT_KM = 0.3,
  BESIDE_M = 300;
export const isSkiSeason = (ms: number) => [12, 1, 2, 3, 4].includes(swissParts(ms).month);
const areLiftHours = (ms: number) => ((m) => m >= 510 && m <= 990)(((p) => p.hour * 60 + p.minute)(swissParts(ms)));
/** A guess at how long it takes, door to door: on foot as far as that is quicker, else what trains and buses usually need. */
export const guess = (km: number) => Math.round(Math.min(((km * 1.3) / 4.5) * 60, 12 + km * 1.4));
export const dayNumber = (ms: number) => Date.parse(swissDate(ms)) / 864e5;
/** A number drawn for a name and a day, the same on every device (FNV-1a, stirred once more so that a day apart is far apart). */
export function lot(name: string, day: number): number {
  let h = 2_166_136_261;
  for (const b of new TextEncoder().encode(`${day}|${name}`)) h = Math.imul(h ^ b, 16_777_619);
  h = Math.imul(h ^ (h >>> 16), 0x85ebca6b);
  h = Math.imul(h ^ (h >>> 13), 0xc2b2ae35);
  return (h ^ (h >>> 16)) >>> 0;
}
const FOR_MANY = [
  'markt',
  'market',
  'marche',
  'mercat',
  'konzert',
  'concert',
  'festival',
  'ausstellung',
  'exposition',
  'exhibition',
  'mostra',
  'openair',
  'umzug',
];
const FOR_SOME = [
  'newcomers',
  'language',
  'employment',
  'advice',
  'health',
  'women',
  'lgbtq',
  'deaf',
  'blind-low-vision',
  'adaptive-sport',
];
/** 0: many would go, 1: anybody could, 2: for somebody in particular, who has not chosen it. */
export const rankEvent = (e: Pick<Happening, 'title' | 'tags'>, tags: Set<string>) =>
  e.tags.some((t) => tags.has(t))
    ? 0
    : e.tags.some((t) => FOR_SOME.includes(t))
      ? 2
      : ((title) => (FOR_MANY.some((w) => title.includes(w)) ? 0 : 1))(fold(e.title));
/** A large ski area is worth a longer way: so many minutes at most, and how good it is, its size against the way (the less the better). */
export const longestWay = (lifts: number) => (lifts >= 12 ? 150 : lifts >= 5 ? 90 : 45),
  skiScore = (lifts: number, minutes: number) => minutes - 3 * Math.min(lifts, 20);
/** How high up the ways are usually free of snow, by month (m). A rule of thumb; no snow report says so. */
export const snowFree = (ms: number) =>
  [1000, 1000, 1000, 1300, 1700, 2200, 3000, 3000, 2800, 2200, 1400, 1100][swissParts(ms).month - 1];
/** What is much the same for a day out: one of each before a second one of any. */
const SORTS = ['museum', 'castle', 'animals', 'other', 'town', 'viewpoint', 'stroll'] as const;
type Sort = (typeof SORTS)[number];
const SORT_OF: Record<string, Sort> = {
  museum: 'museum',
  castle: 'castle',
  zoo: 'animals',
  aquarium: 'animals',
  town: 'town',
  viewpoint: 'viewpoint',
  tower: 'viewpoint',
  park: 'stroll',
  bridge: 'stroll',
  fountain: 'stroll',
};
export const sortOf = (t: Trip): Sort => SORT_OF[t.kind] ?? 'other';
const isOpenSort = (s: Sort) => s === 'town' || s === 'viewpoint' || s === 'stroll';

interface Found {
  s: Suggestion;
  minutes: number;
  score: number;
}
const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
/** The best of each kind; second ones only where the other kinds have nothing. */
export function choose(q: Question, count = MOST): Suggestion[] {
  const season: Kind[] = isSkiSeason(q.now) ? ['ski', 'event', 'hike', 'trip'] : ['hike', 'event', 'trip', 'bike'],
    day = dayNumber(q.now),
    at = (time: string) => clock(q.now, time);
  const km = (p: LngLat) => distM(q.here, p) / 1000;
  /** How long it takes, as far as known, and when that is; null: there is no way there. */
  function reach(id: string, far: number): { minutes: number; at: number } | null {
    const t = q.travel.get(id),
      minutes = takes(t)?.minutes ?? guess(far);
    return t === 'none' ? null : { minutes, at: Math.max(takes(t)?.arrival ?? 0, q.now + minutes * MIN) };
  }
  /** A suggestion that is reached in `limit` minutes at most, where `why` finds a reason for the time one gets there. */
  function found(
    kind: Kind,
    key: string,
    name: string,
    p: LngLat,
    limit: number,
    why: (arrival: number) => Why | null,
  ): Found | null {
    const id = `${kind}:${key}`,
      far = km(p),
      there = q.without.has(id) ? null : reach(id, far),
      reason = there && there.minutes <= limit ? why(there.at) : null;
    return (
      reason && {
        s: { id, kind, name, why: reason, at: p, km: far, travel: q.travel.get(id) ?? null },
        minutes: there!.minutes,
        score: there!.minutes,
      }
    );
  }
  const isOwn = (id: string) => !q.own || q.own.has(id) || q.kept.includes(id);
  const place = (id: string) => ((i) => (i < 0 ? Infinity : i))(q.kept.indexOf(id));
  /** Those kept from earlier today first, then by `score`. */
  const ranked = (list: Found[]) =>
    list
      .map((f) => ({ f, at: place(f.s.id) }))
      .sort((a, b) => (a.at === b.at ? 0 : a.at - b.at) || a.f.score - b.f.score || compare(a.f.s.id, b.f.s.id))
      .map(({ f }) => f.s);
  /** The nearest few that hold, in an order that is the day's: every day another one of them comes first, all day the same one. */
  function ofTheDay<T>(all: T[], where: (x: T) => LngLat, make: (x: T) => Found | null, size = POOL): Suggestion[] {
    const near = all
        .map((x) => ({ x, km: km(where(x)) }))
        .filter((n) => n.km <= (q.isFar ? FURTHER_KM : FAR_KM))
        .sort((a, b) => a.km - b.km),
      pool: Found[] = [],
      rest: Found[] = [];
    for (const { x } of near) {
      if (pool.length >= size && !q.kept.length) break;
      const f = make(x);
      if (!f) continue;
      if (pool.length < size) pool.push({ ...f, score: lot(f.s.id, day) });
      else if (q.kept.includes(f.s.id)) rest.push(f);
    }
    return ranked([...pool, ...rest]);
  }
  /** The same, those with a photo of their own before the others. */
  const ownFirst = <T>(
    all: T[],
    id: (x: T) => string,
    where: (x: T) => LngLat,
    make: (x: T) => Found | null,
    size = POOL,
  ): Suggestion[] =>
    [true, false].flatMap((own) =>
      ofTheDay(
        all.filter((x) => isOwn(id(x)) === own),
        where,
        make,
        size,
      ),
    );
  /** The day's light, where it lasts from `from` for so many minutes. */
  const lightFrom = (from: number, minutes: number, p: LngLat): Daylight | null =>
    ((l) => (l && from >= l.rise - 30 * MIN && from + minutes * MIN <= l.set ? l : null))(daylight(q.now, p));

  /** Today's, still to come or on for a good while yet; a series and a venue once. */
  function events(): Suggestion[] {
    const byId = new Map(q.events.map((e) => [`event:${e.id}`, e])),
      titles = new Set<string>(),
      pins = new Set<string>(),
      today = swissDate(q.now);
    return ranked(
      q.events.flatMap((e) => {
        const { start, end } = e;
        if (start === null || e.areaOnly || swissDate(start) !== today) return [];
        const f = found('event', e.id, e.title, e.at, 45, (arrival) =>
          arrival <= start || (end !== null && arrival + 45 * MIN <= end)
            ? { is: 'event', start, end, venue: e.venue.split(', ')[0] }
            : null,
        );
        // (an hour to wait counts as much as six minutes' way)
        return f ? [{ ...f, score: f.score + Math.max(0, start - q.now) / 600e3 + 1000 * rankEvent(e, q.tags) }] : [];
      }),
    ).filter((s) =>
      ((e, pin) => !titles.has(e.title) && !pins.has(pin) && (titles.add(e.title), pins.add(pin), true))(
        byId.get(s.id)!,
        byId.get(s.id)!.at.join(),
      ),
    );
  }
  /** In the season, while the lifts run for two hours yet. (One drag lift is a village's own.) */
  const skiing = () =>
    !isSkiSeason(q.now)
      ? []
      : ranked(
          q.data.ski.flatMap((a) => {
            const open = q.openLifts.get(a.id) ?? null;
            if (a.lifts < 2 || !a.door || open === 0) return [];
            const f = found('ski', a.id, a.name, a.door, longestWay(a.lifts), (arrival) =>
              areLiftHours(arrival + 120 * MIN) || arrival < at('08:30') ? { is: 'lifts', open, all: a.lifts } : null,
            );
            return f ? [{ ...f, score: skiScore(a.lifts, f.minutes) }] : [];
          }),
        );
  /** Out of the ski season, with two hours of light. */
  const biking = () =>
    isSkiSeason(q.now) || swissParts(q.now).month === 11
      ? []
      : ranked(
          q.data.mtb.flatMap((a) => {
            const f =
              a.km >= 10 && a.door
                ? found('bike', a.id, a.name, a.door, a.lifts > 0 && a.km >= 40 ? 120 : 60, (arrival) =>
                    lightFrom(arrival, 120, a.door!) ? { is: 'trails', km: a.km, lifts: a.lifts } : null,
                  )
                : null;
            return f ? [{ ...f, score: f.score - Math.min(a.km, 80) / 2 - (a.lifts > 0 ? 20 : 0) }] : [];
          }),
        );
  /** Back at a stop half an hour before sunset, not longer to reach than to walk, nothing difficult; two of one long route count as one, and two between the same places (either way round). */
  function hiking(): Suggestion[] {
    const highest = snowFree(q.now),
      seen = new Set<string>(),
      pair = new Map<string, string>();
    const fit = q.data.hikes.filter(
      (h) =>
        h.hasStops &&
        h.top <= highest &&
        h.isFree === q.isFree &&
        h.level < 2 &&
        h.minutes >= (q.isFree ? 30 : 60) &&
        h.minutes <= 300,
    );
    for (const h of fit) pair.set('hike:' + h.id, [h.from, h.to].sort(compare).join('|'));
    const make = (h: Hike) =>
      found('hike', h.id, invitation(h), h.start, Math.min(90, Math.max(30, h.minutes)), (arrival) =>
        ((light) => light && { is: 'hike' as const, minutes: h.minutes, light: light.set })(
          lightFrom(arrival, h.minutes + 30, h.start),
        ),
      );
    return ownFirst(
      fit,
      (h) => 'hike:' + h.id,
      (h) => h.start,
      make,
    ).filter((s) => {
      const marks = [s.id.split('.')[0], pair.get(s.id) ?? s.id],
        isNew = !marks.some((m) => seen.has(m));
      marks.forEach((m) => seen.add(m));
      return isNew;
    });
  }
  /** With an hour of daylight, and not up in the snow. That nobody shuts it is all that is known: nothing says "open". */
  const outside = (t: Trip, arrival: number): Why | null =>
    t.top <= snowFree(q.now) && lightFrom(Math.max(arrival, at('09:00')), 60, t.at)
      ? { is: 'sight', kind: t.kind }
      : null;
  /** In the open the visit ends at sunset, where the hours go on; null: no hour of light is left. */
  function byDay(v: Visit, arrival: number, p: LngLat): Visit | null {
    const start = Math.max(arrival, v.from ? at(v.from) : arrival),
      light = lightFrom(start, 60, p),
      dusk = light && swissHm(light.set);
    // ("02:00" is after midnight)
    return !dusk ? null : { ...v, until: v.until && v.until > swissHm(start) && v.until < dusk ? v.until : dusk };
  }
  /** Open for an hour once one is there, by its own hours; where these cannot be read, in the middle of the day. */
  function inside(t: Trip, arrival: number): Why | null {
    const v = t.hours ? askVisit(t.hours, arrival) : {};
    if (v === 'closed') return null;
    if (v === 'unknown')
      return arrival <= at('15:00') && (!t.isOpenAir || lightFrom(arrival, 60, t.at))
        ? { is: 'check', kind: t.kind }
        : null;
    // (nobody shuts it)
    if (t.isOpenAir && !v.from && !v.until) return outside(t, arrival);
    const hours = t.isOpenAir ? byDay(v, arrival, t.at) : v;
    return hours && { is: 'visit', kind: t.kind, ...hours };
  }
  /** The nearest few of each sort, of which the day picks: one with a door, one in the open, and so on, those of the same sort again only after all others. */
  function visits(): Suggestion[] {
    const all = new Map<Sort, Trip[]>(),
      near = new Map<Sort, Suggestion[]>();
    for (const t of q.data.trips) {
      if (
        (q.isFree && t.wheelchair !== 'yes') ||
        (q.pictured && q.pictured.has(`trip:${t.id}`) === q.isPlain) ||
        q.beside.some((p) => distM(p, t.at) < BESIDE_M)
      )
        continue;
      all.set(sortOf(t), [...(all.get(sortOf(t)) ?? []), t]);
    }
    for (const [sort, these] of all)
      near.set(
        sort,
        ownFirst(
          these,
          (t) => 'trip:' + t.id,
          (t) => t.at,
          (t) =>
            km(t.at) < (t.isOutside ? SIGHT_KM : TRIP_KM)
              ? null
              : found('trip', t.id, t.name, t.at, sort === 'stroll' ? 30 : q.isFar ? 120 : 90, (arrival) =>
                  (t.isOutside ? outside : inside)(t, arrival),
                ),
          Math.max(3, Math.floor(POOL / all.size)),
        ),
      );
    const sorts = SORTS.filter((s) => near.get(s)?.length).sort((a, b) => lot(a, day) - lot(b, day)),
      doors = sorts.filter((s) => !isOpenSort(s)),
      open = sorts.filter(isOpenSort);
    const mixed = Array.from({ length: Math.max(doors.length, open.length) }, (_, i) =>
      [doors[i], open[i]].filter(Boolean),
    ).flat();
    // (within a turn those that are surely open first)
    const list = Array.from({ length: POOL }, (_, turn) =>
      ((these) => [...these.filter(isSure), ...these.filter((s) => !isSure(s))])(
        mixed.flatMap((s) => near.get(s)![turn] ?? []),
      ),
    ).flat();
    const out: Suggestion[] = [];
    // (the bear pit and the bear park are one way: of two beside each other the first)
    for (const s of [...list.filter((x) => q.kept.includes(x.id)), ...list.filter((x) => !q.kept.includes(x.id))])
      if (!out.some((o) => distM(o.at, s.at) < BESIDE_M)) out.push(s);
    return out;
  }
  const of: Record<Kind, () => Suggestion[]> = {
    event: events,
    ski: () => (q.isFree ? [] : skiing()),
    bike: () => (q.isFree ? [] : biking()),
    hike: hiking,
    trip: visits,
  };
  const order = [...season.filter((k) => !q.last.has(k)), ...season.filter((k) => q.last.has(k))].filter(
    (k) => q.kinds.has(k) && (!q.isPlain || k === 'trip'),
  );
  const byKind = order.map((k) => of[k]()).filter((l) => l.length),
    chosen: Suggestion[] = [];
  const most = byKind.length > 1 ? OF_A_KIND : OF_ONE_KIND,
    of1 = (k: Kind) => chosen.filter((s) => s.kind === k).length;
  for (const own of [true, false]) {
    const lists = byKind.map((l) => l.filter((s) => isOwn(s.id) === own));
    for (let turn = 0; turn < most; turn++)
      for (const list of lists)
        if (chosen.length < count && list[turn] && of1(list[turn].kind) < most) chosen.push(list[turn]);
  }
  return [...chosen.filter(isSure), ...chosen.filter((s) => !isSure(s))];
}
/** So many days on, at that time. */
export const morning = (days: number, now: number, time = '08:00') => fromSwiss(nextDay(swissDate(now), days), time);
