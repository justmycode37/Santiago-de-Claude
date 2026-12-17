// Proximity nudge for search ranking and settlement deduplication.
import { distKm } from '../geo.ts';
interface Ranked { title: string; lngLat?: LngLat | [number, number] | null }

export const NEAR_PULL = 1.5;
const FAR_KM = 200;
const SAME_NAME_KM = 30;
const SETTLEMENT = /^(City|Town|Village|Hamlet|Suburb|Quarter|Neighbourhood|Locality|Isolated dwelling)$/;

const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '').replace(/\s+/g, ' ').trim();
const namesOf = (title: string) => {
  const t = fold(title);
  const k = t.lastIndexOf(', ');
  return k < 0 ? [t] : [t, t.slice(k + 2)];
};

export function nearPull(km: number): number {
  return km > 0 ? NEAR_PULL * Math.min(1, Math.log10(1 + km) / Math.log10(1 + FAR_KM)) : 0;
}

export function nudgeNearYou<T extends Ranked>(text: string, list: T[], nearestFirst: boolean, here: LngLat | null): T[] {
  if (nearestFirst || !here || list.length < 2) return list;
  const typed = fold(text);
  const kmOf = (r: T) => (r.lngLat && Number.isFinite(r.lngLat[0]) && Number.isFinite(r.lngLat[1]) ? distKm(here, r.lngLat) : NaN);
  const nearestNamed = Math.min(...list.filter((r) => !!typed && namesOf(r.title || '').includes(typed)).map(kmOf).filter((d) => !Number.isNaN(d)));
  return list
    .map((r, i) => {
      const d = kmOf(r);
      const exact = !!typed && fold(r.title || '') === typed && !(d > SAME_NAME_KM && nearestNamed < d / 10);
      return { r, i, s: i + (exact || Number.isNaN(d) ? 0 : nearPull(d)) };
    })
    .sort((a, b) => a.s - b.s || a.i - b.i)
    .map((x) => x.r);
}

export function onceEach<T extends { name: string; detail?: string }>(places: T[]): T[] {
  const seen = new Set<string>();
  return places.filter((p) => {
    if (!SETTLEMENT.test((p.detail || '').split(' · ')[0])) return true;
    const k = p.name.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '') + '|' + p.detail;
    return !seen.has(k) && !!seen.add(k);
  });
}
