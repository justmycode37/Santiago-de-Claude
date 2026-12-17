// Search category chips, text-to-category matching, and ranked nearby category loading.
import { map } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { hideToast, showToast } from '../toast.ts';
import { KIND, inputs, list, type SearchIcon, type SearchResult } from './search.ts';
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
  key: string;
  label: string;
  icon: SearchIcon;
  query?: string;
  enter?: () => void;
  subtitle?: string;
  words?: string[];
  newcomer?: boolean;
}

const CORE_CATEGORIES: SearchCategory[] = [
  { key: 'offices', label: 'Town halls & migration', icon: KIND.building!, newcomer: true, query: 'immigration office' },
  { key: 'restaurants', label: 'Restaurants', icon: KIND.food!, query: 'restaurant' },
  { key: 'cafes', label: 'Cafés', icon: KIND.cafe!, query: 'cafe' },
  { key: 'supermarkets', label: 'Supermarkets', icon: KIND.shop!, query: 'supermarket' },
  { key: 'hotels', label: 'Hotels', icon: KIND.bed!, query: 'hotel' },
  { key: 'bars', label: 'Bars', icon: KIND.bar!, query: 'bar' },
  { key: 'bakeries', label: 'Bakeries', icon: KIND.cafe!, query: 'bakery' },
  { key: 'pharmacies', label: 'Pharmacies', icon: KIND.health!, query: 'pharmacy' },
  { key: 'museums', label: 'Museums', icon: KIND.building!, query: 'museum' },
  { key: 'parks', label: 'Parks', icon: KIND.nature!, query: 'park' },
  { key: 'atms', label: 'Cash machines', icon: KIND.money!, query: 'atm' },
  { key: 'gyms', label: 'Gyms', icon: KIND.sport!, query: 'gym' },
];

const BOARD_ICON: SearchIcon = { color: 'var(--navy)', svg: '<rect x="3.5" y="5" width="17" height="12" rx="2"/><path d="M7 9h4M7 13h7M15 9h2M9 21h6M12 17v4"/>' };
const allCategories = (): SearchCategory[] => [...SLOTS.list('search.categories'), ...CORE_CATEGORIES];
const categoryByKey = (k: string) => CORE_CATEGORIES.find((c) => c.key === k)!;

function categoriesForYou(): SearchCategory[] {
  const h = swissParts(nowMs()).hour;
  const order = h >= 5 && h < 10 ? ['cafes', 'bakeries', 'supermarkets', 'restaurants', 'pharmacies', 'parks', 'hotels', 'museums']
    : h >= 10 && h < 15 ? ['restaurants', 'cafes', 'supermarkets', 'museums', 'parks', 'pharmacies', 'hotels', 'bars']
    : h >= 15 && h < 21 ? ['restaurants', 'supermarkets', 'bars', 'cafes', 'hotels', 'pharmacies', 'gyms', 'museums']
    : ['bars', 'restaurants', 'hotels', 'atms', 'pharmacies', 'supermarkets', 'cafes', 'parks'];
  const newcomer = SETTINGS.prefs().newcomer ? allCategories().filter((c) => c.newcomer) : [];
  const addons = SLOTS.list('search.categories').filter((c) => !c.newcomer);
  return [...newcomer, ...addons, ...order.map(categoryByKey)];
}

export function categoryForText(text: string): SearchCategory | null {
  const q = fold(text).replace(NEAR_PHRASE, '').trim();
  if (q.length < 3) return null;
  for (const c of allCategories()) {
    if (fold(c.label) === q || (c.words || []).some((w) => fold(w) === q || (q.length >= 5 && fold(w).startsWith(q)))) return c;
  }
  const label = PlaceSearch ? PlaceSearch.matchCategory(text) : null;
  if (!label) return null;
  const ours = CORE_CATEGORIES.find((c) => c.query && PlaceSearch.matchCategory(c.query) === label);
  return ours || { key: 'q:' + fold(label), label, icon: KIND.other, query: text.replace(NEAR_PHRASE, '').trim() || text };
}

export function categoryFromHistory(key: string, label: string, query?: string): SearchCategory | null {
  const ours = allCategories().find((c) => c.key === key);
  if (ours) return ours;
  if (!query) return null;
  return categoryForText(query) || { key, label, icon: KIND.other, query };
}

function makeIcon(tag: 'span' | 'div', cls: string, ic: SearchIcon) {
  const el = mk(tag, cls);
  el.style.background = ic.color;
  if (ic.fg) el.style.color = ic.fg;
  el.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${ic.svg}</svg>`;
  return el;
}

function makeChip(ic: SearchIcon, label: string, run: () => void) {
  const b = mk('button', 'cat-chip');
  b.type = 'button';
  b.append(makeIcon('span', 'cat-icon', ic), label);
  onTap(b, run);
  return b;
}

export function renderCategories() {
  const all = categoriesForYou();
  const groups: [string, SearchCategory[]][] = [
    ['New to Switzerland', all.filter((c) => c.newcomer)],
    ['Nearby', all.filter((c) => !c.newcomer)],
  ];
  const depChip = () => makeChip(BOARD_ICON, 'Departures', () => {
    closeSearch();
    const at = userLngLat || (map.getCenter().toArray() as [number, number]);
    void openNearestBoard(at).then((found) => {
      if (!found) showToast(userLngLat ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.');
    });
  });
  for (const [title, cats] of groups) {
    if (!cats.length) continue;
    const li = mk('li', 'cats');
    const row = mk('div', 'cats-row');
    row.append(...(title === 'Nearby' ? [depChip()] : []), ...cats.map((c) => makeChip(c.icon, c.label, () => enterCategory(c))));
    li.append(mk('div', 'cats-title', title), row);
    list.appendChild(li);
  }
  list.classList.add('open');
  list.scrollTop = 0;
}

export function categoryRow(c: SearchCategory) {
  const li = mk('li', 'cat-row');
  li.setAttribute('role', 'option');
  const text = mk('div', 'text');
  const t = mk('div', 'title');
  t.append(mk('span', null, c.label));
  const s = mk('div', 'subtitle');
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
  searchState.category = c;
  searchState.results = [];
  searchState.partial = false;
  searchState.last = null;
  searchState.reqId++;
  setField('to', c.label);
  closeSearch();
  if (c.enter) {
    categoryLayer.open();
    c.enter();
    return;
  }
  void loadCategory(c, false);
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

const placeScore = (p: { score?: number }, km: number, inView: boolean) => (p.score || 0) - km * 0.6 - (inView ? 0 : 3);

export async function loadCategory(c: SearchCategory, areaOnly: boolean) {
  const id = ++categoryReq;
  const view = map.getBounds();
  const bbox: PlaceBbox | undefined = areaOnly ? [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()] : undefined;
  const finding = showToast(`Finding the best ${c.label.toLowerCase()} here…`, 8000);
  const placesReq = loadPlaces(bbox);
  const [online, mod] = await Promise.all([searchPlacesOnline(c.query!, bbox).catch(() => null), loadPlaceSheet()]);
  if (!online?.results.length) await placesReq;
  if (id !== categoryReq || searchState.category !== c) { hideToast(finding); return; }
  if (!mod) return;
  const from = searchOrigin();
  const found = nearestPool(online ? online.results : [], from, 30);
  const rank = (): SearchResult[] => {
    const ranked = found.map((p) => {
      const km = distKm(from, p.lngLat);
      const result: SearchResult = {
        title: p.title, subtitle: p.subtitle, kind: p.kind, origin: 'place', lngLat: p.lngLat, distance: p.distance, source: p.source,
        id: p.id, category: cuisineOr(p.category), address: p.address, openNow: p.openNow, openText: p.openText,
        photo: p.photo || undefined,
        info: { ...p.info, openingHours: p.hours || undefined, website: p.website || undefined, phone: p.phone || undefined },
      };
      return {
        result,
        score: placeScore(p, km, view.contains(p.lngLat))
          + (c.key === 'offices' && /migra|einwohner|integration|population/i.test(p.title) ? 4 : 0),
      };
    });
    if (!ranked.length) for (const r of searchPlaces(c.query!, true).kinds) ranked.push({ result: r, score: -distKm(from, r.lngLat) });
    return ranked.sort((a, b) => b.score - a.score).slice(0, 15).map((x) => x.result);
  };
  let places = rank();
  hideToast(finding);
  if (!places.length) {
    showToast(!online && navigator.onLine === false
      ? 'No connection. Places load once you’re online.'
      : !online ? 'Places could not be loaded right now.'
      : `No ${c.label.toLowerCase()} found here.`);
    return;
  }
  const shown = mod.showResults({ title: c.label, text: c.query!, field: c.label, places, openNow: !!online?.openNow }, !areaOnly);
  if (!PlaceSearch.wantsDetails(found)) return;
  await PlaceSearch.enrich(found).catch(() => found);
  if (id !== categoryReq || searchState.category !== c) return;
  places = rank();
  mod.updateResults(shown, places);
}
