// Which photo a suggestion, a row and an activity has (the iPhone app's ExplorePhotos), and where a browser gets it. Every photo says whose it is.
import { swissParts } from '../swiss-time.ts';
import type { Trip } from './data.ts';
import { keyOf, type Suggestion } from './rules.ts';
export type Season = 'winter' | 'summer';
/** As explore/photos.json has it. `focus`: what every crop keeps in sight, 0…1 from the upper left, of the app's upright part, or of the whole photo where that is all there is; `wide`: of the
 * whole photo; `tone`: its average colour; `bundled`: its files are here, 2: a wide one too; `width`: how wide it is on Commons. */
export interface Photo {
  name: string;
  commons: string;
  source?: string;
  author: string;
  licence: string;
  licenceURL: string;
  focus: [number, number];
  wide?: [number, number];
  tone: string;
  line?: Record<string, string>;
  season?: Season;
  bundled?: 1 | 2;
  width?: number;
  folder: string;
}
export interface Photos {
  activities: Record<string, Photo[]>;
  places: Record<string, Photo[]>;
}
/** `isOfPlace`: it shows that very place, else it is an example of what one does there, and said to be. `tone`: the colour of a card without a photo. */
export interface Pick {
  photo: Photo | null;
  isOfPlace: boolean;
  tone: Photo | null;
}
export const isExample = (p: Pick | undefined) => !!p?.photo && !p.isOfPlace;
export const pageOf = (p: Photo) =>
  p.source ?? 'https://commons.wikimedia.org/wiki/File:' + encodeURIComponent(p.commons.replaceAll(' ', '_'));
export const titleOf = (p: Photo) => p.commons.replace(/\.\w+$/, '').replaceAll('_', ' ');
export const creditOf = (p: Photo) => `${p.author}, ${p.licence}`;
/** Snow lies in the mountains from December to April; a green meadow then would promise what is not there. */
export const seasonOf = (ms: number): Season => ([12, 1, 2, 3, 4].includes(swissParts(ms).month) ? 'winter' : 'summer');

// Where it is
const WIDTHS = [500, 960, 1280, 1920];
/** A photo that is not here comes from Wikimedia Commons, in one of the widths it keeps ready. */
export const commonsAt = (p: Photo, width: number) =>
  ((n) => `https://thumb.wikimedia.org/wikipedia/commons/thumb/${p.folder[0]}/${p.folder}/${n}/${width}px-${n}`)(
    encodeURIComponent(p.commons.replaceAll(' ', '_')).replace(
      /['*]/g,
      (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase(),
    ),
  );
const fromCommons = (p: Photo) =>
  ((widths) => (widths.length ? widths : [WIDTHS[0]]))(WIDTHS.filter((w) => w < (p.width ?? Infinity)))
    .map((w) => `${commonsAt(p, w)} ${w}w`)
    .join(', ');
export interface Source {
  type?: string;
  media?: string;
  srcset: string;
}
/** What a <picture> is made of: `wide`: it fills a wide window, where the upright part would be a small piece made large. */
export function sourcesOf(p: Photo, wide: boolean): { sources: Source[]; src: string; isRemote: boolean } {
  const file = (rest: string) => `explore/photos/${p.name}${rest}`,
    media = '(min-aspect-ratio: 1/1)';
  if (!p.bundled) return { sources: [{ srcset: fromCommons(p) }], src: commonsAt(p, WIDTHS[0]), isRemote: true };
  const upright = { type: 'image/avif', srcset: `${file('-640.avif')} 640w, ${file('-1080.avif')} 1080w` };
  const large =
    p.bundled === 2
      ? { type: 'image/avif', media, srcset: `${file('-wide-1400.avif')} 1400w, ${file('-wide-2400.avif')} 2400w` }
      : { media, srcset: `${commonsAt(p, 1280)} 1280w, ${commonsAt(p, 1920)} 1920w` };
  return { sources: wide ? [large, upright] : [upright], src: file('-480.jpg'), isRemote: false };
}

// The choice
/** What could not be had: now, and the last time (another try does not make it any likelier). */
export interface Shelf {
  missing: Set<string>;
  doubtful: Set<string>;
  isOnline: boolean;
}
export const SHELF: Shelf = { missing: new Set(), doubtful: new Set(), isOnline: true };
const canBeHad = (p: Photo, s: Shelf) => !!p.bundled || (s.isOnline && !s.doubtful.has(p.name));
/** The photo of the very place, the season's first; null: there is none. `isSeasonal`: one of the other season is none (a hike, a viewpoint: the meadow would be promised in the snow). */
function allOfPlace(all: Photos, keys: string[], day: number, isSeasonal: boolean, missing: Set<string>): Photo[] {
  const season = seasonOf(day),
    list = keys.map((k) => all.places[k]).find(Boolean) ?? [],
    rank = (p: Photo) => (p.season === season ? 0 : p.season ? 2 : 1);
  return list
    .filter((p) => !missing.has(p.name) && (!isSeasonal || rank(p) < 2))
    .map((p, i) => ({ p, i }))
    .sort((a, b) => rank(a.p) - rank(b.p) || a.i - b.i)
    .map(({ p }) => p);
}
export const ofPlace = (all: Photos, keys: string[], day: number, isSeasonal: boolean, shelf = SHELF): Photo | null =>
  ((list) => list.find((p) => !shelf.doubtful.has(p.name)) ?? list[0] ?? null)(
    allOfPlace(all, keys, day, isSeasonal, shelf.missing),
  );
/** The day trips that have a photo of their own to be had on that day. (What one does somewhere always has one: an example.) */
export const picturedTrips = (all: Photos, trips: Trip[], day: number, shelf = SHELF) =>
  new Set(
    trips
      .filter((t) =>
        allOfPlace(all, [`trips/${t.id}`, `sights/${t.id}`], day, t.kind === 'viewpoint', shelf.missing).some((p) =>
          canBeHad(p, shelf),
        ),
      )
      .map((t) => `trip:${t.id}`),
  );
/** Everything that has a photo of its very own on that day, not only an example, by suggestion. */
export function ownPhotos(all: Photos, trips: Trip[], day: number, shelf = SHELF): Set<string> {
  const own = picturedTrips(all, trips, day, shelf);
  for (const key of Object.keys(all.places)) {
    const [file, id] = [key.slice(0, key.indexOf('/')), key.slice(key.indexOf('/') + 1)],
      kind = ({ ski: 'ski', mtb: 'bike', hikes: 'hike' } as Record<string, string>)[file];
    if (kind && allOfPlace(all, [key], day, kind === 'hike', shelf.missing).some((p) => canBeHad(p, shelf)))
      own.add(`${kind}:${id}`);
  }
  return own;
}
/** A photo for a kind; `turn` takes another one of the season's. One that is on the screen already is not taken again while there are others. */
export function ofKind(
  all: Photos,
  kind: string,
  day: number,
  turn = 0,
  used: Set<string> = new Set(),
  missing: Set<string> = SHELF.missing,
): Photo | null {
  const season = seasonOf(day),
    some = (all.activities[kind] ?? []).filter((p) => !missing.has(p.name)),
    right = some.filter((p) => !p.season || p.season === season);
  const pool = right.length ? right : some,
    free = pool.filter((p) => !used.has(p.name)),
    from = free.length ? free : pool;
  return from[turn % from.length] ?? null;
}
/** Those whose subject would stand under a wide window's sidebar. */
export const underSidebar = (all: Photos) =>
  Object.values(all.activities)
    .flat()
    .filter((p) => p.wide && p.wide[0] < 0.3)
    .map((p) => p.name);
/** For a tile whose title stands in an upper corner: one whose subject is not under it. */
export function ofTile(
  all: Photos,
  kind: string,
  day: number,
  used: Set<string>,
  missing: Set<string> = SHELF.missing,
): Photo | null {
  const list = (all.activities[kind] ?? []).flatMap((_, i) => ofKind(all, kind, day, i, used, missing) ?? []);
  return list.find((p) => p.focus[0] >= 0.45) ?? list[0] ?? null;
}
const KEYS: Record<Suggestion['kind'], (key: string) => string[]> = {
  event: () => [],
  ski: (k) => [`ski/${k}`],
  bike: (k) => [`mtb/${k}`],
  hike: (k) => [`hikes/${k}`],
  trip: (k) => [`trips/${k}`, `sights/${k}`],
};
/** What one does there: somebody at it can stand for it, said to be an example. Nothing stands for a town, a castle or a museum. */
const EXAMPLE: Partial<Record<Suggestion['kind'], string>> = { event: 'event', ski: 'ski', bike: 'mtb', hike: 'hike' };
const isSeasonal = (s: Suggestion) => s.why.is === 'hike' || ('kind' in s.why && s.why.kind === 'viewpoint');
/** Of everything on the page in turn, each its own as far as there are enough; `before`: an example stays with its suggestion when others come and go. */
export function picks(
  all: Photos,
  list: Suggestion[],
  now: number,
  o: { before?: Map<string, Pick>; without?: Set<string>; shelf?: Shelf } = {},
): Map<string, Pick> {
  const shelf = o.shelf ?? SHELF,
    out = new Map<string, Pick>(),
    owns = new Map<string, Photo>(),
    stay = new Map<string, Photo>();
  for (const s of list) {
    const own = s.isAsked ? null : ofPlace(all, KEYS[s.kind](keyOf(s)), s.day ?? now, isSeasonal(s), shelf),
      was = o.before?.get(s.id);
    if (own) owns.set(s.id, own);
    if (was?.photo && !was.isOfPlace && !shelf.missing.has(was.photo.name)) stay.set(s.id, was.photo);
  }
  const used = new Set([...(o.without ?? []), ...[...stay.values(), ...owns.values()].map((p) => p.name)]);
  for (const s of list) {
    const own = owns.get(s.id),
      kind = EXAMPLE[s.kind],
      any = own ?? stay.get(s.id) ?? (kind ? ofKind(all, kind, s.day ?? now, 0, used, shelf.missing) : null);
    const tone =
      any ?? ofPlace(all, KEYS[s.kind](keyOf(s)), s.day ?? now, isSeasonal(s), { ...shelf, missing: new Set() });
    if (any || tone) out.set(s.id, { photo: any, isOfPlace: !!own, tone });
    if (any) used.add(any.name);
  }
  return out;
}
/** For a row of a list; null where the place has no photo of its own. */
export function pickRow(
  all: Photos,
  keys: string[],
  example: string | null,
  seasonal: boolean,
  id: string,
  day: number,
  shelf = SHELF,
): Pick | null {
  const best = ofPlace(all, keys, day, seasonal, { ...shelf, missing: new Set() }),
    own = ofPlace(all, keys, day, seasonal, shelf);
  if (!best || own) return own && { photo: own, isOfPlace: true, tone: own };
  // (always the same one for the same place)
  const photo = example
    ? ofKind(
        all,
        example,
        day,
        [...new TextEncoder().encode(id)].reduce((a, b) => a + b, 0),
        new Set(),
        shelf.missing,
      )
    : null;
  return { photo, isOfPlace: false, tone: photo ?? best };
}
/** All of them, each once, by name. */
export function credits(all: Photos): Photo[] {
  const seen = new Map<string, Photo>();
  for (const p of [...Object.values(all.activities), ...Object.values(all.places)].flat())
    if (!seen.has(pageOf(p))) seen.set(pageOf(p), p);
  return [...seen.values()].sort((a, b) => titleOf(a).localeCompare(titleOf(b), 'en', { numeric: true }));
}
