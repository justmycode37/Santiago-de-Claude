// ---------- The regions the engine covers, and what each has ----------
// The app was built for Switzerland: one box (CH_BOUNDS, src/map-start.ts), "inSwitzerland()" (src/app/location.ts)
// and features taken for granted (live data, coach order, a fare). An engine built for more says, in its meta
// (Meta.regions, kante/proto), which regions it covers, with a box, the days its timetable has, what it has there
// and whom to credit; this file is how the app reads that (docs/dach/contracts.md). An engine that lists no region
// (one from before regions, or none reached yet) is Switzerland and Liechtenstein, as the app always took it.
//
// Nothing of the page here, and no generated code: the early script and the tests can take it as it is. The meta is
// handed in by whoever has it (setRegions(regionsOfMeta(meta))); what the page remembers of it between visits is the
// plain form toStored() gives and fromStored() reads back.

/** A place as the map has it: longitude first. */
export type Lng_Lat = readonly [lng: number, lat: number];
/** A box: its south-west and north-east corners, as CH_BOUNDS has them. */
export type Bounds = readonly [southWest: Lng_Lat, northEast: Lng_Lat];

/** What a region can have. The engine lists the ones it has there (Region.features in kante/proto); the app hides
 *  what asks for one that is not listed. More may come: a name the app does not know is passed over. */
export type RegionFeature = 'live' | 'platforms' | 'formation' | 'occupancy' | 'fare' | 'walk' | 'addresses' | 'hills' | 'search';
export const REGION_FEATURES: readonly RegionFeature[] = ['live', 'platforms', 'formation', 'occupancy', 'fare', 'walk', 'addresses', 'hills', 'search'];

/** A timetable feed a region has loaded. */
export interface RegionFeed {
  /** "ch", "delfi": what a trip's `feed` names (the engine's first feed is also the empty string there). */
  id: string;
  name: string;
  version: string;
  validFrom: string;
  validTo: string;
  /** It has live data (whatever its state now). */
  live: boolean;
}

export interface Region {
  /** "ch", "de", "at". */
  id: string;
  /** In English, as the engine says it; the app's own words go by `id`. */
  name: string;
  /** ISO 3166-1 alpha-2, lowercase: "ch", "li". */
  countries: readonly string[];
  bounds: Bounds;
  /** The days its timetable has, "2026-12-13"; '' when not known. */
  validFrom: string;
  validTo: string;
  features: ReadonlySet<string>;
  attribution: readonly string[];
  feeds: readonly RegionFeed[];
}

/** Switzerland and Liechtenstein as the app has always taken them: the box of old, and everything there (what the
 *  engine lacks is told by its features, as before). The regions when the engine lists none. */
export const SWITZERLAND: Region = {
  id: 'ch',
  name: 'Switzerland and Liechtenstein',
  countries: ['ch', 'li'],
  bounds: [[5.7, 45.6], [10.7, 48.0]],
  validFrom: '',
  validTo: '',
  features: new Set<string>(REGION_FEATURES),
  attribution: [],
  feeds: [{ id: 'ch', name: 'opentransportdata.swiss', version: '', validFrom: '', validTo: '', live: true }],
};

// ---- from the engine's meta

/** The parts of the meta read here (kante/proto: Meta.regions), loosely: the generated type fits. */
interface MetaCoord { latE7?: number; lonE7?: number }
interface MetaBox { southWest?: MetaCoord; northEast?: MetaCoord }
interface MetaFeed { id?: string; name?: string; version?: string; validFrom?: string; validTo?: string; realtime?: unknown }
interface MetaRegion {
  id?: string; name?: string; countries?: readonly string[]; bounds?: MetaBox; validFrom?: string; validTo?: string;
  features?: readonly string[]; attribution?: readonly string[]; feeds?: readonly MetaFeed[];
}

const deg = (c: MetaCoord | undefined, k: 'latE7' | 'lonE7') => (c?.[k] ?? NaN) / 1e7;
const boxOk = (b: Bounds) => b.flat().every(Number.isFinite) && b[0][0] < b[1][0] && b[0][1] < b[1][1];

/** The regions a meta lists, in its order (Switzerland first where the engine has it); null when it lists none
 *  that can be read: take the default then. */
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
    });
  }
  return out.length ? out : null;
}

/** The regions as plain data, to keep between visits (the early script opens the map before any meta). */
export interface StoredRegion { id: string; name: string; countries: string[]; bounds: [[number, number], [number, number]]; validFrom: string; validTo: string; features: string[]; attribution: string[]; feeds: RegionFeed[] }
export const toStored = (list: readonly Region[]): StoredRegion[] => list.map((r) => ({
  id: r.id, name: r.name, countries: [...r.countries], bounds: [[r.bounds[0][0], r.bounds[0][1]], [r.bounds[1][0], r.bounds[1][1]]],
  validFrom: r.validFrom, validTo: r.validTo, features: [...r.features], attribution: [...r.attribution], feeds: r.feeds.map((f) => ({ ...f })),
}));
/** What toStored() gave, read back (as JSON gives it: anything); null when it is not that. */
export function fromStored(v: unknown): Region[] | null {
  if (!Array.isArray(v) || !v.length) return null;
  const out: Region[] = [];
  const strs = (x: unknown): string[] => (Array.isArray(x) ? x.filter((s): s is string => typeof s === 'string') : []);
  const str = (x: unknown) => (typeof x === 'string' ? x : '');
  for (const r of v as Partial<StoredRegion>[]) {
    const b = r?.bounds;
    if (!r || typeof r.id !== 'string' || !r.id || !Array.isArray(b) || b.length !== 2 || !b.every((c) => Array.isArray(c) && c.length === 2) || !boxOk(b)) return null;
    out.push({
      id: r.id, name: str(r.name) || r.id, countries: strs(r.countries), bounds: [[b[0][0], b[0][1]], [b[1][0], b[1][1]]],
      validFrom: str(r.validFrom), validTo: str(r.validTo), features: new Set(strs(r.features)), attribution: strs(r.attribution),
      feeds: (Array.isArray(r.feeds) ? r.feeds : []).filter((f) => f && typeof f.id === 'string' && f.id)
        .map((f) => ({ id: f.id, name: str(f.name) || f.id, version: str(f.version), validFrom: str(f.validFrom), validTo: str(f.validTo), live: f.live === true })),
    });
  }
  return out;
}

// ---- the regions now

let current: readonly Region[] = [SWITZERLAND];
const listeners = new Set<(list: readonly Region[]) => void>();

/** The regions the engine covers: what was last set, else Switzerland and Liechtenstein. Never empty. */
export const regions = (): readonly Region[] => current;
/** Sets the regions (from a meta: regionsOfMeta(); from the last visit: fromStored()); null or none: the default. */
export function setRegions(list: readonly Region[] | null | undefined) {
  const next = list?.length ? list : [SWITZERLAND];
  const same = next.length === current.length && next.every((r, i) => JSON.stringify(toStored([r])) === JSON.stringify(toStored([current[i]])));
  current = next;
  if (!same) for (const fn of listeners) fn(current);
}
/** fn() is called when the regions change; returns its remover. */
export function onRegions(fn: (list: readonly Region[]) => void): () => void { listeners.add(fn); return () => { listeners.delete(fn); }; }

// ---- where

const inBox = ([lng, lat]: Lng_Lat, b: Bounds) => lng >= b[0][0] && lng <= b[1][0] && lat >= b[0][1] && lat <= b[1][1];

/** The regions whose box holds the place, in the engine's order (boxes of neighbours overlap). */
export const regionsAt = (ll: Lng_Lat, list: readonly Region[] = current): Region[] => list.filter((r) => inBox(ll, r.bounds));
/** The first of them (Switzerland where its box holds the place and the engine has it), or null: not covered. */
export const regionAt = (ll: Lng_Lat, list: readonly Region[] = current): Region | null => list.find((r) => inBox(ll, r.bounds)) ?? null;
/** Whether the engine covers the place: in place of inSwitzerland() (src/app/location.ts). */
export const inCoverage = (ll: Lng_Lat, list: readonly Region[] = current): boolean => list.some((r) => inBox(ll, r.bounds));
/** One box round every region: in place of CH_BOUNDS where one box is asked for (the map's limits, with a margin
 *  of the caller's). With the default regions it is CH_BOUNDS. */
export function coverageBounds(list: readonly Region[] = current): Bounds {
  let [w, s, e, n] = [Infinity, Infinity, -Infinity, -Infinity];
  for (const { bounds: b } of list) { w = Math.min(w, b[0][0]); s = Math.min(s, b[0][1]); e = Math.max(e, b[1][0]); n = Math.max(n, b[1][1]); }
  return [[w, s], [e, n]];
}
/** A remembered place as it is read back (JSON): a point the engine covers, or null. In place of cleanLocation()
 *  (src/map-start.ts). */
export function coveredLocation(v: unknown, list: readonly Region[] = current): [number, number] | null {
  return Array.isArray(v) && v.length === 2 && v.every(Number.isFinite) && inCoverage(v as [number, number], list) ? v as [number, number] : null;
}

// ---- what a region has

export const regionById = (id: string, list: readonly Region[] = current): Region | null => list.find((r) => r.id === id) ?? null;
/** The region of a station's or an address's country ("de"), or null. */
export const regionOfCountry = (country: string | null | undefined, list: readonly Region[] = current): Region | null =>
  (country && list.find((r) => r.countries.includes(country))) || null;
/** The region a trip's feed belongs to: `feed` as Trip.feed, RideLeg.feed and Departure.feed give it ('' or absent:
 *  the engine's first feed, so the first region). Null for a feed no region lists. */
export function regionOfFeed(feed: string | null | undefined, list: readonly Region[] = current): Region | null {
  if (!feed) return list[0] ?? null;
  return list.find((r) => r.feeds.some((f) => f.id === feed)) ?? null;
}
/** Whether the region has the feature. No region (a place not covered, a feed not listed): it has not. */
export const regionHas = (region: Region | null | undefined, feature: RegionFeature): boolean => !!region && region.features.has(feature);
/** Whether a trip of this feed can have the feature: live times, a coach order, an occupancy forecast. */
export const feedHas = (feed: string | null | undefined, feature: RegionFeature, list: readonly Region[] = current): boolean => regionHas(regionOfFeed(feed, list), feature);
/** Whether the feature is there at the place: in any region whose box holds it (the boxes overlap at the borders,
 *  and what one of two regions there has may be what the place has). */
export const hasAt = (ll: Lng_Lat, feature: RegionFeature, list: readonly Region[] = current): boolean => regionsAt(ll, list).some((r) => r.features.has(feature));
/** Every credit line of the regions, each once, in their order. */
export function creditLines(list: readonly Region[] = current): string[] {
  const out: string[] = [];
  for (const r of list) for (const line of r.attribution) if (!out.includes(line)) out.push(line);
  return out;
}
