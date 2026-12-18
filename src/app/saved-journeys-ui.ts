// ---- Your saved journeys (src/saved-journeys.ts): the bookmark in a journey's action bar, and the list of them in the
// search (nothing typed, where to), above "Recent" ----
// The bar's button: renderFoot() in sheet-content.ts. The list: renderEmptyQuery() in search-pins.ts. A row opens its
// journey again as a reload does (journey-nav.ts openSaved()): drawn from what is kept alone, it needs the engine only
// once tapped, and the journey sheet then says what it says when the engine cannot answer.
import { inputs, list, type SearchIcon, type TripField } from './search.ts';
import { onTap, render } from './search-pins.ts';
import { head, listRow } from './search-history-ui.ts';
import { settingRole } from './saved-places-ui.ts';
import { journeyDescription, shownJourney } from './journey-actions.ts';
import { openSaved } from './journey-nav.ts';
import { dayLabel, fmtTime, journeyEnd, kDur, journeyStart, planMs, stopName, viaStep, type JourneyRideStep } from './journey-steps.ts';
import { kBtn, kIcon } from './sheet.ts';
import { journey, searchState } from './state.ts';
import { showToast } from '../toast.ts';
import { nowMs } from '../now.ts';
import { MAX_JOURNEYS, SAVED_JOURNEYS, type SavedJourney } from '../saved-journeys.ts';
import type { SharedJourney } from '../shared-journey.ts';
import { ll } from '../kante-api.ts';

/** Rows in the search list before "Show all". */
const SHOWN = 3;
const ICON: SearchIcon = { color: 'var(--navy)', svg: '<path d="M7 4h10v16l-5-3.8L7 20z"/>' };
const CANT = 'Could not change your saved journeys on this device.';

// ---- The bookmark in the action bar ----
let button: HTMLButtonElement | null = null;
// The journey as it is kept, with its description and when it leaves and arrives as shown (Unix seconds). Not with
// the settings it was planned with: opened, it is planned with yours, as a reload's journey is (unless it was found
// only at a link's sender's pace: theirs, as a reload keeps them, journey-nav.ts). A start that was where
// you were (or the map centre: also as a shared link names it) is not kept: the station it boards at first is its
// start, as a saved connection is from station to station, and the walk there is left out. Not when the via is on
// the way to that station, or is it: its start stays, so the journey saved still goes through the via.
function toKeep(s: SharedJourney) {
  const first = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride');
  const ll0 = first && (first.depLL || ll(first.s.from.quay?.pos));
  const id = first?.s.from.quay?.stationId;
  const v = s.via && viaStep(journey.steps, s.via.kanteId), before = !!v && !!v.walk && v.i < journey.steps.indexOf(first!);
  // (or the trip starts at it: from there without it, pill.ts `since`; its start is the via, shownJourney())
  const viaFirst = !!s.via && ((!!s.via.kanteId && s.via.kanteId === id) || before || s.via.since != null);
  const station = first && ll0 && ll0.every(Number.isFinite) && !viaFirst && (s.from.title === 'Your location' || s.from.title === 'Map centre');
  const dep = station ? first.t0! : journeyStart();
  const from = station ? { title: stopName(first.s.from) || s.from.title, lngLat: ll0, ...(id?.startsWith('st:') ? { kanteId: id } : {}) } : s.from;
  const { via, ...rest } = s, keepVia = via ? { via } : {};
  // (the headline from the station, then)
  const description = journeyDescription().replace(/^\S+/, fmtTime(dep));
  // (from the station, departing: looked for from a minute before its train is timetabled, not from the walk's start,
  // too early to reach it on a busy line; the engine counts 30 s to get onto the platform from a spot)
  const planned = station && s.mode === 'dep' ? planMs(first.s.from, 'dep') : null;
  const at = planned ? Math.floor(planned / 1000) - 60 : s.at;
  return { j: { ...rest, ...keepVia, from, at, description, options: journey.sharedBySender ? s.options : undefined }, dep: Math.round(dep / 1000), arr: Math.round(journeyEnd() / 1000) };
}
function paint(b: HTMLButtonElement) {
  const s = shownJourney(), now = nowMs();
  const keep = s && toKeep(s);
  const e = keep && SAVED_JOURNEYS.find(keep.j, now);
  if (e && keep.arr > e.arr) SAVED_JOURNEYS.extend(e.id, keep.arr, now); // (late: kept until a while after it arrives now)
  const on = !!e;
  b.classList.toggle('on', on);
  b.setAttribute('aria-pressed', String(on));
}
function toggle(b: HTMLButtonElement) {
  const s = shownJourney(), now = nowMs();
  if (!s) return;
  const keep = toKeep(s);
  // (over for a while since the bar was drawn: nothing to save any more)
  if (SAVED_JOURNEYS.gone(keep, now)) { b.remove(); showToast('This journey is over, so it can’t be saved any more.'); return; }
  const e = SAVED_JOURNEYS.find(keep.j, now);
  // (filled, but gone from what is kept meanwhile: not saved again, the bookmark only says so)
  if (!e && b.classList.contains('on')) { paint(b); return; }
  if (e) { if (!SAVED_JOURNEYS.remove(e.id, now)) showToast(CANT); }
  else if (SAVED_JOURNEYS.add(keep.j, keep.dep, keep.arr, now)) showToast('Journey saved. Find it in the search.');
  else showToast(SAVED_JOURNEYS.count(now) >= MAX_JOURNEYS ? `You can save up to ${MAX_JOURNEYS} journeys. Remove one first.` : CANT);
  paint(b);
}
/** "Save journey" for the journey on show (null: a walk only, the same at any time, or one long over). Its label
 *  stays; aria-pressed says whether it is saved. */
export function saveButton(): HTMLButtonElement | null {
  button = null;
  if (!journey.conn || !journey.steps.some((st) => st.type === 'ride') || SAVED_JOURNEYS.gone({ arr: journeyEnd() / 1000 }, nowMs())) return null;
  const b = kBtn('round-btn save-journey', 'Save journey', () => toggle(b), kIcon('bookmark', 18));
  paint(b);
  return (button = b);
}
/** The bar kept as it was (renderFoot()): the bookmark follows a delay learnt meanwhile all the same. */
export function refreshSave() {
  if (button?.isConnected) paint(button);
}

// ---- The list in the search ----
let all = false;
function open(e: SavedJourney) {
  if (!SAVED_JOURNEYS.list(nowMs()).some((x) => x.id === e.id)) { render(); return; } // removed in another tab meanwhile
  openSaved(e.j);
}
function row(e: SavedJourney) {
  const day = document.createElement('span');
  day.textContent = dayLabel(e.dep * 1000); // (words of the app's own: translated)
  const rest = document.createElement('span');
  rest.translate = false; // times and lines
  rest.textContent = ` · ${e.j.description!.split('\n')[0]}`;
  // (through a via: its name between the ends, its stay after the day, as the via row says it)
  const via = e.j.via, stay = document.createElement('span');
  stay.textContent = `Stay ${kDur(via?.stayS || 0)}`;
  return listRow(ICON, [`${e.j.from.title} → ${via ? `${via.title} → ` : ''}${e.j.to.title}`], [day, ...(via?.stayS ? [' · ', stay] : []), rest], () => open(e), () => {
    if (!SAVED_JOURNEYS.remove(e.id, nowMs())) showToast(CANT);
    render();
  }, 'Remove from saved journeys');
}
/** Nothing typed, where to: your saved journeys, soonest first (the first few, then "Show all"). */
export function renderSavedJourneys(field: TripField) {
  if (field !== 'to' || settingRole()) return;
  const saved = SAVED_JOURNEYS.list(nowMs());
  if (!saved.length) return;
  const top = head('Saved journeys', false);
  if (saved.length > SHOWN) {
    const more = document.createElement('button');
    more.type = 'button';
    more.className = 'hist-clear';
    more.textContent = all ? 'Show fewer' : 'Show all';
    more.tabIndex = -1;
    onTap(more, () => { all = !all; render(); });
    top.append(more);
  }
  list.append(top, ...(all ? saved : saved.slice(0, SHOWN)).map(row));
  list.classList.add('open');
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  // saved or removed here or in another tab: the bookmark follows; another tab's change, the list too
  inputs.to.addEventListener('blur', () => { all = false; }); // "Show all" lasts while the search is open
  SAVED_JOURNEYS.KEY.onChange((elsewhere) => {
    if (button?.isConnected) paint(button);
    if (elsewhere && list.classList.contains('open') && !inputs[searchState.field].value.trim()) render();
  });
}
