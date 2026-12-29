// Local search history store with recency/frequency decay, deduplication, and prefix matching.
import { removeById, storedList } from './store.ts';
import { distM } from './geo.ts';
export interface HistoryPlace {
  title: string;
  sub: string;
  kind: string;
  origin: string;
  ll: [lng: number, lat: number];
  kanteId?: string;
}
export interface HistoryCategory {
  key: string;
  label: string;
  query?: string;
}
export type HistoryItem =
  { k: 'p'; p: HistoryPlace } | ({ k: 'c' } & HistoryCategory) | { k: 'j'; from: HistoryPlace; to: HistoryPlace };
export type HistoryEntry = HistoryItem & { id: string; t: number; s: number };
export type HistoryFilter = (e: HistoryEntry) => boolean;
export const MAX_ENTRIES = 40,
  HALF_LIFE_MS = 30 * 24 * 3600e3,
  ORIGINS = ['address', 'gazetteer', 'zipcode', 'gg25', 'kante', 'place'];
const KEEP_NEWEST = 8,
  REPEAT_MS = 15 * 60e3,
  FREQUENT_MIN = 1.5,
  MAX_TEXT = 160,
  all: HistoryFilter = () => true;
let enabled: () => boolean | undefined = () => true,
  seq = 0;
export const rememberWhen = (on: () => boolean | undefined) => {
  enabled = on;
};
export const isOn = () => enabled() !== false;
export const nextId = (now: number) => `${now.toString(36)}${(seq++ % 1296).toString(36).padStart(2, '0')}`;
export const fold = (s: string) =>
  s
    .toLowerCase()
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/ß/g, 'ss')
    .replace(/\s+/g, ' ')
    .trim();
export const wordsOf = (s: string) =>
  fold(s)
    .split(/[^\p{L}\p{N}\p{M}]+/u)
    .filter(Boolean); // (letters of any script, with their marks)
export const prefixMatch = (words: string[], text: string) =>
  words.every((w) => wordsOf(text).some((t) => t.startsWith(w)));
export const samePlace = (
  a: { title: string; ll: readonly number[]; kanteId?: string; origin?: string },
  b: { title: string; ll: readonly number[]; kanteId?: string; origin?: string },
) =>
  a.kanteId && b.kanteId
    ? a.kanteId === b.kanteId
    : fold(a.title) === fold(b.title) &&
      distM(a.ll, b.ll) < (a.origin === 'address' || b.origin === 'address' ? 30 : 150);
const sameItem = (a: HistoryItem, b: HistoryItem) =>
  a.k === 'p'
    ? b.k === 'p' && samePlace(a.p, b.p)
    : a.k === 'c'
      ? b.k === 'c' && a.key === b.key
      : b.k === 'j' && samePlace(a.from, b.from) && samePlace(a.to, b.to);
export const stableSubtitle = (sub: string) =>
  sub
    .split(' · ')
    .map((x) => x.trim())
    .filter((x) => x && !/^\d+(?:[.,]\d+)?\s?k?m$/i.test(x) && !/^★/.test(x) && !/^(open|closed)(\s+now)?$/i.test(x))
    .join(' · ');
const text = (v: unknown, max = MAX_TEXT): string | null => (typeof v === 'string' && v.length <= max ? v : null);
export function cleanPlace(v: unknown, origins: readonly string[] = ORIGINS): HistoryPlace | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>,
    title = text(o.title),
    sub = text(o.sub) ?? '',
    kind = text(o.kind, 20),
    origin = text(o.origin, 20),
    ll = o.ll as unknown[];
  if (
    !title?.trim() ||
    !kind ||
    !/^[a-z]+$/.test(kind) ||
    !origin ||
    !origins.includes(origin) ||
    !Array.isArray(ll) ||
    ll.length !== 2 ||
    !ll.every((x) => typeof x === 'number' && Number.isFinite(x))
  )
    return null;
  const [lng, lat] = ll as number[];
  if (Math.abs(lng) > 180 || Math.abs(lat) > 90) return null;
  const kanteId = text(o.kanteId, 80);
  return kanteId ? { title, sub, kind, origin, ll: [lng, lat], kanteId } : { title, sub, kind, origin, ll: [lng, lat] };
}
function cleanItem(v: unknown): HistoryItem | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  if (o.k === 'p') return ((p) => (p ? ({ k: 'p', p } as const) : null))(cleanPlace(o.p));
  if (o.k === 'c') {
    const key = text(o.key, 80),
      label = text(o.label),
      query = text(o.query);
    return !key || !label?.trim() ? null : query ? { k: 'c', key, label, query } : { k: 'c', key, label };
  }
  return o.k === 'j'
    ? ((from, to) => (from && to && !samePlace(from, to) ? ({ k: 'j', from, to } as const) : null))(
        cleanPlace(o.from),
        cleanPlace(o.to),
      )
    : null;
}
function cleanEntry(v: unknown): HistoryEntry | null {
  const item = cleanItem(v),
    o = item && (v as Record<string, unknown>),
    id = o && text(o.id, 40);
  return o &&
    id &&
    typeof o.t === 'number' &&
    Number.isFinite(o.t) &&
    o.t > 0 &&
    typeof o.s === 'number' &&
    Number.isFinite(o.s) &&
    o.s > 0
    ? { ...item, id, t: o.t, s: Math.min(o.s, 1000) }
    : null;
}
const KEY = storedList('search-history-v1', cleanEntry);
export const list = (): HistoryEntry[] =>
  ((ids) =>
    KEY.get()
      .filter((e) => !ids.has(e.id) && !!ids.add(e.id))
      .sort((a, b) => b.t - a.t))(new Set<string>());
export const score = (e: HistoryEntry, now = Date.now()) => e.s * 0.5 ** (Math.max(0, now - e.t) / HALF_LIFE_MS);
const keepId = (p: HistoryPlace, old: HistoryPlace): HistoryPlace =>
  !p.kanteId && old.kanteId ? { ...p, kanteId: old.kanteId } : p;
export const round = (p: HistoryPlace): HistoryPlace => ({
  ...p,
  sub: stableSubtitle(p.sub),
  ll: [+p.ll[0].toFixed(5), +p.ll[1].toFixed(5)],
});
export const entryTitle = (e: HistoryItem) =>
  e.k === 'p' ? e.p.title : e.k === 'c' ? e.label : `${e.from.title} → ${e.to.title}`;
const byScore = (now: number) => (a: HistoryEntry, b: HistoryEntry) => score(b, now) - score(a, now) || b.t - a.t;
export function record(item: HistoryItem, now = Date.now()): boolean {
  if (!isOn()) return false;
  const clean = cleanItem(
    item.k === 'p'
      ? { k: 'p', p: round(item.p) }
      : item.k === 'j'
        ? { k: 'j', from: round(item.from), to: round(item.to) }
        : item,
  );
  if (!clean) return false;
  const items = list(),
    i = items.findIndex((e) => sameItem(e, clean)),
    old = i >= 0 ? items.splice(i, 1)[0] : null;
  const merged: HistoryItem =
    old && clean.k === 'p' && old.k === 'p'
      ? { k: 'p', p: keepId(clean.p, old.p) }
      : old && clean.k === 'j' && old.k === 'j'
        ? { k: 'j', from: keepId(clean.from, old.from), to: keepId(clean.to, old.to) }
        : clean;
  items.unshift(
    old
      ? { ...merged, id: old.id, t: Math.max(now, old.t), s: score(old, now) + (now - old.t < REPEAT_MS ? 0 : 1) }
      : { ...clean, id: nextId(now), t: now, s: 1 },
  );
  while (items.length > MAX_ENTRIES) {
    let worst = KEEP_NEWEST;
    for (let j = KEEP_NEWEST + 1; j < items.length; j++)
      if (score(items[j], now) <= score(items[worst], now)) worst = j;
    items.splice(worst, 1);
  }
  return KEY.set(items);
}
export const recent = (n: number, filter: HistoryFilter = all): HistoryEntry[] =>
  isOn() ? list().filter(filter).slice(0, n) : [];
export const frequent = (
  n: number,
  except: HistoryEntry[] = [],
  filter: HistoryFilter = all,
  now = Date.now(),
): HistoryEntry[] =>
  ((skip) =>
    isOn()
      ? list()
          .filter((e) => filter(e) && !skip.has(e.id) && score(e, now) >= FREQUENT_MIN)
          .sort(byScore(now))
          .slice(0, n)
      : [])(new Set(except.map((e) => e.id)));
export const matching = (typed: string, n: number, filter: HistoryFilter = all, now = Date.now()): HistoryEntry[] =>
  ((words) =>
    words.length
      ? list()
          .filter((e) => filter(e) && prefixMatch(words, entryTitle(e)))
          .sort(byScore(now))
          .slice(0, n)
      : [])(isOn() ? wordsOf(typed) : []);
export const remove = (id: string): boolean => removeById(KEY, list(), id);
export const clear = (): boolean => KEY.remove(),
  count = () => list().length;
/** Puts back what was cleared, behind what has been searched for since. Not once searches are no longer remembered. */
export const restore = (old: HistoryEntry[]): boolean =>
  isOn() &&
  ((now) => KEY.set([...now, ...old.filter((e) => !now.some((x) => sameItem(x, e)))].slice(0, MAX_ENTRIES)))(list());
export const SEARCH_HISTORY = {
  KEY,
  record,
  recent,
  frequent,
  matching,
  remove,
  clear,
  restore,
  count,
  list,
  rememberWhen,
  isOn,
};
