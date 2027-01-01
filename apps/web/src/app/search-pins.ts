import { likely } from './ahead.ts';
import {
  KIND,
  inField,
  inputs,
  list,
  searchPage,
  type FieldSearch,
  type SearchField,
  type SearchResult,
  type TripField,
} from './search.ts';
import { listed, typed } from './search-session.ts';
import type * as Wire from '../search-wire.ts';
import { blurSearch, choose, closeSearch, openPlaceResult } from './trip-ends.ts';
import { map } from './map.ts';
import { speakPins, transit, transitTaps } from './transit.ts';
import { MODE_NAME, h, kBadge } from './sheet.ts';
import { fmtDist } from '../util.ts';
import { inWords, lineLabel, modeOf } from './journey-steps.ts';
import { showLine } from './vehicle-follow.ts';
import { journey, placeView, searchState } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE, lineKey } from '../live.ts';
import type { Line } from '../kante-api.ts';
import { hideToast, showLoadFailed, showToast } from '../toast.ts';
import { categoryOf, categoryRow, enterCategory, exitCategory, listCategory, renderCategories } from './categories.ts';
import { openEntry, renderHistory, typedHistoryRow } from './search-history-ui.ts';
import {
  renderSavedJourneys,
  renderShortcuts,
  savedResult,
  settingRole,
  starButton,
  typedSavedRow,
} from './saved-places-ui.ts';
import { PlaceSearch } from '../places.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { SEARCH_HISTORY } from '../search-history.ts';
import { load } from '../lazy.ts';
import { LAYERS } from '../layers.ts';
import { announce } from '../announce.ts';
import { openBoardById, openNearestBoard } from './platforms.ts';
export { typed };

const FILL_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M17 17L7.5 7.5M7 15V7h8"/></svg>';
const MAP_SVG =
  '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4L3 6.5v13.5l6-2.5 6 2.5 6-2.5V4l-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
const M_SUB = '(?:Train|Tram|Bus|Boat|Cable car|Metro|Ferry|Funicular)';
const GENERIC_SUB = new RegExp(`^(?:\\d+(?:[.,']\\d+)?\\s*k?m|Open\\b.*|Closed\\b.*|${M_SUB}(?:,\\s*${M_SUB})*)$`, 'i');
let onMap: SearchResult[] = [],
  chosen: SearchResult | null = null,
  pickPin: (r: SearchResult) => void = () => {};
const composed = new WeakMap<HTMLInputElement, string>(),
  refill = new WeakMap<HTMLInputElement, { text: string; word: string; until: number }>();
/** The text of which all rows are shown. */
let expanded = '',
  clearing = false,
  rowIds = 0,
  sayTimer: ReturnType<typeof setTimeout> | undefined;
export const areaChip = document.getElementById('areaChip')!;
export let pins: FieldSearch | null = null;
const pinsLayer = LAYERS.kind('pins', { close: () => clearPlacePins() });
const attr = <T extends Element>(el: T, k: string, v: string) => (el.setAttribute(k, v), el);
const lineName = (
  line: Line | undefined,
  j = KANTE_LIVE.journeyLike(line),
  mode = modeOf(j.category),
  label = lineLabel(j),
) => (mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`);
const optLi = (cls: string | null, onClick: () => void, ...kids: (Node | string)[]) =>
  ((li) => (onTap(li, onClick), li))(attr(h('li', cls, ...kids), 'role', 'option'));
function sendPins() {
  transit(
    'search',
    onMap.map((r, i) => ({
      id: String(i),
      at: r.lngLat,
      name: r.title,
      spoken: `${r.title}, ${r.subtitle}`,
      kinds: r.category ? [r.category, inWords(r.category)] : [],
      glyph: (r.icon || KIND[r.kind] || KIND.other).svg,
      selected: r === chosen,
    })),
  );
  speakPins();
}
const removePins = () => (([onMap, chosen] = [[], null]), sendPins());
const stopTap = (el: HTMLElement) =>
  ['touchstart', 'touchend', 'click'].forEach((ev) => el.addEventListener(ev, (e) => e.stopPropagation()));
/** A tap on one of the rows; what comes of it, `act` does. */
export const tap =
  (of: Wire.Of, i = 0) =>
  () =>
    void typed.step({ tap: { of, i } });
function act({ of, i, card }: Wire.Go) {
  const { show, rows, saved, recent } = typed,
    take = (r: SearchResult) => void (card ? openPlaceResult(r) : choose(r));
  if (of === 'row') take(rows[i]);
  if (of === 'saved') take(savedResult(saved[i]));
  if (of === 'recent') openEntry(recent[i], take);
  if (of === 'offer') enterCategory(categoryOf(show.offers[i]));
  if (of === 'pins') showPlacesOnMap();
  if (of !== 'line') return;
  const { box, vehicles } = typed.line(show.lines[i]),
    { line } = vehicles[0];
  closeSearch();
  showLine({ key: lineKey(line!), line: line!, vehicles, headsigns: show.lines[i].signs }, box);
}
/** Something happened, and the list is drawn as it is then. */
export function refresh(did: Partial<Wire.Did> = {}) {
  if (!typed.step(did)?.show) render();
}
/** What the list says where there are no rows. */
const message = () =>
  ({
    noConnection: 'No connection. The search works again once you’re online.',
    unavailable: 'Search unavailable',
    noResults: 'No results',
  })[typed.show.say as string] ?? (typed.show.busy || !typed.show.say ? 'Searching…' : 'No results');
const partialNote = () =>
  navigator.onLine === false
    ? 'No connection: stops and addresses show once you’re online.'
    : 'Stops and addresses could not be loaded.';
const iconBox = (k: { color: string; fg?: string; svg: string }) => {
  const icon = Object.assign(h('div', 'icon'), {
    innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true">${k.svg}</svg>`,
  });
  return (Object.assign(icon.style, { background: k.color, ...(k.fg ? { color: k.fg } : {}) }), icon);
};
const lineRow = (row: Wire.LineRow, i: number) => {
  const line = typed.line(row).vehicles[0].line!,
    n = row.vehicles.length,
    where = row.signs.map((x) => `to ${x}`).join(' · ');
  const many = n === 1 ? `1 on the way, ${fmtDist(row.metres)} away` : `${n} on the way nearby`;
  return optLi(
    'line-row',
    tap('line', i),
    h('span', 'icon line-icon kj', kBadge(KANTE_LIVE.journeyLike(line, row.signs[0]), 'lg')),
    h('div', 'text', h('div', 'title', lineName(line)), h('div', 'subtitle', [where, many].filter(Boolean).join(' · '))),
  );
};
export const loadPlaceSheet = () =>
  load(import.meta.url, () => import('./place-sheet.ts')).catch(
    (e) => (
      showLoadFailed(e, 'to see these places', 'The places could not be shown. Check the connection and try again.'),
      null
    ),
  );
export function clearPlacePins() {
  if (clearing) return;
  clearing = true;
  [
    () => pinsLayer.closed(),
    exitCategory,
    removePins,
    stopListing,
    () => ([pins, areaChip.hidden] = [null, true]),
    () => placeView.close?.(),
  ].forEach((f) => f());
  clearing = false;
}
export function drawPlacePins(
  places: SearchResult[],
  text: string,
  field: TripField,
  onPick: (r: SearchResult) => void,
): void {
  pins = { text, field };
  [onMap, chosen, pickPin] = [places, null, onPick];
  sendPins();
}
/** The one whose card is open, or whose row the mouse is on. */
export const choosePlacePin = (r: SearchResult | null) => ((chosen = r), sendPins());
export const pointAtPlacePin = (r: SearchResult | null) => transit('press', r && String(onMap.indexOf(r)));
transitTaps.search = (hit) => ((r) => r && pickPin(r))(onMap[Number(hit.id)]);
/** Places that are looked up to be shown on the map: of a kind, or what a text finds. */
interface Listing {
  text: string;
  title?: string;
  here: boolean;
  field: TripField;
  none: Parameters<typeof showToast>[0];
  finding?: string;
  shown?: () => void;
}
let listing: Listing | null = null,
  findingToast: ReturnType<typeof showToast> | undefined;
function stopListing() {
  if (!listing) return;
  listing = null;
  if (findingToast !== undefined) hideToast(findingToast);
  findingToast = undefined;
  listed.step({ leave: true });
}
export function listPlaces(l: Listing) {
  stopListing();
  listing = l;
  areaChip.hidden = true;
  if (l.finding) findingToast = showToast(l.finding, 8000);
  void loadPlaceSheet();
  listed.step({ list: { text: l.text, here: l.here } });
}
async function showListed() {
  const l = listing,
    { rows, show } = listed;
  if (!l || show.busy) return;
  const mod = rows.length && l.field === 'to' ? await loadPlaceSheet() : null;
  if (listing !== l) return;
  stopListing();
  if (!rows.length || (l.field === 'to' && !mod)) {
    if (!l.here) clearPlacePins();
    if (!rows.length)
      showToast(
        show.say === 'noConnection'
          ? 'No connection. Places load once you’re online.'
          : show.say === 'unavailable'
            ? 'Places could not be loaded right now.'
            : l.none,
      );
    return;
  }
  l.shown?.();
  if (mod)
    return void mod.showResults(
      { title: l.title ?? show.category ?? `“${l.text}”`, text: l.text, field: l.title ?? l.text, places: rows },
      !l.here,
    );
  drawPlacePins(rows, l.text, 'from', (r) => choose(r, 'from'));
  pinsLayer.open();
}
export function showPlacesOnMap() {
  const field = searchState.field as TripField,
    text = inputs[field].value.trim();
  closeSearch();
  listPlaces({ text, here: false, field, none: 'No results' });
}
function searchArea() {
  if (searchState.category) return listCategory(searchState.category, true);
  if (pins)
    listPlaces({
      text: pins.text,
      here: true,
      field: pins.field as TripField,
      none: ['Nothing found in this part of the map for', { asIs: `“${pins.text}”` }],
    });
}
export function onTap(el: HTMLElement, fn: () => void) {
  let start: { x: number; y: number } | null = null;
  const on = <K extends keyof HTMLElementEventMap>(
    ev: K,
    hdl: (e: HTMLElementEventMap[K]) => void,
    opts?: AddEventListenerOptions,
  ) => el.addEventListener(ev, hdl, opts);
  on('pointerdown', (e) => e.preventDefault());
  on(
    'touchstart',
    (e) => {
      start = e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null;
    },
    { passive: true },
  );
  on(
    'touchmove',
    (e) => start && Math.hypot(e.touches[0].clientX - start.x, e.touches[0].clientY - start.y) > 10 && (start = null),
    { passive: true },
  );
  on('touchcancel', () => {
    start = null;
  });
  on('touchend', (e) => start && e.cancelable && ((start = null), e.preventDefault(), fn()));
  on('click', fn);
}
for (const input of Object.values(inputs))
  if (input) {
    input.addEventListener('compositionstart', () => composed.set(input, ''));
    input.addEventListener('compositionupdate', (e) => composed.set(input, e.data || ''));
    input.addEventListener('compositionend', (e) => {
      const r = refill.get(input);
      composed.delete(input);
      refill.delete(input);
      if (r && performance.now() <= r.until && (e.data || '').trim() === r.word.trim())
        setTimeout(
          () =>
            input.value.startsWith(r.text) &&
            input.value.slice(r.text.length).trim() === r.word.trim() &&
            fill(input, r.text),
        );
    });
  }
function fill(input: HTMLInputElement, text: string) {
  input.value = text;
  if (document.activeElement !== input) input.focus();
  try {
    input.setSelectionRange(text.length, text.length);
  } catch {}
  return ((input.scrollLeft = input.scrollWidth), input.dispatchEvent(new Event('input', { bubbles: true })));
}
export function fillButton(title: string, kind: string, subtitle = ''): HTMLButtonElement {
  const b = attr(
    Object.assign(h('button', 'row-fill'), { type: 'button', tabIndex: -1, innerHTML: FILL_SVG }),
    'aria-label',
    'Fill in the search box',
  );
  stopTap(b);
  return (
    onTap(b, () => {
      const input = inputs[searchState.field],
        text = typed.step({ fill: { title, address: kind === 'address' ? subtitle : null } })!.text!,
        word = composed.get(input);
      word ? refill.set(input, { text, word, until: performance.now() + 600 }) : refill.delete(input);
      fill(input, text);
      composed.delete(input);
    }),
    b
  );
}
function withBoard(li: HTMLElement, r: SearchResult) {
  const sub = li.querySelector('.subtitle');
  if (!sub) return;
  const text = sub.textContent || '',
    m = /^(.*\S) · (\d[\d.,']* k?m)$/.exec(text);
  const dotOf = () => attr(h('span', 'sub-dot', text ? '·' : ''), 'aria-hidden', 'true');
  const b = Object.assign(h('button', 'row-board', 'Departures'), { type: 'button', tabIndex: -1 });
  stopTap(b);
  onTap(b, () => {
    list.classList.remove('open');
    blurSearch();
    const uic = r.kanteId && KANTE ? KANTE.uicOf(r.kanteId) : null;
    void (uic ? openBoardById(uic) : Promise.resolve(false))
      .then((ok) => ok || openNearestBoard(r.lngLat))
      .then((ok) => !ok && showToast('This stop’s departures are not on the map.'));
  });
  sub.classList.add('has-board');
  sub.replaceChildren(
    h('span', 'sub-text', m ? m[1] : text),
    ...(m ? [dotOf(), h('span', 'sub-km', m[2])] : []),
    dotOf(),
    b,
  );
}
export function fillSubtitle(
  el: HTMLElement,
  r: { subtitle?: string; kind?: string; origin?: string; address?: string },
) {
  if (!r.subtitle) return;
  if (r.kind === 'address') return void (el.textContent = r.subtitle);
  if (r.kind === 'station' && r.origin !== 'gazetteer') return el.append(h('span', null, r.subtitle));
  const addrParts = new Set(r.address ? [r.address, r.address.split(',')[0], ...r.address.split(' · ')] : []);
  const onlyFirst = r.origin === 'gg25' || r.origin === 'gazetteer' || r.kind === 'postcode',
    noAddr = r.address === undefined;
  r.subtitle
    .split(' · ')
    .forEach(
      (p, idx) => (
        idx && el.append(' · '),
        el.append(
          (onlyFirst && idx > 0) || addrParts.has(p) || (noAddr && idx > 0 && !GENERIC_SUB.test(p))
            ? p
            : h('span', null, p),
        )
      ),
    );
}
export function render() {
  if (list.contains(document.activeElement)) inputs[searchState.field].focus({ preventScroll: true });
  draw();
  const sel =
    ':scope > .text > .title, :scope > .text > .subtitle:not(.has-board), :scope > .text > .subtitle > :is(.sub-text, .sub-km)';
  list.querySelectorAll<HTMLElement>('[role="option"]').forEach((r) => {
    if (!r.querySelector('button')) return;
    const parts = [...r.querySelectorAll<HTMLElement>(sel)].filter((e) => e.textContent!.trim());
    if (parts.length)
      parts.forEach((e) => (e.id ||= `row${++rowIds}`)),
        r.setAttribute('aria-labelledby', parts.map((e) => e.id).join(' '));
  });
  clearTimeout(sayTimer);
  const input = inputs[searchState.field],
    text = input.value.trim();
  if (!text || (typed.show.busy && !typed.rows.length) || !inField(searchState.field)) return;
  likely(searchState.field, typed.rows[0]);
  sayTimer = setTimeout(() => {
    if (input.value.trim() !== text || !inField(searchState.field) || !list.classList.contains('open')) return;
    const n = list.querySelectorAll('[role="option"]:not(.on-map):not(.more)').length,
      count = `${n} ${n === 1 ? 'result' : 'results'}`;
    announce(!n ? message() : typed.show.say === 'partial' ? [`${count}.`, partialNote()] : count);
  }, 900);
}
function draw() {
  list.replaceChildren();
  const field = searchState.field,
    text = inputs[field].value.trim(),
    { show, rows } = typed;
  if (!text) {
    if (field === 'via' && !searchPage.rows) return void list.classList.remove('open');
    if (inField(field) && searchPage.rows)
      list.append(...searchPage.rows(field)); // (they draw the shortcuts and the history as well)
    else if (inField(field) && field !== 'via')
      [renderShortcuts, renderSavedJourneys, renderHistory].forEach((fn) => fn(field)),
        field === 'to' && !journey.dest && !settingRole() && renderCategories();
    return void (!list.children.length && list.classList.remove('open'));
  }
  list.append(
    ...show.offers.map((o, i) => categoryRow(categoryOf(o), tap('offer', i))),
    ...show.saved.map((i) => typedSavedRow(typed.saved[i], tap('saved', i))),
    ...show.recent.map((i) => typedHistoryRow(typed.recent[i], tap('recent', i))),
    ...show.lines.map(lineRow),
  );
  if (!rows.length && !list.children.length) list.appendChild(h('li', 'empty', message()));
  let onMapLast: HTMLElement | null = null;
  if (show.pins) {
    const onMap = Object.assign(optLi('on-map', showPlacesOnMap), { innerHTML: MAP_SVG });
    onMap.append(
      field === 'from'
        ? `Show ${show.pins} places on the map`
        : `See ${show.pins} ${show.category?.toLowerCase() ?? 'places'} on the map`,
    );
    show.category ? list.appendChild(onMap) : (onMapLast = onMap);
  }
  const visible = expanded === text ? rows : rows.slice(0, show.category ? 5 : 3);
  for (const [i, r] of visible.entries()) {
    const s = h('div', 'subtitle'),
      via = field === 'via',
      star = via ? null : starButton(r);
    fillSubtitle(s, r);
    const li = optLi(
      null,
      tap('row', i),
      iconBox(r.icon || KIND[r.kind] || KIND.other),
      h('div', 'text', h('div', 'title', r.title), s),
    );
    if (r.photo) {
      const img = Object.assign(h('img', r.photoIsLogo ? 'thumb logo' : 'thumb'), {
        alt: '',
        loading: 'lazy',
        decoding: 'async',
        referrerPolicy: 'no-referrer',
      });
      img.addEventListener('error', () => img.remove());
      img.src = r.photo;
      li.append(img);
    }
    if (star) li.classList.add('has-star'), li.append(star);
    if (r.origin !== 'pin') li.classList.add('has-fill'), li.append(fillButton(r.title, r.kind, r.subtitle));
    if (r.kind === 'station' && r.kanteId?.startsWith('st:') && !settingRole() && !via) withBoard(li, r);
    list.appendChild(li);
  }
  if (onMapLast) list.appendChild(onMapLast);
  if (rows.length > visible.length)
    list.appendChild(optLi('more', () => ((expanded = text), render()), 'Show more…'));
  if (show.say === 'partial') list.prepend(h('li', 'empty partial', partialNote()));
  if (visible.some((r) => r.source === 'osm')) list.appendChild(h('li', 'attr', PlaceSearch.attribution));
  list.classList.add('open');
  if (expanded !== text) list.scrollTop = 0;
}
export function start() {
  areaChip.addEventListener('click', searchArea);
  addEventListener('online', () => typed.step());
  for (const { KEY } of [SAVED_PLACES, SEARCH_HISTORY])
    KEY.onChange(() => list.classList.contains('open') && typed.step());
  typed.heard = (go) => (go ? act(go) : (inField(searchState.field) || list.classList.contains('open')) && render());
  listed.heard = () => void showListed();
}
