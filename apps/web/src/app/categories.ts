import { map } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { hideToast, showToast } from '../toast.ts';
import { KIND, inputs, list, type SearchIcon, type SearchKind, type SearchResult } from './search.ts';
import { flow, intent, response } from '../search-intent.ts';
import { rulesNow } from '../rules.ts';
import { searchOrigin, searchPlaces, searchPlacesOnline } from './search-places.ts';
import { loadPlaces } from './map-places.ts';
import { areaChip, clearPlacePins, loadPlaceSheet, onTap } from './search-pins.ts';
import { closeSearch, setField } from './trip-ends.ts';
import { endJourney } from './routing.ts';
import { rememberCategory } from './search-history-ui.ts';
import { journey, popup, searchState } from './state.ts';
import type { PlaceBbox } from '../places.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS } from '../extensions/slots.ts';
import { LAYERS } from '../layers.ts';
import { openNearestBoard } from './platforms.ts';
import { hereLately, onceHere } from './location.ts';
import { mk } from '../dom.ts';
import { nowMs } from '../now.ts';
import { swissParts } from '../swiss-time.ts';
import { TRIP } from '../shell/trip-seam.ts';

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
const CORE_CATEGORIES: SearchCategory[] = (
  [
    ['offices', 'Town halls & migration', 'building', 'immigration office', true],
    ['restaurants', 'Restaurants', 'food', 'restaurant'],
    ['cafes', 'Cafés', 'cafe', 'cafe'],
    ['supermarkets', 'Supermarkets', 'shop', 'supermarket'],
    ['hotels', 'Hotels', 'bed', 'hotel'],
    ['bars', 'Bars', 'bar', 'bar'],
    ['bakeries', 'Bakeries', 'cafe', 'bakery'],
    ['pharmacies', 'Pharmacies', 'health', 'pharmacy'],
    ['museums', 'Museums', 'building', 'museum'],
    ['parks', 'Parks', 'nature', 'park'],
    ['atms', 'Cash machines', 'money', 'atm'],
    ['gyms', 'Gyms', 'sport', 'gym'],
  ] as [string, string, SearchKind, string, boolean?][]
).map(([key, label, k, query, newcomer]) => ({ key, label, icon: KIND[k]!, query, ...(newcomer ? { newcomer } : {}) }));
const BOARD_ICON: SearchIcon = {
  color: 'var(--navy)',
  svg: '<rect x="3.5" y="5" width="17" height="12" rx="2"/><path d="M7 9h4M7 13h7M15 9h2M9 21h6M12 17v4"/>',
};
const allCategories = (): SearchCategory[] => [...SLOTS.list('search.categories'), ...CORE_CATEGORIES];
function categoriesForYou(): SearchCategory[] {
  const h = swissParts(nowMs()).hour,
    slot = SLOTS.list('search.categories');
  const order = intent<string[]>({ hours: h }) ?? CORE_CATEGORIES.filter((c) => !c.newcomer).map((c) => c.key);
  return [
    ...(SETTINGS.prefs().newcomer ? allCategories().filter((c) => c.newcomer) : []),
    ...slot.filter((c) => !c.newcomer),
    ...order.map((k) => CORE_CATEGORIES.find((c) => c.key === k)!),
  ];
}
export function categoryForText(text: string): SearchCategory | null {
  const offered = allCategories();
  const rows = offered.map(({ key, label, words, query }) => ({ key, label, words, query }));
  type Match = { index: number } | { label: string; key: string; query: string };
  const match = flow<Match | null>({ shortcut: { text, rows } });
  if (!match) return null;
  return 'index' in match ? offered[match.index] : { ...match, icon: KIND.other };
}
export const categoryFromHistory = (key: string, label: string, query?: string): SearchCategory | null =>
  allCategories().find((c) => c.key === key) ||
  (query ? categoryForText(query) || { key, label, icon: KIND.other, query } : null);
function appendEl<K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, ...kids: (Node | string)[]) {
  const el = mk(tag, cls);
  el.append(...kids);
  return el;
}
function makeIcon(tag: 'span' | 'div', cls: string, ic: SearchIcon) {
  const el = Object.assign(mk(tag, cls), { innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true">${ic.svg}</svg>` });
  Object.assign(el.style, { background: ic.color, ...(ic.fg ? { color: ic.fg } : {}) });
  return el;
}
function makeChip(ic: SearchIcon, label: string, run: () => void) {
  const b = Object.assign(appendEl('button', 'cat-chip', makeIcon('span', 'cat-icon', ic), label), { type: 'button' });
  onTap(b, run);
  return b;
}
let boardAsk = 0;
const openBoardHere = () =>
  void ((here) =>
    openNearestBoard(here || (map.getCenter().toArray() as [number, number])).then(
      (found) => !found && showToast(here ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.'),
    ))(hereLately());
export function renderCategories() {
  const all = categoriesForYou(),
    dep = () =>
      makeChip(BOARD_ICON, 'Departures', () => {
        closeSearch();
        const ask = ++boardAsk,
          top = LAYERS.top(),
          { req } = popup,
          plan = journey.req;
        onceHere(() => {
          if (
            ask === boardAsk &&
            (top === 'search' || LAYERS.top() === top) &&
            popup.req === req &&
            journey.req === plan
          )
            openBoardHere();
        });
      });
  for (const [title, cats] of [
    ['New to Switzerland', all.filter((c) => c.newcomer)],
    ['Nearby', all.filter((c) => !c.newcomer)],
  ] as const)
    if (cats.length)
      list.appendChild(
        appendEl(
          'li',
          'cats',
          mk('div', 'cats-title', title),
          appendEl(
            'div',
            'cats-row',
            ...(title === 'Nearby' ? [dep()] : []),
            ...cats.map((c) => makeChip(c.icon, c.label, () => enterCategory(c))),
          ),
        ),
      );
  list.classList.add('open');
  list.scrollTop = 0;
}
export function categoryRow(c: SearchCategory) {
  const li = appendEl(
    'li',
    'cat-row',
    makeIcon('div', 'icon', c.icon),
    appendEl(
      'div',
      'text',
      appendEl('div', 'title', mk('span', null, c.label)),
      appendEl('div', 'subtitle', mk('span', null, c.subtitle || 'The best ones in this area')),
    ),
  );
  li.setAttribute('role', 'option');
  onTap(li, () => enterCategory(c));
  return li;
}
const cuisineOr = (cat: string) => (([k, e]) => (e ? e[0].toUpperCase() + e.slice(1) : k))(cat.split(', '));
let categoryReq = 0,
  findingToast: ReturnType<typeof showToast> | undefined;
const categoryLayer = LAYERS.kind('category', { close: () => clearPlacePins() });
export function enterCategory(c: SearchCategory) {
  rememberCategory(c);
  clearTimeout(searchState.debounce);
  if (!c.enter && journey.dest && !TRIP.look?.goesOn()) endJourney(true);
  clearPlacePins();
  Object.assign(searchState, { category: c, results: [], partial: false, last: null, reqId: searchState.reqId + 1 });
  setField('to', c.label);
  closeSearch();
  categoryLayer.open();
  c.enter ? c.enter() : void loadCategory(c, false);
}
export function exitCategory() {
  categoryLayer.closed();
  if (!searchState.category) return;
  const { label } = searchState.category;
  [searchState.category, categoryReq, areaChip.hidden] = [null, categoryReq + 1, true];
  if (findingToast !== undefined) hideToast(findingToast);
  findingToast = undefined;
  if (inputs.to.value === label) setField('to', '');
  refreshOverlays();
}
export async function loadCategory(c: SearchCategory, areaOnly: boolean) {
  const id = ++categoryReq,
    view = map.getBounds(),
    bbox: PlaceBbox | undefined = areaOnly
      ? [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()]
      : undefined;
  const finding = (findingToast = showToast(`Finding the best ${c.label.toLowerCase()} here…`, 8000)),
    placesReq = loadPlaces(bbox);
  const [online, mod] = await Promise.all([searchPlacesOnline(c.query!, bbox).catch(() => null), loadPlaceSheet()]);
  if (!online?.results.length) await placesReq;
  hideToast(finding);
  const stale = () => !response(id, categoryReq, c.key, searchState.category?.key ?? null)?.accept;
  if (stale() || !mod) return void (!stale() && !areaOnly && clearPlacePins());
  const from = searchOrigin(),
    found = online?.results ?? [];
  const rank = (): SearchResult[] => {
    if (!found.length) return searchPlaces(c.query!, true).kinds.slice(0, 15);
    const hits = found.map((p) => ({
      title: p.title,
      score: p.score ?? 0,
      ll: p.lngLat,
      id: p.id,
      unnamed: p.unnamed,
    }));
    const order = rulesNow()!<{ hits: number[] }>('ranking', {
      best: c.key,
      here: from,
      view: [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()],
      hits,
    });
    return order.hits
      .map((i) => found[i])
      .map((p) => ({
        title: p.title,
        subtitle: p.subtitle,
        kind: p.kind,
        origin: 'place' as const,
        lngLat: p.lngLat,
        distance: p.distance,
        source: p.source,
        id: p.id,
        category: cuisineOr(p.category),
        address: p.address,
        openNow: p.openNow,
        openText: p.openText,
        photo: p.photo || undefined,
        info: {
          ...p.info,
          openingHours: p.hours || undefined,
          website: p.website || undefined,
          phone: p.phone || undefined,
        },
      }));
  };
  const places = rank();
  if (!places.length) {
    if (!areaOnly) clearPlacePins();
    return void showToast(
      !online && navigator.onLine === false
        ? 'No connection. Places load once you’re online.'
        : !online
          ? 'Places could not be loaded right now.'
          : `No ${c.label.toLowerCase()} found here.`,
    );
  }
  categoryLayer.out();
  mod.showResults({ title: c.label, text: c.query!, field: c.label, places, openNow: !!online?.openNow }, !areaOnly);
}
