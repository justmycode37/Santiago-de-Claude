// ---- Time picker: tap the departure or arrival time ----
import { dayLabel } from './journey-steps.ts';
import { startJourney } from './pill.ts';
import { journey } from './state.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { defineKey } from '../store.ts';
import { fromSwiss, swissDate, swissHm } from '../swiss-time.ts';
import { SETTINGS } from '../settings.ts';
import { KANTE } from '../engine.ts';

/** When the trip should be: leave at ('dep') or arrive by ('arr') a date and time; both empty = now. */
export type TimeMode = 'dep' | 'arr';
/** `at`: the moment (ms) date and time were read from (sharedQuery()), which tells the two 02:xx of the autumn night apart. */
export interface JourneyQuery { mode: TimeMode; date: string; time: string; at?: number }

const tSheet = document.getElementById('tSheet')!;
const tDim = document.getElementById('tDim')!;
const tDate = document.getElementById('tDate') as HTMLInputElement;
const tTime = document.getElementById('tTime') as HTMLInputElement;
let tMode: TimeMode = 'dep';
// The date and time fields are in Swiss time (src/swiss-time.ts), as the timetable is, whatever zone the phone is in
/** "2026-11-23": the Swiss date of a moment (ms). */
export const dateValue = (ms: number) => swissDate(ms);
const timeValue = (ms: number) => swissHm(ms);
// The chip in the card: "Leave now", "Leave 14:30", "Arrive by 9:00 Tomorrow"
export function updateWhenChip() {
  const { mode, date, time } = journey.query;
  const noon = date ? fromSwiss(date, '12:00') : NaN;
  const day = date && date !== dateValue(nowMs()) && Number.isFinite(noon) ? ' ' + dayLabel(noon) : '';
  document.getElementById('whenText')!.textContent = !date && !time ? 'Leave now'
    : `${mode === 'arr' ? 'Arrive by' : 'Leave'} ${time || ''}${day}`.replace(/\s+/g, ' ');
  document.getElementById('whenChip')!.hidden = !journey.dest;
  // beside it, "Less outside" (outside.ts): on or off for every trip, until switched again
  const less = document.getElementById('outsideChip')!;
  less.hidden = !journey.dest;
  less.setAttribute('aria-pressed', String(!!SETTINGS.prefs().lessOutside));
}
function setTMode(m: TimeMode) {
  tMode = m;
  document.querySelectorAll<HTMLButtonElement>('#tSeg button').forEach((b) => b.classList.toggle('active', b.dataset.mode === m));
}
function openTimeSheet(mode: TimeMode) {
  if (!journey.dest) return;
  setTMode(mode);
  const ref = journey.conn ? (mode === 'arr' ? journey.conn.t1 : journey.conn.t0) : nowMs();
  tDate.value = journey.query.date || dateValue(ref);
  // only the days the engine's timetable has (known bugs P3: past its end there was only "no connection")
  KANTE.ready().then((m) => { tDate.min = m?.validFrom || ''; tDate.max = m?.validTo || ''; }, () => {});
  tTime.value = journey.query.time || timeValue(ref);
  if (journey.query.mode !== mode && journey.conn) { tDate.value = dateValue(ref); tTime.value = timeValue(ref); }
  tSheet.classList.add('open');
  tDim.classList.add('open');
  tSheet.setAttribute('aria-hidden', 'false');
  timeLayer.open();
}
export function closeTimeSheet() {
  timeLayer.closed();
  tSheet.classList.remove('open');
  tDim.classList.remove('open');
  tSheet.setAttribute('aria-hidden', 'true');
}
// A layer of the Back stack (src/layers.ts), of the journey's (it ends with it)
const timeLayer = LAYERS.kind('time', { within: ['plan'], close: closeTimeSheet });

// The mode the time sheet was last used with, remembered on this device: the chip opens on it while the trip leaves
// now. Only the choice, never a date or time, which would be out of date. (Its own key, not the settings': writing
// those would save this tab's copy of all of them. "Reset all settings" removes it too.)
const MODE_KEY = defineKey<TimeMode>('timeMode', {
  parse: (raw) => (raw === 'arr' ? 'arr' : 'dep'),
  serialize: (mode) => (mode === 'arr' ? 'arr' : null),
  default: () => 'dep',
  resets: true,
});
const lastMode = (): TimeMode => MODE_KEY.get();
const rememberMode = (mode: TimeMode) => { MODE_KEY.set(mode); }; // (blocked: this visit only)

export function start() {
  document.getElementById('whenChip')!.addEventListener('click', () => {
    const { mode, date, time } = journey.query;
    openTimeSheet(date || time ? mode : lastMode());
  });
  document.getElementById('outsideChip')!.addEventListener('click', () => {
    SETTINGS.set({ lessOutside: !SETTINGS.prefs().lessOutside });
    updateWhenChip();
    if (journey.dest) startJourney(journey.dest, true);
  });
  document.getElementById('jDepBtn')!.addEventListener('click', () => openTimeSheet('dep'));
  document.getElementById('jArrBtn')!.addEventListener('click', () => openTimeSheet('arr'));
  document.querySelectorAll<HTMLButtonElement>('#tSeg button').forEach((b) => b.addEventListener('click', () => setTMode(b.dataset.mode as TimeMode)));
  tDim.addEventListener('click', closeTimeSheet);
  // (no trip any more: a place's card opened in its place, which ends it, while the sheet was still on the screen)
  document.getElementById('tNow')!.addEventListener('click', () => {
    closeTimeSheet();
    if (!journey.dest) return;
    journey.query = { mode: 'dep', date: '', time: '' };
    rememberMode('dep');
    startJourney(journey.dest, true);
  });
  document.getElementById('tDone')!.addEventListener('click', () => {
    closeTimeSheet();
    if (!journey.dest) return;
    journey.query = { mode: tMode, date: tDate.value, time: tTime.value };
    rememberMode(tMode);
    startJourney(journey.dest, true);
  });
}
