// The words of Explore, the iPhone app's own. A line is made of pieces: a text is translated by the page (src/translate.ts), a name ({ name }) never is.
import { fmtDist } from '../util.ts';
import { nextDay, swissDate, swissHm, swissParts } from '../swiss-time.ts';
import { hikeTitle, type Data, type Hike } from './data.ts';
import { keyOf, otherDay, snowFree, takes, type LineMode, type Suggestion } from './rules.ts';
import type { Pick } from './photos.ts';
export type Piece = string | { name: string };
export type Line = Piece[];
export const plainText = (line: Line) => line.map((p) => (typeof p === 'string' ? p : p.name)).join('');
const name = (n: string): Piece => ({ name: n });
/** Those that say something, with a dot between them. */
export const dotted = (...parts: (Line | string | null | undefined)[]): Line =>
  parts
    .map((p) => (typeof p === 'string' ? [p] : (p ?? [])))
    .filter((p) => p.length && plainText(p))
    .flatMap((p, i) => (i ? [' · ', ...p] : p));
/** "1 h 05 min", "38 min" */
export const duration = (minutes: number) =>
  ((m) =>
    ((h, r) => (!h ? `${r} min` : r ? `${h} h ${String(r).padStart(2, '0')} min` : `${h} h`))(
      Math.floor(m / 60),
      m % 60,
    ))(Math.max(1, Math.round(minutes)));
const BY: Record<LineMode, string> = {
  train: 'by train',
  tram: 'by tram',
  bus: 'by bus',
  boat: 'by boat',
  cable: 'by cable car',
};
export const way = (minutes: number, by: LineMode | null) => `${duration(minutes)} ${by ? BY[by] : 'walk'}`;
export const away = (km: number) => `${distance(km)} away`;
export const distance = (km: number) => (km < 10 ? fmtDist(km * 1000) : `${Math.round(km)} km`);
const lifts = (n: number) => (n === 1 ? '1 ski lift' : `${n} ski lifts`),
  liftsOpen = (n: number) => (n === 1 ? '1 lift open' : `${n} lifts open`);
export const placeKind = (kind: string) =>
  ({
    museum: 'Museum',
    castle: 'Castle',
    zoo: 'Zoo',
    aquarium: 'Aquarium',
    theme_park: 'Theme park',
    viewpoint: 'Viewpoint',
    tower: 'Tower',
    town: 'Historic town',
    park: 'Park',
    bridge: 'Bridge',
    fountain: 'Fountain',
  })[kind] ?? 'Attraction';
/** "Bern", not "Aletsch Arena" or "Zermatt – Breuil-Cervinia". */
const isTown = (s: Suggestion) => s.why.is === 'trails' && s.why.lifts <= 2 && !/[-–/·0-9]/.test(s.name);
/** The name; of a bike area that is called like its town, what one does there. */
export const nameOf = (s: Suggestion): Line => (isTown(s) ? ['Mountain biking around ', name(s.name)] : [name(s.name)]);
const DAYS = 'Sunday Monday Tuesday Wednesday Thursday Friday Saturday'.split(' ');
/** "today", "tomorrow", "Saturday" */
export function dayWord(day: number | undefined, now: number): string {
  if (day === undefined || swissDate(day) === swissDate(now)) return 'today';
  return swissDate(day) === nextDay(swissDate(now), 1) ? 'tomorrow' : DAYS[swissParts(day).weekday];
}
/** The day it is for has gone by: "today" would be yesterday. `opened`: the day of one that was for "today". */
export const isOver = (s: Suggestion, opened: number, now: number) => swissDate(now) > swissDate(s.day ?? opened);
const WHAT: Record<string, string> = { event: 'Event', lifts: 'Skiing', trails: 'Mountain biking', hike: 'Hike' };
// ("Attraction" says nothing)
const what = (s: Suggestion) =>
  'kind' in s.why ? ((w) => (w === 'Attraction' ? 'Day trip' : w))(placeKind(s.why.kind)) : WHAT[s.why.is];
/** Over the name, what it is and when: "Skiing · today", "Museum · Saturday". */
export const kicker = (s: Suggestion, now: number) => dotted(what(s), dayWord(s.day, now));
/** One line that makes one look forward: the photo's own, where there is one of that place, else what the data says. */
export function lineOf(s: Suggestion, pick: Pick | undefined, data: Data, now: number, language: string): Line {
  const own = pick?.isOfPlace ? pick.photo?.line : undefined,
    w = s.why;
  if (own?.[language]) return [name(own[language])];
  if (own?.en) return [own.en];
  if (w.is === 'event')
    return dotted(w.start > now ? swissHm(w.start) : w.end !== null ? `until ${swissHm(w.end)}` : '', [name(w.venue)]);
  if (w.is === 'lifts') return areaLine(data.ski.find((a) => a.id === keyOf(s)) ?? { lifts: w.all, km: 0 }, 'ski');
  if (w.is === 'trails') return [`${w.km} km of trails`];
  if (w.is === 'hike')
    return ((h) => dotted(`${duration(w.minutes)} on foot`, h && `up to ${h.top} m`))(
      data.hikes.find((h) => h.id === keyOf(s)),
    );
  return ((town) => (town ? [name(town)] : []))(data.trips.find((t) => t.id === keyOf(s))?.town);
}
const hours = (v: { from?: string; until?: string }) =>
  v.from ? `opens ${v.from}` : v.until ? `until ${v.until}` : '';
/** What one has to know of today besides: "13 lifts open", "until 17:00", "check the opening hours". */
export const noteOf = ({ why: w }: Suggestion) =>
  w.is === 'lifts' && w.open !== null
    ? liftsOpen(w.open)
    : w.is === 'visit'
      ? hours(w)
      : w.is === 'check'
        ? 'check the opening hours'
        : '';
/** The promise: when to leave, and how long it takes. "Leave 13:01", "there in 1 h 26 min"; "8 min walk"; "38 km away" while nobody has said. */
export function promise(s: Suggestion, now: number): { leave: string | null; there: string } | null {
  const t = takes(s.travel);
  if (s.travel === 'none') return null;
  if (!t) return { leave: null, there: away(s.km) };
  if (t.leave !== null) return { leave: `Leave ${swissHm(t.leave)}`, there: `there in ${duration(t.minutes)}` };
  return t.by
    ? { leave: null, there: `${duration(t.minutes)} away` }
    : { leave: otherDay(s, now) === null ? 'Leave now' : null, there: way(t.minutes, null) };
}
/** The second line on its own page: "Ski area · 24 ski lifts", "Museum · until 17:00", "14:00 · Münsterplatz", "Hike of 3 h 15 min". */
export function facts(s: Suggestion, now: number): Line {
  const w = s.why;
  if (w.is === 'event')
    return dotted(w.start > now || w.end === null ? swissHm(w.start) : `until ${swissHm(w.end)}`, [name(w.venue)]);
  if (w.is === 'lifts') return w.open === null ? dotted('Ski area', lifts(w.all)) : [liftsOpen(w.open)];
  if (w.is === 'trails') return isTown(s) ? [`${w.km} km of trails`] : dotted('Mountain biking', `${w.km} km`);
  if (w.is === 'hike') return [`Hike of ${duration(w.minutes)}`];
  return dotted(placeKind(w.kind), w.is === 'visit' ? hours(w) : w.is === 'check' ? 'check the opening hours' : '');
}
/** An area in its list: "24 ski lifts · 91 km of runs". */
export const areaLine = (a: { lifts: number; km: number }, sport: 'ski' | 'mtb') =>
  dotted(a.lifts > 0 ? lifts(a.lifts) : '', a.km > 0 ? `${a.km} km of ${sport === 'ski' ? 'runs' : 'trails'}` : '');
/** A hike in its list: "3 h 15 min · 13 km · 100 m up". */
export const hikeLine = (h: Hike) => dotted(duration(h.minutes), `${h.km} km`, `${h.up} m up`);
/** Exactly from where to where, as its name may leave that out. */
export const stretch = (s: Suggestion, data: Data) =>
  ((h) => (h && hikeTitle(h) !== s.name ? hikeTitle(h) : null))(
    s.kind === 'hike' ? data.hikes.find((x) => x.id === keyOf(s)) : undefined,
  );
/** Until when in the year the high ways are under snow, roughly; null in summer. */
export const snowNote = (now: number) =>
  ((m) => (m >= 3000 ? null : `Above about ${m} m there is usually snow on the ways at this time of the year.`))(
    snowFree(now),
  );
