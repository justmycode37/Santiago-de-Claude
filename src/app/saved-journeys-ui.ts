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
import { dayLabel, fmtTime, journeyEnd, journeyStart, stopName, type JourneyRideStep } from './journey-steps.ts';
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
// the settings it was planned with: opened, it is planned with yours, as a reload's journey is. A start that was where
// you were (or the map centre: also as a shared link names it) is not kept: the station it boards at first is its
// start, as a saved connection is from station to station, and the walk there is left out.
function toKeep(s: SharedJourney) {
  const first = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride');
  const at = first && (first.depLL || ll(first.s.from.quay?.pos));
  const station = first && at && at.every(Number.isFinite) && (s.from.title === 'Your location' || s.from.title === 'Map centre');
  const id = first?.s.from.quay?.stationId;
  const dep = station ? first.t0! : journeyStart();
  const from = station ? { title: stopName(first.s.from) || s.from.title, lngLat: at, ...(id?.startsWith('st:') ? { kanteId: id } : {}) } : s.from;
  // (the headline from the station, then)
  const description = journeyDescription().replace(/^\S+/, fmtTime(dep));
  return { j: { ...s, from, description, options: undefined }, dep: Math.round(dep / 1000), arr: Math.round(journeyEnd() / 1000) };
}
function paint(b: HTMLButtonElement) {
  const s = shownJourney();
  const on = !!s && !!SAVED_JOURNEYS.find(toKeep(s).j, nowMs());
  b.classList.toggle('on', on);
  b.setAttribute('aria-pressed', String(on));
}
function toggle(b: HTMLButtonElement) {
  const s = shownJourney(), now = nowMs();
  if (!s) return;
  const keep = toKeep(s);
  // (over for a while since the bar was drawn: nothing to save any more)
  if (SAVED_JOURNEYS.gone(keep, now)) { b.remove(); return; }
  const e = SAVED_JOURNEYS.find(keep.j, now);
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
  return listRow(ICON, [`${e.j.from.title} → ${e.j.to.title}`], [day, rest], () => open(e), () => {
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
