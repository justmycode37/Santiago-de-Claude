// What Explore can suggest and list without asking anybody: the iPhone app's own files (explore/*.json, tools/explore-from-ios.mts).
import { fold } from '../search-history.ts';
type Row = (string | number)[];
/** A ski or bike area. `door`: the lift to go to; null: no stop is near one. `plain`: all of its name, `towns`: those with a stop in it, both without accents and spaces. */
export interface Area {
  id: string;
  name: string;
  lifts: number;
  km: number;
  door: LngLat | null;
  plain: string;
  towns: string[];
}
/** A signed route, or a stage of one. `level`: 0 easy, 1 a mountain path, 2 difficult; `hasStops`: near its start and its end; `isWhole`: the route has no other stage. */
export interface Hike {
  id: string;
  name: string;
  from: string;
  to: string;
  km: number;
  up: number;
  minutes: number;
  top: number;
  level: number;
  isFree: boolean;
  hasStops: boolean;
  start: LngLat;
  isWhole: boolean;
}
/** A place with opening hours, or (`isOutside`) one in the open that has no door. `isOpenAir`: it has hours, and lies in the open all the same. `top`: how high up one walks to it (m). */
export interface Trip {
  id: string;
  kind: string;
  name: string;
  town: string;
  hours: string;
  website: string;
  wheelchair: string;
  at: LngLat;
  isOutside: boolean;
  isOpenAir: boolean;
  top: number;
}
export interface Data {
  ski: Area[];
  mtb: Area[];
  hikes: Hike[];
  trips: Trip[];
}
export const NO_DATA: Data = { ski: [], mtb: [], hikes: [], trips: [] };
export const FILES = ['ski', 'mtb', 'hikes', 'trips', 'sights'] as const;
export const plain = (s: string) => fold(s).replace(/[^a-z0-9]+/g, '');
const text = (r: Row, i: number) => String(r[i] ?? ''),
  num = (r: Row, i: number) => Number(r[i] ?? 0);
const point = (r: Row, i: number): LngLat | null =>
  typeof r[i] === 'number' && typeof r[i + 1] === 'number' ? [r[i + 1] as number, r[i] as number] : null;
const some = <T>(x: T | null): x is T => x !== null;
const area = (r: Row): Area => ({
  id: text(r, 0),
  name: text(r, 1).split('/')[0].trim().replace(/ - /g, ' – '),
  lifts: num(r, 2),
  km: num(r, 3),
  door: point(r, 5),
  plain: plain(text(r, 1)),
  towns: text(r, 4).split(' ').filter(Boolean),
});
const hike = (r: Row): Hike | null =>
  ((start) =>
    start && {
      id: text(r, 0),
      name: text(r, 1),
      from: text(r, 2),
      to: text(r, 3),
      km: num(r, 4),
      up: num(r, 5),
      minutes: num(r, 6),
      top: num(r, 7),
      level: num(r, 8),
      isFree: r[9] === 1,
      hasStops: r[10] === 1,
      start,
      isWhole: false,
    })(point(r, 11));
const trip = (r: Row): Trip | null =>
  ((at) =>
    at && {
      id: text(r, 0),
      kind: text(r, 1),
      name: text(r, 2),
      town: text(r, 3),
      hours: text(r, 4),
      website: text(r, 5),
      wheelchair: text(r, 6),
      at,
      isOutside: false,
      isOpenAir: r[9] === 1,
      top: 0,
    })(point(r, 7));
const sight = (r: Row): Trip | null =>
  ((at) =>
    at && {
      id: text(r, 0),
      kind: text(r, 1),
      name: text(r, 2),
      town: text(r, 3),
      hours: '',
      website: '',
      wheelchair: '',
      at,
      isOutside: true,
      isOpenAir: false,
      top: num(r, 6),
    })(point(r, 4));
export function readData(files: Partial<Record<(typeof FILES)[number], Row[]>>): Data {
  const hikes = (files.hikes ?? []).map(hike).filter(some),
    stages = new Map<string, number>();
  for (const h of hikes) stages.set(h.name, (stages.get(h.name) ?? 0) + 1);
  for (const h of hikes) h.isWhole = stages.get(h.name) === 1;
  return {
    ski: (files.ski ?? []).map(area),
    mtb: (files.mtb ?? []).map(area),
    hikes,
    trips: [...(files.trips ?? []).map(trip), ...(files.sights ?? []).map(sight)].filter(some),
  };
}
/** Whether an area has the text (`plain`) in its name, or is in a town whose name starts with it (Davos: Parsenn, Jakobshorn …). */
export const isFound = (a: Area, q: string) =>
  !!q && (a.plain.includes(q) || (q.length >= 3 && a.towns.some((t) => t.startsWith(q))));

/** The town once where both ends are in it, and without its canton: "Zermatt, Blauherd – Sunnegga", "Furi – Zermatt". */
export function ends(from: string, to: string): string {
  const both = [from, to].map((e) => e.replace(/ \([A-Z]{1,2}\)$/, ''));
  const [a, b] = both.map((e) =>
    ((m) => (m ? { town: m[1], spot: m[2] ?? m[3] } : { town: e, spot: undefined }))(
      /^(.+?)(?:, (.+)| \((.+)\))$/.exec(e),
    ),
  );
  if (a.town !== b.town) return both.join(' – ');
  return a.spot && b.spot ? `${a.town}, ${a.spot} – ${b.spot}` : `${a.spot ?? both[0]} – ${b.spot ?? both[1]}`;
}
function towns(from: string, to: string): string {
  const [a, b] = [from, to].map((s) =>
    s
      .split(/[,(]/)[0]
      .trim()
      .replace(/ [A-Z]{2}$/, ''),
  );
  return a === b || !a || !b ? ends(from, to) : `${a} – ${b}`;
}
const isRound = (h: Hike) => h.from === h.to;
/** Where it goes says more than the name of the long route it is a part of: "Magglingen – Biel/Bienne", and a round's name. */
export const hikeTitle = (h: Hike) => (isRound(h) ? h.name : ends(h.from, h.to));
/** What one looks forward to, on a photo: the route's own name where this is all of it ("Eiger Trail"), else the two towns, "Bern – Münsingen". */
export const invitation = (h: Hike) => (isRound(h) || h.isWhole ? h.name : towns(h.from, h.to));
