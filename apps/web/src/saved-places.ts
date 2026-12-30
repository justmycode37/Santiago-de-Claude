import { incomingLink } from './incoming.ts';
import { STARTUP } from './startup-policy.ts';
import {
  nextId,
  placeList,
  placeRule,
  type HistoryEntry,
  type HistoryPlace,
  type PlaceLike,
} from './search-history.ts';
import { valid, type SharedJourney } from './shared-journey.ts';
import { defineKey, readRaw } from './store.ts';
import { rulesNow } from './rules.ts';
export type SavedRole = 'home' | 'work' | 'fav';
/** `star`: when a Home or Work was starred (its `t` then): the star, with its name, comes back once the role moves or goes. */
export interface SavedPlace {
  id: string;
  role: SavedRole;
  p: HistoryPlace;
  name?: string;
  t: number;
  star?: number;
  icon?: string;
  pos?: number;
}
export const MAX_FAVS = STARTUP.maxFavs;
const { key: KEY, ask, edit } = placeList<SavedPlace>('saved-places-v1', 'saved');
export const list = KEY.get;
export const get = (role: 'home' | 'work'): SavedPlace | null => list().find((e) => e.role === role) ?? null;
export const label = (e: SavedPlace) => e.name || e.p.title;
export const find = (p: PlaceLike) => ask<SavedPlace>({ op: 'find', p });
export const count = () => list().length;
// What the UI calls Home and Work in the app's language ("Zuhause", "Domicile"…): the words come in a moment after the first
// ask (the language's own translations, else Google's), so until then only "home" / "work" match.
type AppLang = { code: string; say(text: string, cb: (t: string) => void): void };
const ASK_AGAIN_MS = 10000; // (an ask without a connection is never answered)
let roleLang = '',
  roleAsked = 0,
  roleNames: Partial<Record<SavedRole, string>> = {};
function roleLabels(): typeof roleNames {
  const a = (globalThis as { APP_LANG?: AppLang }).APP_LANG;
  if (a && (roleLang !== a.code || (!(roleNames.home && roleNames.work) && Date.now() - roleAsked > ASK_AGAIN_MS))) {
    const names: typeof roleNames = roleLang === a.code ? roleNames : (roleNames = {});
    [roleLang, roleAsked] = [a.code, Date.now()];
    for (const [role, en] of [
      ['home', 'Home'],
      ['work', 'Work'],
    ] as const)
      a.say(en, (t) => {
        names[role] = t;
      });
  }
  return a ? roleNames : {};
}
export function matching(text: string, limit: number) {
  const names = roleLabels(),
    saved = list(),
    rows = saved.map((e) => ({
      title: `${e.role === 'fav' ? '' : `${e.role} ${names[e.role] ?? ''}`} ${e.name ?? ''} ${e.p.title}`,
    }));
  return (placeRule<number[]>({ select: { rows, text, limit } }) ?? []).map((i) => saved[i]);
}
export function notSaved() {
  return (e: HistoryEntry) => e.k !== 'p' || !find(e.p);
}
const change = (action: object) => !!edit(action);
export const setRole = (role: 'home' | 'work', p: HistoryPlace, now = Date.now()) =>
  change({ op: 'save', role, p, now, id: nextId(now) });
export const addFav = (p: HistoryPlace, now = Date.now()) =>
  change({ op: 'save', role: 'fav', p, now, id: nextId(now) });
export const rename = (id: string, name: string) => change({ op: 'rename', id, name });
export const remove = (id: string) => change({ op: 'remove', id });
export const restore = (entry: SavedPlace) => change({ op: 'restore', entry });
export const SAVED_PLACES = {
  KEY,
  list,
  get,
  find,
  label,
  matching,
  count,
  notSaved,
  setRole,
  addFav,
  rename,
  remove,
  restore,
};
export interface SavedJourney {
  id: string;
  j: SharedJourney;
  /** Local only, outside the shared journey. An unreadable snapshot leaves the written description intact. */
  snapshot?: string;
  dep: number;
  arr: number;
  t: number;
}
export const MAX_JOURNEYS = STARTUP.maxTrips,
  KEEP_AFTER_S = STARTUP.keepAfterS;
interface Book {
  items: SavedJourney[];
  status: 'ok' | 'duplicate' | 'present' | 'full' | 'collision' | 'over';
  changed: boolean;
  empty: boolean;
  selected: SavedJourney | null;
  raw?: string;
}
const key = 'saved-journeys-v1';
const file = defineKey<string>(key, { parse: (s) => s, serialize: (s) => s, default: () => '' });
function askBook(raw: string | null, action: object, now?: number) {
  return rulesNow()?.<Book>('saved-trips', {
    book: { format: 'web', raw, now: now === undefined ? undefined : now / 1000, ...action },
  });
}
function book(action: object, now: number) {
  const raw = readRaw(key);
  if (raw === undefined || !Number.isFinite(now)) return;
  const answer = askBook(raw, action, now);
  if (!answer) return;
  if (answer.changed) {
    // Never overwrite a simultaneous edit or a failed read with a filtered view.
    if (readRaw(key) !== raw) return;
    if (!(answer.empty === true ? file.remove() : file.set(answer.raw!))) return;
  }
  return answer;
}
const J_KEY = defineKey<SavedJourney[]>(key, {
  parse: (raw) => askBook(raw, { op: 'read' })?.items,
  serialize: (items) => (items.length ? JSON.stringify({ v: 1, items }) : null),
  default: () => [],
});
export const sameSave = (s: SavedJourney, other?: SavedJourney) =>
  other?.id === s.id && other.t === s.t && other.snapshot === s.snapshot;
const newJourneyId = () => [...crypto.getRandomValues(new Uint32Array(2))].map((n) => n.toString(36)).join('');
export const gone = ({ arr }: Pick<SavedJourney, 'arr'>, now: number) =>
  rulesNow()?.<boolean>('saved-trips', { over: { arr, now: now / 1000 } }) ?? true;
function listJourneys(now = Date.now()): SavedJourney[] {
  return book({ op: 'list' }, now)?.items ?? [];
}
export const SAVED_JOURNEYS = {
  KEY: J_KEY,
  list: listJourneys,
  gone,
  find(j: SharedJourney, now = Date.now()): SavedJourney | null {
    return book({ op: 'find', trip: j }, now)?.selected ?? null;
  },
  count: (now = Date.now()) => listJourneys(now).length,
  add(j: SharedJourney, dep: number, arr: number, now = Date.now(), snapshot?: string): boolean {
    const item = { id: newJourneyId(), j: valid(j), dep, arr, t: Math.round(now), snapshot };
    return book({ op: 'insert', item }, now)?.changed === true;
  },
  refresh(saved: SavedJourney, snapshot: string, arr: number, now: number) {
    return book({ op: 'update', before: saved, item: { ...saved, snapshot, arr } }, now)?.selected ?? undefined;
  },
  extend: (id: string, arr: number, now = Date.now()): boolean => !!book({ op: 'extend', id, arr }, now),
  remove: (id: string, now = Date.now()): boolean => !!book({ op: 'remove', id }, now),
  restore(item: SavedJourney, now = Date.now()): boolean {
    const result = book({ op: 'restore', item }, now);
    return result?.changed === true || result?.status === 'present';
  },
};
export function recentOf(hash: string): string | null {
  const link = incomingLink(hash);
  return link?.kind === 'recent' ? link.id : null;
}
