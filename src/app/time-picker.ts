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

const tSheet = document.getElementById('tSheet')!;
const tDim = document.getElementById('tDim')!;
const tDate = document.getElementById('tDate') as HTMLInputElement;
const tTime = document.getElementById('tTime') as HTMLInputElement;
const MODE_KEY = defineKey<TimeMode>('timeMode', {
  parse: (raw) => (raw === 'arr' ? 'arr' : 'dep'),
  serialize: (mode) => (mode === 'arr' ? 'arr' : null),
  default: () => 'dep',
  resets: true,
});

let tMode: TimeMode = 'dep';
let opener: HTMLElement | null = null;
let madeInert: HTMLElement[] = [];

export const dateValue = (ms: number) => swissDate(ms);
export const rememberMode = (mode: TimeMode) => { MODE_KEY.set(mode); };

export function updateWhenChip() {
  const { mode, date, time } = journey.query;
  const noon = date ? fromSwiss(date, '12:00') : NaN;
  const day = date && date !== dateValue(nowMs()) && Number.isFinite(noon) ? ' ' + dayLabel(noon) : '';
  document.getElementById('whenText')!.textContent = !date && !time
    ? 'Leave now'
    : `${mode === 'arr' ? 'Arrive by' : 'Leave'} ${time || ''}${day}`.replace(/\s+/g, ' ');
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

function openTimeSheet(mode: TimeMode) {
  if (!journey.dest) return;
  setTMode(mode);
  const ref = journey.conn ? (mode === 'arr' ? journey.conn.t1 : journey.conn.t0) : nowMs();
  const switched = journey.query.mode !== mode && !!journey.conn;
  tDate.value = switched ? dateValue(ref) : journey.query.date || dateValue(ref);
  tTime.value = switched ? swissHm(ref) : journey.query.time || swissHm(ref);
  KANTE.ready().then((m) => { tDate.min = m?.validFrom || ''; tDate.max = m?.validTo || ''; }, () => {});
  tSheet.classList.add('open');
  tDim.classList.add('open');
  tSheet.setAttribute('aria-hidden', 'false');
  tSheet.setAttribute('aria-modal', 'true');
  tSheet.inert = false;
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
  tSheet.classList.remove('open');
  tDim.classList.remove('open');
  tSheet.setAttribute('aria-hidden', 'true');
  tSheet.removeAttribute('aria-modal');
  tSheet.inert = true;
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
  document.getElementById('whenChip')!.addEventListener('click', () => {
    const { mode, date, time } = journey.query;
    openTimeSheet(date || time ? mode : MODE_KEY.get());
  });
  document.getElementById('outsideChip')!.addEventListener('click', () => {
    SETTINGS.set({ lessOutside: !SETTINGS.prefs().lessOutside });
    updateWhenChip();
    planChanged();
    if (journey.dest) startJourney(journey.dest, true);
  });
  document.getElementById('jDepBtn')!.addEventListener('click', () => openTimeSheet('dep'));
  document.getElementById('jArrBtn')!.addEventListener('click', () => openTimeSheet('arr'));
  document.querySelectorAll<HTMLButtonElement>('#tSeg button').forEach((b) => b.addEventListener('click', () => setTMode(b.dataset.mode as TimeMode)));
  tDim.addEventListener('click', closeTimeSheet);
  tSheet.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); closeTimeSheet(); } });
  document.getElementById('tNow')!.addEventListener('click', () => applyQuery({ mode: 'dep', date: '', time: '' }));
  document.getElementById('tDone')!.addEventListener('click', () => applyQuery({ mode: tMode, date: tDate.value, time: tTime.value }));
}
