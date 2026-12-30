import { STARTUP } from './startup-policy.ts';
// Local v1 storage. All place-store questions run synchronously on this device.
import { readRaw, textKey } from './store.ts';
import { rulesNow } from './rules.ts';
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
export const MAX_ENTRIES = STARTUP.maxHistory,
  HALF_LIFE_MS = STARTUP.halfLifeMs;
const all: HistoryFilter = () => true;
let enabled: () => boolean | undefined = () => true,
  seq = 0;
export const rememberWhen = (on: () => boolean | undefined) => {
  enabled = on;
};
export const isOn = () => enabled() === true;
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
export function placeRule<T>(question: object): T | null {
  try {
    return rulesNow()?.<T | null>('place-store', question) ?? null;
  } catch {
    // Never turn an unavailable or unreadable answer into a write of an empty list.
    return null;
  }
}

export function placeList<T>(name: string, domain: 'saved' | 'history') {
  const file = textKey(name);
  const ask = <R>(action: object) => {
    const raw = readRaw(name);
    return raw === undefined ? null : placeRule<R>({ [domain]: { raw, ...action } });
  };
  const get = () => ask<{ items: T[] }>({ op: 'list' })?.items ?? [];
  const edit = (action: object) => {
    const result = ask<{ items: T[]; raw: string | null; gone?: T[] }>(action);
    if (!result) return null;
    return file.set(result.raw) ? result : null;
  };
  return { ask, edit, key: { name, get, remove: file.remove, onChange: file.onChange } };
}

export type PlaceLike = { title: string; ll: readonly number[]; kanteId?: string; origin?: string };
export const samePlace = (a: PlaceLike, b: PlaceLike) => placeRule<boolean>({ same: { a, b } }) ?? false;
export const stableSubtitle = (subtitle: string) => placeRule<string>({ subtitle }) ?? '';
export const cleanPlace = (p: unknown, saved = false) => placeRule<HistoryPlace>({ clean: { p: p ?? null, saved } });
export const round = (p: HistoryPlace) => cleanPlace(p, true) ?? p;
export const entryTitle = (e: HistoryItem) =>
  e.k === 'p' ? e.p.title : e.k === 'c' ? e.label : `${e.from.title} → ${e.to.title}`;
export const score = ({ t, s }: HistoryEntry, now = Date.now()) => placeRule<number>({ score: { t, s, now } }) ?? 0;

const { key: KEY, edit } = placeList<HistoryEntry>('search-history-v1', 'history');
export const list = KEY.get;
function change(action: object): HistoryEntry[] | null {
  return edit({ ...action, enabled: isOn() })?.gone ?? null;
}
export const record = (item: HistoryItem, now = Date.now()) =>
  isOn() && !!change({ op: 'record', item, now, id: nextId(now) });
export const recent = (n: number, filter: HistoryFilter = all): HistoryEntry[] =>
  isOn() ? list().filter(filter).slice(0, n) : [];
function select(items: HistoryEntry[], limit: number, now: number, text?: string) {
  const rows = items.map((e) => ({ t: e.t, s: e.s, title: entryTitle(e) }));
  return (placeRule<number[]>({ select: { rows, limit, now, text } }) ?? []).map((i) => items[i]);
}
export function frequent(n: number, except: HistoryEntry[] = [], filter: HistoryFilter = all, now = Date.now()) {
  const skip = new Set(except.map((e) => e.id));
  return isOn()
    ? select(
        list().filter((e) => filter(e) && !skip.has(e.id)),
        n,
        now,
      )
    : [];
}
export const matching = (typed: string, n: number, filter: HistoryFilter = all, now = Date.now()) =>
  isOn() ? select(list().filter(filter), n, now, typed) : [];
export const remove = (id: string) => !!change({ op: 'remove', id });
let cleared = 0;
export function clear() {
  if (!KEY.remove()) return false;
  cleared++;
  return true;
}
export const count = () => list().length;
export const restore = (gone: HistoryEntry[]) => isOn() && !!change({ op: 'restore', gone });
export function undoRemoval(gone: HistoryEntry[]) {
  const epoch = cleared;
  return () => epoch === cleared && (!gone.length || restore(gone));
}
export function forget(p: HistoryPlace) {
  const gone = change({ op: 'forget', p });
  return gone ? undoRemoval(gone) : () => false;
}
export const SEARCH_HISTORY = {
  KEY,
  record,
  recent,
  frequent,
  matching,
  remove,
  clear,
  restore,
  forget,
  count,
  list,
  rememberWhen,
  isOn,
};
