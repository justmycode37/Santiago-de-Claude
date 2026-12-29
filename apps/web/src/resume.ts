// What is opened again (main.ts): in the Android app when it comes back after the system ended it, and in a tab that is reloaded.
import { isMark, type LayerEntry } from './layers.ts';
import { LAYERS_OF_13 } from './shell/look.ts';
const REOPENS = new Set(['home', 'plan', 'trip', 'follow', 'settings', 'language', 'addons']),
  PASSED = new Set(['step', 'journey-sheet', 'page', 'trip-away', 'journey-map', 'trip-map']);
/** The layers up to the first that cannot be opened again. What lies under a journey (the page or list it was opened from) and what only shows or hides it is passed over. */
export function resumable(layers: readonly LayerEntry[]): LayerEntry[] {
  const plan = layers.findIndex((l) => l.k === 'plan'),
    clean = layers.filter((l, i) => !PASSED.has(l.k) && (i > plan || REOPENS.has(l.k)));
  const stop = clean.findIndex((l) => !REOPENS.has(l.k));
  return stop < 0 ? clean : clean.slice(0, stop);
}
/** A tab reloaded with a layer that the new look's frame makes: it opens its layers when the frame is there. Else that one, and what lies over it, would be dropped. */
export const needsFrame = (state: unknown): boolean =>
  ((m) => isMark(m) && m.layers.some((l) => (LAYERS_OF_13 as readonly string[]).includes(l.k)))(
    (state as { layers?: unknown } | null)?.layers,
  );
