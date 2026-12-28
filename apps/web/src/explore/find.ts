// The lists behind Explore's tiles: everything of a kind, the nearest first.
import { distM } from '../geo.ts';
import { fold } from '../search-history.ts';
import { hikeTitle, isFound, plain, type Data, type Trip } from './data.ts';
import { pickRow, type Photos, type Pick } from './photos.ts';
import { sortOf } from './rules.ts';
import { areaLine, dotted, hikeLine, placeKind, type Line } from './words.ts';
export type List = 'ski' | 'mtb' | 'hikes' | 'trips';
export const LISTS: List[] = ['ski', 'mtb', 'hikes', 'trips'];
/** `km` as the crow flies; null: no stop is near it. `id`: an area's, a hike's or a place's. */
export interface Row {
  id: string;
  title: string;
  line: Line;
  km: number | null;
  place?: Trip;
}
/** All of a list that have every word of the search; ski and bike areas also by the towns they are in. */
export function find(list: List, data: Data, here: LngLat, query = '', isFree = false): Row[] {
  const words = fold(query).split(' ').filter(Boolean),
    q = plain(query),
    km = (p: LngLat | null) => p && distM(here, p) / 1000;
  const fits = (...texts: string[]) =>
    ((all) => words.every((w) => all.some((t) => t.includes(w))))(words.length ? texts.map(fold) : []);
  const rows: Row[] =
    list === 'hikes'
      ? data.hikes
          .filter((x) => x.isFree === isFree && fits(x.name, x.from, x.to))
          .map((x) => ({ id: x.id, title: hikeTitle(x), line: hikeLine(x), km: km(x.start) }))
      : // (a park, a bridge or a fountain is no day trip, but can be looked for)
        list === 'trips'
        ? data.trips
            .filter(
              (t) =>
                (!isFree || t.wheelchair === 'yes') &&
                (words.length > 0 || sortOf(t) !== 'stroll') &&
                fits(t.name, t.town, placeKind(t.kind)),
            )
            .map((t) => ({
              id: t.id,
              title: t.name,
              line: dotted(placeKind(t.kind), t.town ? [{ name: t.town }] : null),
              km: km(t.at),
              place: t,
            }))
        : data[list]
            .filter((a) => fits(a.name) || isFound(a, q))
            .map((a) => ({ id: a.id, title: a.name, line: areaLine(a, list), km: km(a.door) }));
  return rows.sort((a, b) => (a.km ?? Infinity) - (b.km ?? Infinity) || (a.title < b.title ? -1 : 1));
}
const EXAMPLE: Record<List, string | null> = { ski: 'ski', mtb: 'mtb', hikes: 'hike', trips: null };
export const photoKind = (list: List) => EXAMPLE[list] ?? 'trip';
export const pickOf = (photos: Photos, list: List, r: Row, day: number): Pick | null =>
  pickRow(
    photos,
    list === 'trips' ? [`trips/${r.id}`, `sights/${r.id}`] : [`${list}/${r.id}`],
    EXAMPLE[list],
    list === 'hikes' || r.place?.kind === 'viewpoint',
    r.id,
    day,
  );
