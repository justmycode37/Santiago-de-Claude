import { valid, type SharedJourney } from './shared-journey.ts';
import { removeById, storedList } from './store.ts';
import type { LngLat } from './geo.ts';
export interface SavedJourney { id: string; j: SharedJourney; dep: number; arr: number; t: number }
export const MAX_JOURNEYS = 20, KEEP_AFTER_S = 2 * 3600;
function clean(v: unknown): SavedJourney | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>, { id, dep, arr, t } = o;
  const j = o.j && typeof o.j === 'object' ? valid(o.j as SharedJourney) : null;
  const okTime = (n: unknown, ms: number) => Number.isSafeInteger(n) && (n as number) > 0 && Number.isFinite(new Date((n as number) * ms).getTime());
  if (!j?.rides || !j.description || typeof id !== 'string' || !id || id.length > 40
    || !okTime(dep, 1000) || !okTime(arr, 1000) || !okTime(t, 1) || (arr as number) < (dep as number)) return null;
  return { id, j, dep: dep as number, arr: arr as number, t: t as number };
}
const KEY = storedList('saved-journeys-v1', clean);
const near = (a: LngLat, b: LngLat) => Math.abs(a[0] - b[0]) < 1e-4 && Math.abs(a[1] - b[1]) < 1e-4;
const sameStart = (a: SharedJourney['from'], b: SharedJourney['from']) => (!!a.kanteId?.startsWith('st:') && a.kanteId === b.kanteId) || near(a.lngLat, b.lngLat);
const same = (a: SharedJourney, b: SharedJourney) => a.rides === b.rides && sameStart(a.from, b.from) && near(a.to.lngLat, b.to.lngLat);
const newId = () => [...crypto.getRandomValues(new Uint32Array(2))].map((n) => n.toString(36)).join('');
export const gone = (e: Pick<SavedJourney, 'arr'>, now: number) => e.arr + KEEP_AFTER_S <= now / 1000;
export function list(now = Date.now()): SavedJourney[] {
  const out: SavedJourney[] = [];
  for (const e of KEY.get()) if (!gone(e, now) && !out.some((x) => x.id === e.id || same(x.j, e.j))) out.push(e);
  return out.sort((a, b) => a.dep - b.dep || a.t - b.t).slice(0, MAX_JOURNEYS);
}
export const find = (j: SharedJourney, now = Date.now()): SavedJourney | null => list(now).find((e) => same(e.j, j)) ?? null;
export const count = (now = Date.now()) => list(now).length;
export function add(j: SharedJourney, dep: number, arr: number, now = Date.now()): boolean {
  now = Math.round(now);
  const e = clean({ id: newId(), j, dep, arr, t: now }), items = list(now);
  return !!e && !gone(e, now) && !items.some((x) => same(x.j, e.j)) && items.length < MAX_JOURNEYS && KEY.set([...items, e]);
}
export function extend(id: string, arr: number, now = Date.now()): boolean {
  const items = list(now), e = items.find((x) => x.id === id);
  return !e || !Number.isSafeInteger(arr) || arr <= e.arr || KEY.set(items.map((x) => (x === e ? { ...x, arr } : x)));
}
export const remove = (id: string, now = Date.now()): boolean => removeById(KEY, list(now), id);
export const SAVED_JOURNEYS = { KEY, list, find, count, add, extend, remove, gone };
