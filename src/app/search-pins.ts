// ---- The search's places on the map, the results list below the search bar, and the place sheet ----
// Places as pins on the map: tap one for its card (place-sheet.ts). The results list (render()) is what the search
// bar shows while you type; nothing typed, it shows renderEmptyQuery().

import { form, inputs, COLLAPSED_COUNT, KIND, isPlaceResult, list, type FieldSearch, type SearchResult, type TripField } from './search.ts';
import { closeSearch, blurSearch, choose } from './trip-ends.ts';
import { gpsOn, userLngLat } from './location.ts';
import { map } from './map.ts';
import { MODE_NAME, h, kBadge } from './sheet.ts';
import { fmtDist } from '../util.ts';
import { lineLabel, modeOf } from './journey-steps.ts';
import { showLine } from './vehicle-follow.ts';
import { journey, searchState, placeView } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import type { Line, VehiclesResponse } from '../kante-api.ts';
import { groupLines, lineQuery, type LineGroup } from '../vehicle-pick.ts';
import * as maplibregl from 'maplibre-gl';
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

// ---- Lines in the search: "Tram 9", "9", "Bus 12", "S1", "IC 8" typed where to go lists the lines of that name with
//      vehicles on the way nearby (the engine has no list of lines: its live vehicles around where the search measures
//      from, src/vehicle-pick.ts). Their rows come first in the results; choosing one shows that line's vehicles on the
//      map to follow one (vehicle-follow.ts showLine()).
//      A provider of its own beside the place search: it listens to the destination field itself (also to one
//      character, which the place search leaves alone) and to Enter, and the results list asks it for its rows
//      (lineRows() in render() below). Not while a journey is on show. ----

// Around where the search measures from: a town's lines (about 9 km across), else a region's (about 45 km)
const BOXES: [dLon: number, dLat: number][] = [[0.06, 0.04], [0.3, 0.2]];
const MAX_ROWS = 4;
/** What the rows were found for: the text, the lines, the box they were found in. */
let found: { text: string; groups: LineGroup[]; box: KanteBbox | null; busy: boolean; at: number } | null = null;
let req = 0, timer: ReturnType<typeof setTimeout> | undefined;
// The vehicles of a box, kept for a moment (typing "9", "91", "9" again asks once)
const cache = new Map<string, { at: number; data: VehiclesResponse }>();

const asked = () => searchState.field === 'to' && !journey.dest;
// You, while the map shows where you are; else the middle of the map (as the place search measures)
const origin = (): LngLat => (gpsOn() && userLngLat && map.getBounds().contains(userLngLat) ? userLngLat : map.getCenter().toArray());

function onInput() {
  const text = inputs.to.value.trim(), q = asked() ? lineQuery(text) : null;
  clearTimeout(timer);
  if (!q || !KANTE.available()) { if (found) found = null; req++; return; }
  if (found && found.text === text && Date.now() - found.at < 60000) return;
  found = { text, groups: [], box: null, busy: true, at: Date.now() };
  const id = ++req;
  timer = setTimeout(() => { void look(text, q, id); }, 200);
}
async function look(text: string, q: NonNullable<ReturnType<typeof lineQuery>>, id: number) {
  const from = origin();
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
    const groups = groupLines(q, hit.data.vehicles || [], from);
    if (groups.length) { found = { text, groups: groups.slice(0, MAX_ROWS), box, busy: false, at: Date.now() }; rerender(); return; }
  }
  if (id !== req) return;
  found = { text, groups: [], box: null, busy: false, at: Date.now() };
  rerender();
}
function rerender() {
  if (found && inputs.to.value.trim() === found.text && asked() && document.activeElement === inputs.to) render();
}
const lineName = (line: Line | undefined) => {
  const j = KANTE_LIVE.journeyLike(line), mode = modeOf(j.category), label = lineLabel(j);
  return mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`;
};
function chooseLine(g: LineGroup) {
  const box = found && found.box;
  if (!box) return;
  closeSearch();
  showLine(g, box);
}

/** The rows of the lines found for what the destination field says now (search-pins.ts render() puts them first). */
export function lineRows(): HTMLElement[] {
  if (!found || found.busy || found.text !== inputs.to.value.trim() || !asked()) return [];
  return found.groups.map((g) => {
    const li = h('li', 'line-row');
    li.setAttribute('role', 'option');
    const n = g.vehicles.length;
    const where = g.headsigns.map((x) => `to ${x}`).join(' · ');
    const many = n === 1 ? `1 on the way, ${fmtDist(g.nearestKm * 1000)} away` : `${n} on the way nearby`;
    li.append(h('span', 'icon line-icon kj', kBadge(KANTE_LIVE.journeyLike(g.line, g.headsigns[0]), 'lg')),
      h('div', 'text', h('div', 'title', lineName(g.line)), h('div', 'subtitle', [where, many].filter(Boolean).join(' · '))));
    onTap(li, () => chooseLine(g));
    return li;
  });
}

export function startLineSearch() {
  inputs.to.addEventListener('input', onInput);
  // back in the field: the lines found for it again (the place search has no list for one character), looked for
  // anew after a minute
  inputs.to.addEventListener('focus', () => {
    const text = inputs.to.value.trim();
    if (found && found.text === text && !found.busy && Date.now() - found.at < 60000) { if (found.groups.length) render(); }
    else onInput();
  });
  // Enter with a line's rows first in the list: that line (before the place search takes the first place)
  form.addEventListener('submit', (e) => {
    const rows = lineRows();
    if (!rows.length || !found) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    chooseLine(found.groups[0]);
  }, true);
}

const placeMarkers: maplibregl.Marker[] = [];
export const areaChip = document.getElementById('areaChip')!;
export let pins: FieldSearch | null = null; // { text, field }: the search whose places are on the map

/** The place sheet (list and card), loaded the first time it is needed; null (and a toast) when it could not be. */
export async function loadPlaceSheet() {
  try {
    return await load(import.meta.url, () => import('./place-sheet.ts'));
  } catch (e) {
    showToast(reloadNote(e, 'to see these places') || 'The places could not be shown. Check the connection and try again.');
    return null;
  }
}

// The start's places as pins (no sheet): a layer of the Back stack (src/layers.ts), as the destination's list is
const pinsLayer = LAYERS.kind('pins', { close: () => clearPlacePins() });
let clearing = false;
/** The search's places leave the map, and their sheet closes (it calls back here when closed by hand). */
export function clearPlacePins() {
  if (clearing) return;
  clearing = true;
  pinsLayer.closed();
  exitCategory();
  removePins();
  pins = null;
  areaChip.hidden = true;
  if (placeView.close) placeView.close();
  clearing = false;
}
function removePins() {
  for (const m of placeMarkers) m.remove();
  placeMarkers.length = 0;
}
/** Places as pins (replacing those there); onPick: a pin tapped. Returns their elements, in the order given. */
export function drawPlacePins(places: SearchResult[], text: string, field: TripField, onPick: (r: SearchResult) => void): HTMLElement[] {
  removePins();
  const els = places.map((r) => {
    const k = r.icon || KIND[r.kind] || KIND.other;
    const el = document.createElement('button');
    el.type = 'button';
    el.className = 'place-pin';
    el.setAttribute('aria-label', `${r.title}, ${r.subtitle}`);
    const icon = document.createElement('div');
    icon.className = 'icon';
    icon.style.background = k.color;
    if (k.fg) icon.style.color = k.fg;
    icon.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${k.svg}</svg>`;
    const name = document.createElement('span');
    name.textContent = r.title;
    el.append(icon, name);
    el.addEventListener('click', (e) => { e.stopPropagation(); onPick(r); });
    placeMarkers.push(new maplibregl.Marker({ element: el, anchor: 'top', offset: [0, -14] }).setLngLat(r.lngLat).addTo(map));
    return el;
  });
  pins = { text, field };
  return els;
}

// "See results": the places for what was typed as a list (the sheet) and pins: the places the search bar found, with
// OpenStreetMap's details.
export async function showPlacesOnMap() {
  const field = searchState.field;
  const text = inputs[field].value.trim();
  const typed = searchState.results.filter(isPlaceResult);
  clearTimeout(searchState.debounce); // a search still waiting for a pause in typing: not any more
  const id = ++searchState.reqId; // a newer search or pick (or a trip chosen) drops this one
  list.classList.remove('open');
  blurSearch();
  if (field === 'from') { // a start: the pins only, a tap picks it
    if (!typed.length) return;
    drawPlacePins(typed, text, field, (r) => choose(r, 'from'));
    pinsLayer.open();
    return;
  }
  const mod = await loadPlaceSheet();
  if (!mod || id !== searchState.reqId) return;
  const places = typed;
  const title = searchState.placeCategory || `“${text}”`;
  enrichList(places, mod, mod.showResults({ title, text, field: text, places, openNow: splitOpenNow(text)[1] }));
}
// OpenStreetMap's places: their photos, hours and websites join the rows when they arrive (one request per type); the
// engine's places come with their details, and their Wikidata photo joins them when the engine has none ("search-pictures")
async function enrichList(places: SearchResult[], mod: NonNullable<Awaited<ReturnType<typeof loadPlaceSheet>>>, list: object) {
  const osm = places.filter((r) => r.id && /^osm:[NWR]\d+$/.test(r.id));
  const engine = places.filter((r) => r.id && r.id.startsWith('poi:') && !r.photo && r.info?.wikidata);
  if (!osm.length && !engine.length) return;
  const asResult = (r: SearchResult, own: boolean) => ({ ...r, id: r.id!, category: r.category || '', address: r.address || '', source: 'osm' as const, origin: 'place' as const,
    kind: r.kind === 'place' || r.kind === 'address' || r.kind === 'city' || r.kind === 'postcode' || r.kind === 'water' ? 'other' as const : r.kind, distance: r.distance ?? null,
    ...(own ? { details: true } : {}) });
  const asResults = [...osm.map((r) => asResult(r, false)), ...engine.map((r) => asResult(r, true))];
  if (!PlaceSearch.wantsDetails(asResults)) return;
  const done = await PlaceSearch.enrich(asResults).catch(() => null);
  if (!done) return;
  done.slice(0, osm.length).forEach((e, i) => Object.assign(osm[i], { photo: osm[i].photo || e.photo || undefined, openNow: e.openNow ?? osm[i].openNow, openText: e.openText || osm[i].openText,
    info: { ...(osm[i].info || {}), openingHours: e.hours || undefined, website: e.website || undefined, phone: e.phone || undefined } }));
  done.slice(osm.length).forEach((e, i) => { if (e.photo && !engine[i].photo) engine[i].photo = e.photo; });
  mod.updateResults(list, places); // only if that list is still the one shown
}

// "Search this area": the same search again, for the part of the map now in view. The camera stays put.
async function searchArea() {
  if (searchState.category && !searchState.category.enter) { areaChip.hidden = true; loadCategory(searchState.category, true); return; }
  if (!pins) return;
  const { text, field } = pins, id = ++searchState.reqId, view = map.getBounds();
  areaChip.hidden = true;
  const bbox: PlaceBbox = [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()];
  // the engine measures from the middle of the map once it shows somewhere else than you (searchOrigin)
  const [online, , kante] = await Promise.all([searchPlacesOnline(text, bbox).catch(() => null), loadPlaces(bbox),
    searchKante(text).catch(() => null)]);
  if (id !== searchState.reqId || !pins || pins.text !== text) return;
  const found = combineResults(text, null, online, searchPlaces(text, true), kante)
    .filter((r) => isPlaceResult(r) && view.contains(r.lngLat));
  // (what was typed as it is: never sent to the page's translation)
  if (!found.length) { showToast(['Nothing found in this part of the map for', { asIs: `“${text}”` }]); return; }
  searchState.results = found;
  searchState.partial = false; // (asked online: the engine's places among them)
  searchState.last = { field, text };
  if (field === 'from') { drawPlacePins(found, text, field, (r) => choose(r, 'from')); pinsLayer.open(); return; }
  const mod = await loadPlaceSheet();
  if (!mod || id !== searchState.reqId) return;
  enrichList(found, mod, mod.showResults({ title: searchState.placeCategory || `“${text}”`, text, places: found, openNow: !!(online && online.openNow) }, false));
}

// A tap on a result row. On phones the click only comes after the browser has moved focus away from the
// search box, and that blur hides the list, so the click never reaches the row. Touches are therefore handled
// on touchend, before any of that happens, and the click that would follow is cancelled. Mouse, keyboard and
// screen readers still use the click.
export function onTap(el: HTMLElement, fn: () => void) {
  let start: { x: number; y: number } | null = null;
  el.addEventListener('pointerdown', (e) => e.preventDefault()); // mouse: keep focus in the search box
  el.addEventListener('touchstart', (e) => {
    const t = e.touches[0];
    start = e.touches.length === 1 ? { x: t.clientX, y: t.clientY } : null;
  }, { passive: true });
  el.addEventListener('touchmove', (e) => {
    const t = e.touches[0];
    if (start && Math.hypot(t.clientX - start.x, t.clientY - start.y) > 10) start = null; // scrolling the list
  }, { passive: true });
  el.addEventListener('touchcancel', () => { start = null; });
  el.addEventListener('touchend', (e) => {
    if (!start || !e.cancelable) return; // not cancelable: leave it to the click
    start = null;
    e.preventDefault(); // no focus change, no late click on whatever opens underneath
    fn();
  });
  el.addEventListener('click', fn);
}

// A place picked in the list: its card (Directions and Start are on it); a stop, an address or a town, and any pick
// for the start (or for Home or Work: saved-places-ui.ts), is planned at once, as before. The row tapped is the one
// picked (not the row now at its place in the results: they may have changed since it was drawn).
function pick(r: SearchResult) {
  clearTimeout(searchState.debounce);
  typeAheadOff();
  if (searchState.field === 'to' && isPlaceResult(r) && !settingRole()) {
    const id = ++searchState.reqId;
    list.classList.remove('open');
    blurSearch();
    loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
  } else choose(r);
}
// ↖ beside a suggestion: its name into the search box, to type on from there (search-fill.ts). Beside the row, not in
// it (a tap on it must not also pick the result), and worked from the search box as the rows are: the box keeps the
// focus and the keyboard stays up, and the search runs again for the new text. Its label names no place: the page's
// translation sends labels to Google Translate (translate.ts), and a place's name is neither translated nor sent.
const FILL_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M17 17L7.5 7.5M7 15V7h8"/></svg>';
// A word the keyboard is still composing (Gboard's underlined word) can be committed after ↖ has filled the box, and
// would land after the name ("Kramgasse kra"). So when the composition ends soon after ↖ (REFILL_MS), commits that very
// word and added just it, the filled text is put back. A word typed afterwards takes longer than that to start.
const REFILL_MS = 600;
const composed = new WeakMap<HTMLInputElement, string>(); // the word being composed, while one is
const refill = new WeakMap<HTMLInputElement, { text: string; word: string; until: number }>();
for (const input of Object.values(inputs)) {
  if (!input) continue; // (a test without the page)
  input.addEventListener('compositionstart', () => composed.set(input, ''));
  input.addEventListener('compositionupdate', (e) => composed.set(input, e.data || ''));
  input.addEventListener('compositionend', (e) => {
    composed.delete(input);
    const r = refill.get(input);
    refill.delete(input);
    if (!r || performance.now() > r.until || (e.data || '').trim() !== r.word.trim()) return;
    // (after the browser has put the committed word in: the next task)
    setTimeout(() => {
      const added = input.value.startsWith(r.text) ? input.value.slice(r.text.length).trim() : null;
      if (added && added === r.word.trim()) fill(input, r.text);
    });
  });
}
function fill(input: HTMLInputElement, text: string) {
  input.value = text;
  if (document.activeElement !== input) input.focus();
  try { input.setSelectionRange(text.length, text.length); } catch { /* (a type without a caret) */ }
  input.scrollLeft = input.scrollWidth; // the end of a long name in view, where you type on
  input.dispatchEvent(new Event('input', { bubbles: true })); // searched as if typed (trip-ends.ts)
}
/** The street ↖ last put in a field, and the town of the address it came from (search-fill.ts withPlace(): its
 *  house number is looked for there). */
export const filled: { field: TripField | null; street: string; place: string } = { field: null, street: '', place: '' };
export function fillButton(title: string, kind: string, subtitle?: string): HTMLButtonElement {
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'row-fill';
  b.tabIndex = -1;
  b.setAttribute('aria-label', 'Fill in the search box');
  b.innerHTML = FILL_SVG;
  for (const ev of ['touchstart', 'touchend', 'click']) b.addEventListener(ev, (e) => e.stopPropagation());
  onTap(b, () => {
    const input = inputs[searchState.field];
    const text = fillText(title, kind, input.value);
    const place = placeOf(kind, subtitle);
    Object.assign(filled, place ? { field: searchState.field, street: text, place } : { field: null, street: '', place: '' });
    const word = composed.get(input);
    if (word) refill.set(input, { text, word, until: performance.now() + REFILL_MS });
    else refill.delete(input);
    fill(input, text);
    composed.delete(input); // (a composition the fill ended without telling: a later one sets it again)
  });
  return b;
}

// "Departures" at the end of a stop's grey line: its board (platforms.ts), without planning a trip there (a tap on
// the row plans it). Its UIC number from the engine's id of it; a stop found elsewhere (swisstopo): the stop nearest
// to it on the map. Small, in the line under the name, so the name keeps its room beside ☆ and ↖.
function withBoard(li: HTMLElement, r: SearchResult) {
  const sub = li.querySelector('.subtitle');
  if (!sub) return;
  const text = sub.textContent || '';
  // (its distance at the end stays whole: what gives way is what stops there, "Train, Tram, B…", not "1.…")
  const m = /^(.*\S) · (\d[\d.,']* k?m)$/.exec(text);
  const words = document.createElement('span');
  words.className = 'sub-text';
  words.textContent = m ? m[1] : text; // (transport modes: Train, Tram, Bus — translated with the page)
  const dotOf = () => {
    const dot = document.createElement('span');
    dot.className = 'sub-dot';
    dot.textContent = text ? '·' : '';
    dot.setAttribute('aria-hidden', 'true');
    return dot;
  };
  const dot = dotOf();
  const far = m ? [dotOf(), Object.assign(document.createElement('span'), { className: 'sub-km', textContent: m[2] })] : [];
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'row-board';
  b.tabIndex = -1; // (as ☆ and ↖: the list's keys go by its rows)
  b.textContent = 'Departures'; // (its label names no place: the page's translation would send it)
  for (const ev of ['touchstart', 'touchend', 'click']) b.addEventListener(ev, (e) => e.stopPropagation());
  onTap(b, () => {
    clearTimeout(searchState.debounce);
    typeAheadOff();
    list.classList.remove('open');
    blurSearch();
    const uic = r.kanteId && KANTE ? KANTE.uicOf(r.kanteId) : null;
    void (uic ? openBoardById(uic) : Promise.resolve(false))
      .then((ok) => ok || openNearestBoard(r.lngLat))
      .then((ok) => { if (!ok) showToast('This stop’s departures are not on the map.'); });
  });
  sub.classList.add('has-board');
  sub.replaceChildren(words, ...far, dot, b);
}

// Generic subtitle parts safe to translate when a saved/history entry has no separate `address` field
const GENERIC_SUB = /^(?:\d+(?:[.,']\d+)?\s*k?m|Open\b.*|Closed\b.*|(?:Train|Tram|Bus|Boat|Cable car|Metro|Ferry|Funicular)(?:,\s*(?:Train|Tram|Bus|Boat|Cable car|Metro|Ferry|Funicular))*)$/i;

// Fills a result's grey subtitle line so generic UI terms (transport modes, categories, distances, Open/Closed) are
// wrapped in <span> and translated, while proper nouns (addresses, postcodes+towns, municipalities, cantons) remain
// direct text nodes of .results .subtitle (kept as written by translate.ts NAMES).
export function fillSubtitle(el: HTMLElement, r: { subtitle?: string; kind?: string; origin?: string; address?: string }) {
  if (!r.subtitle) return;
  if (r.kind === 'address') { el.textContent = r.subtitle; return; }
  const span = (s: string) => { const sp = document.createElement('span'); sp.textContent = s; return sp; };
  if (r.kind === 'station' && r.origin !== 'gazetteer') { el.append(span(r.subtitle)); return; }
  const parts = r.subtitle.split(' · ');
  const addrParts = new Set(r.address ? [r.address, r.address.split(',')[0], ...r.address.split(' · ')] : []);
  const onlyFirst = r.origin === 'gg25' || r.origin === 'gazetteer' || r.kind === 'postcode';
  const noAddr = r.address === undefined;
  parts.forEach((p, idx) => {
    if (idx) el.append(' · ');
    const isPlace = (onlyFirst && idx > 0) || addrParts.has(p) || (noAddr && idx > 0 && !GENERIC_SUB.test(p));
    el.append(isPlace ? p : span(p));
  });
}

function row(icon: { color: string; fg?: string; svg: string }, r: SearchResult) {
  const li = document.createElement('li');
  li.setAttribute('role', 'option');
  const i = document.createElement('div');
  i.className = 'icon';
  i.style.background = icon.color;
  if (icon.fg) i.style.color = icon.fg;
  i.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${icon.svg}</svg>`;
  const text = document.createElement('div');
  text.className = 'text';
  const t = document.createElement('div');
  t.className = 'title';
  t.textContent = r.title;
  const s = document.createElement('div');
  s.className = 'subtitle';
  fillSubtitle(s, r);
  text.append(t, s);
  li.append(i, text);
  return li;
}

/** Nothing typed in a field: what the list offers. Sections are added here in this order; each is skipped when it
 *  has nothing to show: your saved places first, your saved journeys, then your recent and frequent searches, then
 *  the categories. */
function renderEmptyQuery() {
  if (searchState.field === 'via') { list.classList.remove('open'); return; } // a place to type (trip-ends.ts setVia())
  const focused = document.activeElement === inputs[searchState.field];
  // Home, Work and the starred places as one row (saved-places-ui.ts); while setting one, how to
  if (focused) renderShortcuts(searchState.field);
  // where to: your saved journeys (saved-journeys-ui.ts)
  if (focused) renderSavedJourneys(searchState.field);
  // your recent and frequent searches (search-history-ui.ts)
  if (focused) renderHistory(searchState.field);
  // where to (not where from, not while a trip is on show, not while setting Home): the categories
  if (searchState.field === 'to' && !journey.dest && focused && !settingRole()) renderCategories();
  if (!list.children.length) list.classList.remove('open');
}

export function render(emptyText = 'No results') {
  // A screen reader's focus on a button of a row (TalkBack focuses what it presses: ×, "Set home", Clear): back to the
  // search box the list belongs to before the rows are drawn anew. The button going with the focus on it would leave
  // the focus on the page, which closes the search (trip-ends.ts) and ends setting Home. (The box's focus handler may
  // draw the list itself, or close it for a text not searched yet: the list is drawn here after it, as it is now.)
  if (list.contains(document.activeElement)) inputs[searchState.field].focus({ preventScroll: true });
  draw(emptyText);
  nameRows();
  sayCount(emptyText);
}
// A row's name for a screen reader: its title and its subtitle, not the names of the ☆ and ↖ buttons in it. By their
// ids (aria-labelledby), not copied into an aria-label: the page's translation would send the place's name to Google.
let rowIds = 0;
function nameRows() {
  list.querySelectorAll<HTMLElement>('[role="option"]').forEach((row) => {
    if (!row.querySelector('button')) return; // (nothing else in it: its words are its name)
    // (a stop's grey line holds its Departures button: its words only, the row plans a trip)
    const parts = [...row.querySelectorAll<HTMLElement>(':scope > .text > .title, :scope > .text > .subtitle:not(.has-board), :scope > .text > .subtitle > :is(.sub-text, .sub-km)')].filter((e) => e.textContent!.trim());
    if (!parts.length) return;
    for (const e of parts) if (!e.id) e.id = `row${++rowIds}`;
    row.setAttribute('aria-labelledby', parts.map((e) => e.id).join(' '));
  });
}
// Why only our own places are listed (draw(), sayCount())
const partialNote = () => navigator.onLine === false ? 'No connection: stops and addresses show once you’re online.'
  : 'Stops and addresses could not be loaded.';
// While typing: how many results there are, or why there are none ("No connection…"), said once the list has
// settled; the list itself appears with no sound
let sayTimer: ReturnType<typeof setTimeout> | undefined;
function sayCount(emptyText: string) {
  clearTimeout(sayTimer);
  const input = inputs[searchState.field], text = input.value.trim();
  if (!text || emptyText === 'Searching…' || document.activeElement !== input) return;
  sayTimer = setTimeout(() => {
    if (input.value.trim() !== text || document.activeElement !== input || !list.classList.contains('open')) return;
    const n = list.querySelectorAll('[role="option"]:not(.on-map):not(.more)').length;
    // (the English words, not the row's: the page's translation has put its own there, and they are translated here)
    // (only our own places: why the stops are missing, after the count; two sentences, each translated as the
    // screen has it)
    const count = `${n} ${n === 1 ? 'result' : 'results'}`;
    announce(!n ? emptyText : searchState.partial && searchState.results.length ? [`${count}.`, partialNote()] : count);
  }, 900);
}
function draw(emptyText: string) {
  list.innerHTML = '';
  if (!inputs[searchState.field].value.trim()) { renderEmptyQuery(); return; }
  const typedCategory = categoryForText(inputs[searchState.field].value);
  if (typedCategory && searchState.field === 'to') list.appendChild(categoryRow(typedCategory));
  const history = renderTypedHistory(); // searches of yours the text matches (search-history-ui.ts)
  const lines = lineRows(); // "Tram 9": the lines of that name nearby (above)
  list.append(...lines);
  // (one letter is not searched for: no "No results" under your own searches)
  if (!searchState.results.length && !lines.length && !(history && inputs[searchState.field].value.trim().length < 2)) {
    const li = document.createElement('li');
    li.className = 'empty';
    li.textContent = emptyText;
    list.appendChild(li);
  }
  const placeCount = searchState.results.filter(isPlaceResult).length;
  let onMapLast: HTMLElement | null = null;
  // (one place to pick, not a list: saved-places-ui.ts; the via's, whose places sheet would end the trip it is for)
  const enough = settingRole() || searchState.field === 'via' ? false : placeCount >= 2;
  if (enough && (isPlaceResult(searchState.results[0] || {} as SearchResult) || !searchState.results.length)
    && !(typedCategory && searchState.field === 'to')) {
    const onMap = document.createElement('li');
    onMap.className = 'on-map';
    onMap.setAttribute('role', 'option');
    onMap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4L3 6.5v13.5l6-2.5 6 2.5 6-2.5V4l-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
    const text = inputs[searchState.field].value.trim();
    onMap.append(searchState.field === 'from' ? `Show ${placeCount} places on the map`
      : searchState.placeCategory ? `See ${placeCount} ${searchState.placeCategory.toLowerCase()} on the map` : `See ${placeCount} places on the map`);
    onTap(onMap, showPlacesOnMap);
    // a kind of place ("restaurant"): all of them on the map comes first; a name ("Migros"): its matches come first
    if (searchState.placeCategory) list.appendChild(onMap);
    else onMapLast = onMap;
  }
  const visible = searchState.expanded ? searchState.results : searchState.results.slice(0, searchState.placeCategory ? 5 : COLLAPSED_COUNT);
  visible.forEach((r) => {
    const li = row(r.icon || KIND[r.kind] || KIND.other, r);
    if (r.photo) { // a photo of the place, or its brand's logo
      const img = document.createElement('img');
      img.className = r.photoIsLogo ? 'thumb logo' : 'thumb';
      img.alt = '';
      img.loading = 'lazy';
      img.decoding = 'async';
      img.referrerPolicy = 'no-referrer';
      img.addEventListener('error', () => img.remove());
      img.src = r.photo;
      li.append(img);
    }
    // (a via is only picked: no ☆, no Departures)
    const via = searchState.field === 'via', star = via ? null : starButton(r); // to keep it among your saved places (saved-places-ui.ts)
    if (star) { li.classList.add('has-star'); li.append(star); }
    if (r.origin !== 'pin') { li.classList.add('has-fill'); li.append(fillButton(r.title, r.kind, r.subtitle)); }
    if (r.kind === 'station' && r.origin !== 'pin' && !settingRole() && !via) withBoard(li, r);
    onTap(li, () => pick(r));
    list.appendChild(li);
  });
  if (onMapLast) list.appendChild(onMapLast);
  if (!searchState.expanded && searchState.results.length > visible.length) {
    const more = document.createElement('li');
    more.className = 'more';
    more.setAttribute('role', 'option');
    more.textContent = 'Show more…';
    onTap(more, () => { searchState.expanded = true; render(); });
    list.appendChild(more);
  }
  // Only our own places (no connection, or the stops and addresses did not answer): banner at the top so it stays above the fold
  if (searchState.partial && searchState.results.length) {
    const note = document.createElement('li');
    note.className = 'empty partial';
    note.textContent = partialNote();
    list.prepend(note);
  }
  if (visible.some((r) => r.source === 'osm')) { // places from places.ts: credit their source
    const attr = document.createElement('li');
    attr.className = 'attr';
    attr.textContent = PlaceSearch.attribution;
    list.appendChild(attr);
  }
  list.classList.add('open');
  if (!searchState.expanded) list.scrollTop = 0;
}

export function start() {
  areaChip.addEventListener('click', searchArea);
}
