// Regions advertised by GetMeta (default: CH/LI), persisted in localStorage, plus map limits and stop-level feature checks.
import { countryOf } from './station-id.ts';

export type Lng_Lat = readonly [lng: number, lat: number];
export type Bounds = readonly [southWest: Lng_Lat, northEast: Lng_Lat];
export type RegionFeature = 'live' | 'platforms' | 'formation' | 'occupancy' | 'fare' | 'walk' | 'addresses' | 'hills' | 'search';
const REGION_FEATURES: readonly RegionFeature[] = ['live', 'platforms', 'formation', 'occupancy', 'fare', 'walk', 'addresses', 'hills', 'search'];

export interface RegionFeed { id: string; name: string; version: string; validFrom: string; validTo: string; live: boolean }
export interface Region {
  id: string; name: string; countries: readonly string[]; bounds: Bounds;
  validFrom: string; validTo: string; features: ReadonlySet<string>;
  attribution: readonly string[]; feeds: readonly RegionFeed[]; fareNetworks: readonly string[];
}
export interface CallLike { quay?: { stationId?: string; sloid?: string; id?: string } | null }

export const SWITZERLAND: Region = {
  id: 'ch', name: 'Switzerland and Liechtenstein', countries: ['ch', 'li'], bounds: [[5.7, 45.6], [10.7, 48.0]],
  validFrom: '', validTo: '', features: new Set<string>(REGION_FEATURES),
  attribution: ['Timetable and real-time data: opentransportdata.swiss'],
  feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '', validFrom: '', validTo: '', live: true }],
  fareNetworks: [],
};

interface MetaCoord { latE7?: number; lonE7?: number }
interface MetaRegion {
  id?: string; name?: string; countries?: readonly string[]; bounds?: { southWest?: MetaCoord; northEast?: MetaCoord };
  validFrom?: string; validTo?: string; features?: readonly string[]; attribution?: readonly string[];
  feeds?: readonly { id?: string; name?: string; version?: string; validFrom?: string; validTo?: string; realtime?: unknown }[];
  fareNetworks?: readonly string[];
}
const deg = (c: MetaCoord | undefined, k: 'latE7' | 'lonE7') => (c?.[k] ?? NaN) / 1e7;
const boxOk = (b: Bounds) => b.flat().every(Number.isFinite) && b[0][0] < b[1][0] && b[0][1] < b[1][1];

export function regionsOfMeta(meta: { regions?: readonly MetaRegion[] } | null | undefined): Region[] | null {
  const out: Region[] = [];
  for (const r of meta?.regions ?? []) {
    const bounds: Bounds = [[deg(r.bounds?.southWest, 'lonE7'), deg(r.bounds?.southWest, 'latE7')], [deg(r.bounds?.northEast, 'lonE7'), deg(r.bounds?.northEast, 'latE7')]];
    if (!r.id || !boxOk(bounds)) continue;
    out.push({
      id: r.id, name: r.name || r.id, countries: [...(r.countries ?? [])], bounds,
      validFrom: r.validFrom || '', validTo: r.validTo || '',
      features: new Set(r.features ?? []), attribution: [...(r.attribution ?? [])],
      feeds: (r.feeds ?? []).filter((f) => f.id).map((f) => ({ id: f.id!, name: f.name || f.id!, version: f.version || '', validFrom: f.validFrom || '', validTo: f.validTo || '', live: f.realtime != null })),
      fareNetworks: [...(r.fareNetworks ?? [])],
    });
  }
  return out.length ? out : null;
}

interface StoredRegion { id: string; name: string; countries: string[]; bounds: [[number, number], [number, number]]; validFrom: string; validTo: string; features: string[]; attribution: string[]; feeds: RegionFeed[]; fareNetworks: string[] }
export const toStored = (list: readonly Region[]): StoredRegion[] => list.map((r) => ({
  id: r.id, name: r.name, countries: [...r.countries], bounds: [[r.bounds[0][0], r.bounds[0][1]], [r.bounds[1][0], r.bounds[1][1]]],
  validFrom: r.validFrom, validTo: r.validTo, features: [...r.features], attribution: [...r.attribution],
  feeds: r.feeds.map((f) => ({ ...f })), fareNetworks: [...r.fareNetworks],
}));
export function fromStored(v: unknown): Region[] | null {
  if (!Array.isArray(v) || !v.length) return null;
  const out: Region[] = [], strs = (x: unknown) => (Array.isArray(x) ? x.filter((s): s is string => typeof s === 'string') : []);
  const str = (x: unknown) => (typeof x === 'string' ? x : '');
  for (const r of v as Partial<StoredRegion>[]) {
    const b = r?.bounds;
    if (!r || typeof r.id !== 'string' || !r.id || !Array.isArray(b) || b.length !== 2 || !b.every((c) => Array.isArray(c) && c.length === 2) || !boxOk(b)) return null;
    out.push({
      id: r.id, name: str(r.name) || r.id, countries: strs(r.countries), bounds: [[b[0][0], b[0][1]], [b[1][0], b[1][1]]],
      validFrom: str(r.validFrom), validTo: str(r.validTo), features: new Set(strs(r.features)), attribution: strs(r.attribution),
      feeds: (Array.isArray(r.feeds) ? r.feeds : []).filter((f) => f && typeof f.id === 'string' && f.id)
        .map((f) => ({ id: f.id, name: str(f.name) || f.id, version: str(f.version), validFrom: str(f.validFrom), validTo: str(f.validTo), live: f.live === true })),
      fareNetworks: strs(r.fareNetworks),
    });
  }
  return out;
}

const REGIONS_KEY = 'mapRegions';
let current: readonly Region[] = [SWITZERLAND];
const listeners = new Set<(list: readonly Region[]) => void>();
export const regions = (): readonly Region[] => current;
export function setRegions(list: readonly Region[] | null | undefined) {
  const next = list?.length ? list : [SWITZERLAND];
  const same = next.length === current.length && next.every((r, i) => JSON.stringify(toStored([r])) === JSON.stringify(toStored([current[i]])));
  current = next;
  if (!same) for (const fn of listeners) fn(current);
}
export function onRegions(fn: (list: readonly Region[]) => void): () => void { listeners.add(fn); return () => { listeners.delete(fn); }; }
export const metaRegions = (meta: Parameters<typeof regionsOfMeta>[0]): void => setRegions(regionsOfMeta(meta));
try { if (typeof localStorage !== 'undefined') setRegions(fromStored(JSON.parse(localStorage.getItem(REGIONS_KEY) || 'null') as unknown)); } catch {}
onRegions((list) => { if (typeof localStorage !== 'undefined') try { localStorage.setItem(REGIONS_KEY, JSON.stringify(toStored(list))); } catch {} });

const inBox = ([lng, lat]: Lng_Lat, b: Bounds) => lng >= b[0][0] && lng <= b[1][0] && lat >= b[0][1] && lat <= b[1][1];
export const regionsAt = (ll: Lng_Lat, list: readonly Region[] = current): Region[] => list.filter((r) => inBox(ll, r.bounds));
export const inCoverage = (ll: Lng_Lat): boolean => current.some((r) => inBox(ll, r.bounds));
export function coverageBounds(list: readonly Region[] = current): Bounds {
  let [w, s, e, n] = [Infinity, Infinity, -Infinity, -Infinity];
  for (const { bounds: b } of list) { w = Math.min(w, b[0][0]); s = Math.min(s, b[0][1]); e = Math.max(e, b[1][0]); n = Math.max(n, b[1][1]); }
  return [[w, s], [e, n]];
}
export const swissOnly = (): boolean => current.every((r) => r.id === SWITZERLAND.id);
export function mapLimits(): { maxBounds: [LngLat, LngLat]; minZoom: number } {
  if (swissOnly()) return { maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 };
  const [[w, s], [e, n]] = coverageBounds(), fit = Math.log2((360 * 360) / (512 * (e - w)));
  return { maxBounds: [[w - 1.2, s - 0.7], [e + 1.5, n + 0.6]], minZoom: Math.max(3, Math.min(6, Math.floor(fit * 2) / 2)) };
}

export const regionOfCountry = (country: string | null | undefined, list: readonly Region[] = current): Region | null =>
  (country && list.find((r) => r.countries.includes(country))) || null;
export const regionOfFeed = (feed: string | null | undefined, list: readonly Region[] = current): Region | null =>
  (!feed ? list[0] ?? null : list.find((r) => r.feeds.some((f) => f.id === feed)) ?? null);
export const regionHas = (region: Region | null | undefined, feature: RegionFeature): boolean => !!region && region.features.has(feature);
export const feedHas = (feed: string | null | undefined, feature: RegionFeature, list: readonly Region[] = current): boolean => regionHas(regionOfFeed(feed, list), feature);
export function creditLines(list: readonly Region[] = current): string[] {
  const out: string[] = [];
  for (const r of list) for (const line of r.attribution) if (!out.includes(line)) out.push(line);
  return out;
}

export const countryOfQuay = (q: CallLike['quay']): string | null => (q ? countryOf(q.stationId) || countryOf(q.sloid) || countryOf(q.id) : null);
export const countryOfCall = (c: CallLike | null | undefined): string | null => countryOfQuay(c?.quay);
const stopRegion = (country: string | null): Region => regionOfCountry(country) ?? current[0];
export const hasAtStop = (c: CallLike | null | undefined, feature: RegionFeature): boolean => regionHas(stopRegion(countryOfCall(c)), feature);
export const fareNetworksAt = (c: CallLike | null | undefined): readonly string[] => stopRegion(countryOfCall(c)).fareNetworks;
export const coveredCountries = (): Set<string> => new Set(current.flatMap((r) => r.countries));
export const onCoveredCountries = (fn: () => void): (() => void) => onRegions(fn);
