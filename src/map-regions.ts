// The area the app covers, for the map: how far it can be moved and zoomed out, and whether it is Switzerland alone.
// Coverage is said by the engine, not assumed (docs/engine-contract.md, "Regions in `GetMeta`"). The regions themselves are
// src/regions.ts's (docs/engine-contract.md): Switzerland with Liechtenstein until the engine's meta lists its own.
// This file also keeps them between visits (REGIONS_KEY), so the next visit opens with them at once, before any meta
// (the <head>'s early script reads this file: src/inline/early.ts), and takes the engine's meta (metaRegions():
// src/app/map.ts hands it in each time the meta answers).
//
// Nothing of the page here.
import { SWITZERLAND, coverageBounds, fromStored, onRegions, regions, regionsOfMeta, setRegions, toStored } from './regions.ts';

/** Where the regions the engine last named are kept on the device (as src/regions.ts's toStored() gives them). */
const REGIONS_KEY = 'mapRegions';

/** The engine's meta has answered: its regions are the ones covered (none listed: Switzerland and Liechtenstein). */
export function metaRegions(meta: Parameters<typeof regionsOfMeta>[0]): void {
  setRegions(regionsOfMeta(meta));
}

// ---- the regions to start with: as the engine last named them ----
try {
  // (read off globalThis: Node, which runs the tests and the tools, has none)
  if (typeof localStorage !== 'undefined') setRegions(fromStored(JSON.parse(localStorage.getItem(REGIONS_KEY) || 'null') as unknown));
} catch { /* not readable: the default */ }
onRegions((list) => {
  if (typeof localStorage === 'undefined') return;
  try { localStorage.setItem(REGIONS_KEY, JSON.stringify(toStored(list))); } catch { /* not kept: the meta says it again next time */ }
});

/** Only Switzerland's region is covered: the app as it was for Switzerland alone (its wording, its bounds, its map). */
export const swissOnly = (): boolean => regions().every((r) => r.id === SWITZERLAND.id);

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
  return { maxBounds: [[w - 1.2, s - 0.7], [e + 1.5, n + 0.6]], minZoom: Math.max(3, Math.min(6, Math.floor(fit * 2) / 2)) };
}
