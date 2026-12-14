// The area the app covers, for the map: where it may open, how far it can be moved, where a location or a pin counts.
// Coverage is said by the engine, not assumed (docs/dach/plan.md, decision 12). The regions themselves are
// src/regions.ts's (docs/dach/contracts.md): Switzerland with Liechtenstein until the engine's meta lists its own.
// This file is what the map makes of them, and three things that module leaves to its caller:
//   - where the regions are kept between visits (REGIONS_KEY), so the next visit opens with them at once, before any
//     meta (the <head>'s early script reads this file: src/inline/early.ts, through src/map-start.ts);
//   - the engine's meta handed in (metaRegions(): src/app/map.ts does, each time the meta answers);
//   - regions named for a test: `?regions=ch,de,at` in the address (for that page load only; nothing is kept), or
//     the same list under TRIAL_KEY on the device (until it is removed: for timing the page at its plain address,
//     where a question in the address makes it start as for a link: tools/perf/map-load.mjs --regions).
//
// Nothing of the page here.
import { SWITZERLAND, coverageBounds, fromStored, inCoverage as covered, onRegions, regions, regionsOfMeta, setRegions, toStored, type Region } from './regions.ts';

/** Whether a point lies in a region the app covers (by the regions' boxes: roughly, as it always was). One argument,
 *  so that it can be handed to filter() and every(). */
export const inCoverage = (ll: readonly [number, number]): boolean => covered(ll);

/** A region for the map: its id and its bounds [west, south, east, north] in degrees. */
export interface MapRegion { id: string; bounds: [w: number, s: number, e: number, n: number] }
const forMap = (r: Region): MapRegion => ({ id: r.id, bounds: [r.bounds[0][0], r.bounds[0][1], r.bounds[1][0], r.bounds[1][1]] });
/** Switzerland with Liechtenstein, roughly (the box the app has always used): the built-in default. */
export const SWISS: MapRegion = forMap(SWITZERLAND);
/** Where the regions the engine last named are kept on the device (as src/regions.ts's toStored() gives them). */
export const REGIONS_KEY = 'mapRegions';
/** Where regions named for a test are read from on the device ("ch,de,at"); nothing of the app writes it. */
export const TRIAL_KEY = 'mapRegionsTrial';

// ---- regions named for a test (the engine's meta gives its own boxes and what each region has) ----
const named = (id: string, name: string, bounds: Region['bounds'], features: string[]): Region =>
  ({ id, name, countries: [id], bounds, validFrom: '', validTo: '', features: new Set(features), attribution: [], feeds: [] });
const NAMED: Record<string, Region | null> = {
  ch: SWITZERLAND,
  li: null, // (Switzerland's region has it)
  de: named('de', 'Germany', [[5.8, 47.2], [15.1, 55.1]], ['live', 'walk', 'addresses', 'hills', 'search']),
  at: named('at', 'Austria', [[9.5, 46.3], [17.2, 49.1]], ['walk', 'addresses', 'hills', 'search']),
};
/** Regions were named for a test: the engine's are not taken, and nothing is kept. */
let trial = false;
/** Names the regions by id, for a test ("ch", "de", "at"; null or none known: the engine's again, Switzerland until
 *  its meta answers). True when it named some. */
export function setCoverage(ids: readonly string[] | null): boolean {
  const list = (ids ?? []).map((id) => NAMED[id.trim().toLowerCase()]).filter((r): r is Region => !!r);
  trial = list.length > 0;
  setRegions(trial ? list : null);
  return trial;
}
/** The engine's meta has answered: its regions are the ones covered (none listed: Switzerland and Liechtenstein). */
export function metaRegions(meta: Parameters<typeof regionsOfMeta>[0]): void {
  if (!trial) setRegions(regionsOfMeta(meta));
}

// ---- the regions to start with: named for a test (the address), else as the engine last named them ----
try {
  // (read off globalThis: Node, which runs the tests and the tools, has neither)
  const page = globalThis as { location?: { search: string } };
  const store = typeof localStorage !== 'undefined';
  const asked = (page.location ? new URLSearchParams(page.location.search).get('regions') : null) ?? (store ? localStorage.getItem(TRIAL_KEY) : null);
  if (!(asked && setCoverage(asked.split(','))) && store) {
    setRegions(fromStored(JSON.parse(localStorage.getItem(REGIONS_KEY) || 'null') as unknown));
  }
} catch { /* not readable: the default */ }
onRegions((list) => {
  if (trial || typeof localStorage === 'undefined') return;
  try { localStorage.setItem(REGIONS_KEY, JSON.stringify(toStored(list))); } catch { /* not kept: the meta says it again next time */ }
});

/** The regions the app covers now, for the map. */
export const coverage = (): MapRegion[] => regions().map(forMap);
/** `fn` is called when the regions change; returns its remover. */
export const onCoverage = (fn: () => void): (() => void) => onRegions(() => { try { fn(); } catch (e) { console.error(e); } });
/** Only Switzerland's region is covered: the app as it was for Switzerland alone (its wording, its bounds, its map). */
export const swissOnly = (): boolean => regions().every((r) => r.id === SWITZERLAND.id);

/** The box round all the regions [west, south, east, north]. */
export function coverageBox(): MapRegion['bounds'] {
  const [[w, s], [e, n]] = coverageBounds();
  return [w, s, e, n];
}
/**
 * How far the map can be moved and zoomed out: for Switzerland alone as it always was; else the regions' box with
 * the same room round it, and far enough out for the box to fit across a phone's screen (360 px).
 */
export function mapLimits(): { maxBounds: [LngLat, LngLat]; minZoom: number } {
  if (swissOnly()) return { maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 };
  const [w, s, e, n] = coverageBox();
  // (512 px tiles: the world is 512 · 2^zoom px wide)
  const fit = Math.log2((360 * 360) / (512 * (e - w)));
  return { maxBounds: [[w - 1.2, s - 0.7], [e + 1.5, n + 0.6]], minZoom: Math.max(3, Math.min(6, Math.floor(fit * 2) / 2)) };
}
