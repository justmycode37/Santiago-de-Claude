import { ORIGINS, cleanPlace, fold, round, samePlace, type HistoryEntry, type HistoryPlace } from './search-history.ts';
import { storedList } from './store.ts';

export type SavedRole = 'home' | 'work' | 'fav';
export interface SavedPlace { id: string; role: SavedRole; p: HistoryPlace; name?: string; t: number }

export const MAX_FAVS = 30;
const MAX_NAME = 60;
const SAVED_ORIGINS = [...ORIGINS, 'pin'];
const ROLES: SavedRole[] = ['home', 'work', 'fav'];

function clean(v: unknown): SavedPlace | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>, p = cleanPlace(o.p, SAVED_ORIGINS);
  const role = o.role as SavedRole, id = o.id, t = o.t;
  if (!p || !ROLES.includes(role) || typeof id !== 'string' || !id || id.length > 40) return null;
  if (typeof t !== 'number' || !Number.isFinite(t) || t <= 0) return null;
  const e: SavedPlace = { id, role, p, t };
  if (typeof o.name === 'string' && o.name.trim() && o.name.length <= MAX_NAME) e.name = o.name;
  return e;
}

const KEY = storedList('saved-places-v1', clean);

export function list(): SavedPlace[] {
  const ids = new Set<string>(), roles = new Set<SavedRole>(), out: SavedPlace[] = [];
  for (const e of KEY.get()) {
    if (ids.has(e.id) || (e.role !== 'fav' && roles.has(e.role)) || out.some((x) => samePlace(x.p, e.p))) continue;
    ids.add(e.id);
    roles.add(e.role);
    out.push(e);
  }
  const rank = (e: SavedPlace) => ROLES.indexOf(e.role);
  let favs = 0;
  return out.sort((a, b) => rank(a) - rank(b) || a.t - b.t).filter((e) => e.role !== 'fav' || ++favs <= MAX_FAVS);
}

const save = (items: SavedPlace[]) => KEY.set(items);
let seq = 0;
const newId = (now: number) => `${now.toString(36)}${(seq++ % 1296).toString(36).padStart(2, '0')}`;

export const get = (role: 'home' | 'work'): SavedPlace | null => list().find((e) => e.role === role) ?? null;
export const label = (e: SavedPlace) => e.name || e.p.title;

type PlaceLike = Parameters<typeof samePlace>[0];
const isOf = (e: SavedPlace, p: PlaceLike) => samePlace(e.p, p) || (!!e.name && samePlace({ ...e.p, title: e.name }, p));
export const find = (p: PlaceLike): SavedPlace | null => list().find((e) => isOf(e, p)) ?? null;

export function matching(typed: string, n: number): SavedPlace[] {
  const words = fold(typed).split(/[^a-z0-9]+/).filter(Boolean);
  if (!words.length) return [];
  return list().filter((e) => {
    const tw = fold([e.role === 'fav' ? '' : e.role, e.name || '', e.p.title].join(' ')).split(/[^a-z0-9]+/).filter(Boolean);
    return words.every((w) => tw.some((t) => t.startsWith(w)));
  }).slice(0, n);
}

export const count = () => list().length;

export function notSaved(): (e: HistoryEntry) => boolean {
  const saved = list();
  return (e) => e.k !== 'p' || !saved.some((s) => isOf(s, e.p));
}

export function setRole(role: 'home' | 'work', p: HistoryPlace, now = Date.now()): boolean {
  const c = cleanPlace(round(p), SAVED_ORIGINS);
  if (!c) return false;
  const items = list().filter((e) => e.role !== role && !samePlace(e.p, c));
  items.push({ id: newId(now), role, p: c, t: now });
  return save(items);
}

export function addFav(p: HistoryPlace, now = Date.now()): boolean {
  const c = cleanPlace(round(p), SAVED_ORIGINS);
  if (!c) return false;
  const items = list();
  if (items.some((e) => samePlace(e.p, c)) || items.filter((e) => e.role === 'fav').length >= MAX_FAVS) return false;
  items.push({ id: newId(now), role: 'fav', p: c, t: now });
  return save(items);
}

export function rename(id: string, name: string): boolean {
  const items = list(), e = items.find((x) => x.id === id);
  if (!e) return false;
  const n = name.replace(/\s+/g, ' ').trim().slice(0, MAX_NAME);
  if (n && n !== e.p.title) e.name = n;
  else delete e.name;
  return save(items);
}

export function remove(id: string): boolean {
  const items = list(), left = items.filter((e) => e.id !== id);
  return left.length === items.length || save(left);
}

export const SAVED_PLACES = { KEY, list, get, find, label, matching, count, notSaved, setRole, addFav, rename, remove };
