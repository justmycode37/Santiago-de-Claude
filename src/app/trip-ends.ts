// Trip origin/destination fields, search form lifecycle, and following-mode transitions.
import { map } from './map.ts';
import { root } from '../theme.ts';
import { setMenu } from './menu.ts';
import { userLngLat } from './location.ts';
import { FIELDS, clears, destMarker, form, inputs, isPlaceResult, list, startMarker, wrap, type SearchResult, type TripField } from './search.ts';
import { search, searchKept, typeAhead, typeAheadOff } from './search-places.ts';
import { areaChip, clearPlacePins, filled, loadPlaceSheet, pins, render, showPlacesOnMap } from './search-pins.ts';
import { armPin, pinMenu } from './pins.ts';
import { closeBoard } from './platforms.ts';
import { categoryForText, enterCategory } from './categories.ts';
import { loadPlaces } from './map-places.ts';
import { overSearch, placeSheet, sheetDetent } from './sheet.ts';
import { renderFoot, renderHead } from './sheet-content.ts';
import { startJourney } from './pill.ts';
import { endJourney } from './routing.ts';
import { stopFollowCam } from './follow-cam.ts';
import { pickTypedHistory, rememberChoice, rememberTrip } from './search-history-ui.ts';
import { endSetting, saveChoice, settingRole } from './saved-places-ui.ts';
import { journey, placeView, planOrigin, searchState, type JourneyDest, type JourneyOrigin } from './state.ts';
import { sharedQuery, type SharedJourney } from '../shared-journey.ts';
import { LAYERS } from '../layers.ts';
import { followLayer } from './journey-nav.ts';
import type { JourneyQuery } from './time-picker.ts';
import { showToast } from '../toast.ts';
import { distKm } from '../geo.ts';
import { keepScreenOn } from './wake-lock.ts';
import { KANTE } from '../engine.ts';
import { planChanged } from './journey-copy.ts';
import { cancelReminders, startedFollowing } from './trip-reminders.ts';

const tripBtn = document.getElementById('tripBtn')!;
const jPillEl = document.getElementById('jPill')!;
const SAME_M = 25;
let userMove = false;

export const pointOf = (f: TripField) => (f === 'from' ? searchState.tripStart : journey.dest);

export function setField(f: TripField, text: string) {
  inputs[f].value = text;
  clears[f].classList.toggle('show', !!text);
}

export function blurSearch() {
  for (const f of FIELDS) inputs[f].blur();
  if (document.activeElement instanceof HTMLElement && list.contains(document.activeElement)) document.activeElement.blur();
}

export function closeSearch() {
  list.classList.remove('open');
  blurSearch();
}

const searchLayer = LAYERS.kind('search', { close: closeSearch, stays: true });
const planOpen = () => document.body.classList.contains('plan-open');

export function tripLabel() {
  const to = placeView.directions?.to;
  tripBtn.setAttribute('aria-label', planOpen() ? 'Swap start and destination' : to ? `Directions to ${to}` : 'Choose where the trip starts');
}

export function setPlanOpen(on: boolean) {
  document.body.classList.toggle('plan-open', on);
  tripLabel();
  inputs.to.placeholder = on ? 'Where to?' : 'Search places';
  inputs.from.placeholder = userLngLat ? 'Your location' : 'Map centre';
}

export function setFollowing(on: boolean) {
  if (on === document.body.classList.contains('following')) return;
  if (!on) followLayer.closed();
  document.body.classList.toggle('following', on);
  keepScreenOn(on);
  if (on) { closeSearch(); startedFollowing(); }
  else { stopFollowCam(); cancelReminders(false); }
  if (journey.conn) { renderHead(true); renderFoot(); }
  layoutTop();
  if (document.body.classList.contains('journey-mode')) {
    placeSheet(!on && sheetDetent === 'full' && overSearch() ? 'mid' : sheetDetent, true);
  }
}

export function topUiBottom() {
  const cls = document.body.classList;
  const fc = cls.contains('vehicle-following') && !cls.contains('following') ? document.querySelector<HTMLElement>('.follow-card') : null;
  return Math.max(
    form.offsetHeight ? wrap.offsetTop + form.offsetTop + form.offsetHeight : 0,
    jPillEl.offsetHeight ? jPillEl.offsetTop + jPillEl.offsetHeight : 0,
    fc?.offsetHeight ? fc.offsetTop + fc.offsetHeight : 0,
  );
}

export function layoutTop() {
  root.style.setProperty('--top-ui', `${topUiBottom()}px`);
}

export function sameEnds(a: JourneyDest | null | undefined, b: JourneyDest | null | undefined) {
  return !!a && !!b && ((!!a.kanteId && a.kanteId === b.kanteId) || distKm(a.lngLat, b.lngLat) * 1000 < SAME_M);
}

function searchDone() {
  clearTimeout(searchState.debounce);
  searchState.reqId++;
  typeAheadOff();
}

function clearResults() {
  searchState.results = [];
  searchState.partial = false;
  searchState.placeCategory = null;
  searchState.last = null;
}

function refuseSame(f: TripField) {
  searchDone();
  closeSearch();
  setField(f, pointOf(f)?.title || '');
  showToast("Start and destination can't be the same");
}

function syncStartPoint(r: JourneyDest | null) {
  searchState.tripStart = r;
  setField('from', r ? r.title : '');
  if (r) startMarker.setLngLat(r.lngLat).addTo(map);
  else startMarker.remove();
}

export function showDestinationJourney(
  r: JourneyDest,
  quiet?: boolean,
  shared?: SharedJourney,
  again?: { query: JourneyQuery; origin?: JourneyOrigin; restore?: boolean },
): boolean {
  if (sameEnds(r, searchState.tripStart)) { refuseSame('to'); return false; }
  clearTimeout(searchState.debounce);
  searchState.reqId++;
  const first = !journey.dest;
  if (!again) planChanged();
  if (again) journey.query = again.query;
  else if (shared) journey.query = sharedQuery(shared);
  else if (first) journey.query = { mode: 'dep', date: '', time: '' };
  clearPlacePins();
  journey.dest = r;
  setField('to', r.title);
  closeSearch();
  if (!again) closeBoard();
  destMarker.setLngLat(r.lngLat).addTo(map);
  setPlanOpen(true);
  setFollowing(false);
  startJourney(r, !!again || !first || !!quiet, again?.origin, shared, again?.restore);
  return true;
}

export function setStart(r: JourneyDest | null, fly?: boolean): boolean {
  if (sameEnds(r, journey.dest)) { refuseSame('from'); return false; }
  clearTimeout(searchState.debounce);
  searchState.reqId++;
  clearPlacePins();
  syncStartPoint(r);
  closeSearch();
  closeBoard();
  setPlanOpen(true);
  setFollowing(false);
  journey.origin = null;
  planChanged();
  if (journey.dest) startJourney(journey.dest, true);
  else if (r && fly) map.flyTo({ center: r.lngLat, zoom: Math.max(map.getZoom(), 15), bearing: 0, pitch: 0, speed: 1.4 });
  return true;
}

export function choose(r: SearchResult, field = searchState.field) {
  searchDone();
  if (saveChoice(r)) return;
  const taken = field === 'from' ? setStart(r, true) : showDestinationJourney(r);
  if (taken) rememberChoice(r);
}

export function startHere() {
  journey.origin = null;
  journey.query = { mode: 'dep', date: '', time: '' };
  if (searchState.tripStart) syncStartPoint(null);
}

export function chooseTrip(from: JourneyDest, to: JourneyDest, shared?: SharedJourney, saved?: boolean): boolean {
  if (sameEnds(from, to)) { refuseSame('to'); return false; }
  searchDone();
  clearPlacePins();
  syncStartPoint(from);
  journey.query = { mode: 'dep', date: '', time: '' };
  const taken = showDestinationJourney(to, !!shared, shared, saved && shared ? { query: sharedQuery(shared), restore: true } : undefined);
  if (!shared) rememberTrip();
  return taken;
}

export function select(i: number) {
  const r = searchState.results[i];
  if (r) choose(r);
}

function swapEnds() {
  const a = searchState.tripStart;
  const b = journey.dest;
  if (!a && !b) return;
  if (!a && b && !journey.origin && !userLngLat) {
    endJourney(true);
    setStart(b);
    inputs.to.focus();
    return;
  }
  const o = planOrigin(b && journey.origin, null, userLngLat, () => map.getCenter().toArray());
  const dest = a || { title: o.label, subtitle: '', kind: 'address', origin: 'pin', lngLat: o.ll };
  if (sameEnds(dest, b)) { refuseSame('to'); return; }
  syncStartPoint(b || null);
  showDestinationJourney(dest, true);
  rememberTrip();
}

export function start() {
  if (window.ResizeObserver) {
    new ResizeObserver(() => {
      layoutTop();
      if (document.body.classList.contains('journey-mode')) placeSheet(sheetDetent, false);
    }).observe(form);
  }
  layoutTop();

  const leaveField = (f: TripField) => {
    const closed = () => { searchLayer.closed(); filled.field = null; };
    if (document.hasFocus()) closed();
    else addEventListener('focus', () => { if (!FIELDS.some((g) => document.activeElement === inputs[g])) closed(); }, { once: true });
    list.classList.remove('open');
    document.body.classList.remove('searching');
    endSetting();
    if (pins && pins.field === f) return;
    const p = pointOf(f);
    if (p) setField(f, p.title);
    else if (f === 'from' && journey.dest) setField(f, '');
  };

  list.addEventListener('focusout', (e) => {
    const to = e.relatedTarget;
    if (to instanceof Node && (list.contains(to) || FIELDS.some((g) => inputs[g] === to))) return;
    leaveField(searchState.field);
  });

  for (const f of FIELDS) {
    const input = inputs[f];
    input.addEventListener('input', (e) => {
      searchState.field = f;
      const text = input.value.trim();
      clears[f].classList.toggle('show', !!input.value);
      clearTimeout(searchState.debounce);
      clearPlacePins();
      if (text.length < 2) {
        typeAheadOff();
        searchState.reqId++;
        clearResults();
        render();
        return;
      }
      searchState.debounce = setTimeout(() => search(text), searchKept(text) ? 60 : 200);
      if (!(e as InputEvent).isComposing) typeAhead(text, f);
    });

    input.addEventListener('focus', () => {
      searchLayer.open();
      searchState.field = f;
      document.body.classList.add('searching');
      setMenu(false);
      armPin(null);
      pinMenu.remove();
      loadPlaces();
      KANTE.load();
      const p = pointOf(f);
      const val = input.value.trim();
      if ((p && input.value === p.title) || (f === 'to' && searchState.category && input.value === searchState.category.label)) {
        input.select();
        list.classList.remove('open');
      } else if (!val) {
        render();
      } else if (searchState.last?.field === f && searchState.last.text === val) {
        if (searchState.partial && navigator.onLine !== false) void search(val);
        else render();
      } else {
        list.classList.remove('open');
      }
    });

    input.addEventListener('blur', (e) => {
      if (e.relatedTarget instanceof Node && list.contains(e.relatedTarget)) return;
      leaveField(f);
    });

    clears[f].addEventListener('pointerdown', (e) => e.preventDefault());
    clears[f].addEventListener('click', () => {
      searchState.field = f;
      clearResults();
      searchDone();
      clearPlacePins();
      if (!settingRole() && !(f === 'to' && journey.dest) && f === 'from' && searchState.tripStart) setStart(null);
      setField(f, '');
      render();
      input.focus();
    });
  }

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const field = searchState.field;
    const text = inputs[field].value.trim();
    if (text.length >= 2 && !(searchState.last?.field === field && searchState.last.text === text) && !(field === 'to' && categoryForText(text))) {
      clearTimeout(searchState.debounce);
      await search(text);
      if (searchState.field !== field || inputs[field].value.trim() !== text) return;
    }
    const setting = !!settingRole();
    if (setting && !inputs[searchState.field].value.trim()) return;
    const to = searchState.field === 'to' && !setting;
    const typed = to ? categoryForText(inputs.to.value) : null;
    const first = searchState.results[0];
    const places = searchState.results.filter(isPlaceResult).length;
    if (typed) enterCategory(typed);
    else if (pickTypedHistory()) return;
    else if ((to && first && isPlaceResult(first) && places >= 2) || (!to && !setting && searchState.placeCategory && places >= 2)) showPlacesOnMap();
    else if (to && first && isPlaceResult(first)) {
      searchDone();
      const id = searchState.reqId;
      closeSearch();
      loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(first); });
    } else if (first) {
      select(0);
    }
  });

  tripBtn.addEventListener('click', () => {
    if (planOpen()) swapEnds();
    else if (placeView.directions) placeView.directions.go();
    else setPlanOpen(true);
  });
  document.getElementById('tripClose')!.addEventListener('click', () => endJourney());
  document.getElementById('jEdit')!.addEventListener('click', () => setFollowing(false));

  const dismissUi = () => { blurSearch(); setMenu(false); };
  map.on('movestart', (e) => {
    userMove = !!e.originalEvent;
    if (userMove) dismissUi();
  });
  map.on('moveend', () => {
    if (userMove && (pins || (searchState.category && !searchState.category.enter))) areaChip.hidden = false;
  });
  map.on('mousedown', dismissUi);
  map.on('touchstart', dismissUi);
}
