// ---- The page as it was, for the Android app that Android started again. Android may end an app that is out of
//      sight, and starts it again when you come back to it; the app's MainActivity then opens '?resume=1', not the
//      history the page had (a browser's tab keeps that, and a reload opens its layers again: src/layers.ts). So the
//      layers that are open (a journey, followed or not; Settings…) are kept as they change and as the page goes out
//      of sight, and opened again from there as a new visit opens the layers its address names, each with an entry of
//      its own (Back closes them one at a time). ----
import { LAYERS } from '../layers.ts';
import type { LayerEntry } from '../layer-rule.ts';
import { jsonKey } from '../store.ts';

/** Kept longer than this, they are not opened again: you have moved on. */
const MAX_AGE = 12 * 3600_000;
/** The layers that can open again from what their entry keeps (their kind's reopen()); a step of a journey cannot,
 *  and is left out; from any other on, nothing is kept (a place card, a search, an add-on's page). */
const REOPENS = new Set(['home', 'plan', 'trip', 'follow', 'settings', 'language', 'addons']);
const reopening = (layers: LayerEntry[]) => {
  const out: LayerEntry[] = [];
  for (const l of layers) {
    if (l.k === 'step' || l.k === 'journey-sheet') continue;
    if (!REOPENS.has(l.k)) break;
    out.push(l);
  }
  return out;
};

interface Kept { layers: LayerEntry[]; at: number }
const KEPT = jsonKey<Kept | null>('resume', {
  clean(saved) {
    const o = saved as Partial<Kept> | null;
    if (!o || typeof o.at !== 'number' || !Array.isArray(o.layers)) return undefined;
    const layers = o.layers.filter((l): l is LayerEntry => !!l && typeof l === 'object' && typeof l.k === 'string' && typeof l.id === 'string');
    return layers.length ? { layers, at: o.at } : null;
  },
  default: () => null,
  empty: (k) => !k,
});

/** The Android app (Capacitor's), whose page Android may end and start again. */
const inApp = () => !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();

function keep() {
  const mark = history.state && history.state.layers;
  const layers = reopening(mark && Array.isArray(mark.layers) ? mark.layers : []);
  KEPT.set(layers.length ? { layers, at: Date.now() } : null);
}

/** Keeps the layers from now on (the Android app only). */
export function start() {
  if (!inApp()) return;
  LAYERS.onChange(keep);
  addEventListener('pagehide', keep);
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') keep(); });
}

/** The address asks for the page as it was ('?resume=1'): the layers kept, unless they are old; the address goes on
 *  without it. null: a new visit as any other. With '&nofollow=1' ("Stop following" pressed on the trip's
 *  notification meanwhile: trip-reminders.ts), the journey without following it. */
export function resumed(): LayerEntry[] | null {
  const q = new URLSearchParams(location.search);
  if (!q.has('resume')) return null;
  const nofollow = q.has('nofollow');
  q.delete('resume');
  q.delete('nofollow');
  const search = q.toString();
  history.replaceState(history.state, '', location.pathname + (search ? '?' + search : '') + location.hash);
  const kept = KEPT.get();
  if (!kept || Date.now() - kept.at >= MAX_AGE) return null;
  return nofollow ? kept.layers.filter((l) => l.k !== 'follow') : kept.layers;
}
