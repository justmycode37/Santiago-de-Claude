// ---- A small pull towards what is near you, on top of the search's own order (search-places.ts combineResults()).
//      Each result keeps its place, plus up to NEAR_PULL places for how far it is from where you are (log scale, from
//      0 here to the full pull at FAR_KM and beyond); the list is then sorted by that, stably. The pull is between one
//      and two places, so a result passes the one just before it only when that one is far (over about 30 km) and it is
//      much nearer, and nothing moves more than one place: the sources' own ranking (the
//      engine's, which already prefers nearer stops among equals; places before addresses; …) stays what decides.
//      Only from your real position (GPS), never the middle of the map; a result named exactly what was typed keeps its
//      place (unless another of that name is much nearer: SAME_NAME_KM); and a list of a kind of place ("pharmacy") is
//      nearest first already, so it is left as it is.
//      No imports: the caller gives where you are (tools/test_search_rank.mts runs it in Node). ----

/** What it needs of a result (search.ts SearchResult). */
import { distKm } from '../geo.ts';
interface Ranked { title: string; lngLat?: LngLat | [number, number] | null }

/** At most this many places down for being far away: over one, so a much nearer neighbour can pass a far result;
 *  under two, so it never passes more than one. */
export const NEAR_PULL = 1.5;
/** From this far on, the whole pull, km. */
const FAR_KM = 200;
const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '').replace(/\s+/g, ' ').trim();
/** A result named exactly what was typed is pulled after all when it is this far (km) and another of that name is
 *  ten times nearer: "Bellevue" typed in Zürich, the village by Geneva (220 km) and the stop "Zürich, Bellevue". "Bern"
 *  typed in Zürich stays Bern: nothing near is named Bern. */
const SAME_NAME_KM = 30;
/** Its name: the title, or a stop's after its place ("Zürich, Bellevue": Bellevue). */
const namesOf = (title: string) => { const t = fold(title), k = t.lastIndexOf(', '); return k < 0 ? [t] : [t, t.slice(k + 2)]; };

/** How far down a result `km` from you is pulled, in places (0 … NEAR_PULL). */
export function nearPull(km: number): number {
  if (!(km > 0)) return 0;
  return NEAR_PULL * Math.min(1, Math.log10(1 + km) / Math.log10(1 + FAR_KM));
}

/** The list with the pull applied. `here`: where you are by GPS (null: as it is); `nearestFirst`: the list is ordered
 *  by distance already (a kind of place), then it is returned as it is. */
export function nudgeNearYou<T extends Ranked>(text: string, list: T[], nearestFirst: boolean, here: LngLat | null): T[] {
  if (nearestFirst || !here || list.length < 2) return list;
  const typed = fold(text);
  const kmOf = (r: T) => { const ll = r.lngLat; return ll && Number.isFinite(ll[0]) && Number.isFinite(ll[1]) ? distKm(here, ll) : NaN; };
  const named = (r: T) => !!typed && namesOf(r.title || '').includes(typed);
  const nearestNamed = Math.min(...list.filter(named).map(kmOf).filter((d) => !Number.isNaN(d)));
  const scored = list.map((r, i) => {
    const d = kmOf(r);
    const exact = !!typed && fold(r.title || '') === typed && !(d > SAME_NAME_KM && nearestNamed < d / 10);
    return { r, i, s: i + (exact || Number.isNaN(d) ? 0 : nearPull(d)) };
  });
  scored.sort((a, b) => a.s - b.s || a.i - b.i);
  return scored.map((x) => x.r);
}

// A town or village OpenStreetMap maps twice (a node and its area, or two nodes: the engine's "Engelberg",
// "Village · 6390" twice, kilometres apart) once: the first, the nearer or better match. Only settlements: two
// shops of one name and street are two shops.
const SETTLEMENT = /^(City|Town|Village|Hamlet|Suburb|Quarter|Neighbourhood|Locality|Isolated dwelling)$/;
export function onceEach<T extends { name: string; detail?: string }>(places: T[]): T[] {
  const seen = new Set<string>();
  return places.filter((p) => {
    if (!SETTLEMENT.test((p.detail || '').split(' · ')[0])) return true;
    const k = p.name.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '') + '|' + p.detail;
    return !seen.has(k) && !!seen.add(k);
  });
}
