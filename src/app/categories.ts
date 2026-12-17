// Search category chips, text-to-category matching, and ranked nearby category loading.
import { map } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { hideToast, showToast } from '../toast.ts';
import { KIND, inputs, list, type SearchIcon, type SearchKind, type SearchResult } from './search.ts';
import { NEAR_PHRASE, fold, searchOrigin, searchPlaces, searchPlacesOnline } from './search-places.ts';
import { areaChip, clearPlacePins, loadPlaceSheet, onTap } from './search-pins.ts';
import { closeSearch, setField } from './trip-ends.ts';
import { loadPlaces } from './map-places.ts';
import { distKm } from '../geo.ts';
import { endJourney } from './routing.ts';
import { rememberCategory } from './search-history-ui.ts';
import { journey, searchState } from './state.ts';
import { PlaceSearch, nearestPool, type PlaceBbox } from '../places.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS } from '../extensions/slots.ts';
import { LAYERS } from '../layers.ts';
import { openNearestBoard } from './platforms.ts';
import { userLngLat } from './location.ts';
import { mk } from '../dom.ts';
import { nowMs } from '../now.ts';
import { swissParts } from '../swiss-time.ts';

export interface SearchCategory {
  key: string; label: string; icon: SearchIcon; query?: string; enter?: () => void; subtitle?: string; words?: string[]; newcomer?: boolean;
}
const CORE_SPEC: [string, string, SearchKind, string, boolean?][] = [
  ['offices', 'Town halls & migration', 'building', 'immigration office', true], ['restaurants', 'Restaurants', 'food', 'restaurant'],
  ['cafes', 'Cafés', 'cafe', 'cafe'], ['supermarkets', 'Supermarkets', 'shop', 'supermarket'], ['hotels', 'Hotels', 'bed', 'hotel'],
  ['bars', 'Bars', 'bar', 'bar'], ['bakeries', 'Bakeries', 'cafe', 'bakery'], ['pharmacies', 'Pharmacies', 'health', 'pharmacy'],
  ['museums', 'Museums', 'building', 'museum'], ['parks', 'Parks', 'nature', 'park'], ['atms', 'Cash machines', 'money', 'atm'], ['gyms', 'Gyms', 'sport', 'gym'],
];
const CORE_CATEGORIES: SearchCategory[] = CORE_SPEC.map(([key, label, k, query, newcomer]) => ({ key, label, icon: KIND[k]!, query, ...(newcomer ? { newcomer } : {}) }));
const BOARD_ICON: SearchIcon = { color: 'var(--navy)', svg: '<rect x="3.5" y="5" width="17" height="12" rx="2"/><path d="M7 9h4M7 13h7M15 9h2M9 21h6M12 17v4"/>' };
const allCategories = (): SearchCategory[] => [...SLOTS.list('search.categories'), ...CORE_CATEGORIES];
const categoryByKey = (k: string) => CORE_CATEGORIES.find((c) => c.key === k)!;

function categoriesForYou(): SearchCategory[] {
  const h = swissParts(nowMs()).hour;
  const order = h >= 5 && h < 10 ? ['cafes', 'bakeries', 'supermarkets', 'restaurants', 'pharmacies', 'parks', 'hotels', 'museums']
    : h >= 10 && h < 15 ? ['restaurants', 'cafes', 'supermarkets', 'museums', 'parks', 'pharmacies', 'hotels', 'bars']
    : h >= 15 && h < 21 ? ['restaurants', 'supermarkets', 'bars', 'cafes', 'hotels', 'pharmacies', 'gyms', 'museums']
    : ['bars', 'restaurants', 'hotels', 'atms', 'pharmacies', 'supermarkets', 'cafes', 'parks'];
  return [
    ...(SETTINGS.prefs().newcomer ? allCategories().filter((c) => c.newcomer) : []),
    ...SLOTS.list('search.categories').filter((c) => !c.newcomer),
    ...order.map(categoryByKey),
  ];
}
export function categoryForText(text: string): SearchCategory | null {
  const q = fold(text).replace(NEAR_PHRASE, '').trim();
  if (q.length < 3) return null;
  const hit = allCategories().find((c) => fold(c.label) === q || (c.words || []).some((w) => fold(w) === q || (q.length >= 5 && fold(w).startsWith(q))));
  if (hit) return hit;
  const label = PlaceSearch ? PlaceSearch.matchCategory(text) : null;
  if (!label) return null;
  return CORE_CATEGORIES.find((c) => c.query && PlaceSearch.matchCategory(c.query) === label)
    || { key: 'q:' + fold(label), label, icon: KIND.other, query: text.replace(NEAR_PHRASE, '').trim() || text };
}
export const categoryFromHistory = (key: string, label: string, query?: string): SearchCategory | null =>
  allCategories().find((c) => c.key === key) || (query ? categoryForText(query) || { key, label, icon: KIND.other, query } : null);

function makeIcon(tag: 'span' | 'div', cls: string, ic: SearchIcon) {
  const el = Object.assign(mk(tag, cls), { innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true">${ic.svg}</svg>` });
  el.style.background = ic.color;
  if (ic.fg) el.style.color = ic.fg;
  return el;
}
function makeChip(ic: SearchIcon, label: string, run: () => void) {
  const b = Object.assign(mk('button', 'cat-chip'), { type: 'button' });
  b.append(makeIcon('span', 'cat-icon', ic), label);
  onTap(b, run);
  return b;
}

export function renderCategories() {
  const all = categoriesForYou();
  const depChip = () => makeChip(BOARD_ICON, 'Departures', () => {
    closeSearch();
    void openNearestBoard(userLngLat || (map.getCenter().toArray() as [number, number])).then((found) => {
      if (!found) showToast(userLngLat ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.');
    });
  });
  for (const [title, cats] of [['New to Switzerland', all.filter((c) => c.newcomer)], ['Nearby', all.filter((c) => !c.newcomer)]] as const) {
    if (!cats.length) continue;
    const li = mk('li', 'cats'), row = mk('div', 'cats-row');
    row.append(...(title === 'Nearby' ? [depChip()] : []), ...cats.map((c) => makeChip(c.icon, c.label, () => enterCategory(c))));
    li.append(mk('div', 'cats-title', title), row);
    list.appendChild(li);
  }
  list.classList.add('open');
  list.scrollTop = 0;
}
export function categoryRow(c: SearchCategory) {
  const li = mk('li', 'cat-row'), text = mk('div', 'text'), t = mk('div', 'title'), s = mk('div', 'subtitle');
  li.setAttribute('role', 'option');
  t.append(mk('span', null, c.label));
  s.append(mk('span', null, c.subtitle || 'The best ones in this area'));
  text.append(t, s);
  li.append(makeIcon('div', 'icon', c.icon), text);
  onTap(li, () => enterCategory(c));
  return li;
}

const cuisineOr = (category: string) => {
  const [kind, extra] = category.split(', ');
  return extra ? extra[0].toUpperCase() + extra.slice(1) : kind;
};
let categoryReq = 0;
const categoryLayer = LAYERS.kind('category', { close: () => clearPlacePins() });

export function enterCategory(c: SearchCategory) {
  rememberCategory(c);
  clearTimeout(searchState.debounce);
  if (!c.enter && journey.dest) endJourney(true);
  clearPlacePins();
  Object.assign(searchState, { category: c, results: [], partial: false, last: null, reqId: searchState.reqId + 1 });
  setField('to', c.label);
  closeSearch();
  if (c.enter) {
    categoryLayer.open();
    c.enter();
  } else void loadCategory(c, false);
}
export function exitCategory() {
  categoryLayer.closed();
  if (!searchState.category) return;
  const label = searchState.category.label;
  searchState.category = null;
  categoryReq++;
  areaChip.hidden = true;
  if (inputs.to.value === label) setField('to', '');
  refreshOverlays();
}

export async function loadCategory(c: SearchCategory, areaOnly: boolean) {
  const id = ++categoryReq, view = map.getBounds();
  const bbox: PlaceBbox | undefined = areaOnly ? [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()] : undefined;
  const finding = showToast(`Finding the best ${c.label.toLowerCase()} here…`, 8000);
  const placesReq = loadPlaces(bbox);
  const [online, mod] = await Promise.all([searchPlacesOnline(c.query!, bbox).catch(() => null), loadPlaceSheet()]);
  if (!online?.results.length) await placesReq;
  if (id !== categoryReq || searchState.category !== c) return hideToast(finding);
  if (!mod) return;
  const from = searchOrigin(), found = nearestPool(online ? online.results : [], from, 30);
  const rank = (): SearchResult[] => {
    const ranked: { result: SearchResult; score: number }[] = found.map((p) => ({
      result: {
        title: p.title, subtitle: p.subtitle, kind: p.kind, origin: 'place', lngLat: p.lngLat, distance: p.distance, source: p.source,
        id: p.id, category: cuisineOr(p.category), address: p.address, openNow: p.openNow, openText: p.openText, photo: p.photo || undefined,
        info: { ...p.info, openingHours: p.hours || undefined, website: p.website || undefined, phone: p.phone || undefined },
      },
      score: (p.score || 0) - distKm(from, p.lngLat) * 0.6 - (view.contains(p.lngLat) ? 0 : 3)
        + (c.key === 'offices' && /migra|einwohner|integration|population/i.test(p.title) ? 4 : 0),
    }));
    if (!ranked.length) for (const r of searchPlaces(c.query!, true).kinds) ranked.push({ result: r, score: -distKm(from, r.lngLat) });
    return ranked.sort((a, b) => b.score - a.score).slice(0, 15).map((x) => x.result);
  };
  let places = rank();
  hideToast(finding);
  if (!places.length) {
    showToast(!online && navigator.onLine === false ? 'No connection. Places load once you’re online.'
      : !online ? 'Places could not be loaded right now.' : `No ${c.label.toLowerCase()} found here.`);
    return;
  }
  const shown = mod.showResults({ title: c.label, text: c.query!, field: c.label, places, openNow: !!online?.openNow }, !areaOnly);
  if (!PlaceSearch.wantsDetails(found)) return;
  await PlaceSearch.enrich(found).catch(() => found);
  if (id !== categoryReq || searchState.category !== c) return;
  places = rank();
  mod.updateResults(shown, places);
}
