// Only the small, timetable-independent rules see these rows. Keep the originals for display and selection.
import { rulesNow } from './rules.ts';
import type { SearchResult } from './app/search-dom.ts';
import type { SavedPlace } from './saved-places.ts';
import { entryTitle, score, type HistoryEntry, type HistoryPlace } from './search-history.ts';
import { distKm } from './geo.ts';

interface Order {
  hits: number[];
  saved: number[];
  recent: number[];
}
const hit = (r: SearchResult) => ({
  title: r.title,
  id: r.kanteId ?? (r.id?.startsWith('poi:') ? r.id : undefined),
  ll: r.lngLat,
  kind: r.kind,
});
const place = (p: HistoryPlace) => ({ title: p.title, id: p.kanteId, ll: p.ll, kind: p.kind });

export function suggestions(text: string, results: SearchResult[], saved: SavedPlace[], recent: HistoryEntry[]) {
  const ask = rulesNow();
  if (!ask) return null;
  const now = Date.now();
  const order = ask<Order>('ranking', {
    text,
    hits: results.map(hit),
    saved: saved.map((s) => ({ ...place(s.p), alias: s.name, role: s.role })),
    recent: recent.map((e) => ({ ...(e.k === 'p' ? place(e.p) : { title: entryTitle(e) }), score: score(e, now) })),
  });
  return { saved: order.saved.map((i) => saved[i]), recent: order.recent.map((i) => recent[i]) };
}

export function ranked(
  text: string,
  sources: Partial<Record<'engine' | 'kind' | 'online' | 'name' | 'swiss', SearchResult[]>>,
  category: boolean,
  here: LngLat | null,
  isPlace: (r: SearchResult) => boolean,
) {
  const results: SearchResult[] = [];
  const hits = Object.entries(sources).flatMap(([source, rows]) =>
    rows.map((r) => {
      results.push(r);
      return {
        ...hit(r),
        source,
        place: isPlace(r),
        km: here && distKm(here, r.lngLat),
        distance: r.distance,
        prominence: r.prominence,
        unnamed: r.unnamed,
      };
    }),
  );
  const order = rulesNow()?.<Order>('ranking', { text, hits, category });
  if (order) return order.hits.map((i) => results[i]);
  // A first visit offline can lack the rules. Keep the available rows, including the bundled places.
  const fallback = category
    ? [...results].sort((a, b) => (a.distance ?? Infinity) - (b.distance ?? Infinity))
    : results;
  return fallback.filter(
    (r, i) =>
      !fallback
        .slice(0, i)
        .some(
          (p) =>
            p.title === r.title &&
            distKm(p.lngLat, r.lngLat) < 0.03 &&
            (!p.kanteId || !r.kanteId || p.kanteId === r.kanteId),
        ),
  );
}
