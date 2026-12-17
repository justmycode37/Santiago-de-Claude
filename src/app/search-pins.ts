import * as maplibregl from 'maplibre-gl';
import { COLLAPSED_COUNT, KIND, form, inputs, isPlaceResult, list, type FieldSearch, type SearchResult, type TripField } from './search.ts';
import { blurSearch, choose, closeSearch } from './trip-ends.ts';
import { gpsOn, userLngLat } from './location.ts';
import { map } from './map.ts';
import { MODE_NAME, h, kBadge } from './sheet.ts';
import { fmtDist } from '../util.ts';
import { lineLabel, modeOf } from './journey-steps.ts';
import { showLine } from './vehicle-follow.ts';
import { journey, placeView, searchState } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import type { Line, VehiclesResponse } from '../kante-api.ts';
import { groupLines, lineQuery, type LineGroup } from '../vehicle-pick.ts';
import { showToast } from '../toast.ts';
import { combineResults, searchKante, searchPlaces, searchPlacesOnline, typeAheadOff } from './search-places.ts';
import { categoryForText, categoryRow, exitCategory, loadCategory, renderCategories } from './categories.ts';
import { loadPlaces } from './map-places.ts';
import { renderHistory, renderTypedHistory } from './search-history-ui.ts';
import { renderShortcuts, settingRole, starButton } from './saved-places-ui.ts';
import { renderSavedJourneys } from './saved-journeys-ui.ts';
import { PlaceSearch, splitOpenNow, type PlaceBbox } from '../places.ts';
import { load, reloadNote } from '../lazy.ts';
import { LAYERS } from '../layers.ts';
import { fillText, placeOf } from './search-fill.ts';
import { announce } from '../announce.ts';
import { openBoardById, openNearestBoard } from './platforms.ts';

// ---- Live line search in destination field ----
const BOXES: [number, number][] = [[0.06, 0.04], [0.3, 0.2]];
const MAX_ROWS = 4;
let found: { text: string; groups: LineGroup[]; box: KanteBbox | null; busy: boolean; at: number } | null = null;
let req = 0, timer: ReturnType<typeof setTimeout> | undefined;
const cache = new Map<string, { at: number; data: VehiclesResponse }>();
const asked = () => searchState.field === 'to' && !journey.dest;
const origin = (): LngLat => (gpsOn() && userLngLat && map.getBounds().contains(userLngLat) ? userLngLat : map.getCenter().toArray());

function onInput() {
  const text = inputs.to.value.trim(), q = asked() ? lineQuery(text) : null;
  clearTimeout(timer);
  if (!q || !KANTE.available()) {
    found = null;
    req++;
    return;
  }
  if (found?.text === text && Date.now() - found.at < 60000) return;
  found = { text, groups: [], box: null, busy: true, at: Date.now() };
  const id = ++req;
  timer = setTimeout(() => { void look(text, q, id); }, 200);
}
async function look(text: string, q: NonNullable<ReturnType<typeof lineQuery>>, id: number) {
  const from = origin();
  let groups: LineGroup[] = [], foundBox: KanteBbox | null = null;
  for (const [dx, dy] of BOXES) {
    const box: KanteBbox = [from[0] - dx, from[1] - dy, from[0] + dx, from[1] + dy];
    const round = box.map((x) => Math.round(x * 100) / 100) as KanteBbox, key = round.join(',');
    let hit = cache.get(key);
    if (!hit || Date.now() - hit.at > 20000) {
      const data = await KANTE.vehicles(KANTE_LIVE.bboxOf(round)).catch(() => null);
      if (id !== req) return;
      if (!data) break;
      if (cache.size > 8) cache.clear();
      cache.set(key, hit = { at: Date.now(), data });
    }
    const foundGroups = groupLines(q, hit.data.vehicles || [], from);
    if (foundGroups.length) {
      groups = foundGroups.slice(0, MAX_ROWS);
      foundBox = box;
      break;
    }
  }
  if (id !== req) return;
  found = { text, groups, box: foundBox, busy: false, at: Date.now() };
  if (inputs.to.value.trim() === text && asked() && document.activeElement === inputs.to) render();
}
const lineName = (line: Line | undefined) => {
  const j = KANTE_LIVE.journeyLike(line), mode = modeOf(j.category), label = lineLabel(j);
  return mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`;
};
function chooseLine(g: LineGroup) {
  if (!found?.box) return;
  const box = found.box;
  closeSearch();
  showLine(g, box);
}
function optLi(cls: string | null, onClick: () => void, ...kids: (Node | string)[]) {
  const li = h('li', cls, ...kids);
  li.setAttribute('role', 'option');
  onTap(li, onClick);
  return li;
}
export function lineRows(): HTMLElement[] {
  if (!found || found.busy || found.text !== inputs.to.value.trim() || !asked()) return [];
  return found.groups.map((g) => {
    const n = g.vehicles.length, where = g.headsigns.map((x) => `to ${x}`).join(' · ');
    const many = n === 1 ? `1 on the way, ${fmtDist(g.nearestKm * 1000)} away` : `${n} on the way nearby`;
    return optLi('line-row', () => chooseLine(g),
      h('span', 'icon line-icon kj', kBadge(KANTE_LIVE.journeyLike(g.line, g.headsigns[0]), 'lg')),
      h('div', 'text', h('div', 'title', lineName(g.line)), h('div', 'subtitle', [where, many].filter(Boolean).join(' · '))));
  });
}
export function startLineSearch() {
  inputs.to.addEventListener('input', onInput);
  inputs.to.addEventListener('focus', () => {
    const text = inputs.to.value.trim();
    if (found?.text === text && !found.busy && Date.now() - found.at < 60000) {
      if (found.groups.length) render();
    } else onInput();
  });
  form.addEventListener('submit', (e) => {
    if (!lineRows().length || !found) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    chooseLine(found.groups[0]);
  }, true);
}

// ---- Map pins & place sheet ----
const placeMarkers: maplibregl.Marker[] = [];
export const areaChip = document.getElementById('areaChip')!;
export let pins: FieldSearch | null = null;
const pinsLayer = LAYERS.kind('pins', { close: () => clearPlacePins() });
let clearing = false;

export async function loadPlaceSheet() {
  try { return await load(import.meta.url, () => import('./place-sheet.ts')); }
  catch (e) {
    showToast(reloadNote(e, 'to see these places') || 'The places could not be shown. Check the connection and try again.');
    return null;
  }
}
function removePins() {
  for (const m of placeMarkers) m.remove();
  placeMarkers.length = 0;
}
export function clearPlacePins() {
  if (clearing) return;
  clearing = true;
  pinsLayer.closed();
  exitCategory();
  removePins();
  pins = null;
  areaChip.hidden = true;
  placeView.close?.();
  clearing = false;
}
function iconBox(k: { color: string; fg?: string; svg: string }) {
  const icon = h('div', 'icon');
  icon.style.background = k.color;
  if (k.fg) icon.style.color = k.fg;
  icon.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${k.svg}</svg>`;
  return icon;
}
export function drawPlacePins(places: SearchResult[], text: string, field: TripField, onPick: (r: SearchResult) => void): HTMLElement[] {
  removePins();
  const els = places.map((r) => {
    const el = Object.assign(h('button', 'place-pin', iconBox(r.icon || KIND[r.kind] || KIND.other), h('span', null, r.title)), { type: 'button' });
    el.setAttribute('aria-label', `${r.title}, ${r.subtitle}`);
    el.addEventListener('click', (e) => { e.stopPropagation(); onPick(r); });
    placeMarkers.push(new maplibregl.Marker({ element: el, anchor: 'top', offset: [0, -14] }).setLngLat(r.lngLat).addTo(map));
    return el;
  });
  pins = { text, field };
  return els;
}
async function enrichList(places: SearchResult[], mod: NonNullable<Awaited<ReturnType<typeof loadPlaceSheet>>>, listObj: object) {
  const osm = places.filter((r) => r.id && /^osm:[NWR]\d+$/.test(r.id));
  const engine = places.filter((r) => r.id?.startsWith('poi:') && !r.photo && r.info?.wikidata);
  if (!osm.length && !engine.length) return;
  const asResult = (r: SearchResult, own: boolean) => ({
    ...r, id: r.id!, category: r.category || '', address: r.address || '', source: 'osm' as const, origin: 'place' as const,
    kind: r.kind === 'place' || r.kind === 'address' || r.kind === 'city' || r.kind === 'postcode' || r.kind === 'water' ? 'other' as const : r.kind,
    distance: r.distance ?? null, ...(own ? { details: true } : {}),
  });
  const asResults = [...osm.map((r) => asResult(r, false)), ...engine.map((r) => asResult(r, true))];
  if (!PlaceSearch.wantsDetails(asResults)) return;
  const done = await PlaceSearch.enrich(asResults).catch(() => null);
  if (!done) return;
  done.slice(0, osm.length).forEach((e, i) => Object.assign(osm[i], {
    photo: osm[i].photo || e.photo || undefined, openNow: e.openNow ?? osm[i].openNow, openText: e.openText || osm[i].openText,
    info: { ...(osm[i].info || {}), openingHours: e.hours || undefined, website: e.website || undefined, phone: e.phone || undefined },
  }));
  done.slice(osm.length).forEach((e, i) => { if (e.photo && !engine[i].photo) engine[i].photo = e.photo; });
  mod.updateResults(listObj, places);
}
async function showPinsOrSheet(places: SearchResult[], text: string, field: TripField, id: number, openNow: boolean, fit: boolean, withField = false) {
  if (field === 'from') {
    if (!places.length) return;
    drawPlacePins(places, text, field, (r) => choose(r, 'from'));
    return pinsLayer.open();
  }
  const mod = await loadPlaceSheet();
  if (!mod || id !== searchState.reqId) return;
  const opts = { title: searchState.placeCategory || `“${text}”`, text, places, openNow, ...(withField ? { field: text } : {}) };
  void enrichList(places, mod, mod.showResults(opts, fit));
}
function dismissSearch(stopAhead = false) {
  clearTimeout(searchState.debounce);
  if (stopAhead) typeAheadOff();
  list.classList.remove('open');
  blurSearch();
}
export async function showPlacesOnMap() {
  const field = searchState.field, text = inputs[field].value.trim(), typed = searchState.results.filter(isPlaceResult);
  const id = ++searchState.reqId;
  dismissSearch();
  await showPinsOrSheet(typed, text, field, id, splitOpenNow(text)[1], true, true);
}
async function searchArea() {
  if (searchState.category && !searchState.category.enter) {
    areaChip.hidden = true;
    return loadCategory(searchState.category, true);
  }
  if (!pins) return;
  const { text, field } = pins, id = ++searchState.reqId, view = map.getBounds();
  areaChip.hidden = true;
  const bbox: PlaceBbox = [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()];
  const [online, , kante] = await Promise.all([
    searchPlacesOnline(text, bbox).catch(() => null),
    loadPlaces(bbox),
    searchKante(text).catch(() => null),
  ]);
  if (id !== searchState.reqId || !pins || pins.text !== text) return;
  const res = combineResults(text, null, online, searchPlaces(text, true), kante).filter((r) => isPlaceResult(r) && view.contains(r.lngLat));
  if (!res.length) return showToast(`Nothing found for “${text}” in this part of the map.`);
  Object.assign(searchState, { results: res, partial: false, last: { field, text } });
  await showPinsOrSheet(res, text, field, id, !!online?.openNow, false);
}

// ---- Tap handling, row fill, board button & rendering ----
export function onTap(el: HTMLElement, fn: () => void) {
  let start: { x: number; y: number } | null = null;
  el.addEventListener('pointerdown', (e) => e.preventDefault());
  el.addEventListener('touchstart', (e) => {
    const t = e.touches[0];
    start = e.touches.length === 1 ? { x: t.clientX, y: t.clientY } : null;
  }, { passive: true });
  el.addEventListener('touchmove', (e) => {
    const t = e.touches[0];
    if (start && Math.hypot(t.clientX - start.x, t.clientY - start.y) > 10) start = null;
  }, { passive: true });
  el.addEventListener('touchcancel', () => { start = null; });
  el.addEventListener('touchend', (e) => {
    if (!start || !e.cancelable) return;
    start = null;
    e.preventDefault();
    fn();
  });
  el.addEventListener('click', fn);
}
function pick(r: SearchResult) {
  if (searchState.field === 'to' && isPlaceResult(r) && !settingRole()) {
    const id = ++searchState.reqId;
    dismissSearch(true);
    void loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
  } else {
    clearTimeout(searchState.debounce);
    typeAheadOff();
    choose(r);
  }
}

const FILL_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M17 17L7.5 7.5M7 15V7h8"/></svg>';
const composed = new WeakMap<HTMLInputElement, string>();
const refill = new WeakMap<HTMLInputElement, { text: string; word: string; until: number }>();
for (const input of Object.values(inputs)) {
  if (!input) continue;
  input.addEventListener('compositionstart', () => composed.set(input, ''));
  input.addEventListener('compositionupdate', (e) => composed.set(input, e.data || ''));
  input.addEventListener('compositionend', (e) => {
    composed.delete(input);
    const r = refill.get(input);
    refill.delete(input);
    if (!r || performance.now() > r.until || (e.data || '').trim() !== r.word.trim()) return;
    setTimeout(() => {
      const added = input.value.startsWith(r.text) ? input.value.slice(r.text.length).trim() : null;
      if (added && added === r.word.trim()) fill(input, r.text);
    });
  });
}
function fill(input: HTMLInputElement, text: string) {
  input.value = text;
  if (document.activeElement !== input) input.focus();
  try { input.setSelectionRange(text.length, text.length); } catch { /* ignore */ }
  input.scrollLeft = input.scrollWidth;
  input.dispatchEvent(new Event('input', { bubbles: true }));
}
const stopTap = (el: HTMLElement) => {
  for (const ev of ['touchstart', 'touchend', 'click']) el.addEventListener(ev, (e) => e.stopPropagation());
};
export const filled: { field: TripField | null; street: string; place: string } = { field: null, street: '', place: '' };
export function fillButton(title: string, kind: string, subtitle?: string): HTMLButtonElement {
  const b = Object.assign(h('button', 'row-fill'), { type: 'button', tabIndex: -1, innerHTML: FILL_SVG });
  b.setAttribute('aria-label', 'Fill in the search box');
  stopTap(b);
  onTap(b, () => {
    const input = inputs[searchState.field], text = fillText(title, kind, input.value), place = placeOf(kind, subtitle);
    Object.assign(filled, place ? { field: searchState.field, street: text, place } : { field: null, street: '', place: '' });
    const word = composed.get(input);
    if (word) refill.set(input, { text, word, until: performance.now() + 600 });
    else refill.delete(input);
    fill(input, text);
    composed.delete(input);
  });
  return b;
}
function withBoard(li: HTMLElement, r: SearchResult) {
  const sub = li.querySelector('.subtitle');
  if (!sub) return;
  const text = sub.textContent || '', m = /^(.*\S) · (\d[\d.,']* k?m)$/.exec(text);
  const dotOf = () => {
    const d = h('span', 'sub-dot', text ? '·' : '');
    d.setAttribute('aria-hidden', 'true');
    return d;
  };
  const b = Object.assign(h('button', 'row-board', 'Departures'), { type: 'button', tabIndex: -1 });
  stopTap(b);
  onTap(b, () => {
    dismissSearch(true);
    const uic = r.kanteId && KANTE ? KANTE.uicOf(r.kanteId) : null;
    void (uic ? openBoardById(uic) : Promise.resolve(false))
      .then((ok) => ok || openNearestBoard(r.lngLat))
      .then((ok) => { if (!ok) showToast('This stop’s departures are not on the map.'); });
  });
  sub.classList.add('has-board');
  sub.replaceChildren(h('span', 'sub-text', m ? m[1] : text), ...(m ? [dotOf(), h('span', 'sub-km', m[2])] : []), dotOf(), b);
}

const GENERIC_SUB = /^(?:\d+(?:[.,']\d+)?\s*k?m|Open\b.*|Closed\b.*|(?:Train|Tram|Bus|Boat|Cable car|Metro|Ferry|Funicular)(?:,\s*(?:Train|Tram|Bus|Boat|Cable car|Metro|Ferry|Funicular))*)$/i;
export function fillSubtitle(el: HTMLElement, r: { subtitle?: string; kind?: string; origin?: string; address?: string }) {
  if (!r.subtitle) return;
  if (r.kind === 'address') return void (el.textContent = r.subtitle);
  if (r.kind === 'station' && r.origin !== 'gazetteer') return el.append(h('span', null, r.subtitle));
  const addrParts = new Set(r.address ? [r.address, r.address.split(',')[0], ...r.address.split(' · ')] : []);
  const onlyFirst = r.origin === 'gg25' || r.origin === 'gazetteer' || r.kind === 'postcode', noAddr = r.address === undefined;
  r.subtitle.split(' · ').forEach((p, idx) => {
    if (idx) el.append(' · ');
    el.append((onlyFirst && idx > 0) || addrParts.has(p) || (noAddr && idx > 0 && !GENERIC_SUB.test(p)) ? p : h('span', null, p));
  });
}
const partialNote = () => (navigator.onLine === false
  ? 'No connection: stops and addresses show once you’re online.'
  : 'Stops and addresses could not be loaded.');
let rowIds = 0, sayTimer: ReturnType<typeof setTimeout> | undefined;

export function render(emptyText = 'No results') {
  if (list.contains(document.activeElement)) inputs[searchState.field].focus({ preventScroll: true });
  draw(emptyText);
  const sel = ':scope > .text > .title, :scope > .text > .subtitle:not(.has-board), :scope > .text > .subtitle > :is(.sub-text, .sub-km)';
  list.querySelectorAll<HTMLElement>('[role="option"]').forEach((r) => {
    if (!r.querySelector('button')) return;
    const parts = [...r.querySelectorAll<HTMLElement>(sel)].filter((e) => e.textContent!.trim());
    if (!parts.length) return;
    for (const e of parts) if (!e.id) e.id = `row${++rowIds}`;
    r.setAttribute('aria-labelledby', parts.map((e) => e.id).join(' '));
  });
  clearTimeout(sayTimer);
  const input = inputs[searchState.field], text = input.value.trim();
  if (!text || emptyText === 'Searching…' || document.activeElement !== input) return;
  sayTimer = setTimeout(() => {
    if (input.value.trim() !== text || document.activeElement !== input || !list.classList.contains('open')) return;
    const n = list.querySelectorAll('[role="option"]:not(.on-map):not(.more)').length;
    const count = `${n} ${n === 1 ? 'result' : 'results'}`;
    announce(!n ? emptyText : searchState.partial && searchState.results.length ? [`${count}.`, partialNote()] : count);
  }, 900);
}
function draw(emptyText: string) {
  list.innerHTML = '';
  const text = inputs[searchState.field].value.trim();
  if (!text) {
    if (document.activeElement === inputs[searchState.field]) {
      renderShortcuts(searchState.field);
      renderSavedJourneys(searchState.field);
      renderHistory(searchState.field);
      if (searchState.field === 'to' && !journey.dest && !settingRole()) renderCategories();
    }
    if (!list.children.length) list.classList.remove('open');
    return;
  }
  const typedCategory = categoryForText(inputs[searchState.field].value);
  if (typedCategory && searchState.field === 'to') list.appendChild(categoryRow(typedCategory));
  const history = renderTypedHistory(), lines = lineRows();
  list.append(...lines);
  if (!searchState.results.length && !lines.length && !(history && text.length < 2)) list.appendChild(h('li', 'empty', emptyText));
  const placeCount = searchState.results.filter(isPlaceResult).length;
  let onMapLast: HTMLElement | null = null;
  if (!settingRole() && placeCount >= 2 && (isPlaceResult(searchState.results[0] || {} as SearchResult) || !searchState.results.length)
    && !(typedCategory && searchState.field === 'to')) {
    const onMap = optLi('on-map', showPlacesOnMap);
    onMap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4L3 6.5v13.5l6-2.5 6 2.5 6-2.5V4l-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
    onMap.append(searchState.field === 'from' ? `Show ${placeCount} places on the map`
      : searchState.placeCategory ? `See ${placeCount} ${searchState.placeCategory.toLowerCase()} on the map` : `See ${placeCount} places on the map`);
    if (searchState.placeCategory) list.appendChild(onMap);
    else onMapLast = onMap;
  }
  const visible = searchState.expanded ? searchState.results : searchState.results.slice(0, searchState.placeCategory ? 5 : COLLAPSED_COUNT);
  for (const r of visible) {
    const s = h('div', 'subtitle');
    fillSubtitle(s, r);
    const li = optLi(null, () => pick(r), iconBox(r.icon || KIND[r.kind] || KIND.other), h('div', 'text', h('div', 'title', r.title), s));
    if (r.photo) {
      const img = Object.assign(document.createElement('img'), {
        className: r.photoIsLogo ? 'thumb logo' : 'thumb', alt: '', loading: 'lazy', decoding: 'async', referrerPolicy: 'no-referrer',
      });
      img.addEventListener('error', () => img.remove());
      img.src = r.photo;
      li.append(img);
    }
    const star = starButton(r);
    if (star) {
      li.classList.add('has-star');
      li.append(star);
    }
    if (r.origin !== 'pin') {
      li.classList.add('has-fill');
      li.append(fillButton(r.title, r.kind, r.subtitle));
    }
    if (r.kind === 'station' && r.origin !== 'pin' && !settingRole()) withBoard(li, r);
    list.appendChild(li);
  }
  if (onMapLast) list.appendChild(onMapLast);
  if (!searchState.expanded && searchState.results.length > visible.length) {
    list.appendChild(optLi('more', () => { searchState.expanded = true; render(); }, 'Show more…'));
  }
  if (searchState.partial && searchState.results.length) list.prepend(h('li', 'empty partial', partialNote()));
  if (visible.some((r) => r.source === 'osm')) list.appendChild(h('li', 'attr', PlaceSearch.attribution));
  list.classList.add('open');
  if (!searchState.expanded) list.scrollTop = 0;
}
export function start() { areaChip.addEventListener('click', searchArea); }
