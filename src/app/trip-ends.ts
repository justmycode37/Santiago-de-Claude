// ---- The two ends of the trip ----
import { map } from './map.ts';
import { root } from '../theme.ts';
import { setMenu } from './menu.ts';
import { userLngLat } from './location.ts';
import { FIELDS, clears, destMarker, form, inputs, isPlaceResult, list, startMarker, toks, viaMarker, wrap, type SearchField, type SearchResult, type TripField } from './search.ts';
import { search, searchKept, typeAhead, typeAheadOff } from './search-places.ts';
import { areaChip, clearPlacePins, filled, loadPlaceSheet, pins, render, showPlacesOnMap } from './search-pins.ts';
import { armPin, pinMenu } from './pins.ts';
import { closeBoard } from './platforms.ts';
import { categoryForText, enterCategory } from './categories.ts';
import { loadPlaces } from './map-places.ts';
import { nameSpan, overSearch, placeSheet, sheetDetent } from './sheet.ts';
import { renderFoot, renderHead } from './sheet-content.ts';
import { startJourney } from './pill.ts';
import { forgetVia } from './tracking.ts';
import { endJourney } from './routing.ts';
import { stopFollowCam } from './follow-cam.ts';
import { pickTypedHistory, rememberChoice, rememberTrip } from './search-history-ui.ts';
import { endSetting, saveChoice, settingRole } from './saved-places-ui.ts';
import { journey, placeView, planOrigin, searchState, type JourneyDest, type JourneyOrigin, type JourneyVia } from './state.ts';
import { sameEnds, sharedQuery, type SharedJourney } from '../shared-journey.ts';
import { samePlace } from '../geo.ts';
import { LAYERS } from '../layers.ts';
import { followLayer } from './journey-nav.ts';
import type { JourneyQuery } from './time-picker.ts';
import { showToast } from '../toast.ts';
import { keepScreenOn } from './wake-lock.ts';
import { KANTE } from '../engine.ts';
import { planChanged } from './journey-copy.ts';
import { cancelReminders, startedFollowing } from './trip-reminders.ts';
import { kDur } from './journey-notes.ts';
import { updateWhenChip } from './time-picker.ts';
export const pointOf = (f: SearchField) => (f === 'from' ? searchState.tripStart : f === 'via' ? journey.via : journey.dest);
export function setField(f: SearchField, text: string) {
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
const searchLayer = LAYERS.kind('search', { close: closeSearch, stays: true });

// The card: one pill while you are only looking around; the start row shows once a trip is being planned
const tripBtn = document.getElementById('tripBtn')!;
const planOpen = () => document.body.classList.contains('plan-open');
const tripSaid = tripBtn.querySelector<HTMLElement>('.sr-only')!;
/** ↱'s name: what a tap on it does now (said in words of its own, not an aria-label, which goes to the page's
 *  translation: the place's name as written). */
export function tripLabel() {
  const to = placeView.directions && placeView.directions.to;
  tripSaid.replaceChildren(...(planOpen() ? ['Swap start and destination'] : to ? ['Directions to ', nameSpan(to)] : ['Choose where the trip starts']));
}
export function setPlanOpen(on: boolean) {
  document.body.classList.toggle('plan-open', on);
  tripLabel();
  inputs.to.placeholder = on ? 'Where to?' : 'Search places';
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
  return Math.max(form.offsetHeight ? wrap.offsetTop + form.offsetTop + form.offsetHeight : 0,
    jPillEl.offsetHeight ? jPillEl.offsetTop + jPillEl.offsetHeight : 0,
    fc && fc.offsetHeight ? fc.offsetTop + fc.offsetHeight : 0);
}
export function layoutTop() { root.style.setProperty('--top-ui', topUiBottom() + 'px'); }

export { sameEnds }; // (shared-journey.ts: a '#r=' link keeps what it needs to tell its ends apart)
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
  if (samePlace(r, journey.via)) setVia(null, false); // (going to the via itself: it is on the way no more; a place beside it, it stays)
  clearTimeout(searchState.debounce);
  searchState.reqId++; // a list of places still on its way does not replace the trip
  const first = !journey.dest;
  if (!again) planChanged(); // (another trip, not the one opened again: journey-copy.ts)
  if (again) journey.query = again.query;
  else if (shared) journey.query = sharedQuery(shared);
  else if (first) journey.query = { mode: 'dep', date: '', time: '' };
  clearPlacePins();
  // (when the via's stay counts from is the trip's: another destination's goes, while the one before is still known;
  // a link's, a saved journey's comes with its own)
  if (!shared) forgetVia(r);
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
  // (a start at the via: it stays, the trip leaving from there once its stay is over: pill.ts startJourney())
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
// The place the trip goes through, as the SBB app's "Via": a station (the engine's, 'st:…'), or with an engine that
// plans through any place ("via_place") any place, neither end, with the least time to stay there (0: you may stay
// seated through a station). null: none, its row closed. plan: the trip planned again with it (not as a trip is opened
// anew, which plans by itself). dest: the destination it is not to be (a trip opened with both ends: its own, not the
// one on show). A place where the engine plans through stations alone is let go as the trip is planned (pill.ts).
const viaStay = document.getElementById('viaStay') as HTMLSelectElement;
/** The via may be any place (the engine has "via_place"), not only a station. */
export const viaPlaces = () => KANTE.has('via_place');
/** No via picked (its field left, its pin put nowhere: pins.ts): its row closes, "+ Via" again. */
export function closeEmptyVia() {
  if (journey.via) return;
  setField('via', '');
  document.body.classList.remove('via-open');
  updateWhenChip();
}
export function setVia(v: JourneyVia | null, plan = true, dest = journey.dest, atStart = false): boolean {
  // a trip from "Your location" starts where you are: for a place picked (not one kept: a reload's, its stay changed)
  const here = !searchState.tripStart && plan && v && !sameEnds(v, journey.via) && userLngLat ? { title: '', lngLat: userLngLat } : null;
  // (the via a trip has, its stay changed, a reload's: kept, also where the trip starts, as a link's may: chooseTrip().
  // A place a few metres off either end is another: across a fence, beside it)
  if (v && ((!atStart && !sameEnds(v, journey.via) && samePlace(v, searchState.tripStart || here)) || samePlace(v, dest))) {
    searchDone();
    closeSearch();
    setField('via', journey.via ? journey.via.title : '');
    showToast("The via stop can't be the start or destination");
    return false;
  }
  const was = journey.via;
  journey.via = v;
  setField('via', v ? v.title : '');
  document.body.classList.toggle('via-open', !!v);
  // a stay not among the picker's (a link's own): an option of its own while it is the one, picked
  viaStay.querySelector('option[data-own]')?.remove();
  viaStay.value = String(v ? v.stayS : 0);
  if (v && viaStay.selectedIndex < 0) {
    const own = new Option(kDur(v.stayS), String(v.stayS), true, true);
    own.dataset.own = '';
    viaStay.add(own);
  }
  document.getElementById('viaStayText')!.textContent = v && v.stayS ? `Stay ${kDur(v.stayS)}` : 'No stay';
  viaStay.closest('label')!.hidden = !v;
  if (v) viaMarker.setLngLat(v.lngLat).addTo(map);
  else viaMarker.remove();
  updateWhenChip();
  if (plan) {
    planChanged();
    // (its stay changed, or the via taken away: a start an add-on stands in at its own time, Ski down's valley stop, stays)
    const keep = journey.origin?.query && (!v || sameEnds(v, was)) ? journey.origin : undefined;
    if (journey.dest) startJourney(journey.dest, true, keep);
  }
  return true;
}
// An end is picked, so the search is done: a late answer to it must not open the list again over the trip
function searchDone() { clearTimeout(searchState.debounce); searchState.reqId++; typeAheadOff(); }
export function choose(r: SearchResult, field = searchState.field) {
  searchDone();
  if (field === 'via') {
    if ((viaPlaces() || r.kanteId?.startsWith('st:'))
      && setVia({ title: r.title, subtitle: r.subtitle, lngLat: r.lngLat, kanteId: r.kanteId, origin: r.origin, stayS: journey.via ? journey.via.stayS : 0 })) closeSearch();
    return;
  }
  if (saveChoice(r)) return; // Home or Work being set: saved, no trip (saved-places-ui.ts)
  const taken = field === 'from' ? setStart(r, true) : showDestinationJourney(r);
  if (taken) rememberChoice(r); // the place, and the trip once both ends are picked (search-history-ui.ts)
}
/** A shortcut on the app's icon plans from where you are, leaving now: a start picked before (a trip card left open),
 *  the place the trip on show was planned from, a time set for it and its via are let go (as chooseTrip() does). */
export function startHere() {
  journey.origin = null;
  journey.query = { mode: 'dep', date: '', time: '' };
  setVia(null, false);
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
  // (a link's, a saved journey's: its via, not to be either of its ends; a recent trip goes without one. One that
  // starts at its via, planned again while staying there: the via stays, planned from it as the journey leaves, its
  // stay over by then: tracking.ts viaAtStart(). One that does, its start is the via itself, as saved or shared
  // (journey-actions.ts shownJourney()): a start a few metres off, across a fence, goes through it)
  const v = shared?.via, atStart = !!v && samePlace(v, from);
  const kept = v && atStart && v.at == null && shared!.mode === 'dep' ? { ...v, since: (shared!.at - v.stayS) * 1000 } : v;
  if (!setVia(kept ?? null, false, to, atStart)) setVia(null, false);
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
    new ResizeObserver(() => {
      layoutTop();
      if (document.body.classList.contains('journey-mode')) placeSheet(sheetDetent, false); // the sheet stops below the card
    }).observe(form);
  }
  layoutTop();
  // The search box left: the search closes, and the field shows what it stands for again
  // no via picked: its row closes, "+ Via" again (not while its pin is being put on the map)
  const viaRow = inputs.via.closest('.trip-row')!;
  const pinning = () => toks.via.classList.contains('armed') || document.body.classList.contains('pin-dragging');
  const leaveField = (f: SearchField, to?: EventTarget | null) => {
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
    else if (f === 'via' && !(to instanceof Node && viaRow.contains(to)) && !pinning()) closeEmptyVia(); // (not for its ✕: it stays to be pressed)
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
      // keyboard that composes: Chinese, Japanese), whose text is not yet what is typed. (The via's search waits for
      // the pause: search(), the engine's stations alone with an engine that plans through no other place.)
      if (!(e as InputEvent).isComposing && f !== 'via') typeAhead(text, f);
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
      leaveField(f, e.relatedTarget);
    });
    clears[f].addEventListener('pointerdown', (e) => e.preventDefault());
    // (the via's ✕ left for elsewhere than its field, none picked: the row closes as the field's leaving would)
    // (…and its pin's, by the keyboard: not while it is being put on the map)
    if (f === 'via') {
      for (const b of [clears.via, toks.via]) b.addEventListener('blur', (e) => { if (!pinning() && !(e.relatedTarget instanceof Node && viaRow.contains(e.relatedTarget))) closeEmptyVia(); });
    }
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
      if (f === 'via') { if (journey.via) setVia(null); else closeEmptyVia(); input.blur(); return; } // the via stop goes, and its row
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
      if (searchState.field !== field || inputs[field].value.trim() !== text) return; // typed on meanwhile
    }
    // "restaurants" + Enter: the best restaurants here, as if the category had been tapped; "pizza", "Migros" + Enter:
    // the list of them and their pins; one place: its card; an address or a stop goes
    // straight there
    // (setting Home or Work: no categories, no list, the first result is the one)
    const setting = !!settingRole();
    // nothing typed: no result of an earlier search saved, or taken for the via (the list of the start's or the destination's)
    if ((setting || searchState.field === 'via') && !inputs[searchState.field].value.trim()) return;
    const to = searchState.field === 'to' && !setting;
    const typed = to ? categoryForText(inputs.to.value) : null;
    const first = searchState.results[0];
    const places = searchState.results.filter(isPlaceResult).length;
    if (typed) enterCategory(typed);
    else if (pickTypedHistory()) return; // a search of yours it matches, the row on top (search-history-ui.ts)
    else if (to && first && isPlaceResult(first) && places >= 2) showPlacesOnMap();
    else if (!to && !setting && field !== 'via' && searchState.placeCategory && places >= 2) showPlacesOnMap(); // (a via is one place)
    else if (to && first && isPlaceResult(first)) {
      clearTimeout(searchState.debounce); // (a search still to come would be taken for another pick)
      typeAheadOff();
      const id = ++searchState.reqId; // (another pick while the sheet loads wins, as in search-pins.ts pick())
      closeSearch();
      loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(first); });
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
  // "+ Via": its row, to type the place in (or put its pin on the map); a stay picked replans
  document.getElementById('viaChip')!.addEventListener('click', () => {
    document.body.classList.add('via-open');
    updateWhenChip();
    inputs.via.focus();
  });
  viaStay.addEventListener('change', () => { if (journey.via) setVia({ ...journey.via, stayS: +viaStay.value }); });
  // the via's field: any place, and its pin, with an engine that plans through one; else its stations
  const viaField = () => {
    const any = viaPlaces();
    inputs.via.placeholder = any ? 'Via stop' : 'Via station';
    inputs.via.setAttribute('aria-label', any ? 'Via: search places' : 'Via: search stations');
    toks.via.disabled = !any;
  };
  viaField();
  KANTE.onMeta(viaField);
  document.getElementById('jEdit')!.addEventListener('click', () => setFollowing(false));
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
