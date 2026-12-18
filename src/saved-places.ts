// The places you keep: Home, Work and the ones you star, on this device only (localStorage, next to the search
// history). The search offers them ahead of your recent searches (src/app/saved-places-ui.ts); Settings › Saved places
// lists them to rename and remove. Unlike the search history they do not depend on "Remember searches": you saved
// them on purpose, and clearing the search history or resetting the settings leaves them. This module does nothing as
// it loads and touches no part of the page. docs/search-history.md#saved-places has the rules.
import { ORIGINS, cleanPlace, fold, round, samePlace } from './search-history.ts';
import type { HistoryEntry, HistoryPlace } from './search-history.ts';
import { storedList } from './store.ts';

/** What a saved place is to you: your home, your work, or one you starred. */
export type SavedRole = 'home' | 'work' | 'fav';
/** A kept place: what it is (as the search history keeps a place), your name for it if you gave one, when it was saved. */
export interface SavedPlace { id: string; role: SavedRole; p: HistoryPlace; name?: string; t: number }

/** At most this many starred places. */
export const MAX_FAVS = 30;
const MAX_NAME = 60;
// a spot picked on the map is a place too (origin 'pin'), unlike in the search history
const SAVED_ORIGINS = [...ORIGINS, 'pin'];
const ROLES: SavedRole[] = ['home', 'work', 'fav'];

// ---- Reading and writing: every value checked, what is not right left out ----
function clean(v: unknown): SavedPlace | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  const p = cleanPlace(o.p, SAVED_ORIGINS);
  const role = o.role as SavedRole, id = o.id, t = o.t;
  if (!p || !ROLES.includes(role) || typeof id !== 'string' || !id || id.length > 40) return null;
  if (typeof t !== 'number' || !Number.isFinite(t) || t <= 0) return null;
  const e: SavedPlace = { id, role, p, t };
  if (typeof o.name === 'string' && o.name.trim() && o.name.length <= MAX_NAME) e.name = o.name;
  return e;
}
/** What is kept: { v: 1, items: SavedPlace[] }. */
const KEY = storedList('saved-places-v1', clean);
/** Every saved place: Home, Work, then the starred ones in the order you starred them; [] when storage is blocked. */
export function list(): SavedPlace[] {
  const ids = new Set<string>(), roles = new Set<SavedRole>();
  const out: SavedPlace[] = [];
  for (const e of KEY.get()) {
    if (ids.has(e.id) || (e.role !== 'fav' && roles.has(e.role))) continue; // one Home, one Work
    if (out.some((x) => samePlace(x.p, e.p))) continue; // one place, one entry
    ids.add(e.id);
    roles.add(e.role);
    out.push(e);
  }
  const rank = (e: SavedPlace) => ROLES.indexOf(e.role);
  let favs = 0;
  return out.sort((a, b) => rank(a) - rank(b) || a.t - b.t).filter((e) => e.role !== 'fav' || ++favs <= MAX_FAVS);
}
/** (full or blocked: they stay as they were, and false) */
const save = (items: SavedPlace[]) => KEY.set(items);
let seq = 0;
const newId = (now: number) => `${now.toString(36)}${(seq++ % 1296).toString(36).padStart(2, '0')}`;

// ---- Asking ----
export const get = (role: 'home' | 'work'): SavedPlace | null => list().find((e) => e.role === role) ?? null;
/** What a saved place is called: the name you gave it, else its own. */
export const label = (e: SavedPlace) => e.name || e.p.title;
/** The saved entry of a place (the same place as the search history means it: the same engine id, else the same
 *  name close by), by its own name or by the name you gave it; null when it is not saved. */
type PlaceLike = Parameters<typeof samePlace>[0];
const isOf = (e: SavedPlace, p: PlaceLike) => samePlace(e.p, p) || (!!e.name && samePlace({ ...e.p, title: e.name }, p));
export const find = (p: PlaceLike): SavedPlace | null => list().find((e) => isOf(e, p)) ?? null;
/** What the UI calls Home and Work in the app's language ("Zuhause", "Domicile", "Дом"…), as `APP_LANG.say` has it. The
 *  words come in a moment after the first ask (the language's own translations, else Google's), so the first
 *  key typed may miss them; until then, and in English, only "home" / "work" match. */
const roleLabel: Partial<Record<'home' | 'work', string>> = {};
let roleLang = '';
/** The part of src/translate.ts's APP_LANG used here (its global is not declared in every project that compiles this file). */
type AppLang = { code: string; say(text: string, cb: (t: string) => void): void };
function roleLabels(): Partial<typeof roleLabel> {
  const a = typeof window !== 'undefined' ? (window as { APP_LANG?: AppLang }).APP_LANG : undefined;
  if (!a) return {};
  if (roleLang !== a.code) {
    roleLang = a.code;
    delete roleLabel.home;
    delete roleLabel.work;
    const code = roleLang;
    for (const [role, en] of [['home', 'Home'], ['work', 'Work']] as const) a.say(en, (t) => { if (roleLang === code) roleLabel[role] = t; });
  }
  return roleLabel;
}
/** Saved places whose name, own name or role ("home", "work", or what the UI calls them) has every typed word at the
 *  start of one of its words (letters of any script; accents ignored). */
export function matching(typed: string, n: number): SavedPlace[] {
  const split = (s: string) => fold(s).split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  const words = split(typed);
  if (!words.length) return [];
  const labels = roleLabels();
  return list().filter((e) => {
    const tw = split([e.role === 'fav' ? '' : `${e.role} ${labels[e.role] ?? ''}`, e.name || '', e.p.title].join(' '));
    return words.every((w) => tw.some((t) => t.startsWith(w)));
  }).slice(0, n);
}
export const count = () => list().length;
/** For the search history's lists (its HistoryFilter): an entry that is not a saved place. A saved place that is
 *  also recent is offered once, as saved. */
export function notSaved(): (e: HistoryEntry) => boolean {
  const saved = list();
  return (e) => e.k !== 'p' || !saved.some((s) => isOf(s, e.p));
}

// ---- Changing ----
/**
 * Makes `p` your Home or Work, in place of the one before. One place is saved once: were it starred (or your other
 * one), it moves here. Returns whether it was saved.
 */
export function setRole(role: 'home' | 'work', p: HistoryPlace, now = Date.now()): boolean {
  const clean = cleanPlace(round(p), SAVED_ORIGINS);
  if (!clean) return false;
  const items = list().filter((e) => e.role !== role && !samePlace(e.p, clean));
  items.push({ id: newId(now), role, p: clean, t: now });
  return save(items);
}
/** Stars `p`. Returns false when it is saved already (starred, or your Home or Work), when MAX_FAVS are, or it could not be saved. */
export function addFav(p: HistoryPlace, now = Date.now()): boolean {
  const clean = cleanPlace(round(p), SAVED_ORIGINS);
  if (!clean) return false;
  const items = list();
  if (items.some((e) => samePlace(e.p, clean)) || items.filter((e) => e.role === 'fav').length >= MAX_FAVS) return false;
  items.push({ id: newId(now), role: 'fav', p: clean, t: now });
  return save(items);
}
/** Your own name for a saved place; blank (or its own name) takes yours away. Returns whether that could be saved. */
export function rename(id: string, name: string): boolean {
  const items = list();
  const e = items.find((x) => x.id === id);
  if (!e) return false;
  const n = name.replace(/\s+/g, ' ').trim().slice(0, MAX_NAME);
  if (n && n !== e.p.title) e.name = n;
  else delete e.name;
  return save(items);
}
/** Forgets one saved place (Home and Work then offer to be set again). Returns whether that could be saved. */
export function remove(id: string): boolean {
  const items = list();
  const left = items.filter((e) => e.id !== id);
  return left.length === items.length || save(left);
}

export const SAVED_PLACES = { KEY, list, get, find, label, matching, count, notSaved, setRole, addFav, rename, remove };
