// The area the app covers, for the map: where it may open, how far it can be moved, where a location or a pin counts.
// Coverage is said by the engine, not assumed (docs/dach/plan.md, decision 12): Switzerland with Liechtenstein is the
// built-in default, and every other region is one the engine names.
//
// A STAND-IN until src/regions.ts (stream X, docs/dach/contracts.md) is on the branch: that module reads the regions
// from the engine's meta. Everything of the map asks this file, so the swap is here alone: `coverage()` then returns
// what that module has, and `setCoverage()` is what it calls. Until the engine names regions, they can be set for a
// test with `?regions=ch,de,at` in the address (for that page load only).
//
// Nothing of the page here: the <head>'s early script reads it too (src/inline/early.ts, through src/map-start.ts).

/** A region the app covers: its id and its bounds [west, south, east, north] in degrees. */
export interface MapRegion { id: string; bounds: [w: number, s: number, e: number, n: number] }

/** Switzerland with Liechtenstein, roughly (the box the app has always used): the built-in default. */
export const SWISS: MapRegion = { id: 'ch', bounds: [5.7, 45.6, 10.7, 48.0] };
/** The regions known by id, for a test that names them (`?regions=`): the engine's meta gives its own bounds. */
const KNOWN: Record<string, MapRegion> = {
  ch: SWISS,
  li: { id: 'li', bounds: [9.47, 47.04, 9.64, 47.28] },
  de: { id: 'de', bounds: [5.8, 47.2, 15.1, 55.1] },
  at: { id: 'at', bounds: [9.5, 46.3, 17.2, 49.1] },
};
/** Where the regions the engine last named are kept on the device, so the next visit opens with them at once. */
export const REGIONS_KEY = 'mapRegions';

const isBox = (b: unknown): b is MapRegion['bounds'] => Array.isArray(b) && b.length === 4 && b.every(Number.isFinite) && b[0] < b[2] && b[1] < b[3];
/** A list of regions as it is read back (JSON) or named (ids): those that are whole, or null when none is. */
export function cleanRegions(v: unknown): MapRegion[] | null {
  if (!Array.isArray(v)) return null;
  const out: MapRegion[] = [];
  for (const r of v as unknown[]) {
    if (typeof r === 'string') { if (KNOWN[r.toLowerCase()]) out.push(KNOWN[r.toLowerCase()]); continue; }
    const x = r as Partial<MapRegion> | null;
    if (x && typeof x.id === 'string' && isBox(x.bounds)) out.push({ id: x.id, bounds: [...x.bounds] });
  }
  return out.length ? out : null;
}

/** The regions to start with: named for a test (the address), else as the engine last named them, else the default. */
function initial(): MapRegion[] {
  try {
    // (read off globalThis: Node, which runs the tests and the tools, has neither)
    const page = globalThis as { location?: { search: string } };
    const asked = page.location ? new URLSearchParams(page.location.search).get('regions') : null;
    const kept = typeof localStorage !== 'undefined' ? JSON.parse(localStorage.getItem(REGIONS_KEY) || 'null') as unknown : null;
    return cleanRegions(asked ? asked.split(',') : null) || cleanRegions(kept) || [SWISS];
  } catch { return [SWISS]; }
}
let regions: MapRegion[] = initial();
const listeners = new Set<() => void>();

/** The regions the app covers now. */
export const coverage = (): readonly MapRegion[] => regions;
/** The engine has named its regions (src/regions.ts will call this): kept for the next visit, and told to the map. */
export function setCoverage(list: unknown): void {
  const next = cleanRegions(list) || [SWISS];
  if (JSON.stringify(next) === JSON.stringify(regions)) return;
  regions = next;
  try { localStorage.setItem(REGIONS_KEY, JSON.stringify(next)); } catch { /* not kept: asked again next time */ }
  for (const fn of [...listeners]) { try { fn(); } catch (e) { console.error(e); } }
}
/** `fn` is called when the regions change; returns its remover. */
export function onCoverage(fn: () => void): () => void { listeners.add(fn); return () => { listeners.delete(fn); }; }

/** Whether a point lies in a region the app covers (by the regions' bounds: roughly, as it always was). */
export const inCoverage = ([lng, lat]: LngLat): boolean =>
  regions.some(({ bounds: b }) => lng >= b[0] && lng <= b[2] && lat >= b[1] && lat <= b[3]);
/** Only the built-in default is covered: the app as it was for Switzerland alone (its wording, its bounds). */
export const swissOnly = (): boolean => regions.length === 1 && regions[0].id === SWISS.id;

/** The box round all the regions [west, south, east, north]. */
export function coverageBox(): MapRegion['bounds'] {
  const b: MapRegion['bounds'] = [Infinity, Infinity, -Infinity, -Infinity];
  for (const r of regions) { b[0] = Math.min(b[0], r.bounds[0]); b[1] = Math.min(b[1], r.bounds[1]); b[2] = Math.max(b[2], r.bounds[2]); b[3] = Math.max(b[3], r.bounds[3]); }
  return b;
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
