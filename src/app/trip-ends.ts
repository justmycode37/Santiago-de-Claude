// ---- The two ends of the trip ----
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
import { followLayer, planLayer } from './journey-nav.ts';
import type { JourneyQuery } from './time-picker.ts';
import { showToast } from '../toast.ts';
import { distKm } from '../geo.ts';
import { keepScreenOn } from './wake-lock.ts';
import { KANTE } from '../engine.ts';
import { planChanged } from './journey-copy.ts';
import { cancelReminders, startedFollowing } from './trip-reminders.ts';
export const pointOf = (f: TripField) => (f === 'from' ? searchState.tripStart : journey.dest);
export function setField(f: TripField, text: string) {
  inputs[f].value = text;
  clears[f].classList.toggle('show', !!text);
}
export function blurSearch() {
  for (const f of FIELDS) inputs[f].blur();
  // a screen reader's focus on a button in the list (see leaveField()): it goes too, and the search with it
  if (document.activeElement instanceof HTMLElement && list.contains(document.activeElement)) document.activeElement.blur();
}
export function closeSearch() { list.classList.remove('open'); blurSearch(); }
// Typing in either field is a layer (src/layers.ts): Back closes the keyboard (Android's own first Back) and then the
// search. It stays open when the journey under it ends because its destination is being typed anew.
const searchLayer = LAYERS.kind('search', { close: () => { searchDone(); closeSearch(); }, stays: true });

// The first pick may need to download the sheet. Keep the search's
// history slot until the card or list can replace it, so Back cancels
// the pick even on a cold start.
let openingId = 0;
const opening = LAYERS.kind('opening-places', { close: () => { searchState.reqId++; } });
export async function openPlaceSheet(show: (mod: NonNullable<Awaited<ReturnType<typeof loadPlaceSheet>>>) => void) {
  const id = ++searchState.reqId;
  opening.open();
  openingId = id;
  const mod = await loadPlaceSheet();
  if (id === openingId) opening.out();
  if (mod && id === searchState.reqId) show(mod);
}
export function openPlaceResult(r: SearchResult) {
  clearTimeout(searchState.debounce);
  typeAheadOff();
  closeSearch();
  void openPlaceSheet(mod => mod.showPlace(r));
}

// The card: one pill while you are only looking around; the start row shows once a trip is being planned
const tripBtn = document.getElementById('tripBtn')!;
const planOpen = () => document.body.classList.contains('plan-open');
/** ↱'s name: what a tap on it does now. */
export function tripLabel() {
  const to = placeView.directions && placeView.directions.to;
  tripBtn.setAttribute('aria-label', planOpen() ? 'Swap start and destination' : to ? `Directions to ${to}` : 'Choose where the trip starts');
}
export function setPlanOpen(on: boolean) {
  // The two-field planner can be open before there is a destination.
  // Use the same history entry when the draft becomes a real journey.
  if (on && !journey.dest && !planLayer.isOpen()) planLayer.open();
  document.body.classList.toggle('plan-open', on);
  tripLabel();
  inputs.to.placeholder = 'Where to?';
  inputs.from.placeholder = userLngLat ? 'Your location' : 'Map centre';
}
// Under way (after Start): the card folds into the progress pill. Changing either end brings it back.
export function setFollowing(on: boolean) {
  if (on === document.body.classList.contains('following')) return;
  if (!on) followLayer.closed(); // Back: the card again (journey-nav.ts)
  document.body.classList.toggle('following', on);
  keepScreenOn(on); // the screen stays on while you follow the journey
  if (on) { closeSearch(); startedFollowing(); } // (on your way: no reminder to leave; the trip on the lock screen)
  else { stopFollowCam(); cancelReminders(false); } // north up and flat again; no more reminders of your stops
  if (journey.conn) { renderHead(true); renderFoot(); } // Start has done its work; the pill has the times
  layoutTop();
  // (back from under way, held sideways: a raised sheet would now cover the card that was asked for)
  if (document.body.classList.contains('journey-mode')) placeSheet(!on && sheetDetent === 'full' && overSearch() ? 'mid' : sheetDetent, true);
}
// Bottom edge of what is at the top of the screen: the search card, or the progress pill once under way.
// (Their boxes, not their rectangles on screen: the pill slides in.)
const jPillEl = document.getElementById('jPill')!;
// Following a vehicle while planning, its card at the top takes the search card's place (vehicle-follow.ts); under way
// it stands below the pill, which is then what counts (the card is placed by --top-ui itself, so it must not count then).
export function topUiBottom() {
  const cls = document.body.classList;
  const fc = cls.contains('vehicle-following') && !cls.contains('following') ? document.querySelector<HTMLElement>('.follow-card') : null;
  if (cls.contains('home-open') && !cls.contains('searching') && !cls.contains('plan-open')) return 0;
  return Math.max(form.offsetHeight ? wrap.offsetTop + form.offsetTop + form.offsetHeight : 0,
    jPillEl.offsetHeight ? jPillEl.offsetTop + jPillEl.offsetHeight : 0,
    fc && fc.offsetHeight ? fc.offsetTop + fc.offsetHeight : 0);
}
export function layoutTop() { root.style.setProperty('--top-ui', topUiBottom() + 'px'); }

// The same place at both ends makes no trip: the same stop or place of the engine, or two points a few metres apart
const SAME_M = 25;
export function sameEnds(a: JourneyDest | null | undefined, b: JourneyDest | null | undefined) {
  return !!a && !!b && ((!!a.kanteId && a.kanteId === b.kanteId) || distKm(a.lngLat, b.lngLat) * 1000 < SAME_M);
}
// …so choosing it is refused: the field goes back to what it was
function refuseSame(f: TripField) {
  searchDone();
  closeSearch();
  const p = pointOf(f);
  setField(f, p ? p.title : '');
  showToast("Start and destination can't be the same");
}

// A destination has been chosen (a result, a place on the map, an event, a dropped pin): plan the trip there.
// quiet: the camera stays where it is until the trip is found (you have just put the pin there yourself)
// again: the trip of a history entry planned again (a reload: journey-nav.ts), at its time, from where it was planned,
// and `shared` (restore) the journey that was open in it
// false: not taken (it is where the trip starts).
export function showDestinationJourney(r: JourneyDest, quiet?: boolean, shared?: SharedJourney,
  again?: { query: JourneyQuery; origin?: JourneyOrigin; restore?: boolean }): boolean {
  if (sameEnds(r, searchState.tripStart)) { refuseSame('to'); return false; }
  clearTimeout(searchState.debounce);
  searchState.reqId++; // a list of places still on its way does not replace the trip
  const first = !journey.dest;
  if (!again) planChanged(); // (another trip, not the one opened again: journey-copy.ts)
  if (again) journey.query = again.query;
  else if (shared) journey.query = sharedQuery(shared);
  else if (first) journey.query = { mode: 'dep', date: '', time: '' };
  clearPlacePins();
  journey.dest = r;
  setField('to', r.title);
  closeSearch();
  // a stop's board left open would stand over the trip, at a stop the map has left (not as a trip is opened again: a
  // reload's, planned once you are located, must not close the board the widget has opened meanwhile). After the
  // search has closed: under it, the board's layer would stay in the history below the trip's (layers.ts
  // popupLayer()), and a reload or the Android app started again would not open the trip
  if (!again) closeBoard();
  destMarker.setLngLat(r.lngLat).addTo(map);
  setPlanOpen(true);
  setFollowing(false);
  startJourney(r, !!again || !first || !!quiet, again && again.origin, shared, again && again.restore);
  return true;
}
// Where the trip starts: a place, a dropped pin, or null for where you are. false: not taken (it is the destination).
export function setStart(r: JourneyDest | null, fly?: boolean): boolean {
  if (sameEnds(r, journey.dest)) { refuseSame('from'); return false; }
  clearTimeout(searchState.debounce);
  searchState.reqId++;
  clearPlacePins();
  searchState.tripStart = r;
  setField('from', r ? r.title : '');
  closeSearch();
  closeBoard(); // (after the search: as above)
  if (r) startMarker.setLngLat(r.lngLat).addTo(map);
  else startMarker.remove();
  setPlanOpen(true);
  setFollowing(false);
  journey.origin = null; // (a start cleared: not kept as where the trip starts)
  planChanged();
  if (journey.dest) startJourney(journey.dest, true);
  else if (r && fly) map.flyTo({ center: r.lngLat, zoom: Math.max(map.getZoom(), 15), bearing: 0, pitch: 0, speed: 1.4 });
  return true;
}
// An end is picked, so the search is done: a late answer to it must not open the list again over the trip
function searchDone() { clearTimeout(searchState.debounce); searchState.reqId++; typeAheadOff(); }
export function choose(r: SearchResult, field = searchState.field) {
  searchDone();
  if (saveChoice(r)) return; // Home or Work being set: saved, no trip (saved-places-ui.ts)
  const taken = field === 'from' ? setStart(r, true) : showDestinationJourney(r);
  if (taken) rememberChoice(r); // the place, and the trip once both ends are picked (search-history-ui.ts)
}
/** A shortcut on the app's icon plans from where you are, leaving now: a start picked before (a trip card left open),
 *  the place the trip on show was planned from, and a time set for it are let go (as chooseTrip() does). */
export function startHere() {
  journey.origin = null;
  journey.query = { mode: 'dep', date: '', time: '' };
  if (!searchState.tripStart) return;
  searchState.tripStart = null;
  setField('from', '');
  startMarker.remove();
}
// A trip from the search history: both ends at once, planned once, leaving now; a shared journey (a link), or with
// `saved` one of yours (journey-nav.ts openSaved()): its trip at its time, that journey picked. false: not taken.
export function chooseTrip(from: JourneyDest, to: JourneyDest, shared?: SharedJourney, saved?: boolean): boolean {
  if (sameEnds(from, to)) { refuseSame('to'); return false; }
  searchDone();
  clearPlacePins();
  searchState.tripStart = from;
  setField('from', from.title);
  startMarker.setLngLat(from.lngLat).addTo(map);
  journey.query = { mode: 'dep', date: '', time: '' };
  const taken = showDestinationJourney(to, !!shared, shared, saved && shared ? { query: sharedQuery(shared), restore: true } : undefined);
  if (!shared) rememberTrip();
  return taken;
}
export function select(i: number) {
  const r = searchState.results[i];
  if (r) choose(r);
}
// Start ⇄ destination. "Where you are" becomes a fixed point when it turns into the destination.
function swapEnds() {
  const a = searchState.tripStart, b = journey.dest;
  if (!a && !b) return;
  // the trip has no start yet (where from is asked, or the first fix waited for: startJourney()): the destination
  // becomes the start, and the destination is asked for
  if (!a && b && !journey.origin && !userLngLat) {
    endJourney(true);
    setStart(b);
    inputs.to.focus();
    return;
  }
  // (where the trip on show starts, not the map centre now: planning it has moved the map)
  const o = planOrigin(b && journey.origin, null, userLngLat, () => map.getCenter().toArray());
  const dest = a || { title: o.label, subtitle: '', kind: 'address', origin: 'pin', lngLat: o.ll };
  if (sameEnds(dest, b)) { refuseSame('to'); return; } // (the destination is where you are: swapped, both would be)
  searchState.tripStart = b || null;
  setField('from', searchState.tripStart ? searchState.tripStart.title : '');
  if (searchState.tripStart) startMarker.setLngLat(searchState.tripStart.lngLat).addTo(map);
  else startMarker.remove();
  showDestinationJourney(dest, true);
  rememberTrip();
}

// Moving the map closes the keyboard, results and menu; once it has moved away from the places shown,
// "Search this area" looks for them there
let userMove = false;

export function start() {
  if (window.ResizeObserver) {
    const topObserver = new ResizeObserver(() => {
      layoutTop();
      if (document.body.classList.contains('journey-mode')) placeSheet(sheetDetent, true); // the sheet stops below the card
    });
    topObserver.observe(form);
    topObserver.observe(jPillEl);
  }
  layoutTop();
  // The search box left: the search closes, and the field shows what it stands for again
  const leaveField = (f: TripField) => {
    // (the window losing focus to another app blurs the field too: the search is still open when you come back).
    // A street ↖ filled is let go with it: typed again another time, it is searched as typed (search-fill.ts)
    const closed = () => { searchLayer.closed(); filled.field = null; };
    if (document.hasFocus()) closed();
    else addEventListener('focus', () => { if (!FIELDS.some((g) => document.activeElement === inputs[g])) closed(); }, { once: true });
    list.classList.remove('open');
    document.body.classList.remove('searching');
    endSetting(); // setting Home or Work lasts while the box has the focus
    // back to what the field stands for, unless its search is on the map as pins
    if (pins && pins.field === f) return;
    const p = pointOf(f);
    if (p) setField(f, p.title);
    else if (f === 'from' && journey.dest) setField(f, ''); // the trip on show starts where you are
  };
  // the focus on a button of the list leaves it, and not for a field: as if the field had been left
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
      if (text.length < 2) { typeAheadOff(); searchState.reqId++; searchState.results = []; searchState.partial = false; searchState.placeCategory = null; searchState.last = null; render(); return; }
      // A text searched a moment ago asks swisstopo and the engine nothing (their answers are kept): a short pause
      // then, which still makes one search of keys typed in quick succession (the places online are asked again).
      searchState.debounce = setTimeout(() => search(text), searchKept(text) ? 60 : 200);
      // the engine meanwhile, as you type (search-places.ts); not while a word is still being put together (a
      // keyboard that composes: Chinese, Japanese), whose text is not yet what is typed
      if (!(e as InputEvent).isComposing) typeAhead(text, f);
    });
    input.addEventListener('focus', () => {
      searchLayer.open();
      searchState.field = f;
      document.body.classList.add('searching');
      setMenu(false);
      armPin(null);
      pinMenu.remove();
      loadPlaces(); // so places (toilets, pharmacies…) are ready to be searched
      KANTE.load(); // and the engine's client, so its stops come as the first keys are typed (not only once the map has drawn)
      const p = pointOf(f);
      // the place already chosen, or the category on the map: typing replaces it · your own unfinished search: its
      // results again · nothing typed: the categories
      if ((p && input.value === p.title) || (f === 'to' && searchState.category && input.value === searchState.category.label)) { input.select(); list.classList.remove('open'); }
      else if (!input.value.trim()) render();
      else if (searchState.last && searchState.last.field === f && searchState.last.text === input.value.trim()) {
        // (a list of our own places alone, from while there was no connection: searched again now there may be one)
        if (searchState.partial && navigator.onLine !== false) void search(input.value.trim());
        else render();
      }
      else list.classList.remove('open');
    });
    input.addEventListener('blur', (e) => {
      // The focus moved onto a button in the list (☆, ↖, a category): TalkBack focuses a button as it presses it, and
      // a keyboard tabs there. The search stays open until the focus leaves the list (below).
      if (e.relatedTarget instanceof Node && list.contains(e.relatedTarget)) return;
      leaveField(f);
    });
    clears[f].addEventListener('pointerdown', (e) => e.preventDefault());
    clears[f].addEventListener('click', () => {
      searchState.field = f;
      searchState.results = [];
      searchState.partial = false;
      searchState.placeCategory = null;
      searchState.last = null;
      searchState.reqId++;
      clearTimeout(searchState.debounce);
      typeAheadOff();
      clearPlacePins();
      // Home or Work being set, or the destination of a trip on show: only the text goes, the trip stays until
      // another place is picked (leaving the field brings its name back). The sheet's ✕ ends a trip, not this one
      // beside the field and the swap button.
      if (settingRole() || (f === 'to' && journey.dest)) { /* the text only */ }
      else if (f === 'from' && searchState.tripStart) setStart(null);
      setField(f, '');
      render();
      input.focus();
    });
  }
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    // Enter before the pause in typing has searched: this text is searched first (not the list of the text before)
    const field = searchState.field, text = inputs[field].value.trim();
    if (text.length >= 2 && !(searchState.last && searchState.last.field === field && searchState.last.text === text)
      && !(field === 'to' && categoryForText(text))) {
      clearTimeout(searchState.debounce);
      await search(text);
      if (!searchLayer.isOpen() || searchState.field !== field || inputs[field].value.trim() !== text) return; // typed on meanwhile
    }
    // "restaurants" + Enter: the best restaurants here, as if the category had been tapped; "pizza", "Migros" + Enter:
    // the list of them and their pins; one place: its card; an address or a stop goes
    // straight there
    // (setting Home or Work: no categories, no list, the first result is the one)
    const setting = !!settingRole();
    if (setting && !inputs[searchState.field].value.trim()) return; // nothing typed: no result of an earlier search saved
    const to = searchState.field === 'to' && !setting;
    const typed = to ? categoryForText(inputs.to.value) : null;
    const first = searchState.results[0];
    const places = searchState.results.filter(isPlaceResult).length;
    if (typed) enterCategory(typed);
    else if (pickTypedHistory()) return; // a search of yours it matches, the row on top (search-history-ui.ts)
    else if (to && first && isPlaceResult(first) && places >= 2) showPlacesOnMap();
    else if (!to && !setting && searchState.placeCategory && places >= 2) showPlacesOnMap();
    else if (to && first && isPlaceResult(first)) {
      openPlaceResult(first);
    }
    else if (first) select(0);
  });
  // ↱ with a place's card open plans the way there, as the card's Directions button does: the place is what you
  // were looking at, so opening empty fields would ask for it again
  tripBtn.addEventListener('click', () => {
    if (planOpen()) swapEnds();
    else if (placeView.directions) placeView.directions.go();
    else setPlanOpen(true);
  });
  document.getElementById('tripClose')!.addEventListener('click', () => endJourney());
  document.getElementById('jEdit')!.addEventListener('click', () => followLayer.isOpen() ? followLayer.close() : setFollowing(false));
  map.on('movestart', (e) => {
    userMove = !!e.originalEvent; // not the programmatic moves (flyTo after a search)
    if (!userMove) return;
    blurSearch();
    setMenu(false);
  });
  map.on('moveend', () => { if (userMove && (pins || (searchState.category && !searchState.category.enter))) areaChip.hidden = false; });
  map.on('mousedown', () => { blurSearch(); setMenu(false); });
  map.on('touchstart', () => { blurSearch(); setMenu(false); });
}
