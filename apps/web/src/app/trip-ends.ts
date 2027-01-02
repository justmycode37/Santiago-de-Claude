// Trip origin/via/destination fields, search lifecycle, following transitions, time picker, and wake lock.
import type * as FollowWire from '../follow-wire.ts';
import { LIES, map } from './map.ts';
import { setMenu } from './overlays.ts';
import { fixTime, hereLately, onceHere, userLngLat } from './location.ts';
import {
  FIELDS,
  clears,
  destMarker,
  form,
  inputs,
  isPlaceResult,
  list,
  searchPage,
  startMarker,
  toks,
  viaMarkers,
  wrap,
  type SearchField,
  type SearchResult,
  type TripField,
} from './search.ts';
import { layoutTop, topUiBottom } from './layout-top.ts';
export { layoutTop, topUiBottom };
import { beginSearch, response, selection } from '../search-intent.ts';
import { search, searchKept, typeAhead, typeAheadOff } from './search-places.ts';
import { areaChip, clearPlacePins, filled, loadPlaceSheet, pins, render, showPlacesOnMap } from './search-pins.ts';
import { armPin, pinMenu } from './pins.ts';
import { closeBoard } from './platforms.ts';
import { categoryForText, enterCategory } from './categories.ts';
import { loadPlaces } from './map-places.ts';
import { h, nameSpan, overSearch, placeSheet, sheetDetent } from './sheet.ts';
import { renderFoot, renderHead, renderSheet } from './sheet-content.ts';
import { replanVia, startJourney } from './pill.ts';
import { endJourney } from './routing.ts';
import { stopFollowCam } from './follow-cam.ts';
import { pickTypedHistory, rememberChoice, rememberTrip } from './search-history-ui.ts';
import { endSetting, saveChoice, settingRole } from './saved-places-ui.ts';
import {
  journey,
  keptOrigin,
  placeView,
  planOrigin,
  searchState,
  type JourneyDest,
  type JourneyOrigin,
  type JourneyVia,
} from './state.ts';
import { viaVisit } from './via-host.ts';
import { MAX_VIAS, chainVias, sameEnds, sharedQuery, viasKept, viasOf, type SharedJourney } from '../shared-journey.ts';
import { LAYERS } from '../layers.ts';
import { endFollowing, followLayer, planLayer, viaDropped } from './journey-nav.ts';
import { showToast } from '../toast.ts';
import { KANTE } from '../engine.ts';
import { planChanged } from './journey-actions.ts';
import { lastView } from './follow.ts';
import { transitTaps } from './transit.ts';
import { kDur } from './journey-notes.ts';
import { dayLabel, icon } from './journey-steps.ts';
import { nowMs } from '../now.ts';
import { defineKey } from '../store.ts';
import { fromSwiss, nextDay, swissDate, swissHm } from '../swiss-time.ts';
import { SETTINGS } from '../settings.ts';
import { lookIs13 } from '../shell/look.ts';
import { TRIP } from '../shell/trip-seam.ts';
export { sameEnds };
export type TimeMode = 'dep' | 'arr';
export interface JourneyQuery {
  preferences?: import('../engine-journey.ts').RoutePreferences;
  windowS?: number;
  mode: TimeMode;
  date: string;
  time: string;
  at?: number;
}
const byId = (id: string) => document.getElementById(id)!,
  bodyCls = document.body.classList,
  has = (c: string) => bodyCls.contains(c);
const emptyQuery = (): JourneyQuery => ({ mode: 'dep', date: '', time: '' });
const attr = (el: Element, k: string, v: string | null) => (v == null ? el.removeAttribute(k) : el.setAttribute(k, v));
const on = <E extends Event = Event>(el: EventTarget, ev: string, fn: (e: E) => void, opt?: AddEventListenerOptions) =>
  el.addEventListener(ev, fn as EventListener, opt);
const inEl = (el: Element, t: EventTarget | null) => t instanceof Node && el.contains(t);
let wakeWanted = false,
  wakeLock: WakeLockSentinel | null = null,
  wakeBusy = false;
const releaseWake = () => ((l) => ((wakeLock = null), void l?.release().catch(() => {})))(wakeLock);
async function takeWake() {
  if (wakeLock || wakeBusy || !wakeWanted || document.visibilityState !== 'visible' || !('wakeLock' in navigator))
    return;
  wakeBusy = true;
  try {
    (wakeLock = await navigator.wakeLock.request('screen')).addEventListener('release', () => {
      wakeLock = null;
    });
  } catch {
    wakeLock = null;
  }
  if (!(wakeBusy = false) && !wakeWanted) releaseWake();
}
export const keepScreenOn = (onFlag: boolean) => ((wakeWanted = onFlag) ? void takeWake() : releaseWake());
on(document, 'visibilitychange', () => void takeWake());
const [tSheet, tDim, tripBtn, jPillEl] = ['tSheet', 'tDim', 'tripBtn', 'jPill'].map(byId);
const tDate = byId('tDate') as HTMLInputElement,
  tTime = byId('tTime') as HTMLInputElement,
  tRange = byId('tRange') as HTMLInputElement,
  tEnd = byId('tEnd') as HTMLInputElement,
  viaStay = byId('viaStay') as HTMLSelectElement;
const tripSaid = tripBtn.querySelector<HTMLElement>('.sr-only')!,
  tSegBtns = () => document.querySelectorAll<HTMLButtonElement>('#tSeg button');
const MODE_KEY = defineKey<TimeMode>('timeMode', {
  parse: (r) => (r === 'arr' ? 'arr' : 'dep'),
  serialize: (m) => (m === 'arr' ? 'arr' : null),
  default: () => 'dep',
  resets: true,
});
/** Another via is being entered, below the ones there are. */
let viaMore = false;
/** One of several vias is being changed (the new look): its place in the row, else -1. */
let viaAt = -1;
let tMode: TimeMode = 'dep',
  timeOpener: HTMLElement | null = null,
  madeInert: HTMLElement[] = [],
  userMove = false,
  openingId = 0;
export const dateValue = (ms: number) => swissDate(ms),
  rememberMode = (mode: TimeMode) => {
    MODE_KEY.set(mode);
  };
function rangeTimes({ mode, date, time, windowS = 0 }: JourneyQuery) {
  const anchor = fromSwiss(date, time);
  const start = mode === 'arr' ? anchor - windowS * 1000 : anchor;
  return { start, end: start + windowS * 1000 };
}
export function whenWords({ mode, date, time, windowS }: JourneyQuery) {
  if (windowS) {
    const { start, end } = rangeTimes({ mode, date, time, windowS });
    return `${mode === 'arr' ? 'Arrive' : 'Leave'} ${swissHm(start)}–${swissHm(end)}${dateValue(start) !== dateValue(end) ? ' +1' : ''}${dateValue(start) === dateValue(nowMs()) ? '' : ' ' + dayLabel(start)}`;
  }
  const noon = date ? fromSwiss(date, '12:00') : NaN,
    day = date && date !== dateValue(nowMs()) && Number.isFinite(noon) ? ' ' + dayLabel(noon) : '';
  return !date && !time
    ? 'Leave now'
    : `${mode === 'arr' ? 'Arrive by' : 'Leave'} ${time || ''}${day}`.replace(/\s+/g, ' ');
}
export function updateWhenChip() {
  byId('whenText').textContent = whenWords(journey.query);
  byId('whenChip').hidden = byId('journeyPrefs').hidden = !journey.dest;
  byId('viaChip').hidden =
    !journey.dest || viasOf(journey.via).length >= MAX_VIAS || (has('via-open') && !pointOf('via'));
}
const setTMode = (m: TimeMode) => (
  (tMode = m),
  tSegBtns().forEach((b) =>
    ((ok) => (b.classList.toggle('active', ok), attr(b, 'aria-pressed', String(ok))))(b.dataset.mode === m),
  )
);
const setTimeOpen = (open: boolean) => (
  [tSheet, tDim].forEach((el) => el.classList.toggle('open', open)),
  attr(tSheet, 'aria-hidden', String(!open)),
  attr(tSheet, 'aria-modal', open ? 'true' : null),
  (tSheet.inert = !open)
);
function showRange() {
  byId('tEndRow').hidden = !tRange.checked;
  for (const button of tSegBtns()) {
    const arrive = button.dataset.mode === 'arr';
    button.textContent = tRange.checked
      ? arrive
        ? 'Arrive between'
        : 'Leave between'
      : arrive
        ? 'Arrive by'
        : 'Depart at';
  }
  byId('tStartLabel').textContent = tRange.checked ? 'From' : 'Time';
  byId('tEndLabel').textContent = tEnd.value && tEnd.value < tTime.value ? 'Until tomorrow' : 'Until';
  tEnd.setCustomValidity(tRange.checked && tEnd.value === tTime.value ? 'Choose a different end time.' : '');
}
function submitTime() {
  if (!tDate.reportValidity() || !tTime.reportValidity()) return;
  const date = tDate.value,
    time = tTime.value;
  if (!tRange.checked) return applyQuery({ mode: tMode, date, time });
  showRange();
  if (!tEnd.reportValidity()) return;
  const endDate = tEnd.value < time ? nextDay(date, 1) : date;
  const windowS = (fromSwiss(endDate, tEnd.value) - fromSwiss(date, time)) / 1000;
  if (!(windowS > 0)) {
    tEnd.setCustomValidity('Choose a later end time.');
    tEnd.reportValidity();
    return;
  }
  applyQuery(
    tMode === 'arr' ? { mode: tMode, date: endDate, time: tEnd.value, windowS } : { mode: tMode, date, time, windowS },
  );
}
function openTimeSheet(mode: TimeMode) {
  if (!journey.dest && !lookIs13()) return;
  setTMode(mode);
  const ref = journey.conn ? (mode === 'arr' ? journey.conn.t1 : journey.conn.t0) : nowMs(),
    sw = journey.query.mode !== mode && !!journey.conn;
  [tDate.value, tTime.value] = [
    sw ? dateValue(ref) : journey.query.date || dateValue(ref),
    sw ? swissHm(ref) : journey.query.time || swissHm(ref),
  ];
  tRange.checked = !!journey.query.windowS;
  if (tRange.checked) {
    const { start, end } = rangeTimes(journey.query);
    [tDate.value, tTime.value, tEnd.value] = [dateValue(start), swissHm(start), swissHm(end)];
  } else tEnd.value = swissHm(fromSwiss(tDate.value, tTime.value) + 3600000);
  showRange();
  KANTE.ready().then(
    (m) => Object.assign(tDate, { min: m?.validFrom || '', max: m?.validTo || '' }),
    () => {},
  );
  setTimeOpen(true);
  if (!madeInert.length)
    madeInert = ([...document.body.children] as HTMLElement[]).filter(
      (el) =>
        el !== tSheet && el !== tDim && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert,
    );
  timeOpener =
    document.activeElement instanceof HTMLElement && document.activeElement !== document.body
      ? document.activeElement
      : null;
  tSheet.querySelector<HTMLButtonElement>('#tSeg button.active')?.focus({ preventScroll: true });
  madeInert.forEach((el) => {
    el.inert = true;
  });
  timeLayer.open();
}
export function closeTimeSheet() {
  timeLayer.closed();
  const had = tSheet.contains(document.activeElement) || document.activeElement === document.body;
  setTimeOpen(false);
  madeInert.forEach((el) => {
    el.inert = false;
  });
  if (had && timeOpener?.isConnected && timeOpener.getClientRects().length) timeOpener.focus({ preventScroll: true });
  [madeInert, timeOpener] = [[], null];
}
const timeLayer = LAYERS.kind('time', { within: ['plan'], close: closeTimeSheet });
export const applyQuery = (q: JourneyQuery) => (
  closeTimeSheet(),
  (journey.join = null),
  (journey.dest || lookIs13()) &&
    (rememberMode((journey.query = { preferences: journey.query.preferences, ...q }).mode),
    planChanged(),
    updateWhenChip(),
    journey.dest ? startJourney(journey.dest, true) : renderSheet())
); // (the new look: a time before there is a destination)
/** (the via's field has the only via; with several, each has a row of its own and the field is for one more) */
export const pointOf = (f: SearchField) =>
  f === 'from' ? searchState.tripStart : f !== 'via' ? journey.dest : viaMore || journey.via?.next ? null : journey.via;
export const setField = (f: SearchField, text: string) =>
  void ((inputs[f].value = text), clears[f].classList.toggle('show', !!text));
let leave: (f: SearchField) => void = () => {};
export function blurSearch() {
  const { held } = searchPage;
  searchPage.held = null;
  FIELDS.forEach((f) => inputs[f].blur());
  if (document.activeElement instanceof HTMLElement && list.contains(document.activeElement))
    document.activeElement.blur();
  if (held && has('searching')) leave(held); // (the page stood without its field in focus)
}
export const closeSearch = () => (list.classList.remove('open'), blurSearch());
const haltSearch = (ta = false, close = false, dropPins = false) => (
  clearTimeout(searchState.debounce),
  searchState.reqId++,
  ta && typeAheadOff(),
  close && closeSearch(),
  dropPins && clearPlacePins()
);
const clearResults = () => Object.assign(searchState, { results: [], partial: false, placeCategory: null, last: null });
const searchLayer = LAYERS.kind('search', { close: () => haltSearch(true, true), stays: true });
const opening = LAYERS.kind('opening-places', {
  close: () => {
    searchState.reqId++;
  },
});
export async function openPlaceSheet(show: (mod: NonNullable<Awaited<ReturnType<typeof loadPlaceSheet>>>) => void) {
  const id = (openingId = ++searchState.reqId);
  opening.open();
  const mod = await loadPlaceSheet();
  if (id === openingId) opening.out();
  if (mod && id === searchState.reqId) show(mod);
}
export const openPlaceResult = (r: SearchResult) => (
  haltSearch(true, true), void openPlaceSheet((mod) => mod.showPlace(r))
);
export const tripLabel = () =>
  ((to) =>
    tripSaid.replaceChildren(
      ...(has('plan-open')
        ? ['Swap start and destination']
        : to
          ? ['Directions to ', nameSpan(to)]
          : ['Choose where the trip starts']),
    ))(placeView.directions?.to);
export function setPlanOpen(onFlag: boolean) {
  if (onFlag && !journey.dest && !planLayer.isOpen()) planLayer.open();
  bodyCls.toggle('plan-open', onFlag);
  tripLabel();
  [inputs.to.placeholder, inputs.from.placeholder] = ['Where to?', userLngLat ? 'Your location' : 'Map centre'];
}
export function setFollowing(onFlag: boolean) {
  if (onFlag === has('following')) return;
  if (!onFlag) followLayer.closed();
  bodyCls.toggle('following', onFlag);
  bodyCls.remove('via-edit');
  keepScreenOn(onFlag);
  onFlag ? closeSearch() : stopFollowCam();
  if (journey.conn) renderHead(true), renderFoot();
  layoutTop();
  if (has('journey-mode')) placeSheet(!onFlag && sheetDetent === 'full' && overSearch() ? 'mid' : sheetDetent, true);
}
const refuseSame = (f: TripField): false => (
  haltSearch(true, true),
  setField(f, pointOf(f)?.title || ''),
  showToast("Start and destination can't be the same"),
  false
);
const syncStartPoint = (r: JourneyDest | null) => (
  (searchState.tripStart = r), setField('from', r ? r.title : ''), startMarker.show(r?.lngLat, r?.title)
);
const finishEnd = (closeB: boolean) => (closeSearch(), closeB && closeBoard(), setPlanOpen(true), setFollowing(false));
export function showDestinationJourney(
  r: JourneyDest,
  quiet?: boolean,
  shared?: SharedJourney,
  again?: { query: JourneyQuery; origin?: JourneyOrigin; restore?: boolean },
): boolean {
  if (sameEnds(r, searchState.tripStart)) return refuseSame('to');
  if (r !== journey.dest && TRIP.look?.keeps()) return false;
  haltSearch(false, false, true);
  const first = !journey.dest;
  journey.join = null;
  if (!again) planChanged();
  journey.query = again ? again.query : shared ? sharedQuery(shared) : journey.query; // (without a trip: empty, or the time of the plan endJourney(true) kept)
  setField('to', (journey.dest = r).title);
  destMarker.show(r.lngLat, r.title);
  finishEnd(!again);
  return (startJourney(r, !!again || !first || !!quiet, again?.origin, shared, again?.restore), true);
}
export function setStart(r: JourneyDest | null, fly?: boolean): boolean {
  if (sameEnds(r, journey.dest)) return refuseSame('from');
  if (TRIP.look?.keeps()) return false;
  haltSearch(false, false, true);
  syncStartPoint(r);
  finishEnd(true);
  journey.origin = null;
  if (journey.join?.asking) [journey.join.asking, journey.query] = [false, journey.join.query];
  planChanged();
  return (
    journey.dest
      ? startJourney(journey.dest, true)
      : r && fly && map.fly({ center: r.lngLat, zoom: Math.max(map.zoom, 15), bearing: 0, pitch: LIES }),
    true
  );
}
export const closeEmptyVia = () => void (!pointOf('via') && ((viaMore = false), showVias()));
/** A field of the new look's search page: `at` changes that via, without it one more is added. */
export function openField(f: SearchField, at = -1) {
  bodyCls.add('searching');
  viaAt = f === 'via' ? at : -1;
  if (f === 'via') {
    viaMore = at < 0 && !!journey.via;
    showVias();
    bodyCls.add('via-open');
  }
  setField(f, '');
  document.activeElement === inputs[f] ? render() : inputs[f].focus({ preventScroll: true });
}
const fillStay = (select: HTMLSelectElement, text: HTMLElement, stayS: number) => {
  select.querySelector('option[data-own]')?.remove();
  select.value = String(stayS);
  if (select.selectedIndex < 0)
    ((o) => ((o.dataset.own = ''), select.add(o)))(new Option(kDur(stayS), String(stayS), true, true));
  text.textContent = stayS ? `Stay ${kDur(stayS)}` : 'No stay';
};
let viaRows: HTMLElement[] = [];
/** One of several vias: the arrow changes places with the one above (the first: below), a tap on its name or stay sets the stay. */
function viaRowOf(via: JourneyVia, i: number, all: JourneyVia[]): HTMLElement {
  const move = toks.via.cloneNode(true) as HTMLButtonElement,
    clear = clears.via.cloneNode(true) as HTMLButtonElement,
    select = document.createElement('select');
  // (its words written anew, not copied: on the page they may be translated already)
  select.append(
    ...[...viaStay.options]
      .filter((o) => !o.dataset.own)
      .map((o) => new Option(+o.value ? kDur(+o.value) : 'No stay', o.value)),
  );
  attr(select, 'aria-label', 'Minimum stay at the via stop');
  attr(clear, 'aria-label', 'Remove the via stop');
  const name = nameSpan(via.title),
    stay = h('small'),
    j = i ? i - 1 : 1;
  const change = (vias: JourneyVia[], at = -1, sel = '') => (
    setVia(chainVias(vias)),
    journey.dest || viaDropped(journey.via),
    (viaRows[at]?.querySelector<HTMLElement>(sel) ?? byId('viaChip')).focus({ preventScroll: true })
  );
  attr(stay, 'aria-hidden', 'true');
  name.id = `viaName${i}`;
  move.className = 'pin-tok';
  move.disabled = all.length < 2;
  attr(move, 'aria-label', 'Via stop');
  if (!move.disabled) {
    move.innerHTML = `<span class="${i ? 'up' : 'down'}">${icon('up')}</span>`;
    attr(move, 'aria-label', i ? 'Move the via stop up' : 'Move the via stop down');
  }
  fillStay(select, stay, via.stayS);
  for (const [k, el] of [move, select, clear].entries())
    (el.id = `via${i}-${k}`), attr(el, 'aria-labelledby', `${el.id} ${name.id}`);
  on(move, 'click', () =>
    change(
      all.map((v, k) => (k === i ? all[j] : k === j ? via : v)),
      j,
      '.pin-tok',
    ),
  );
  on(select, 'change', () =>
    change(
      all.map((v) => (v === via ? { ...v, stayS: +select.value } : v)),
      i,
      'select',
    ),
  );
  on(clear, 'click', () => (all.length > 1 ? change(all.filter((v) => v !== via)) : dropVia()));
  return h('div', 'trip-row via-stop', move, h('label', 'via-name', name, stay, select), clear);
}
export function showVias() {
  const vias = viasOf(journey.via),
    one = pointOf('via') as JourneyVia | null;
  setField('via', one ? one.title : '');
  bodyCls.toggle('via-open', !!one || viaMore);
  fillStay(viaStay, byId('viaStayText'), one ? one.stayS : 0);
  viaStay.closest('label')!.hidden = !one;
  viaRows.forEach((el) => el.remove());
  viaRows = one ? [] : vias.map(viaRowOf);
  if (viaRows.length) inputs.via.closest('.trip-row')!.before(...viaRows);
  syncViaPins();
  updateWhenChip();
}
/** The vias' pins: none where the trip gets on or off anyway (that stop has its mark), or on the pin of an end. */
export function syncViaPins() {
  const vias = viasOf(journey.via),
    ends = [searchState.tripStart, journey.dest],
    steps = journey.conn && !journey.conn.viaLeftOut ? journey.steps : [];
  viaMarkers.forEach((m, i) =>
    m.show(
      vias[i] && !viaVisit(steps, vias[i])?.host && !ends.some((e) => sameEnds(e, vias[i])) ? vias[i].lngLat : null,
      vias[i]?.title,
    ),
  );
}
// (an end of the trip, or a via on the map: what it is)
transitTaps.endpoint = ({ id }) => {
  const place =
    id === 'start' ? searchState.tripStart : id === 'end' ? journey.dest : viasOf(journey.via)[+id.replace('via', '')];
  if (place) openPlaceResult({ kind: 'other', subtitle: '', ...place } as SearchResult);
};
/** So many of the vias look done with, from the first. */
const viasBehind = () => lastView()?.been ?? 0;
/** One of the vias goes to another place, and keeps its stay; false: it is behind you. */
export function moveVia(i: number, v: Omit<JourneyVia, 'stayS'>): boolean {
  const vias = viasOf(journey.via);
  if (!vias[i] || i < viasBehind()) return false;
  return setVia(chainVias(vias.map((x, j) => (j === i ? { ...v, stayS: x.stayS } : x))));
}
/** A via picked in the field or on the map: in place of the one in the field, or after those there are (`more`: after them anyway). */
export function putVia(v: JourneyVia, more = false) {
  const vias = viasOf(journey.via),
    at = more ? null : (pointOf('via') as JourneyVia | null);
  if (!more && viaAt >= 0 && vias.length > 1 && vias[viaAt])
    return void setVia(chainVias(vias.map((x, i) => (i === viaAt ? { ...v, stayS: x.stayS } : x))));
  if (at) return void setVia({ ...v, stayS: at.stayS });
  const been = viasBehind(); // (one you rode past is not gone back to for the new one)
  if (vias.length - been >= MAX_VIAS) return;
  setVia(chainVias([...vias.slice(been), v]));
  if (been)
    showToast(
      [
        {
          asIs: vias
            .slice(0, been)
            .map((x) => x.title)
            .join(', '),
        },
        'is behind you, so it was taken off the trip.',
      ],
      6000,
    );
}
export function setVia(v: JourneyVia | null, plan = true): true {
  const was = journey.via;
  if (plan) journey.join = null;
  [journey.via, viaMore, viaAt] = [v, false, -1];
  showVias();
  if (plan) bodyCls.remove('via-edit');
  const origin = journey.origin?.query && viasKept(v, was) ? journey.origin : undefined;
  return (
    plan && (planChanged(), journey.dest && !replanVia(was, origin) && startJourney(journey.dest, true, origin)), true
  );
}
/** ('via-edit': under way the fields of a via you have stay, also for its stay, until it is planned or you tap elsewhere) */
export const openVia = () => (
  bodyCls.add('via-open', journey.via ? 'via-edit' : 'searching'), updateWhenChip(), journey.via || inputs.via.focus()
);
/** The vias that the rules leave, each with what is left of its stay. */
export function viasLeft(left: FollowWire.Stay[]) {
  const all = viasOf(journey.via),
    isAll = left.length === all.length && left.every(({ n, stayS }, k) => n === k && stayS === all[n].stayS);
  return isAll ? journey.via : chainVias(left.map(({ n, stayS }) => ({ ...all[n], stayS: Math.round(stayS) })));
}
/** The trip has only these vias from now on. Nothing is planned for it. */
export function goOnBy(via: JourneyVia | null) {
  if (via === journey.via) return;
  setVia(via, false);
  bodyCls.remove('via-edit');
  viaDropped(via);
  renderSheet();
}
/** Takes the first via away. */
export function dropVia() {
  const was = journey.via,
    rest = was?.next ?? null;
  setVia(rest, false);
  bodyCls.remove('via-edit');
  if (journey.dest && replanVia(was, journey.origin?.query ? journey.origin : undefined)) return; // (it may come back with the journey)
  viaDropped(rest);
  renderSheet();
  setVia(rest);
}
export function choose(r: SearchResult, field = searchState.field) {
  haltSearch(true);
  if (field === 'via') {
    putVia({ title: r.title, subtitle: r.subtitle, lngLat: r.lngLat, kanteId: r.kanteId, origin: r.origin, stayS: 0 });
    return closeSearch();
  }
  if (!saveChoice(r) && (field === 'from' ? setStart(r, true) : showDestinationJourney(r))) rememberChoice(r);
}
/** False: a journey that is followed is kept. */
export const startHere = (): boolean =>
  !TRIP.look?.keeps() &&
  (Object.assign(journey, { origin: null, query: emptyQuery() }),
  setVia(null, false),
  searchState.tripStart && syncStartPoint(null),
  true);
export function chooseTrip(from: JourneyDest, to: JourneyDest, shared?: SharedJourney, saved?: boolean): boolean {
  if (sameEnds(from, to)) return refuseSame('to');
  if (TRIP.look?.keeps()) return false;
  haltSearch(true, false, true);
  syncStartPoint(from);
  setVia(shared?.via ?? null, false);
  journey.query = emptyQuery();
  const taken = showDestinationJourney(
    to,
    !!shared,
    shared,
    saved && shared ? { query: sharedQuery(shared), restore: true } : undefined,
  );
  return (!shared && rememberTrip(), taken);
}
export const select = (i: number) => {
  if (searchState.results[i]) choose(searchState.results[i]);
};
function swapEnds() {
  const a = searchState.tripStart,
    b = journey.dest,
    { req } = journey;
  if (a) return swapNow();
  if (b)
    onceHere(() => {
      if (!searchState.tripStart && journey.dest === b && journey.req === req) swapNow();
    });
}
function swapNow() {
  const a = searchState.tripStart,
    b = journey.dest,
    here = hereLately(),
    was = keptOrigin(journey.origin);
  if (!a && b && !was && !here) return (endJourney(true), setStart(b), inputs.to.focus());
  const o = planOrigin(b && was, null, here, () => map.center, fixTime());
  const dest = a || { title: o.label, subtitle: '', kind: 'address', origin: 'pin', lngLat: o.ll };
  if (sameEnds(dest, b)) return void refuseSame('to');
  syncStartPoint(b || null);
  if (journey.via?.next) setVia(chainVias(viasOf(journey.via).reverse()), false);
  showDestinationJourney(dest, true);
  rememberTrip();
}
export function start() {
  for (const [id, fn] of [
    ['whenChip', () => openTimeSheet(journey.query.date || journey.query.time ? journey.query.mode : MODE_KEY.get())],
    ['journeyPrefs', () => SETTINGS.open('setAccessHead')],
    ['jDepBtn', () => openTimeSheet('dep')],
    ['jArrBtn', () => openTimeSheet('arr')],
    ['tNow', () => applyQuery(emptyQuery())],
    ['tDone', submitTime],
    [
      'tripBtn',
      () => (has('plan-open') ? swapEnds() : placeView.directions ? placeView.directions.go() : setPlanOpen(true)),
    ],
    ['tripClose', () => endJourney()],
    ['jEdit', () => (TRIP.look?.leave() ? 0 : endFollowing())],
    ['tDim', closeTimeSheet],
    ['viaChip', () => (journey.via ? ((viaMore = true), showVias(), inputs.via.focus()) : openVia())],
  ] as [string, () => void][])
    on(byId(id), 'click', fn);
  on(document, 'pointerdown', (e) => !inEl(wrap, e.target) && bodyCls.remove('via-edit'));
  on(tRange, 'change', () => {
    if (tRange.checked && !journey.query.windowS && tTime.value && tDate.value)
      tEnd.value = swissHm(fromSwiss(tDate.value, tTime.value) + 3600000);
    showRange();
  });
  for (const input of [tTime, tEnd, tDate]) on(input, 'input', showRange);
  tSegBtns().forEach((b) => on(b, 'click', () => setTMode(b.dataset.mode as TimeMode)));
  on<KeyboardEvent>(tSheet, 'keydown', (e) => e.key === 'Escape' && (e.preventDefault(), closeTimeSheet()));
  if (window.ResizeObserver)
    ((ro) => [form, jPillEl].forEach((el) => ro.observe(el)))(
      new ResizeObserver(() => (layoutTop(), has('journey-mode') && placeSheet(sheetDetent, true))),
    );
  layoutTop();
  const viaRow = inputs.via.closest('.trip-row')!,
    pinning = () => toks.via.classList.contains('armed') || has('pin-dragging');
  const leaveField = (leave = (f: SearchField, to?: EventTarget | null) => {
    if (searchPage.held && searchPage.stays?.(f, to ?? null)) return;
    searchPage.held = null;
    const closed = () => (searchLayer.closed(), (filled.field = null));
    document.hasFocus()
      ? closed()
      : on(window, 'focus', () => !FIELDS.some((g) => document.activeElement === inputs[g]) && closed(), {
          once: true,
        });
    list.classList.remove('open');
    bodyCls.remove('searching');
    endSetting();
    if (pins && pins.field === f) return;
    const p = pointOf(f);
    if (p || (f === 'from' && journey.dest)) setField(f, p ? p.title : '');
    else if (f === 'via' && !inEl(viaRow, to ?? null) && !pinning()) closeEmptyVia();
  });
  on<FocusEvent>(
    list,
    'focusout',
    (e) =>
      !inEl(list, e.relatedTarget) &&
      !FIELDS.some((g) => inputs[g] === e.relatedTarget) &&
      leaveField(searchState.field),
  );
  const clearPopups = () => (setMenu(false), armPin(null), pinMenu.remove());
  for (const f of FIELDS) {
    const input = inputs[f],
      activate = () => ((searchState.field = f), clearTimeout(searchState.debounce), clearPlacePins());
    on<InputEvent>(input, 'input', (e) => {
      const text = input.value.trim();
      activate();
      clears[f].classList.toggle('show', !!input.value);
      // Invalidate immediately, including a delete/retype of the previous query during debounce.
      searchState.reqId++;
      searchState.last = null;
      const plan = beginSearch(text, { kept: searchKept(text) });
      if (!plan) return (clearResults(), render(), void search(text));
      if (!plan.active) return (haltSearch(true), clearResults(), render());
      searchState.debounce = setTimeout(() => search(text), plan.delay);
      if (!e.isComposing && f !== 'via') typeAhead(text, f);
    });
    on(input, 'focus', () => {
      searchLayer.open();
      if (journey.join?.asking) journey.join = null; // left without a start: joinTrip() sets it after its own focus
      searchState.field = f;
      if (searchPage.stays) searchPage.held = f;
      bodyCls.add('searching');
      clearPopups();
      loadPlaces();
      KANTE.load();
      const p = pointOf(f),
        val = input.value.trim();
      if (
        (p && input.value === p.title) ||
        (f === 'to' && searchState.category && input.value === searchState.category.label)
      )
        input.select(), list.classList.remove('open');
      else if (!val) render();
      else if (searchState.last?.field === f && searchState.last.text === val)
        searchState.partial && navigator.onLine !== false ? void search(val) : render();
      else list.classList.remove('open');
    });
    on<FocusEvent>(input, 'blur', (e) => !inEl(list, e.relatedTarget) && leaveField(f, e.relatedTarget));
    on(clears[f], 'pointerdown', (e) => e.preventDefault());
    if (f === 'via')
      [clears.via, toks.via].forEach((b) =>
        on<FocusEvent>(b, 'blur', (e) => !pinning() && !inEl(viaRow, e.relatedTarget) && closeEmptyVia()),
      );
    on(clears[f], 'click', () => {
      activate();
      clearResults();
      haltSearch(true);
      if (f === 'via') return (pointOf('via') ? dropVia() : closeEmptyVia(), input.blur());
      if (!settingRole() && !(f === 'to' && journey.dest) && f === 'from' && searchState.tripStart) setStart(null);
      setField(f, '');
      render();
      input.focus();
    });
  }
  on(form, 'submit', async (e) => {
    e.preventDefault();
    const field = searchState.field,
      text = inputs[field].value.trim();
    if (!text) return;
    const assigning = !!settingRole(),
      typed = field === 'to' && !assigning ? categoryForText(text) : null;
    const waiting = beginSearch(text)?.active && !(searchState.last?.field === field && searchState.last.text === text);
    const choice = (pending: boolean) =>
      selection({
        field,
        assigning,
        waiting: pending,
        category: !!typed,
        first: !!searchState.results[0],
        place: !!searchState.results[0] && isPlaceResult(searchState.results[0]),
        places: searchState.results.filter(isPlaceResult).length,
        recent: !pending && pickTypedHistory(false),
      })?.action;
    let action = choice(!!waiting);
    if (action === 'wait') {
      clearTimeout(searchState.debounce);
      const done = search(text),
        id = searchState.reqId;
      if (
        !(await done) ||
        !searchLayer.isOpen() ||
        !response(id, searchState.reqId, field + text, searchState.field + inputs[searchState.field].value.trim())
          ?.accept
      )
        return;
      action = choice(false);
    }
    switch (action) {
      case 'category':
        if (typed) enterCategory(typed);
        break;
      case 'recent':
        pickTypedHistory();
        break;
      case 'map':
        void showPlacesOnMap();
        break;
      case 'card':
        openPlaceResult(searchState.results[0]);
        break;
      case 'choose':
        select(0);
        break;
    }
  });
  on(viaStay, 'change', () => journey.via && setVia({ ...journey.via, stayS: +viaStay.value }));
  const dismissUi = () => (blurSearch(), setMenu(false));
  map.hear('starts', ({ hand }) => (userMove = !!hand) && dismissUi());
  map.hear('rests', () => {
    if (userMove && (pins || (searchState.category && !searchState.category.enter))) areaChip.hidden = false;
  });
  on(map.face, 'pointerdown', dismissUi);
}
