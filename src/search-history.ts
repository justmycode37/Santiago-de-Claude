// Local search history store with recency/frequency decay, deduplication, and prefix matching.
import { storedList } from './store.ts';
import { distM } from './geo.ts';

export interface HistoryPlace { title: string; sub: string; kind: string; origin: string; ll: [lng: number, lat: number]; kanteId?: string }
export interface HistoryCategory { key: string; label: string; query?: string }
export type HistoryItem =
  | { k: 'p'; p: HistoryPlace }
  | ({ k: 'c' } & HistoryCategory)
  | { k: 'j'; from: HistoryPlace; to: HistoryPlace };
export type HistoryEntry = HistoryItem & { id: string; t: number; s: number };
export type HistoryFilter = (e: HistoryEntry) => boolean;

export const MAX_ENTRIES = 40;
export const HALF_LIFE_MS = 30 * 24 * 3600e3;
export const ORIGINS = ['address', 'gazetteer', 'zipcode', 'gg25', 'kante', 'place'];
const KEEP_NEWEST = 8;
const REPEAT_MS = 15 * 60e3;
const FREQUENT_MIN = 1.5;
const MAX_TEXT = 160;
const all: HistoryFilter = () => true;

let enabled: () => boolean | undefined = () => true;
export function rememberWhen(on: () => boolean | undefined) { enabled = on; }
export const isOn = () => enabled() !== false;

export const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/ß/g, 'ss').replace(/\s+/g, ' ').trim();

export function samePlace(
  a: { title: string; ll: readonly number[]; kanteId?: string; origin?: string },
  b: { title: string; ll: readonly number[]; kanteId?: string; origin?: string },
) {
  if (a.kanteId && b.kanteId) return a.kanteId === b.kanteId;
  return fold(a.title) === fold(b.title) && distM(a.ll, b.ll) < (a.origin === 'address' || b.origin === 'address' ? 30 : 150);
}

const sameItem = (a: HistoryItem, b: HistoryItem) => (a.k === 'p' ? b.k === 'p' && samePlace(a.p, b.p)
  : a.k === 'c' ? b.k === 'c' && a.key === b.key
  : b.k === 'j' && samePlace(a.from, b.from) && samePlace(a.to, b.to));

export function stableSubtitle(sub: string) {
  return sub.split(' · ').map((x) => x.trim())
    .filter((x) => x && !/^\d+(?:[.,]\d+)?\s?k?m$/i.test(x) && !/^★/.test(x) && !/^(open|closed)(\s+now)?$/i.test(x))
    .join(' · ');
}

const text = (v: unknown, max = MAX_TEXT): string | null => (typeof v === 'string' && v.length <= max ? v : null);

export function cleanPlace(v: unknown, origins: readonly string[] = ORIGINS): HistoryPlace | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  const title = text(o.title);
  const sub = text(o.sub) ?? '';
  const kind = text(o.kind, 20);
  const origin = text(o.origin, 20);
  const ll = o.ll as unknown[];
  if (!title?.trim() || !kind || !/^[a-z]+$/.test(kind) || !origin || !origins.includes(origin)) return null;
  if (!Array.isArray(ll) || ll.length !== 2 || !ll.every((x) => typeof x === 'number' && Number.isFinite(x))) return null;
  const [lng, lat] = ll as number[];
  if (Math.abs(lng) > 180 || Math.abs(lat) > 90) return null;
  const p: HistoryPlace = { title, sub, kind, origin, ll: [lng, lat] };
  const kanteId = text(o.kanteId, 80);
  if (kanteId) p.kanteId = kanteId;
  return p;
}

function cleanItem(v: unknown): HistoryItem | null {
  if (!v || typeof v !== 'object') return null;
  const o = v as Record<string, unknown>;
  if (o.k === 'p') { const p = cleanPlace(o.p); return p && { k: 'p', p }; }
  if (o.k === 'c') {
    const key = text(o.key, 80);
    const label = text(o.label);
    const query = text(o.query);
    if (!key || !label?.trim()) return null;
    return query ? { k: 'c', key, label, query } : { k: 'c', key, label };
  }
  if (o.k === 'j') {
    const from = cleanPlace(o.from);
    const to = cleanPlace(o.to);
    return from && to && !samePlace(from, to) ? { k: 'j', from, to } : null;
  }
  return null;
}

function cleanEntry(v: unknown): HistoryEntry | null {
  const item = cleanItem(v);
  if (!item) return null;
  const o = v as Record<string, unknown>;
  const id = text(o.id, 40);
  const { t, s } = o;
  if (!id || typeof t !== 'number' || !Number.isFinite(t) || t <= 0 || typeof s !== 'number' || !Number.isFinite(s) || s <= 0) return null;
  return { ...item, id, t, s: Math.min(s, 1000) };
}

const KEY = storedList('search-history-v1', cleanEntry);

export function list(): HistoryEntry[] {
  const ids = new Set<string>();
  return KEY.get().filter((e) => !ids.has(e.id) && !!ids.add(e.id)).sort((a, b) => b.t - a.t);
}

export const score = (e: HistoryEntry, now = Date.now()) => e.s * 0.5 ** (Math.max(0, now - e.t) / HALF_LIFE_MS);
const keepId = (p: HistoryPlace, old: HistoryPlace): HistoryPlace => (!p.kanteId && old.kanteId ? { ...p, kanteId: old.kanteId } : p);
export const round = (p: HistoryPlace): HistoryPlace => ({ ...p, sub: stableSubtitle(p.sub), ll: [+p.ll[0].toFixed(5), +p.ll[1].toFixed(5)] });

let seq = 0;
const newId = (now: number) => `${now.toString(36)}${(seq++ % 1296).toString(36).padStart(2, '0')}`;

export function record(item: HistoryItem, now = Date.now()): boolean {
  if (!isOn()) return false;
  const clean = cleanItem(item.k === 'p' ? { k: 'p', p: round(item.p) } : item.k === 'j' ? { k: 'j', from: round(item.from), to: round(item.to) } : item);
  if (!clean) return false;
  const items = list();
  const i = items.findIndex((e) => sameItem(e, clean));
  let entry: HistoryEntry;
  if (i >= 0) {
    const old = items.splice(i, 1)[0];
    const merged: HistoryItem = clean.k === 'p' && old.k === 'p' ? { k: 'p', p: keepId(clean.p, old.p) }
      : clean.k === 'j' && old.k === 'j' ? { k: 'j', from: keepId(clean.from, old.from), to: keepId(clean.to, old.to) } : clean;
    entry = { ...merged, id: old.id, t: Math.max(now, old.t), s: score(old, now) + (now - old.t < REPEAT_MS ? 0 : 1) };
  } else {
    entry = { ...clean, id: newId(now), t: now, s: 1 };
  }
  items.unshift(entry);
  while (items.length > MAX_ENTRIES) {
    let worst = -1;
    for (let j = KEEP_NEWEST; j < items.length; j++) if (worst < 0 || score(items[j], now) <= score(items[worst], now)) worst = j;
    items.splice(worst, 1);
  }
  return KEY.set(items);
}

export const recent = (n: number, filter: HistoryFilter = all): HistoryEntry[] => (isOn() ? list().filter(filter).slice(0, n) : []);

export function frequent(n: number, except: HistoryEntry[] = [], filter: HistoryFilter = all, now = Date.now()): HistoryEntry[] {
  if (!isOn()) return [];
  const skip = new Set(except.map((e) => e.id));
  return list().filter((e) => filter(e) && !skip.has(e.id) && score(e, now) >= FREQUENT_MIN)
    .sort((a, b) => score(b, now) - score(a, now) || b.t - a.t).slice(0, n);
}

export const entryTitle = (e: HistoryItem) => (e.k === 'p' ? e.p.title : e.k === 'c' ? e.label : `${e.from.title} → ${e.to.title}`);

export function matching(typed: string, n: number, filter: HistoryFilter = all, now = Date.now()): HistoryEntry[] {
  if (!isOn()) return [];
  const words = fold(typed).split(/[^a-z0-9]+/).filter(Boolean);
  if (!words.length) return [];
  return list().filter((e) => {
    if (!filter(e)) return false;
    const tw = fold(entryTitle(e)).split(/[^a-z0-9]+/).filter(Boolean);
    return words.every((w) => tw.some((t) => t.startsWith(w)));
  }).sort((a, b) => score(b, now) - score(a, now) || b.t - a.t).slice(0, n);
}

export function remove(id: string): boolean {
  const items = list();
  const left = items.filter((e) => e.id !== id);
  return left.length === items.length || KEY.set(left);
}

export const clear = (): boolean => KEY.remove();
export const count = () => list().length;
export const SEARCH_HISTORY = { KEY, record, recent, frequent, matching, remove, clear, count, list, rememberWhen, isOn };
