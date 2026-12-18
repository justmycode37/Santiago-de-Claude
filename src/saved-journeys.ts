// The journeys you save (the bookmark in a journey's action bar), on this device only (localStorage, next to the saved
// places). The search lists them when nothing is typed and opens one again as a reload opens the journey it had: its
// trip planned again, the same rides picked (src/app/saved-journeys-ui.ts). Like the saved places they do not depend
// on "Remember searches", and clearing the search history or resetting the settings leaves them. Each one goes by
// itself a while after it arrives. This module does nothing as it loads and touches no part of the page.
// docs/search-history.md#saved-journeys has the rules.
import { valid, type SharedJourney } from './shared-journey.ts';
import { storedList } from './store.ts';
import type { LngLat } from './geo.ts';

/** A kept journey: what a link carries of it, with its description (the list draws it from that alone, without the
 *  engine); when it leaves and arrives (Unix seconds); when it was saved (ms). */
export interface SavedJourney { id: string; j: SharedJourney; dep: number; arr: number; t: number }

/** At most this many. */
export const MAX_JOURNEYS = 20;
/** Kept until this long after it arrives (s): still there on the way, a delay included, and just after. */
export const KEEP_AFTER_S = 2 * 3600;

// ---- Reading and writing: every value checked, what is not right left out ----
function clean(v: unknown): SavedJourney | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  const j = o.j && typeof o.j === 'object' ? valid(o.j as SharedJourney, true) : null;
  const { id, dep, arr, t } = o;
  // (a journey with rides only: a walk is the same at any time)
  if (!j || !j.rides || !j.description || typeof id !== 'string' || !id || id.length > 40) return null;
  // (whole seconds, and ms, that are dates: a time out of range would throw where it is written as a day)
  const date = (n: unknown, ms: number) => Number.isSafeInteger(n) && (n as number) > 0 && Number.isFinite(new Date((n as number) * ms).getTime());
  if (!date(dep, 1000) || !date(arr, 1000) || !date(t, 1) || (arr as number) < (dep as number)) return null;
  return { id, j, dep: dep as number, arr: arr as number, t: t as number };
}
/** What is kept: { v: 1, items: SavedJourney[] }. */
const KEY = storedList('saved-journeys-v1', clean);

// The same journey: the same rides between the same two ends (within some 10 m; a start at a station: the same station,
// wherever on it, as a platform changed meanwhile or the station picked in the search moves it), through the same via
// (station, else place) with the same stay (or neither through one)
const near = (a: LngLat, b: LngLat) => Math.abs(a[0] - b[0]) < 1e-4 && Math.abs(a[1] - b[1]) < 1e-4;
const sameStart = (a: SharedJourney['from'], b: SharedJourney['from']) => (!!a.kanteId?.startsWith('st:') && a.kanteId === b.kanteId) || near(a.lngLat, b.lngLat);
// (a station by its id, a place by where it is: a #r= link keeps no id of a place that is no station, and its position
// to 6 decimals; a station and a pin on it are two vias, routed differently)
const station = (v: NonNullable<SharedJourney['via']>) => (v.kanteId?.startsWith('st:') ? v.kanteId : null);
const sameVia = (a: SharedJourney['via'], b: SharedJourney['via']) => (!a || !b ? !a && !b
  : a.stayS === b.stayS && station(a) === station(b) && (!!station(a) || near(a.lngLat, b.lngLat)));
const same = (a: SharedJourney, b: SharedJourney) => a.rides === b.rides && sameStart(a.from, b.from) && near(a.to.lngLat, b.to.lngLat) && sameVia(a.via, b.via);

/** Whether it arrived more than KEEP_AFTER_S ago (it goes by itself then). */
export const gone = (e: Pick<SavedJourney, 'arr'>, now: number) => e.arr + KEEP_AFTER_S <= now / 1000;
/** Every saved journey not yet gone, soonest first; [] when storage is blocked. */
export function list(now = Date.now()): SavedJourney[] {
  const out: SavedJourney[] = [];
  for (const e of KEY.get()) {
    if (gone(e, now) || out.some((x) => x.id === e.id || same(x.j, e.j))) continue;
    out.push(e);
  }
  return out.sort((a, b) => a.dep - b.dep || a.t - b.t).slice(0, MAX_JOURNEYS);
}
// (random, as two tabs can save in the same ms; getRandomValues, as randomUUID needs https)
const newId = () => [...crypto.getRandomValues(new Uint32Array(2))].map((n) => n.toString(36)).join('');

/** The saved entry of a journey; null when it is not saved. */
export const find = (j: SharedJourney, now = Date.now()): SavedJourney | null => list(now).find((e) => same(e.j, j)) ?? null;
export const count = (now = Date.now()) => list(now).length;

/** Saves a journey (with its description) that leaves at `dep` and arrives at `arr` (Unix seconds). Returns false when
 *  it is not right or gone already, is saved already, MAX_JOURNEYS are, or it could not be kept. (Those gone are
 *  dropped meanwhile.) */
export function add(j: SharedJourney, dep: number, arr: number, now = Date.now()): boolean {
  now = Math.round(now); // (the page's clock set right by the engine's has fractions of a ms)
  const e = clean({ id: newId(), j, dep, arr, t: now });
  const items = list(now);
  if (!e || gone(e, now) || items.some((x) => same(x.j, e.j)) || items.length >= MAX_JOURNEYS) return false;
  return KEY.set([...items, e]);
}
/** Keeps a saved journey until a while after `arr` (Unix seconds) when it arrives later now (a delay). Returns whether
 *  that could be kept. */
export function extend(id: string, arr: number, now = Date.now()): boolean {
  const items = list(now);
  const e = items.find((x) => x.id === id);
  if (!e || !Number.isSafeInteger(arr) || arr <= e.arr) return true;
  return KEY.set(items.map((x) => (x === e ? { ...x, arr } : x)));
}
/** Forgets one saved journey. Returns whether that could be kept. */
export function remove(id: string, now = Date.now()): boolean {
  const items = list(now);
  const left = items.filter((e) => e.id !== id);
  return left.length === items.length || KEY.set(left);
}

export const SAVED_JOURNEYS = { KEY, list, find, count, add, extend, remove, gone };
