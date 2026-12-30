// Only the small, timetable-independent rules see these rows. Keep the originals for display and selection.
import { rulesNow } from './rules.ts';
import type { SearchResult } from './search-result.ts';
import type { SavedPlace } from './saved-places.ts';
import { entryTitle, score, type HistoryEntry, type HistoryPlace } from './search-history.ts';
import { distKm } from './geo.ts';

interface Order {
  hits: number[];
  saved: number[];
  recent: number[];
  category_label?: string;
}
const hit = (r: SearchResult) => ({
  title: r.title,
  id: r.kanteId ?? (r.id?.startsWith('poi:') ? r.id : undefined),
  ll: r.lngLat,
  kind: r.origin === 'address' ? 'address' : r.kind,
});
const place = (p: HistoryPlace) => ({
  title: p.title,
  id: p.kanteId,
  ll: p.ll,
  kind: p.origin === 'address' ? 'address' : p.kind,
});

export function suggestions(text: string, results: SearchResult[], saved: SavedPlace[], recent: HistoryEntry[]) {
  const ask = rulesNow();
  if (!ask) return { saved: [], recent: [] };
  const now = Date.now();
  const order = ask<Order>('ranking', {
    text,
    hits: results.map(hit),
    saved: saved.map((s) => ({ ...place(s.p), alias: s.name, role: s.role })),
    recent: recent.map((e) => ({ ...(e.k === 'p' ? place(e.p) : { title: entryTitle(e) }), score: score(e, now) })),
  });
  return { saved: order.saved.map((i) => saved[i]), recent: order.recent.map((i) => recent[i]) };
}

export function combined(
  text: string,
  sources: Partial<Record<'engine' | 'kind' | 'online' | 'name', SearchResult[]>>,
  category: boolean,
  here: LngLat | null,
  isPlace: (r: SearchResult) => boolean,
  label?: string | null,
  toiletSpots?: LngLat[],
) {
  const results = Object.values(sources).flat();
  const ask = rulesNow();
  if (!ask) return { results, category: label ?? null };
  const hits = Object.entries(sources).flatMap(([source, rows]) =>
    rows.map((r) => ({
      ...hit(r),
      source,
      place: isPlace(r),
      km: here && distKm(here, r.lngLat),
      distance: r.distance,
      prominence: r.prominence,
      unnamed: r.unnamed,
    })),
  );
  const order = ask<Order>('ranking', { text, hits, category, category_label: label, toilet_spots: toiletSpots });
  return { results: order.hits.map((i) => results[i]), category: order.category_label ?? null };
}

export const ranked = (...args: Parameters<typeof combined>) => combined(...args).results;
