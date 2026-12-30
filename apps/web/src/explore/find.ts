// The lists behind Explore's tiles: everything of a kind, the nearest first.
import { distM } from '../geo.ts';
import { rulesNow } from '../rules.ts';
import { hikeTitle, type Data, type Trip } from './data.ts';
import { pickRow, type Photos, type Pick } from './photos.ts';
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
  const km = (p: LngLat | null) => p && distM(here, p) / 1000;
  const entries =
    list === 'hikes'
      ? data.hikes.map((x) => ({
          title: hikeTitle(x),
          text: [x.name, x.from, x.to].join(' '),
          km: km(x.start),
          accessible: x.isFree,
        }))
      : list === 'trips'
        ? data.trips.map((t) => ({
            title: t.name,
            text: [t.town, placeKind(t.kind)].join(' '),
            km: km(t.at),
            accessible: t.wheelchair === 'yes',
            category: t.kind,
          }))
        : data[list].map((a) => ({ title: a.name, km: km(a.door), alias: a.plain, towns: a.towns }));
  const indices = rulesNow()?.<number[]>('explore', { find: { topic: list, query, free: isFree, rows: entries } });
  return (indices ?? []).map((i) => {
    const { title, km } = entries[i];
    if (list === 'hikes') {
      const hike = data.hikes[i];
      return { id: hike.id, title, km, line: hikeLine(hike) };
    }
    if (list === 'trips') {
      const place = data.trips[i];
      const line = dotted(placeKind(place.kind), place.town ? [{ name: place.town }] : null);
      return { id: place.id, title, km, line, place };
    }
    const area = data[list][i];
    return { id: area.id, title, km, line: areaLine(area, list) };
  });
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
