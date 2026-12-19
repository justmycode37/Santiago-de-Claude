// ---- Categories: what the empty search bar offers ("Restaurants", "Hotels", "Supermarkets", …) ----
// A tap on one (or typing one and pressing Enter) lists the best places of that kind in the part of the map in view
// (the place sheet: photo, name, open state, distance) with their pins; the one picked is shown as a card.
// "Best": how well known the place is on OpenStreetMap and Wikidata (PlaceSearch.enrich). Being near counts a little.
// With "New to Switzerland" on in Settings, categories for newcomers come first: town halls & migration offices, and
// language courses (the community events) with the events add-on. Add-ons bring categories of their own
// ('search.categories', src/extensions/slots.ts): such a category shows what the add-on has (`enter`), not places.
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
  /** Places: what the place search is asked for (a word PlaceSearch knows as a category). */
  query?: string;
  /** An add-on's category: what picking it does (the events' cards on the map), instead of a list of places. */
  enter?: () => void;
  /** Its line under the name while typing (default: "The best ones in this area"). */
  subtitle?: string;
  /** Typed words that pick it (places also match through PlaceSearch.matchCategory). */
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
// the add-ons' first (a newcomer's language courses before the town halls), then core's
const allCategories = (): SearchCategory[] => [...SLOTS.list('search.categories'), ...CORE_CATEGORIES];
const categoryByKey = (k: string) => CORE_CATEGORIES.find((c) => c.key === k)!;
// For you: newcomer categories when that is switched on, then what people look for at this time of day
function categoriesForYou(): SearchCategory[] {
  const h = swissParts(nowMs()).hour; // the time of day in Switzerland
  const order = h >= 5 && h < 10 ? ['cafes', 'bakeries', 'supermarkets', 'restaurants', 'pharmacies', 'parks', 'hotels', 'museums']
    : h >= 10 && h < 15 ? ['restaurants', 'cafes', 'supermarkets', 'museums', 'parks', 'pharmacies', 'hotels', 'bars']
    : h >= 15 && h < 21 ? ['restaurants', 'supermarkets', 'bars', 'cafes', 'hotels', 'pharmacies', 'gyms', 'museums']
    : ['bars', 'restaurants', 'hotels', 'atms', 'pharmacies', 'supermarkets', 'cafes', 'parks'];
  const newcomer = SETTINGS.prefs().newcomer ? allCategories().filter((c) => c.newcomer) : [];
  // an add-on's own category for everyone (Hikes) comes first of the rest: nothing else shows it
  const addons = SLOTS.list('search.categories').filter((c) => !c.newcomer);
  return [...newcomer, ...addons, ...order.map(categoryByKey)];
}
// What was typed, as a category: ours by name or word, else any kind of place the place search knows ("dentist")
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
// A category from the search history (search-history.ts): ours by key, else what its words name now, else as it was
export function categoryFromHistory(key: string, label: string, query?: string): SearchCategory | null {
  const ours = allCategories().find((c) => c.key === key);
  if (ours) return ours;
  if (!query) return null;
  return categoryForText(query) || { key, label, icon: KIND.other, query };
}

// ---- The chips in the empty search list ----
function chipFor(c: SearchCategory) {
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'cat-chip';
  const icon = document.createElement('span');
  icon.className = 'cat-icon';
  icon.style.background = c.icon.color;
  if (c.icon.fg) icon.style.color = c.icon.fg;
  icon.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${c.icon.svg}</svg>`;
  b.append(icon, c.label);
  onTap(b, () => enterCategory(c));
  return b;
}
// "Departures": the board of the stop nearest to you (or to the map's centre), first among the chips (platforms.ts)
const BOARD_ICON = '<rect x="3.5" y="5" width="17" height="12" rx="2"/><path d="M7 9h4M7 13h7M15 9h2M9 21h6M12 17v4"/>';
function departuresChip() {
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'cat-chip';
  const icon = document.createElement('span');
  icon.className = 'cat-icon';
  icon.style.background = 'var(--navy)';
  icon.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${BOARD_ICON}</svg>`;
  b.append(icon, 'Departures');
  onTap(b, () => {
    closeSearch();
    const at = userLngLat || (map.getCenter().toArray() as [number, number]);
    void openNearestBoard(at).then((found) => { if (!found) showToast(userLngLat ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.'); });
  });
  return b;
}
export function renderCategories() {
  const all = categoriesForYou();
  const groups: [string, SearchCategory[]][] = [
    ['New to Switzerland', all.filter((c) => c.newcomer)],
    ['Nearby', all.filter((c) => !c.newcomer)],
  ];
  for (const [title, cats] of groups) {
    if (!cats.length) continue;
    const li = document.createElement('li');
    li.className = 'cats';
    const h = document.createElement('div');
    h.className = 'cats-title';
    h.textContent = title;
    const row = document.createElement('div');
    row.className = 'cats-row';
    row.append(...(title === 'Nearby' ? [departuresChip()] : []), ...cats.map(chipFor));
    li.append(h, row);
    list.appendChild(li);
  }
  list.classList.add('open');
  list.scrollTop = 0;
}
// While typing: the category the text names, as the first row ("Restaurants · the best nearby")
export function categoryRow(c: SearchCategory) {
  const li = document.createElement('li');
  li.setAttribute('role', 'option');
  li.className = 'cat-row';
  const icon = document.createElement('div');
  icon.className = 'icon';
  icon.style.background = c.icon.color;
  if (c.icon.fg) icon.style.color = c.icon.fg;
  icon.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${c.icon.svg}</svg>`;
  const text = document.createElement('div');
  text.className = 'text';
  const t = document.createElement('div');
  t.className = 'title';
  // (a kind of place, not a name: in spans, which App language translates; see subtitleNodes)
  t.append(mk('span', null, c.label));
  const s = document.createElement('div');
  s.className = 'subtitle';
  s.append(mk('span', null, c.subtitle || 'The best ones in this area'));
  text.append(t, s);
  li.append(icon, text);
  onTap(li, () => enterCategory(c));
  return li;
}

// ---- A category: its places as a list (the place sheet) with their pins; an add-on's shows what the add-on has ----
// 'Restaurant, italian' → 'Italian': the kind of food says more than the kind of place
const cuisineOr = (category: string) => { const [kind, extra] = category.split(', '); return extra ? extra[0].toUpperCase() + extra.slice(1) : kind; };
let categoryReq = 0;
let findingToast: ReturnType<typeof showToast> | undefined;

export function enterCategory(c: SearchCategory) {
  rememberCategory(c);
  clearTimeout(searchState.debounce);
  if (!c.enter && journey.dest) endJourney(true); // its places' list takes the trip's place (the sheet)
  clearPlacePins(); // also leaves the category before (exitCategory)
  searchState.category = c;
  searchState.results = [];
  searchState.partial = false;
  searchState.last = null;
  searchState.reqId++;
  setField('to', c.label);
  closeSearch();
  categoryLayer.open(); // Back can cancel the request before any results arrive.
  if (c.enter) {
    c.enter();
    return;
  }
  loadCategory(c, false);
}
const categoryLayer = LAYERS.kind('category', { close: () => clearPlacePins() });
export function exitCategory() {
  categoryLayer.closed();
  if (!searchState.category) return;
  const label = searchState.category.label;
  searchState.category = null;
  categoryReq++;
  if (findingToast !== undefined) hideToast(findingToast);
  findingToast = undefined;
  areaChip.hidden = true;
  if (inputs.to.value === label) setField('to', '');
  refreshOverlays();
}
/** How good a place is, for ranking a category: how well known it is on OpenStreetMap; being near counts a little. */
function placeScore(p: { score?: number }, km: number, inView: boolean) {
  return (p.score || 0) - km * 0.6 - (inView ? 0 : 3);
}

export async function loadCategory(c: SearchCategory, areaOnly: boolean) {
  const id = ++categoryReq;
  const view = map.getBounds();
  const bbox: PlaceBbox | undefined = areaOnly ? [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()] : undefined;
  // our "Finding…" goes when done, never a newer load's or a message shown since
  const finding = findingToast = showToast(`Finding the best ${c.label.toLowerCase()} here…`, 8000);
  const hideFinding = () => hideToast(finding);
  const placesReq = loadPlaces(bbox); // our own places: needed only when nothing is found online
  const [online, mod] = await Promise.all([searchPlacesOnline(c.query!, bbox).catch(() => null), loadPlaceSheet()]);
  if (!online || !online.results.length) await placesReq;
  if (id !== categoryReq || searchState.category !== c) { hideFinding(); return; }
  if (!mod) { hideFinding(); if (!areaOnly) clearPlacePins(); return; }
  const from = searchOrigin();
  // the 30 nearest: their details come in one request, so the best of them can be told apart (nearest first; a place
  // without a name, which only the engine lists, a little farther; and the 30 nearest with a name wherever they are
  // among those without: places.ts nearestPool())
  const found = nearestPool(online ? online.results : [], from, 30);
  const rank = (): SearchResult[] => {
    const ranked = found.map((p) => {
      const km = distKm(from, p.lngLat);
      const result: SearchResult = { title: p.title, subtitle: p.subtitle, kind: p.kind, origin: 'place', lngLat: p.lngLat, distance: p.distance, source: p.source,
        id: p.id, category: cuisineOr(p.category), address: p.address,
        openNow: p.openNow, openText: p.openText, photo: p.photo || undefined,
        info: { ...p.info, openingHours: p.hours || undefined, website: p.website || undefined, phone: p.phone || undefined } };
      return { result, score: placeScore(p, km, view.contains(p.lngLat))
        + (c.key === 'offices' && /migra|einwohner|integration|population/i.test(p.title) ? 4 : 0) }; // the office newcomers go to first
    });
    // our own places (map-places/) when nothing was found online
    if (!ranked.length) for (const r of searchPlaces(c.query!, true).kinds) ranked.push({ result: r, score: -distKm(from, r.lngLat) });
    return ranked.sort((a, b) => b.score - a.score).slice(0, 15).map((x) => x.result);
  };
  // First the places as found, then again once OpenStreetMap's details (photos, hours, how well known) are in
  let places = rank();
  hideFinding();
  if (!places.length) {
    if (!areaOnly) clearPlacePins();
    showToast(!online && navigator.onLine === false
      ? 'No connection. Places load once you’re online.'
      : !online ? 'Places could not be loaded right now.'
      : `No ${c.label.toLowerCase()} found here.`);
    return;
  }
  categoryLayer.out(); // the results take over this history entry
  const shown = mod.showResults({ title: c.label, text: c.query!, field: c.label, places, openNow: !!(online && online.openNow) }, !areaOnly);
  if (!PlaceSearch.wantsDetails(found)) return; // (the engine's places come with theirs, their photos too with "search-pictures")
  await PlaceSearch.enrich(found).catch(() => found);
  if (id !== categoryReq || searchState.category !== c) return;
  places = rank();
  mod.updateResults(shown, places); // the card opened meanwhile stays open
}
