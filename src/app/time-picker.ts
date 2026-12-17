// Departure/arrival time picker sheet and query chip updates.
import { dayLabel } from './journey-steps.ts';
import { startJourney } from './pill.ts';
import { planChanged } from './journey-copy.ts';
import { journey } from './state.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { defineKey } from '../store.ts';
import { fromSwiss, swissDate, swissHm } from '../swiss-time.ts';
import { SETTINGS } from '../settings.ts';
import { KANTE } from '../engine.ts';

export type TimeMode = 'dep' | 'arr';
export interface JourneyQuery { mode: TimeMode; date: string; time: string; at?: number }
const [tSheet, tDim] = ['tSheet', 'tDim'].map((id) => document.getElementById(id)!);
const tDate = document.getElementById('tDate') as HTMLInputElement, tTime = document.getElementById('tTime') as HTMLInputElement;
const MODE_KEY = defineKey<TimeMode>('timeMode', {
  parse: (r) => (r === 'arr' ? 'arr' : 'dep'), serialize: (m) => (m === 'arr' ? 'arr' : null), default: () => 'dep', resets: true,
});
let tMode: TimeMode = 'dep', opener: HTMLElement | null = null, madeInert: HTMLElement[] = [];

export const dateValue = (ms: number) => swissDate(ms);
export const rememberMode = (mode: TimeMode) => { MODE_KEY.set(mode); };

export function updateWhenChip() {
  const { mode, date, time } = journey.query, noon = date ? fromSwiss(date, '12:00') : NaN;
  const day = date && date !== dateValue(nowMs()) && Number.isFinite(noon) ? ' ' + dayLabel(noon) : '';
  document.getElementById('whenText')!.textContent = !date && !time
    ? 'Leave now' : `${mode === 'arr' ? 'Arrive by' : 'Leave'} ${time || ''}${day}`.replace(/\s+/g, ' ');
  document.getElementById('whenChip')!.hidden = !journey.dest;
  const less = document.getElementById('outsideChip')!;
  less.hidden = !journey.dest;
  less.setAttribute('aria-pressed', String(!!SETTINGS.prefs().lessOutside));
}
function setTMode(m: TimeMode) {
  tMode = m;
  document.querySelectorAll<HTMLButtonElement>('#tSeg button').forEach((b) => {
    const on = b.dataset.mode === m;
    b.classList.toggle('active', on);
    b.setAttribute('aria-pressed', String(on));
  });
}
function setOpen(open: boolean) {
  tSheet.classList.toggle('open', open);
  tDim.classList.toggle('open', open);
  tSheet.setAttribute('aria-hidden', String(!open));
  if (open) tSheet.setAttribute('aria-modal', 'true');
  else tSheet.removeAttribute('aria-modal');
  tSheet.inert = !open;
}
function openTimeSheet(mode: TimeMode) {
  if (!journey.dest) return;
  setTMode(mode);
  const ref = journey.conn ? (mode === 'arr' ? journey.conn.t1 : journey.conn.t0) : nowMs(), switched = journey.query.mode !== mode && !!journey.conn;
  tDate.value = switched ? dateValue(ref) : journey.query.date || dateValue(ref);
  tTime.value = switched ? swissHm(ref) : journey.query.time || swissHm(ref);
  KANTE.ready().then((m) => Object.assign(tDate, { min: m?.validFrom || '', max: m?.validTo || '' }), () => {});
  setOpen(true);
  if (!madeInert.length) {
    madeInert = ([...document.body.children] as HTMLElement[]).filter(
      (el) => el !== tSheet && el !== tDim && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert,
    );
  }
  opener = document.activeElement instanceof HTMLElement && document.activeElement !== document.body ? document.activeElement : null;
  tSheet.querySelector<HTMLButtonElement>('#tSeg button.active')?.focus({ preventScroll: true });
  for (const el of madeInert) el.inert = true;
  timeLayer.open();
}
export function closeTimeSheet() {
  timeLayer.closed();
  const had = tSheet.contains(document.activeElement) || document.activeElement === document.body;
  setOpen(false);
  for (const el of madeInert) el.inert = false;
  madeInert = [];
  if (had && opener?.isConnected && opener.getClientRects().length) opener.focus({ preventScroll: true });
  opener = null;
}
const timeLayer = LAYERS.kind('time', { within: ['plan'], close: closeTimeSheet });
function applyQuery(q: JourneyQuery) {
  closeTimeSheet();
  if (!journey.dest) return;
  journey.query = q;
  rememberMode(q.mode);
  planChanged();
  startJourney(journey.dest, true);
}

export function start() {
  const clicks: [string, () => void][] = [
    ['whenChip', () => openTimeSheet(journey.query.date || journey.query.time ? journey.query.mode : MODE_KEY.get())],
    ['outsideChip', () => {
      SETTINGS.set({ lessOutside: !SETTINGS.prefs().lessOutside });
      updateWhenChip();
      planChanged();
      if (journey.dest) startJourney(journey.dest, true);
    }],
    ['jDepBtn', () => openTimeSheet('dep')],
    ['jArrBtn', () => openTimeSheet('arr')],
    ['tNow', () => applyQuery({ mode: 'dep', date: '', time: '' })],
    ['tDone', () => applyQuery({ mode: tMode, date: tDate.value, time: tTime.value })],
  ];
  for (const [id, fn] of clicks) document.getElementById(id)!.addEventListener('click', fn);
  document.querySelectorAll<HTMLButtonElement>('#tSeg button').forEach((b) => b.addEventListener('click', () => setTMode(b.dataset.mode as TimeMode)));
  tDim.addEventListener('click', closeTimeSheet);
  tSheet.addEventListener('keydown', (e) => {
    if (e.key !== 'Escape') return;
    e.preventDefault();
    closeTimeSheet();
  });
}
