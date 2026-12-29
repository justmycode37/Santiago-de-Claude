import { likely } from './ahead.ts';
import { publicMap } from './search-map.ts';
import * as maplibregl from 'maplibre-gl';
import {
  COLLAPSED_COUNT,
  KIND,
  form,
  inField,
  inputs,
  isPlaceResult,
  list,
  searchPage,
  type FieldSearch,
  type SearchField,
  type SearchResult,
  type TripField,
} from './search.ts';
import { blurSearch, choose, closeSearch, openPlaceResult, openPlaceSheet } from './trip-ends.ts';
import { gpsOn, userLngLat } from './location.ts';
import { map } from './map.ts';
import { MODE_NAME, h, kBadge } from './sheet.ts';
import { fmtDist } from '../util.ts';
import { lineLabel, modeOf } from './journey-steps.ts';
import { showLine } from './vehicle-follow.ts';
import { journey, placeView, searchState } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE, groupLines, lineQuery, type LineGroup } from '../live.ts';
import type { Line, VehiclesResponse } from '../kante-api.ts';
import { showLoadFailed, showToast } from '../toast.ts';
import {
  combineResults,
  searchKante,
  loadPlaces,
  searchPlaces,
  searchPlacesOnline,
  typeAheadOff,
} from './search-places.ts';
import { categoryForText, categoryRow, exitCategory, loadCategory, renderCategories } from './categories.ts';
import { renderHistory, renderTypedHistory } from './search-history-ui.ts';
import { renderSavedJourneys, renderShortcuts, settingRole, starButton } from './saved-places-ui.ts';
import { PlaceSearch, fillText, placeOf, splitOpenNow, type PlaceBbox } from '../places.ts';
import { load } from '../lazy.ts';
import { LAYERS } from '../layers.ts';
import { announce } from '../announce.ts';
import { openBoardById, openNearestBoard } from './platforms.ts';

const BOXES: [number, number][] = [
    [0.06, 0.04],
    [0.3, 0.2],
  ],
  MAX_ROWS = 4;
const FILL_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M17 17L7.5 7.5M7 15V7h8"/></svg>';
const MAP_SVG =
  '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4L3 6.5v13.5l6-2.5 6 2.5 6-2.5V4l-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
const M_SUB = '(?:Train|Tram|Bus|Boat|Cable car|Metro|Ferry|Funicular)';
const GENERIC_SUB = new RegExp(`^(?:\\d+(?:[.,']\\d+)?\\s*k?m|Open\\b.*|Closed\\b.*|${M_SUB}(?:,\\s*${M_SUB})*)$`, 'i');
const cache = new Map<string, { at: number; data: VehiclesResponse }>(),
  placeMarkers: maplibregl.Marker[] = [];
const composed = new WeakMap<HTMLInputElement, string>(),
  refill = new WeakMap<HTMLInputElement, { text: string; word: string; until: number }>();
let found: { text: string; groups: LineGroup[]; box: KanteBbox | null; busy: boolean; at: number } | null = null;
let req = 0,
  timer: ReturnType<typeof setTimeout> | undefined,
  clearing = false,
  rowIds = 0,
  sayTimer: ReturnType<typeof setTimeout> | undefined;
export const areaChip = document.getElementById('areaChip')!,
  filled: { field: SearchField | null; street: string; place: string } = { field: null, street: '', place: '' };
export let pins: FieldSearch | null = null;
const pinsLayer = LAYERS.kind('pins', { close: () => clearPlacePins() });
const asked = () => searchState.field === 'to' && !journey.dest;
const origin = (): LngLat =>
  gpsOn() && userLngLat && map.getBounds().contains(userLngLat) ? userLngLat : map.getCenter().toArray();
const attr = <T extends Element>(el: T, k: string, v: string) => (el.setAttribute(k, v), el);
const lineName = (
  line: Line | undefined,
  j = KANTE_LIVE.journeyLike(line),
  mode = modeOf(j.category),
  label = lineLabel(j),
) => (mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`);
const chooseLine = (g: LineGroup) => found?.box && ((box) => (closeSearch(), showLine(g, box)))(found.box);
const optLi = (cls: string | null, onClick: () => void, ...kids: (Node | string)[]) =>
  ((li) => (onTap(li, onClick), li))(attr(h('li', cls, ...kids), 'role', 'option'));
const removePins = () => (placeMarkers.forEach((m) => m.remove()), void (placeMarkers.length = 0));
const stopTap = (el: HTMLElement) =>
  ['touchstart', 'touchend', 'click'].forEach((ev) => el.addEventListener(ev, (e) => e.stopPropagation()));
const pick = (r: SearchResult) =>
  searchState.field === 'to' && isPlaceResult(r) && !settingRole() ? openPlaceResult(r) : choose(r);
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
function onInput() {
  const text = inputs.to.value.trim(),
    q = asked() ? lineQuery(text) : null;
  clearTimeout(timer);
  if (!q || !KANTE.available()) return void ([found, req] = [null, req + 1]);
  if (found?.text === text && Date.now() - found.at < 60000) return;
  const id = ++req;
  found = { text, groups: [], box: null, busy: true, at: Date.now() };
  timer = setTimeout(() => void look(text, q, id), 200);
}
async function look(text: string, q: NonNullable<ReturnType<typeof lineQuery>>, id: number) {
  const from = origin(),
    publicView = publicMap();
  let groups: LineGroup[] = [],
    foundBox: KanteBbox | null = null;
  for (const [dx, dy] of BOXES) {
    const box: KanteBbox = [from[0] - dx, from[1] - dy, from[0] + dx, from[1] + dy];
    const round = box.map((x) => Math.round(x * 100) / 100) as KanteBbox,
      key = round.join(',');
    let hit = cache.get(key);
    if (!hit || Date.now() - hit.at > 20000) {
      const data = await KANTE.vehicles(KANTE_LIVE.bboxOf(round), undefined, publicView).catch(() => null);
      if (id !== req) return;
      if (!data) break;
      if (cache.size > 8) cache.clear();
      cache.set(key, (hit = { at: Date.now(), data }));
    }
    const foundGroups = groupLines(q, hit.data.vehicles || [], from);
    if (foundGroups.length) {
      [groups, foundBox] = [foundGroups.slice(0, MAX_ROWS), box];
      break;
    }
  }
  if (id !== req) return;
  found = { text, groups, box: foundBox, busy: false, at: Date.now() };
  if (inputs.to.value.trim() === text && asked() && inField('to')) render();
}
export function lineRows(): HTMLElement[] {
  if (!found || found.busy || found.text !== inputs.to.value.trim() || !asked()) return [];
  return found.groups.map((g) => {
    const n = g.vehicles.length,
      where = g.headsigns.map((x) => `to ${x}`).join(' · ');
    const many = n === 1 ? `1 on the way, ${fmtDist(g.nearestKm * 1000)} away` : `${n} on the way nearby`;
    return optLi(
      'line-row',
      () => chooseLine(g),
      h('span', 'icon line-icon kj', kBadge(KANTE_LIVE.journeyLike(g.line, g.headsigns[0]), 'lg')),
      h(
        'div',
        'text',
        h('div', 'title', lineName(g.line)),
        h('div', 'subtitle', [where, many].filter(Boolean).join(' · ')),
      ),
    );
  });
}
export function startLineSearch() {
  inputs.to.addEventListener('input', onInput);
  inputs.to.addEventListener('focus', () =>
    found?.text === inputs.to.value.trim() && !found.busy && Date.now() - found.at < 60000
      ? found.groups.length && render()
      : onInput(),
  );
  form.addEventListener(
    'submit',
    (e) =>
      lineRows().length && found && (e.preventDefault(), e.stopImmediatePropagation(), chooseLine(found.groups[0])),
    true,
  );
}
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
): HTMLElement[] {
  removePins();
  pins = { text, field };
  return places.map((r) => {
    const el = attr(
      Object.assign(h('button', 'place-pin', iconBox(r.icon || KIND[r.kind] || KIND.other), h('span', null, r.title)), {
        type: 'button',
      }),
      'aria-label',
      `${r.title}, ${r.subtitle}`,
    );
    el.addEventListener('click', (e) => (e.stopPropagation(), onPick(r)));
    placeMarkers.push(
      new maplibregl.Marker({ element: el, anchor: 'top', offset: [0, -14] }).setLngLat(r.lngLat).addTo(map),
    );
    return el;
  });
}
async function enrichList(
  places: SearchResult[],
  mod: NonNullable<Awaited<ReturnType<typeof loadPlaceSheet>>>,
  listObj: object,
) {
  const osm = places.filter((r) => r.id && /^osm:[NWR]\d+$/.test(r.id)),
    engine = places.filter((r) => r.id?.startsWith('poi:') && !r.photo && r.info?.wikidata);
  if (!osm.length && !engine.length) return;
  const asResult = (r: SearchResult, own: boolean) => ({
    ...r,
    id: r.id!,
    category: r.category || '',
    address: r.address || '',
    source: 'osm' as const,
    origin: 'place' as const,
    kind: (['place', 'address', 'city', 'postcode', 'water'].includes(r.kind) ? 'other' : r.kind) as 'other',
    distance: r.distance ?? null,
    ...(own ? { details: true } : {}),
  });
  const asResults = [...osm.map((r) => asResult(r, false)), ...engine.map((r) => asResult(r, true))];
  const done = PlaceSearch.wantsDetails(asResults) ? await PlaceSearch.enrich(asResults).catch(() => null) : null;
  if (!done) return;
  done.slice(0, osm.length).forEach((e, i) =>
    Object.assign(osm[i], {
      photo: osm[i].photo || e.photo || undefined,
      ...(e.openText && { openNow: e.openNow, openText: e.openText }),
      info: {
        ...(osm[i].info || {}),
        openingHours: e.hours || undefined,
        website: e.website || undefined,
        phone: e.phone || undefined,
      },
    }),
  );
  done.slice(osm.length).forEach((e, i) => e.photo && !engine[i].photo && (engine[i].photo = e.photo));
  mod.updateResults(listObj, places);
}
const showFromPins = (places: SearchResult[], text: string) =>
  places.length && (drawPlacePins(places, text, 'from', (r) => choose(r, 'from')), pinsLayer.open());
export async function showPlacesOnMap() {
  const field = searchState.field,
    text = inputs[field].value.trim(),
    typed = searchState.results.filter(isPlaceResult);
  clearTimeout(searchState.debounce);
  closeSearch();
  if (field === 'from') return void (searchState.reqId++, showFromPins(typed, text));
  const title = searchState.placeCategory || `“${text}”`;
  await openPlaceSheet((mod) =>
    enrichList(
      typed,
      mod,
      mod.showResults({ title, text, field: text, places: typed, openNow: splitOpenNow(text)[1] }),
    ),
  );
}
async function searchArea() {
  if (searchState.category && !searchState.category.enter)
    return ((areaChip.hidden = true), loadCategory(searchState.category, true));
  if (!pins) return;
  const { text, field } = pins,
    id = ++searchState.reqId,
    view = map.getBounds();
  areaChip.hidden = true;
  const bbox: PlaceBbox = [view.getWest(), view.getSouth(), view.getEast(), view.getNorth()];
  const [online, , kante] = await Promise.all([
    searchPlacesOnline(text, bbox).catch(() => null),
    loadPlaces(bbox),
    searchKante(text).catch(() => null),
  ]);
  if (id !== searchState.reqId || !pins || pins.text !== text) return;
  const res = combineResults(text, null, online, searchPlaces(text, true), kante).filter(
    (r) => isPlaceResult(r) && view.contains(r.lngLat),
  );
  if (!res.length) return void showToast(['Nothing found in this part of the map for', { asIs: `“${text}”` }]);
  Object.assign(searchState, { results: res, partial: false, last: { field, text } });
  if (field === 'from') return void showFromPins(res, text);
  const mod = await loadPlaceSheet();
  if (!mod || id !== searchState.reqId || !pins || pins.text !== text) return;
  void enrichList(
    res,
    mod,
    mod.showResults(
      { title: searchState.placeCategory || `“${text}”`, text, places: res, openNow: !!online?.openNow },
      false,
    ),
  );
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
export function fillButton(title: string, kind: string, subtitle?: string): HTMLButtonElement {
  const b = attr(
    Object.assign(h('button', 'row-fill'), { type: 'button', tabIndex: -1, innerHTML: FILL_SVG }),
    'aria-label',
    'Fill in the search box',
  );
  stopTap(b);
  return (
    onTap(b, () => {
      const input = inputs[searchState.field],
        text = fillText(title, kind, input.value),
        place = placeOf(kind, subtitle),
        word = composed.get(input);
      Object.assign(
        filled,
        place ? { field: searchState.field, street: text, place } : { field: null, street: '', place: '' },
      );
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
    clearTimeout(searchState.debounce);
    typeAheadOff();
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
export function render(emptyText = 'No results') {
  if (list.contains(document.activeElement)) inputs[searchState.field].focus({ preventScroll: true });
  draw(emptyText);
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
  if (!text || emptyText === 'Searching…' || !inField(searchState.field)) return;
  likely(searchState.field, searchState.results[0]);
  sayTimer = setTimeout(() => {
    if (input.value.trim() !== text || !inField(searchState.field) || !list.classList.contains('open')) return;
    const n = list.querySelectorAll('[role="option"]:not(.on-map):not(.more)').length,
      count = `${n} ${n === 1 ? 'result' : 'results'}`;
    announce(!n ? emptyText : searchState.partial && searchState.results.length ? [`${count}.`, partialNote()] : count);
  }, 900);
}
function draw(emptyText: string) {
  list.innerHTML = '';
  const field = searchState.field,
    text = inputs[field].value.trim();
  if (!text) {
    if (field === 'via' && !searchPage.rows) return void list.classList.remove('open');
    if (inField(field) && searchPage.rows)
      list.append(...searchPage.rows(field)); // (they draw the shortcuts and the history as well)
    else if (inField(field) && field !== 'via')
      [renderShortcuts, renderSavedJourneys, renderHistory].forEach((fn) => fn(field)),
        field === 'to' && !journey.dest && !settingRole() && renderCategories();
    return void (!list.children.length && list.classList.remove('open'));
  }
  const typedCategory = categoryForText(inputs[field].value);
  if (typedCategory && field === 'to') list.appendChild(categoryRow(typedCategory));
  const history = renderTypedHistory(),
    lines = lineRows();
  list.append(...lines);
  if (!searchState.results.length && !lines.length && !(history && text.length < 2))
    list.appendChild(h('li', 'empty', emptyText));
  const placeCount = searchState.results.filter(isPlaceResult).length;
  let onMapLast: HTMLElement | null = null;
  if (
    !settingRole() &&
    field !== 'via' &&
    placeCount >= 2 &&
    (isPlaceResult(searchState.results[0] || ({} as SearchResult)) || !searchState.results.length) &&
    !(typedCategory && field === 'to')
  ) {
    const onMap = Object.assign(optLi('on-map', showPlacesOnMap), { innerHTML: MAP_SVG });
    onMap.append(
      field === 'from'
        ? `Show ${placeCount} places on the map`
        : searchState.placeCategory
          ? `See ${placeCount} ${searchState.placeCategory.toLowerCase()} on the map`
          : `See ${placeCount} places on the map`,
    );
    searchState.placeCategory ? list.appendChild(onMap) : (onMapLast = onMap);
  }
  const visible = searchState.expanded
    ? searchState.results
    : searchState.results.slice(0, searchState.placeCategory ? 5 : COLLAPSED_COUNT);
  for (const r of visible) {
    const s = h('div', 'subtitle'),
      via = field === 'via',
      star = via ? null : starButton(r);
    fillSubtitle(s, r);
    const li = optLi(
      null,
      () => pick(r),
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
    if (r.kind === 'station' && r.origin !== 'pin' && !settingRole() && !via) withBoard(li, r);
    list.appendChild(li);
  }
  if (onMapLast) list.appendChild(onMapLast);
  if (!searchState.expanded && searchState.results.length > visible.length)
    list.appendChild(optLi('more', () => ((searchState.expanded = true), render()), 'Show more…'));
  if (searchState.partial && searchState.results.length) list.prepend(h('li', 'empty partial', partialNote()));
  if (visible.some((r) => r.source === 'osm')) list.appendChild(h('li', 'attr', PlaceSearch.attribution));
  list.classList.add('open');
  if (!searchState.expanded) list.scrollTop = 0;
}
export const start = () => areaChip.addEventListener('click', searchArea);
