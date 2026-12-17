// Saved journeys bookmark button and search-list section.
import { inputs, list, type SearchIcon, type TripField } from './search.ts';
import { onTap, render } from './search-pins.ts';
import { head, listRow } from './search-history-ui.ts';
import { settingRole } from './saved-places-ui.ts';
import { journeyDescription, shownJourney } from './journey-actions.ts';
import { openSaved } from './journey-nav.ts';
import { dayLabel, fmtTime, journeyEnd, journeyStart, planMs, stopName, type JourneyRideStep } from './journey-steps.ts';
import { kBtn, kIcon } from './sheet.ts';
import { journey, searchState } from './state.ts';
import { showToast } from '../toast.ts';
import { nowMs } from '../now.ts';
import { MAX_JOURNEYS, SAVED_JOURNEYS, type SavedJourney } from '../saved-journeys.ts';
import type { SharedJourney } from '../shared-journey.ts';
import { ll } from '../kante-api.ts';
import { mk } from '../dom.ts';

const SHOWN = 3;
const ICON: SearchIcon = { color: 'var(--navy)', svg: '<path d="M7 4h10v16l-5-3.8L7 20z"/>' };
const CANT = 'Could not change your saved journeys on this device.';

let button: HTMLButtonElement | null = null;
let all = false;

function toKeep(s: SharedJourney) {
  const first = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride');
  const ll0 = first && (first.depLL || ll(first.s.from.quay?.pos));
  const station = first && ll0 && ll0.every(Number.isFinite) && (s.from.title === 'Your location' || s.from.title === 'Map centre');
  const id = first?.s.from.quay?.stationId;
  const dep = station ? first.t0! : journeyStart();
  const from = station ? { title: stopName(first.s.from) || s.from.title, lngLat: ll0, ...(id?.startsWith('st:') ? { kanteId: id } : {}) } : s.from;
  const description = journeyDescription().replace(/^\S+/, fmtTime(dep));
  const planned = station && s.mode === 'dep' ? planMs(first.s.from, 'dep') : null;
  const at = planned ? Math.floor(planned / 1000) - 60 : s.at;
  return {
    j: { ...s, from, at, description, options: journey.sharedBySender ? s.options : undefined },
    dep: Math.round(dep / 1000),
    arr: Math.round(journeyEnd() / 1000),
  };
}

function paint(b: HTMLButtonElement) {
  const s = shownJourney();
  const now = nowMs();
  const keep = s && toKeep(s);
  const e = keep && SAVED_JOURNEYS.find(keep.j, now);
  if (e && keep.arr > e.arr) SAVED_JOURNEYS.extend(e.id, keep.arr, now);
  b.classList.toggle('on', !!e);
  b.setAttribute('aria-pressed', String(!!e));
}

function toggle(b: HTMLButtonElement) {
  const s = shownJourney();
  const now = nowMs();
  if (!s) return;
  const keep = toKeep(s);
  if (SAVED_JOURNEYS.gone(keep, now)) { b.remove(); showToast('This journey is over, so it can’t be saved any more.'); return; }
  const e = SAVED_JOURNEYS.find(keep.j, now);
  if (!e && b.classList.contains('on')) { paint(b); return; }
  if (e) { if (!SAVED_JOURNEYS.remove(e.id, now)) showToast(CANT); }
  else if (SAVED_JOURNEYS.add(keep.j, keep.dep, keep.arr, now)) showToast('Journey saved. Find it in the search.');
  else showToast(SAVED_JOURNEYS.count(now) >= MAX_JOURNEYS ? `You can save up to ${MAX_JOURNEYS} journeys. Remove one first.` : CANT);
  paint(b);
}

export function saveButton(): HTMLButtonElement | null {
  button = null;
  if (!journey.conn || !journey.steps.some((st) => st.type === 'ride') || SAVED_JOURNEYS.gone({ arr: journeyEnd() / 1000 }, nowMs())) return null;
  const b = kBtn('round-btn save-journey', 'Save journey', () => toggle(b), kIcon('bookmark', 18));
  paint(b);
  return (button = b);
}

export function refreshSave() {
  if (button?.isConnected) paint(button);
}

function open(e: SavedJourney) {
  if (!SAVED_JOURNEYS.list(nowMs()).some((x) => x.id === e.id)) { render(); return; }
  openSaved(e.j);
}

function row(e: SavedJourney) {
  const day = mk('span', null, dayLabel(e.dep * 1000));
  const rest = mk('span', null, ` · ${e.j.description!.split('\n')[0]}`);
  rest.translate = false;
  return listRow(ICON, [`${e.j.from.title} → ${e.j.to.title}`], [day, rest], () => open(e), () => {
    if (!SAVED_JOURNEYS.remove(e.id, nowMs())) showToast(CANT);
    render();
  }, 'Remove from saved journeys');
}

export function renderSavedJourneys(field: TripField) {
  if (field !== 'to' || settingRole()) return;
  const saved = SAVED_JOURNEYS.list(nowMs());
  if (!saved.length) return;
  const top = head('Saved journeys', false);
  if (saved.length > SHOWN) {
    const more = mk('button', 'hist-clear', all ? 'Show fewer' : 'Show all');
    more.type = 'button';
    more.tabIndex = -1;
    onTap(more, () => { all = !all; render(); });
    top.append(more);
  }
  list.append(top, ...(all ? saved : saved.slice(0, SHOWN)).map(row));
  list.classList.add('open');
}

export function start() {
  inputs.to.addEventListener('blur', () => { all = false; });
  SAVED_JOURNEYS.KEY.onChange((elsewhere) => {
    if (button?.isConnected) paint(button);
    if (elsewhere && list.classList.contains('open') && !inputs[searchState.field].value.trim()) render();
  });
}
