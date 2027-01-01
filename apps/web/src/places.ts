import { openState, weekLines, type OpenState } from './opening-hours.ts';
import { KANTE } from './engine.ts';
import { PlaceKind as EngineKind, coord, type Place, type PlaceInfo } from './kante-api.ts';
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
const WHEEL: Record<string, string> = {
  yes: 'Wheelchair accessible',
  limited: 'Partly wheelchair accessible',
  no: 'Not wheelchair accessible',
};
const formatDistance = (m: number) =>
  m < 950
    ? `${Math.max(10, Math.round(m / 10) * 10)} m`
    : m < 9950
      ? `${(Math.round(m / 100) / 10).toFixed(1)} km`
      : `${Math.round(m / 1000)} km`;
const withScheme = (u: string | undefined) => (!u ? '' : /^https?:\/\//.test(u) ? u : 'https://' + u);
// OpenStreetMap separates several values of a tag with ";": a phone or website is the first of them.
export const firstValue = (s: string | null | undefined): string => (s ? s.split(';')[0].trim() : '');
export const telHref = (phone: string | null | undefined, n = firstValue(phone).replace(/[^\d+]/g, '')): string =>
  /\d/.test(n) ? 'tel:' + n : '';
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
async function reverse(lngLat: LngLat) {
  return pinLabel(await KANTE.reverse(coord(lngLat)).catch(() => null));
}
export function pinLabel(p: Place | null) {
  if (!p?.name || p.distM == null) return null;
  const name = p.kind === EngineKind.POI || p.tag ? p.name : p.name.replace(/(\s\d+\s?[a-z]?)\.\d+$/i, '$1');
  return { title: p.distM > 80 ? `Near ${name}` : name };
}
export const PlaceSearch = {
  details,
  showDetails,
  reverse,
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
