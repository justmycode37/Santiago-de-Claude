import catalog from '../../../shared/search-categories.json' with { type: 'json' };
import { flow, intent, normalized, withinSearch } from './search-intent.ts';
import { loadRules, rulesNow } from './rules.ts';
import { distKm } from './geo.ts';
import { openState, weekLines, type OpenState } from './opening-hours.ts';
import { KANTE } from './engine.ts';
import { publicPoint } from './public-points.ts';
import { PlaceKind as EngineKind, coord, ll, placeInfo, type Place, type PlaceInfo } from './kante-api.ts';
export type PlaceKind =
  | 'food'
  | 'cafe'
  | 'bar'
  | 'shop'
  | 'health'
  | 'money'
  | 'toilet'
  | 'drink'
  | 'sport'
  | 'bed'
  | 'building'
  | 'mountain'
  | 'nature'
  | 'station'
  | 'other';
export type PlaceBbox = [west: number, south: number, east: number, north: number];
interface PlaceSearchOptions {
  center?: LngLat;
  publicMap?: boolean; // Only for a category around a public map centre, never the search origin.
  origin?: LngLat | null;
  radiusKm?: number;
  bbox?: PlaceBbox | null;
}
export interface PlaceSearchResult {
  title: string;
  subtitle: string;
  category: string;
  address: string;
  kind: PlaceKind;
  lngLat: LngLat;
  origin: 'place';
  source: 'osm';
  id: string;
  distance: number | null;
  building?: boolean;
  openNow?: boolean | null;
  openText?: string;
  website?: string;
  photo?: string;
  hours?: string;
  phone?: string;
  wheelchair?: string;
  score?: number;
  prominence?: number;
  details?: boolean;
  info?: PlaceInfo;
  unnamed?: boolean;
}
export interface PlaceSearchAnswer {
  category: string | null;
  openNow: boolean;
  results: PlaceSearchResult[];
}
export interface PlacePhoto {
  url: string;
  logo?: boolean;
}
export interface PlaceDetails {
  title: string;
  category: string;
  address: string;
  lngLat: LngLat | null;
  open: OpenState | null;
  weekHours: string[];
  hoursText: string;
  phone: string;
  website: string;
  summary: string;
  wheelchair: string;
  photos: PlacePhoto[];
}
export interface PlaceRef {
  title: string;
  category?: string;
  address?: string;
  lngLat?: LngLat | null;
  id?: string;
  kanteId?: string;
  info?: PlaceInfo;
  photo?: string;
  photoIsLogo?: boolean;
}
type Found = Omit<PlaceSearchResult, 'subtitle'> & { subtitle?: string };
type Origin = LngLat | null | undefined;
type Bbox = PlaceBbox | null | undefined;
const WHEEL: Record<string, string> = {
  yes: 'Wheelchair accessible',
  limited: 'Partly wheelchair accessible',
  no: 'Not wheelchair accessible',
};
export const CATEGORIES = catalog.map(({ label, words, tags, names }) => ({
  label,
  words,
  tags,
  names: names ? new RegExp(names, 'i') : undefined,
}));
const distance = (a: LngLat, b: LngLat) => distKm(a, b) * 1000,
  round = (x: number) => x.toFixed(3);
const formatDistance = (m: number) =>
  m < 950
    ? `${Math.max(10, Math.round(m / 10) * 10)} m`
    : m < 9950
      ? `${(Math.round(m / 100) / 10).toFixed(1)} km`
      : `${Math.round(m / 1000)} km`;
const bboxOf = (b: PlaceBbox) => ({ southWest: coord([b[0], b[1]]), northEast: coord([b[2], b[3]]) });
const nearCoord = (c: LngLat) => coord([+round(c[0]), +round(c[1])]);
const withScheme = (u: string | undefined) => (!u ? '' : /^https?:\/\//.test(u) ? u : 'https://' + u);
// OpenStreetMap separates several values of a tag with ";": a phone or website is the first of them.
export const firstValue = (s: string | null | undefined): string => (s ? s.split(';')[0].trim() : '');
export const telHref = (phone: string | null | undefined, n = firstValue(phone).replace(/[^\d+]/g, '')): string =>
  /\d/.test(n) ? 'tel:' + n : '';
function matchCategory(text: string, whole = false) {
  const hit = intent<{ label: string } | null>({ category: { text, whole } });
  return hit ? (CATEGORIES.find((c) => c.label === hit.label) ?? null) : null;
}
const subtitle = (r: Found) =>
  [
    r.category,
    r.distance != null ? formatDistance(r.distance) : '',
    r.openText ? r.openText.split(' · ')[0] : r.openNow === true ? 'Open' : r.openNow === false ? 'Closed' : '',
    r.address,
  ]
    .filter(Boolean)
    .join(' · ');
function ordered<T>(list: T[], mode: string, row: (r: T) => object, limit?: number): T[] {
  const order = rulesNow()!<{ hits: number[] }>('ranking', { list: mode, hits: list.map(row), limit });
  return order.hits.map((i) => list[i]);
}
function dedupe(list: Found[]) {
  return ordered(list, 'dedupe', (r) => ({ title: r.title, ll: r.lngLat, building: r.building }));
}
const cache = new Map<string, unknown>();
export const clearPlaceAnswers = () => cache.clear();
const cachePut = <T>(key: string, data: T): T => (
  cache.size > 200 && cache.delete(cache.keys().next().value!), cache.set(key, data).get(key) as T
);
async function engineSearch(req: Parameters<typeof KANTE.search>[0]) {
  const key = `kante ${JSON.stringify(req)}`;
  return cache.has(key)
    ? (cache.get(key) as Awaited<ReturnType<typeof KANTE.search>>)
    : cachePut(key, await KANTE.search(req));
}
export interface Feature {
  kind: import('./search-result.ts').SearchKind;
  tagKind: PlaceKind;
  what: string;
  address: string;
  serves: string;
  category: string;
  place: boolean;
  building: boolean;
  unnamed: boolean;
  searchable: boolean;
}
export function describePlaces(places: Place[], filterCategory?: string | null) {
  const features = places.map(({ name, detail, category, tag, icon, id, info }) => ({
    name,
    detail,
    category,
    tag,
    icon,
    id,
    origin: 'kante',
    filterCategory,
    cuisine: info?.cuisine,
    diet: info?.diet,
    stars: info?.stars,
  }));
  return flow<Feature[]>({ features })!;
}
function fromEngine(p: Place, f: Feature, origin: Origin): Found {
  const lngLat = publicPoint(ll(p.pos));
  const info = placeInfo(p.info) || {},
    hours = info.openingHours || '',
    open = openState(hours);
  return {
    title: p.name,
    category: f.category,
    address: f.address,
    kind: f.tagKind,
    lngLat,
    origin: 'place',
    source: 'osm',
    id: p.id,
    building: f.building,
    distance: origin ? distance(origin, lngLat) : null,
    website: withScheme(firstValue(info.website)),
    hours,
    phone: firstValue(info.phone),
    wheelchair: info.wheelchair || '',
    photo: info.image || '',
    openNow: open ? open.open : null,
    openText: open ? open.text : '',
    score: (p.prominence ?? 0) / 10,
    prominence: p.prominence,
    details: true,
    info,
    unnamed: f.unnamed,
  };
}
type Nearby = { lngLat: LngLat; unnamed?: boolean; id?: string };
export const nearestFirst = <T extends Nearby>(list: T[], from: LngLat, limit?: number): T[] =>
  ordered(list, 'nearest', (r) => ({ distance: distance(from, r.lngLat), unnamed: r.unnamed, id: r.id }), limit);
export const nearestPool = <T extends Nearby>(list: T[], from: LngLat, n = 30): T[] => nearestFirst(list, from, n);
const inside = (r: Found, b: Bbox) =>
  !b || (r.lngLat[0] >= b[0] && r.lngLat[0] <= b[2] && r.lngLat[1] >= b[1] && r.lngLat[1] <= b[3]);
// A saved card uses its own information. Its title and coordinates are never search terms.
async function details(r: PlaceRef): Promise<PlaceDetails> {
  const info = r.info || {};
  let photo = r.photo || info.image || '',
    logo = !!(r.photoIsLogo && photo);
  if (!photo && info.logo) [photo, logo] = [info.logo, true];
  const week = weekLines(info.openingHours);
  return {
    title: r.title,
    category: r.category || '',
    address: r.address || '',
    lngLat: r.lngLat || null,
    open: openState(info.openingHours),
    weekHours: week,
    hoursText: week.length ? '' : info.openingHours || '',
    phone: firstValue(info.phone),
    website: withScheme(firstValue(info.website)),
    summary: info.cuisine ? info.cuisine[0].toUpperCase() + info.cuisine.slice(1) : '',
    wheelchair: (info.wheelchair && WHEEL[info.wheelchair]) || '',
    photos: photo ? [{ url: photo, logo }] : [],
  };
}
async function showDetails(r: PlaceRef, show: (d: PlaceDetails) => void): Promise<void> {
  const d = await details(r).catch(() => null);
  if (d) show(d);
}
export function splitOpenNow(text: string): [string, boolean] {
  const result = normalized<{ text: string; open: boolean }>({ open: text });
  return [result.text, result.open];
}
export const openFirst = <T extends { openNow?: boolean | null }>(list: T[]): T[] =>
  ordered(list, 'open', (r) => ({ open: r.openNow }));
async function search(
  text: string,
  { center, origin, radiusKm = 1.5, bbox, publicMap }: PlaceSearchOptions = {},
): Promise<PlaceSearchAnswer> {
  // Resolve category intent before allowing an area search.
  if (!rulesNow()) await loadRules();
  interface Request {
    q: string;
    limit: number;
    tags?: string[];
    named?: number;
    radius?: number;
  }
  interface Plan {
    request: Request | null;
    label: string | null;
    open: boolean;
    timeout: number;
  }
  const plan = (named?: number) =>
    flow<Plan>({
      places: { text, publicMap: !!publicMap, radiusKm, area: !!bbox, named },
    });
  const initial = plan();
  if (!initial) throw new Error('Search unavailable');
  const lookup = async (req: Request) => {
    const area = bbox ? { within: bboxOf(bbox) } : { radiusM: req.radius };
    const data = await withinSearch(
      engineSearch(
        req.tags
          ? { q: req.q, near: nearCoord(center!), tags: req.tags, limit: req.limit, named: req.named, ...area }
          : { q: req.q, limit: req.limit },
      ),
      initial.timeout,
    );
    const facts = describePlaces(data.results, initial.label);
    return dedupe(
      data.results.flatMap((p, i) => {
        const f = facts[i];
        if (p.kind !== EngineKind.POI || !p.name || !f.searchable) return [];
        const row = fromEngine(p, f, origin);
        return inside(row, bbox) ? [row] : [];
      }),
    );
  };
  let list: Found[] = [];
  if (initial.request && center) {
    list = await lookup(initial.request);
    if (initial.request.tags) {
      const next = plan(list.filter((r) => !r.unnamed).length)?.request;
      if (next) list = await lookup(next);
      list = nearestFirst(list, origin || center);
    }
  }
  return {
    category: initial.label,
    openNow: initial.open,
    results: list.map((r) => ({ ...r, subtitle: subtitle(r) })),
  };
}
async function reverse(lngLat: LngLat) {
  return pinLabel(await KANTE.reverse(coord(lngLat)).catch(() => null));
}
export function pinLabel(p: Place | null) {
  if (!p?.name || p.distM == null) return null;
  const name = p.kind === EngineKind.POI || p.tag ? p.name : p.name.replace(/(\s\d+\s?[a-z]?)\.\d+$/i, '$1');
  return { title: p.distM > 80 ? `Near ${name}` : name };
}
export const PlaceSearch = {
  search,
  details,
  showDetails,
  reverse,
  matchCategory: (t: string, whole = false): string | null => matchCategory(t, whole)?.label ?? null,
  attribution: 'Places © OpenStreetMap contributors',
  formatDistance,
};
// Compact columnar map-places tile file codec (Node-safe).
export const tileFileName = (key: string) => `${key}.c.json`;
export function tileFile(v: string, rows: MapPlaceRow[]): MapPlaceTileFile {
  const x: number[] = [],
    y: number[] = [],
    c: number[] = [],
    n: (string | 0)[] = [],
    d: MapPlaceTileFile['d'] = {},
    lastRow = new Map<string, number>();
  let lastX = 0,
    lastY = 0;
  rows.forEach(([lon, lat, catId, name, det], i) => {
    const mx = Math.round(lon * 1e6),
      my = Math.round(lat * 1e6);
    if (mx / 1e6 !== lon || my / 1e6 !== lat) throw new Error(`map-places: ${lon},${lat} has more than six decimals`);
    if (typeof name !== 'string' && name !== 0) throw new Error(`map-places: the name of ${lon},${lat} is ${name}`);
    if (det && (!Object.keys(det).length || Object.values(det).some((val) => val === undefined)))
      throw new Error(`map-places: the details of ${lon},${lat} are empty or have a value undefined`);
    x.push(mx - lastX);
    y.push(my - lastY);
    [lastX, lastY] = [mx, my];
    c.length && c[c.length - 2] === catId ? c[c.length - 1]++ : c.push(catId, 1);
    n.push(name);
    for (const [k, value] of Object.entries(det || {})) {
      const field = (d[k as keyof MapPlaceDetails] ||= [[], []]);
      field[0].push(i - (lastRow.get(k) ?? 0));
      field[1].push(value);
      lastRow.set(k, i);
    }
  });
  return { v, x, y, c, n, d };
}
export function rowsOfTile(file: MapPlaceTileFile): MapPlaceRow[] | null {
  if (
    !file ||
    !Array.isArray(file.x) ||
    !Array.isArray(file.y) ||
    !Array.isArray(file.n) ||
    !Array.isArray(file.c) ||
    !file.d ||
    typeof file.d !== 'object' ||
    file.y.length !== file.x.length ||
    file.n.length !== file.x.length ||
    file.c.length % 2
  )
    return null;
  const count = file.x.length,
    rows: MapPlaceRow[] = new Array(count);
  let x = 0,
    y = 0,
    at = 0;
  for (let r = 0; r < file.c.length; r += 2) {
    const end = at + file.c[r + 1];
    if (!(end > at && end <= count)) return null;
    for (; at < end; at++) rows[at] = [(x += file.x[at]) / 1e6, (y += file.y[at]) / 1e6, file.c[r], file.n[at]];
  }
  if (at !== count) return null;
  for (const [k, field] of Object.entries(file.d)) {
    const [steps, values] = field || [];
    if (!Array.isArray(steps) || !Array.isArray(values) || steps.length !== values.length) return null;
    for (let j = 0, i = 0; j < steps.length; j++) {
      if (!((i += steps[j]) >= 0 && i < count) || (j && !steps[j])) return null;
      ((rows[i][4] ||= {}) as Record<string, unknown>)[k] = values[j];
    }
  }
  return rows;
}
// The shared rules return text or indices. Selection still uses each original row.
export const fillText = (title: string, kind: string, typed: string): string =>
  normalized<string>({ fill: { title, address: kind === 'address', typed } });
export const placeOf = (kind: string, sub: string | undefined): string | null =>
  kind === 'address' && sub ? normalized<string | null>({ town: sub }) : null;
export const onStreet = (text: string, street: string): boolean => normalized<boolean>({ street: { text, street } });
export const withPlace = (text: string, street: string, place: string): string =>
  normalized<string>({ street: { text, street, place } });

export function onceEach<T extends { name: string; detail?: string; kind?: number }>(places: T[], stops = false): T[] {
  const ask = rulesNow()!;
  const hits = places.map((p) => ({
    title: p.name,
    detail: p.detail,
    kind: p.kind === EngineKind.STATION ? 'station' : '',
  }));
  return ask<{ hits: number[] }>('ranking', { hits, stops }).hits.map((i) => places[i]);
}
