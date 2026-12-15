// ---------- The regions the engine covers, and what each has ----------
// The app was built for Switzerland: one box round it, one check of whether a place is inside, and features taken for
// granted (live data, coach order, a fare). An engine built for more says, in its meta (Meta.regions, kante/proto),
// which regions it covers, with a box, the days its timetable has, what it has there and whom to credit; this file is
// how the app reads that (docs/engine-contract.md, "Regions in `GetMeta`"). An engine that lists no region (one from
// before regions, or none reached yet) is Switzerland and Liechtenstein, as the app always took it.
//
// Also keeps the regions between visits (localStorage `mapRegions`), so the next visit opens with them at once before
// any meta (src/inline/early.ts reads this file), and answers stop-level feature checks so the app hides what a region
// lacks (Germany: no coach order, occupancy only of MVV's regional buses, a fare only inside a network the engine
// prices; Austria: no live data, no fare). Nothing of the page here, and no generated code.
import { countryOf } from './station-id.ts';

export type Lng_Lat = readonly [lng: number, lat: number];
export type Bounds = readonly [southWest: Lng_Lat, northEast: Lng_Lat];
/** What a region can have. The engine lists the ones it has there (Region.features in kante/proto); the app hides
 *  what asks for one that is not listed. More may come: a name the app does not know is passed over. */
export type RegionFeature = 'live' | 'platforms' | 'formation' | 'occupancy' | 'fare' | 'walk' | 'addresses' | 'hills' | 'search';
export interface RegionFeed { id: string; name: string; version: string; validFrom: string; validTo: string; live: boolean }
export interface Region {
  id: string;
  name: string;
  countries: readonly string[];
  bounds: Bounds;
  validFrom: string;
  validTo: string;
  features: ReadonlySet<string>;
  attribution: readonly string[];
  feeds: readonly RegionFeed[];
  /** The tariffs of zones the engine prices here (GetFare), by id ("mvv"); none where the fare is an outside
   *  service's (Switzerland's: transport.opendata.ch) or there is none. */
  fareNetworks: readonly string[];
}
export interface CallLike { quay?: { stationId?: string; sloid?: string; id?: string } | null }

/** Switzerland and Liechtenstein as the app has always taken them: the box of old, and everything there (what the
 *  engine lacks is told by its features, as before). The regions when the engine lists none. */
export const SWITZERLAND: Region = {
  id: 'ch',
  name: 'Switzerland and Liechtenstein',
  countries: ['ch', 'li'],
  bounds: [[5.7, 45.6], [10.7, 48.0]],
  validFrom: '',
  validTo: '',
  features: new Set(['live', 'platforms', 'formation', 'occupancy', 'fare', 'walk', 'addresses', 'hills', 'search']),
  attribution: ['Timetable and real-time data: opentransportdata.swiss'],
  feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '', validFrom: '', validTo: '', live: true }],
  fareNetworks: [],
};

interface MetaCoord { latE7?: number; lonE7?: number }
interface MetaRegion {
  id?: string;
  name?: string;
  countries?: readonly string[];
  bounds?: { southWest?: MetaCoord; northEast?: MetaCoord };
  validFrom?: string;
  validTo?: string;
  features?: readonly string[];
  attribution?: readonly string[];
  feeds?: readonly { id?: string; name?: string; version?: string; validFrom?: string; validTo?: string; realtime?: unknown }[];
  fareNetworks?: readonly string[];
}

const deg = (c: MetaCoord | undefined, k: 'latE7' | 'lonE7') => (c?.[k] ?? NaN) / 1e7;
const boxOk = (b: Bounds) => b.flat().every(Number.isFinite) && b[0][0] < b[1][0] && b[0][1] < b[1][1];

export function regionsOfMeta(meta: { regions?: readonly MetaRegion[] } | null | undefined): Region[] | null {
  const out: Region[] = [];
  for (const r of meta?.regions ?? []) {
    const bounds: Bounds = [
      [deg(r.bounds?.southWest, 'lonE7'), deg(r.bounds?.southWest, 'latE7')],
      [deg(r.bounds?.northEast, 'lonE7'), deg(r.bounds?.northEast, 'latE7')],
    ];
    if (!r.id || !boxOk(bounds)) continue;
    out.push({
      id: r.id,
      name: r.name || r.id,
      countries: [...(r.countries ?? [])],
      bounds,
      validFrom: r.validFrom || '',
      validTo: r.validTo || '',
      features: new Set(r.features ?? []),
      attribution: [...(r.attribution ?? [])],
      feeds: (r.feeds ?? [])
        .filter((f) => f.id)
        .map((f) => ({
          id: f.id!,
          name: f.name || f.id!,
          version: f.version || '',
          validFrom: f.validFrom || '',
          validTo: f.validTo || '',
          live: f.realtime != null,
        })),
      fareNetworks: [...(r.fareNetworks ?? [])],
    });
  }
  return out.length ? out : null;
}

interface StoredRegion {
  id: string;
  name: string;
  countries: string[];
  bounds: [[number, number], [number, number]];
  validFrom: string;
  validTo: string;
  features: string[];
  attribution: string[];
  feeds: RegionFeed[];
  fareNetworks: string[];
}

export function toStored(list: readonly Region[]): StoredRegion[] {
  return list.map((r) => ({
    id: r.id,
    name: r.name,
    countries: [...r.countries],
    bounds: [[r.bounds[0][0], r.bounds[0][1]], [r.bounds[1][0], r.bounds[1][1]]],
    validFrom: r.validFrom,
    validTo: r.validTo,
    features: [...r.features],
    attribution: [...r.attribution],
    feeds: r.feeds.map((f) => ({ ...f })),
    fareNetworks: [...r.fareNetworks],
  }));
}

export function fromStored(v: unknown): Region[] | null {
  if (!Array.isArray(v) || !v.length) return null;
  const out: Region[] = [];
  const strs = (x: unknown) => (Array.isArray(x) ? x.filter((s): s is string => typeof s === 'string') : []);
  const str = (x: unknown) => (typeof x === 'string' ? x : '');
  for (const r of v as Partial<StoredRegion>[]) {
    const b = r?.bounds;
    if (!r || typeof r.id !== 'string' || !r.id || !Array.isArray(b) || b.length !== 2) return null;
    if (!b.every((c) => Array.isArray(c) && c.length === 2) || !boxOk(b)) return null;
    out.push({
      id: r.id,
      name: str(r.name) || r.id,
      countries: strs(r.countries),
      bounds: [[b[0][0], b[0][1]], [b[1][0], b[1][1]]],
      validFrom: str(r.validFrom),
      validTo: str(r.validTo),
      features: new Set(strs(r.features)),
      attribution: strs(r.attribution),
      feeds: (Array.isArray(r.feeds) ? r.feeds : [])
        .filter((f) => f && typeof f.id === 'string' && f.id)
        .map((f) => ({
          id: f.id,
          name: str(f.name) || f.id,
          version: str(f.version),
          validFrom: str(f.validFrom),
          validTo: str(f.validTo),
          live: f.live === true,
        })),
      fareNetworks: strs(r.fareNetworks),
    });
  }
  return out;
}

const REGIONS_KEY = 'mapRegions';
const listeners = new Set<(list: readonly Region[]) => void>();
let current: readonly Region[] = [SWITZERLAND];

export const regions = (): readonly Region[] => current;

export function setRegions(list: readonly Region[] | null | undefined) {
  const next = list?.length ? list : [SWITZERLAND];
  const same = next.length === current.length && next.every((r, i) => JSON.stringify(toStored([r])) === JSON.stringify(toStored([current[i]])));
  current = next;
  if (!same) for (const fn of listeners) fn(current);
}

export function onRegions(fn: (list: readonly Region[]) => void): () => void {
  listeners.add(fn);
  return () => { listeners.delete(fn); };
}

export const metaRegions = (meta: Parameters<typeof regionsOfMeta>[0]): void => setRegions(regionsOfMeta(meta));

try {
  // (read off globalThis: Node, which runs the tests and the tools, has none)
  if (typeof localStorage !== 'undefined') {
    setRegions(fromStored(JSON.parse(localStorage.getItem(REGIONS_KEY) || 'null') as unknown));
  }
} catch { /* not readable: the default */ }
onRegions((list) => {
  if (typeof localStorage !== 'undefined') {
    try { localStorage.setItem(REGIONS_KEY, JSON.stringify(toStored(list))); } catch { /* not kept: the meta says it again next time */ }
  }
});

const inBox = ([lng, lat]: Lng_Lat, b: Bounds) => lng >= b[0][0] && lng <= b[1][0] && lat >= b[0][1] && lat <= b[1][1];
/** The regions whose box holds the place, in the engine's order (boxes of neighbours overlap). */
export const regionsAt = (ll: Lng_Lat, list: readonly Region[] = current): Region[] => list.filter((r) => inBox(ll, r.bounds));
/** Whether the engine covers the place: whether a region's box holds it (roughly, as it always was). One argument,
 *  so that it can be handed to filter() and every(). */
export const inCoverage = (ll: Lng_Lat): boolean => current.some((r) => inBox(ll, r.bounds));

export function coverageBounds(list: readonly Region[] = current): Bounds {
  let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity;
  for (const { bounds: b } of list) {
    w = Math.min(w, b[0][0]);
    s = Math.min(s, b[0][1]);
    e = Math.max(e, b[1][0]);
    n = Math.max(n, b[1][1]);
  }
  return [[w, s], [e, n]];
}

export const swissOnly = (): boolean => current.every((r) => r.id === SWITZERLAND.id);

/**
 * How far the map can be moved and zoomed out: for Switzerland alone as it always was; else the regions' box with
 * the same room round it, and far enough out for the box to fit across a phone's screen (360 px). (The room is the
 * same for Switzerland; its minimum zoom, 6, is not what the fit gives, 5.5: at 6 its box is about 455 px wide.)
 */
export function mapLimits(): { maxBounds: [LngLat, LngLat]; minZoom: number } {
  if (swissOnly()) return { maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 };
  const [[w, s], [e, n]] = coverageBounds();
  // (512 px tiles: the world is 512 · 2^zoom px wide)
  const fit = Math.log2((360 * 360) / (512 * (e - w)));
  return {
    maxBounds: [[w - 1.2, s - 0.7], [e + 1.5, n + 0.6]],
    minZoom: Math.max(3, Math.min(6, Math.floor(fit * 2) / 2)),
  };
}

export const regionOfCountry = (c: string | null | undefined, list: readonly Region[] = current): Region | null =>
  (c && list.find((r) => r.countries.includes(c))) || null;
/** The region a trip's feed belongs to: `feed` as Trip.feed, RideLeg.feed and Departure.feed give it ('' or absent:
 *  the engine's first feed, so the first region). Null for a feed no region lists. */
export const regionOfFeed = (f: string | null | undefined, list: readonly Region[] = current): Region | null =>
  (!f ? list[0] ?? null : list.find((r) => r.feeds.some((x) => x.id === f)) ?? null);
export const regionHas = (r: Region | null | undefined, f: RegionFeature): boolean => !!r && r.features.has(f);
export const feedHas = (f: string | null | undefined, feat: RegionFeature, list: readonly Region[] = current): boolean =>
  regionHas(regionOfFeed(f, list), feat);
export const creditLines = (list: readonly Region[] = current): string[] => [...new Set(list.flatMap((r) => r.attribution))];

export const countryOfQuay = (q: CallLike['quay']): string | null => (q ? countryOf(q.stationId) || countryOf(q.sloid) || countryOf(q.id) : null);
export const countryOfCall = (c: CallLike | null | undefined): string | null => countryOfQuay(c?.quay);
/** The region whose data a station of `country` is in. A country no region lists, or none known, is the first
 *  region's: the stations abroad the Swiss timetable has (Milano Centrale, Paris Gare de Lyon) keep what they had
 *  before Germany and Austria came. */
const stopRegion = (c: string | null): Region => regionOfCountry(c) ?? current[0];
export const hasAtStop = (c: CallLike | null | undefined, f: RegionFeature): boolean => regionHas(stopRegion(countryOfCall(c)), f);
export const fareNetworksAt = (c: CallLike | null | undefined): readonly string[] => stopRegion(countryOfCall(c)).fareNetworks;
export const coveredCountries = (): Set<string> => new Set(current.flatMap((r) => r.countries));
export const onCoveredCountries = (fn: () => void): (() => void) => onRegions(fn);
