// What the Android app opens again when it comes back after the system ended it (main.ts).
import type { LayerEntry } from './layers.ts';
const REOPENS = new Set(['home', 'plan', 'trip', 'follow', 'settings', 'language', 'addons']), PASSED = new Set(['step', 'journey-sheet', 'page', 'trip-away', 'journey-map', 'trip-map']);
/** The layers up to the first that cannot be opened again. What lies under a journey (the page or list it was opened from) and what only shows or hides it is passed over. */
export function resumable(layers: readonly LayerEntry[]): LayerEntry[] {
  const plan = layers.findIndex((l) => l.k === 'plan'), clean = layers.filter((l, i) => !PASSED.has(l.k) && (i > plan || REOPENS.has(l.k)));
  const stop = clean.findIndex((l) => !REOPENS.has(l.k));
  return stop < 0 ? clean : clean.slice(0, stop);
}
