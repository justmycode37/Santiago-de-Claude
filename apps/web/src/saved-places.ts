import {
  ORIGINS,
  cleanPlace,
  nextId,
  prefixMatch,
  round,
  samePlace,
  wordsOf,
  type HistoryEntry,
  type HistoryPlace,
} from './search-history.ts';
import { valid, type SharedJourney } from './shared-journey.ts';
import { removeById, storedList } from './store.ts';
import type { LngLat } from './geo.ts';
export type SavedRole = 'home' | 'work' | 'fav';
/** `star`: when a Home or Work was starred (its `t` then): the star, with its name, comes back once the role moves or goes. */
export interface SavedPlace {
  id: string;
  role: SavedRole;
  p: HistoryPlace;
  name?: string;
  t: number;
  star?: number;
}
export const MAX_FAVS = 30;
const MAX_NAME = 60,
  SAVED_ORIGINS = [...ORIGINS, 'pin'],
  ROLES: SavedRole[] = ['home', 'work', 'fav'];
function clean(v: unknown): SavedPlace | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>,
    p = cleanPlace(o.p, SAVED_ORIGINS),
    role = o.role as SavedRole,
    { id, t, star } = o;
  if (
    !p ||
    !ROLES.includes(role) ||
    typeof id !== 'string' ||
    !id ||
    id.length > 40 ||
    typeof t !== 'number' ||
    !Number.isFinite(t) ||
    t <= 0
  )
    return null;
  const name = typeof o.name === 'string' && o.name.trim() && o.name.length <= MAX_NAME ? o.name : undefined;
  return {
    id,
    role,
    p,
    ...(name && { name }),
    t,
    ...(role !== 'fav' && typeof star === 'number' && Number.isFinite(star) && star > 0 && { star }),
  };
}
const KEY = storedList('saved-places-v1', clean);
type PlaceLike = Parameters<typeof samePlace>[0];
const isOf = (e: SavedPlace, p: PlaceLike) =>
  samePlace(e.p, p) || (!!e.name && samePlace({ ...e.p, title: e.name }, p));
/** (Two over the limit: the stars that may come back from under Home and Work.) */
export function list(): SavedPlace[] {
  const ids = new Set<string>(),
    roles = new Set<SavedRole>(),
    out: SavedPlace[] = [];
  for (const e of KEY.get())
    if (!ids.has(e.id) && (e.role === 'fav' || !roles.has(e.role)) && !out.some((x) => samePlace(x.p, e.p))) {
      ids.add(e.id);
      roles.add(e.role);
      out.push(e);
    }
  let favs = 0;
  return out
    .sort((a, b) => ROLES.indexOf(a.role) - ROLES.indexOf(b.role) || a.t - b.t)
    .filter((e) => e.role !== 'fav' || ++favs <= MAX_FAVS + 2);
}
export const get = (role: 'home' | 'work'): SavedPlace | null => list().find((e) => e.role === role) ?? null;
export const label = (e: SavedPlace) => e.name || e.p.title;
export const find = (p: PlaceLike): SavedPlace | null => list().find((e) => isOf(e, p)) ?? null;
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
export const matching = (typed: string, n: number): SavedPlace[] =>
  ((words, names) =>
    words.length
      ? list()
          .filter((e) =>
            prefixMatch(
              words,
              `${e.role === 'fav' ? '' : `${e.role} ${names[e.role] ?? ''}`} ${e.name || ''} ${e.p.title}`,
            ),
          )
          .slice(0, n)
      : [])(wordsOf(typed), roleLabels());
export const notSaved = (): ((e: HistoryEntry) => boolean) =>
  (
    (saved) => (e) =>
      e.k !== 'p' || !saved.some((s) => isOf(s, e.p))
  )(list());
const starOnly = ({ star, ...e }: SavedPlace): SavedPlace[] => (star ? [{ ...e, role: 'fav', t: star }] : []);
export function setRole(role: 'home' | 'work', p: HistoryPlace, now = Date.now()): boolean {
  const c = cleanPlace(round(p), SAVED_ORIGINS),
    items = list(),
    was = c && items.find((e) => samePlace(e.p, c));
  const star = was && (was.role === 'fav' ? was.t : was.star);
  return (
    !!c &&
    KEY.set([
      ...items.filter((e) => !samePlace(e.p, c)).flatMap((e) => (e.role === role ? starOnly(e) : [e])),
      { id: nextId(now), role, p: c, ...(star && { ...(was.name && { name: was.name }), star }), t: now },
    ])
  );
}
export function addFav(p: HistoryPlace, now = Date.now()): boolean {
  const c = cleanPlace(round(p), SAVED_ORIGINS),
    items = list();
  return (
    !!c &&
    !items.some((e) => samePlace(e.p, c)) &&
    items.filter((e) => e.role === 'fav').length < MAX_FAVS &&
    KEY.set([...items, { id: nextId(now), role: 'fav', p: c, t: now }])
  );
}
export function rename(id: string, name: string): boolean {
  const items = list(),
    e = items.find((x) => x.id === id);
  if (!e) return false;
  const n = name.replace(/\s+/g, ' ').trim().slice(0, MAX_NAME);
  n && n !== e.p.title ? (e.name = n) : delete e.name;
  return KEY.set(items);
}
export const remove = (id: string): boolean =>
  ((items) =>
    items.some((e) => e.id === id && e.star)
      ? KEY.set(items.flatMap((e) => (e.id === id ? starOnly(e) : [e])))
      : removeById(KEY, items, id))(list());
export const SAVED_PLACES = { KEY, list, get, find, label, matching, count, notSaved, setRole, addFav, rename, remove };
export interface SavedJourney {
  id: string;
  j: SharedJourney;
  /** Local only, outside the shared journey. An unreadable snapshot leaves the written description intact. */
  snapshot?: string;
  dep: number;
  arr: number;
  t: number;
}
export const MAX_JOURNEYS = 20,
  KEEP_AFTER_S = 2 * 3600;
function cleanJourney(v: unknown): SavedJourney | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>,
    { id, dep, arr, t } = o,
    j = o.j && typeof o.j === 'object' ? valid(o.j as SharedJourney) : null;
  const okTime = (n: unknown, ms: number) =>
    Number.isSafeInteger(n) && (n as number) > 0 && Number.isFinite(new Date((n as number) * ms).getTime());
  if (
    !j?.rides.startsWith('st:') ||
    !j.description ||
    typeof id !== 'string' ||
    !id ||
    id.length > 40 ||
    !okTime(dep, 1000) ||
    !okTime(arr, 1000) ||
    !okTime(t, 1) ||
    (arr as number) < (dep as number)
  )
    return null;
  const snapshot = typeof o.snapshot === 'string' ? o.snapshot : undefined;
  return { id, j, dep: dep as number, arr: arr as number, t: t as number, snapshot };
}
const J_KEY = storedList('saved-journeys-v1', cleanJourney);
export const sameSave = (s: SavedJourney, other?: SavedJourney) =>
  other?.id === s.id && other.t === s.t && other.snapshot === s.snapshot;
const near = (a: LngLat, b: LngLat) => Math.abs(a[0] - b[0]) < 1e-4 && Math.abs(a[1] - b[1]) < 1e-4;
const station = (v: { kanteId?: string }) => (v.kanteId?.startsWith('st:') ? v.kanteId : null);
const sameStart = (a: SharedJourney['from'], b: SharedJourney['from']) =>
  (!!station(a) && a.kanteId === b.kanteId) || near(a.lngLat, b.lngLat);
const sameVia = (a: SharedJourney['via'], b: SharedJourney['via']): boolean =>
  !a || !b
    ? !a && !b
    : a.stayS === b.stayS &&
      station(a) === station(b) &&
      (!!station(a) || near(a.lngLat, b.lngLat)) &&
      sameVia(a.next, b.next);
const sameJourney = (a: SharedJourney, b: SharedJourney) =>
  a.rides === b.rides && sameStart(a.from, b.from) && near(a.to.lngLat, b.to.lngLat) && sameVia(a.via, b.via);
const newJourneyId = () => [...crypto.getRandomValues(new Uint32Array(2))].map((n) => n.toString(36)).join('');
export const gone = (e: Pick<SavedJourney, 'arr'>, now: number) => e.arr + KEEP_AFTER_S <= now / 1000;
function listJourneys(now = Date.now()): SavedJourney[] {
  const out: SavedJourney[] = [];
  for (const e of J_KEY.get())
    if (!gone(e, now) && !out.some((x) => x.id === e.id || sameJourney(x.j, e.j))) out.push(e);
  return out.sort((a, b) => a.dep - b.dep || a.t - b.t).slice(0, MAX_JOURNEYS);
}
export const SAVED_JOURNEYS = {
  KEY: J_KEY,
  list: listJourneys,
  gone,
  find: (j: SharedJourney, now = Date.now()): SavedJourney | null =>
    listJourneys(now).find((e) => sameJourney(e.j, j)) ?? null,
  count: (now = Date.now()) => listJourneys(now).length,
  add(j: SharedJourney, dep: number, arr: number, now = Date.now(), snapshot?: string): boolean {
    const t = Math.round(now),
      e = cleanJourney({ id: newJourneyId(), j, dep, arr, t, snapshot }),
      items = listJourneys(t);
    return (
      !!e &&
      !gone(e, t) &&
      !items.some((x) => sameJourney(x.j, e.j)) &&
      items.length < MAX_JOURNEYS &&
      J_KEY.set([...items, e])
    );
  },
  /** A reply for a removed, replaced or already refreshed card no longer owns its slot. */
  refresh(s: SavedJourney, snapshot: string, arr: number, now: number) {
    const items = listJourneys(now),
      old = items.find((x) => sameSave(s, x));
    if (!old) return;
    const next = { ...old, snapshot, arr: Number.isSafeInteger(arr) ? Math.max(old.arr, arr) : old.arr };
    if (next.snapshot === old.snapshot && next.arr === old.arr) return old;
    if (J_KEY.set(items.map((x) => (x === old ? next : x)))) return next;
  },
  extend(id: string, arr: number, now = Date.now()): boolean {
    const items = listJourneys(now),
      e = items.find((x) => x.id === id);
    return (
      !e || !Number.isSafeInteger(arr) || arr <= e.arr || J_KEY.set(items.map((x) => (x === e ? { ...x, arr } : x)))
    );
  },
  remove: (id: string, now = Date.now()): boolean => removeById(J_KEY, listJourneys(now), id),
  /** Brings a removed one back as it was ("Undo"); true too where it was saved again meanwhile. */
  restore(e: SavedJourney, now = Date.now()): boolean {
    const items = listJourneys(now);
    return (
      items.some((x) => x.id === e.id || sameJourney(x.j, e.j)) ||
      (!gone(e, now) && items.length < MAX_JOURNEYS && J_KEY.set([...items, e]))
    );
  },
};
export const recentOf = (hash: string): string | null => /^#go=recent&id=([0-9a-z]{1,16})$/.exec(hash)?.[1] ?? null;
