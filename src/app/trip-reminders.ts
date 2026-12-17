// Android Remind plugin integration: leave alarms, stop alerts, lock-screen progress, and change alerts.
import { SETTINGS } from '../settings.ts';
import { CLOCK, nowMs } from '../now.ts';
import { jsonKey } from '../store.ts';
import { journey, tracking } from './state.ts';
import { fmtTime, journeyEnd, journeyStart, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { categoryMode } from '../line-colors.ts';
import { LAYERS } from '../layers.ts';

interface RemindPlugin {
  schedule(o: { id: number; at: number; title: string; body: string; ask?: boolean }): Promise<unknown>;
  cancel(o: { id: number }): Promise<unknown>;
  ongoing?(o: { title: string; body: string; until: number; chip?: string }): Promise<unknown>;
  clearOngoing?(): Promise<unknown>;
  requestPermissions?(o: { permissions: string[] }): Promise<unknown>;
  addListener?(event: 'stopFollowing', fn: () => void): unknown;
}

const plugin = () => (window as unknown as { Capacitor?: { Plugins?: { Remind?: RemindPlugin } } }).Capacitor?.Plugins?.Remind;
export const canRemind = () => !!plugin();

const LEAVE_ID = 1;
const STOP_ID = 100;
const CHANGE_ID = 950;
const LEAVE_LEAD = 60_000;
const STOP_LEAD = 120_000;
const OFFER_AHEAD = 3 * 60_000;
const MOVE_MS = 30_000;
const AHEAD_MS = 2 * 60_000;

const onPhone = (t: number) => Math.round(t - CLOCK.offset());
const following = () => document.body.classList.contains('following');
const rides = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
const rideKey = (st: JourneyRideStep) => {
  const l = st.s.legs[0];
  return l ? `${l.tripId}@${l.serviceDate}` : `${st.t0}`;
};
const isCancelled = (st: JourneyRideStep) => st.s.legs.some((l, n) => l.cancelled || st.s.live[n]?.trip?.cancelled);
const noun = (st: JourneyRideStep) => {
  const m = categoryMode(st.s.line.category);
  return m === 'train' || m === 'cable' ? 'Platform' : m === 'boat' ? 'Pier' : 'Bay';
};
const stateOf = (st: JourneyRideStep, was?: { plat: string }) => ({
  plat: st.s.from.quay?.label || was?.plat || '',
  cancelled: isCancelled(st),
});

function tripId(): string | null {
  const c = journey.conn;
  if (!c) return null;
  const ride = rides()[0];
  const leg = ride?.s.legs[0];
  return [journey.dest?.title ?? '', leg ? `${leg.tripId}@${leg.serviceDate}` : String(c.t0), ride ? stopName(ride.s.from) : ''].join('|');
}

function leaveTime(): number | null {
  const first = journey.steps[0];
  return (first?.type === 'walk' ? first.t0 : rides()[0]?.t0) ?? null;
}

function leaveText(): { title: string; body: string } {
  const first = journey.steps[0];
  const ride = rides()[0];
  if (!ride) return { title: 'Time to leave', body: `Walk to ${journey.dest?.title ?? 'your destination'}` };
  const what = `${lineLabel(ride.s.line)} at ${fmtTime(ride.t0)} from ${stopName(ride.s.from)}`;
  return first?.type === 'walk'
    ? { title: 'Time to leave', body: `Leave now for the ${what}` }
    : { title: 'Your ride leaves soon', body: `The ${what}` };
}

interface Leave { trip: string; at: number; body: string; fireAt: number }
interface Kept { leave: Leave | null; stops: number[] }
const KEPT = jsonKey<Kept>('reminders', {
  clean(saved) {
    const o = saved as { leave?: Partial<Leave> | null; stops?: unknown } | null;
    if (!o || typeof o !== 'object') return undefined;
    const l = o.leave;
    return {
      leave: l && typeof l.trip === 'string' && typeof l.at === 'number'
        ? { trip: l.trip, at: l.at, body: typeof l.body === 'string' ? l.body : '', fireAt: typeof l.fireAt === 'number' ? l.fireAt : onPhone(l.at - LEAVE_LEAD) }
        : null,
      stops: Array.isArray(o.stops) ? o.stops.filter((x): x is number => Number.isInteger(x)) : [],
    };
  },
  default: () => ({ leave: null, stops: [] }),
  empty: (k) => !k.leave && !k.stops.length,
});

let leave: Leave | null = null;
let stopsSet: number[] = [];
const keep = () => { KEPT.set({ leave, stops: stopsSet }); };

export function offerLeave(now = nowMs()): boolean {
  const at = leaveTime();
  if (!canRemind() || !journey.conn || at == null) return false;
  return at - now > OFFER_AHEAD || (leaveSet() && at > now);
}

export const leaveSet = () => !!leave && leave.trip === tripId();

let busy = false;
let gen = 0;

export async function toggleLeave(): Promise<'refused' | void> {
  const p = plugin();
  if (!p || busy) return;
  if (leaveSet()) { cancelLeave(); return; }
  const at = leaveTime();
  const trip = tripId();
  if (at == null || !trip) return;
  const { title, body } = leaveText();
  busy = true;
  const mine = ++gen;
  const fireAt = onPhone(Math.max(nowMs(), at - LEAVE_LEAD));
  const ok = await p.schedule({ id: LEAVE_ID, at: fireAt, title, body }).then(() => true, () => false);
  busy = false;
  if (mine !== gen || tripId() !== trip) {
    if (ok) void p.cancel({ id: LEAVE_ID }).catch(() => {});
    if (leave) { leave = null; keep(); }
    return;
  }
  if (!ok) return 'refused';
  leave = { trip, at, body, fireAt };
  keep();
}

export function syncLeave() {
  const p = plugin();
  if (!leave || !p || leave.trip !== tripId()) return;
  const at = leaveTime();
  const now = nowMs();
  if (at == null || leave.at - LEAVE_LEAD <= now) return;
  const { title, body } = leaveText();
  if (Math.abs(at - leave.at) < MOVE_MS && body === leave.body) return;
  const fireAt = onPhone(Math.max(now, at - LEAVE_LEAD));
  leave = { ...leave, at, body, fireAt };
  keep();
  void p.schedule({ id: LEAVE_ID, at: fireAt, title, body, ask: false }).catch(() => {});
}

export function plannedTo(dest: string) {
  if (leave && leave.trip.split('|')[0] !== dest) cancelLeave();
}

export function cancelLeave() {
  gen++;
  if (!leave) return;
  leave = null;
  keep();
  void plugin()?.cancel({ id: LEAVE_ID }).catch(() => {});
}

function cancelStops() {
  if (!stopsSet.length) return;
  const p = plugin();
  for (const id of stopsSet) void p?.cancel({ id }).catch(() => {});
  stopsSet = [];
  keep();
}

function scheduleStops() {
  const p = plugin();
  cancelStops();
  const t = tracking.track;
  if (!p || !following() || !SETTINGS.prefs().alightBuzz || t?.arrived) return;
  const now = nowMs();
  const from = t && !t.off ? t.i : 0;
  journey.steps.forEach((st, i) => {
    if (i < from || st.type !== 'ride' || st.t1 == null || st.t1 - STOP_LEAD <= now || isCancelled(st)) return;
    const id = STOP_ID + i;
    stopsSet.push(id);
    void p.schedule({
      id,
      at: onPhone(st.t1 - STOP_LEAD),
      title: `Next: ${stopName(st.s.to)}`,
      ask: false,
      body: `Get off the ${lineLabel(st.s.line)} at ${stopName(st.s.to)} (${fmtTime(st.t1)})`,
    }).catch(() => {});
  });
  keep();
}

let ongoing = '';
let lastLine: Element | null = null;
let lastStale: string | null = null;
let pendingStopAck = false;

function textOf(node: Node): string {
  if (node.nodeType === Node.TEXT_NODE) return (node as Text).data;
  if (!(node instanceof Element) || node.getAttribute('aria-hidden') === 'true' || node.tagName === 'BUTTON') return '';
  return ' ' + [...node.childNodes].map(textOf).join('') + ' ';
}

const tidy = (t: string) => t.replace(/\s+/g, ' ').replace(/\s+([,.])/g, '$1').replace(/\s*·\s*/g, ' · ').replace(/^[\s·]+|[\s·]+$/g, '');
export const lineText = (line: Element) => [...line.children].map((c) => tidy(textOf(c))).filter(Boolean).join(' · ');

export function syncOngoing(line: Element, stale?: string | null) {
  lastLine = line;
  lastStale = stale ?? null;
  const p = plugin();
  if (!p?.ongoing || !journey.conn) return;
  if (!SETTINGS.prefs().tripNotice) { clearOngoing(); return; }
  const end = journeyEnd();
  const title = `${journey.dest?.title ?? 'Your trip'} · ${fmtTime(end)}`;
  const now = nowMs();
  const line1 = lineText(line);
  const chip = chipText(now);
  const start = journeyStart();
  const early = start - now >= 3600_000 && !/\b\d{1,2}:\d{2}\b|\bmin\b/.test(line1);
  const said = early ? (line1 ? `Starts ${fmtTime(start)} · ${line1}` : `Starts ${fmtTime(start)}`) : line1;
  const text = said && stale ? `${said} · ${stale}` : said;
  if (!text || title + text + chip === ongoing) return;
  ongoing = title + text + chip;
  void p.ongoing({ title, body: text, until: onPhone(end + 10 * 60_000), chip }).catch(() => {});
}

export function chipText(now: number) {
  if (tracking.track?.arrived || now > journeyEnd() + 60_000) return '';
  let at: number | null = null;
  for (const st of rides()) {
    if (st.t0 == null || st.t1 == null) continue;
    if (now < st.t0 || now <= st.t1) {
      if (isCancelled(st)) return '';
      at = now < st.t0 ? st.t0 : st.t1;
      break;
    }
  }
  at ??= journeyEnd();
  const m = Math.round((at - now) / 60000);
  return m <= 0 ? 'Now' : m < 60 ? `${m} min` : fmtTime(at);
}

function ackStop() {
  if (!pendingStopAck || following()) return;
  pendingStopAck = false;
  queueMicrotask(() => { if (!following()) void plugin()?.clearOngoing?.().catch(() => {}); });
}

export function clearOngoing() {
  if (!ongoing) return;
  ongoing = '';
  void plugin()?.clearOngoing?.().catch(() => {});
}

const seen = new Map<string, { plat: string; cancelled: boolean }>();
const told = new Map<string, { i: number; text: string; cancelled: boolean }>();

function noteRides() {
  seen.clear();
  told.clear();
  seeRides();
}

export function seeRides() {
  if (!following() || !journey.conn) return;
  for (const st of rides()) {
    const key = rideKey(st);
    if (!seen.has(key)) seen.set(key, stateOf(st));
  }
}

function liveChanged() {
  if (!following() || !journey.conn) { seen.clear(); told.clear(); return; }
  const hidden = document.visibilityState === 'hidden';
  const now = nowMs();
  const t = tracking.track;
  const from = t && !t.off ? t.i : 0;
  let news = false;
  let undone = false;
  const keys = new Set<string>();
  journey.steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    const key = rideKey(st);
    const was = seen.get(key);
    const is = stateOf(st, was);
    keys.add(key);
    seen.set(key, is);
    if (i < from || st.t0 == null || st.t0 + AHEAD_MS < now) { told.delete(key); return; }
    if (told.get(key)?.cancelled && !is.cancelled) { told.delete(key); undone = true; }
    if (!hidden || !was) return;
    const what = `The ${lineLabel(st.s.line)} at ${fmtTime(st.t0)} from ${stopName(st.s.from)}`;
    if (is.cancelled && !was.cancelled) told.set(key, { i, cancelled: true, text: `${what} is cancelled. Open the app for another way.` });
    else if (!is.cancelled && is.plat && was.plat && is.plat !== was.plat) told.set(key, { i, cancelled: false, text: `${what} leaves from ${noun(st)} ${is.plat}, not ${was.plat}.` });
    else return;
    news = true;
  });
  for (const k of [...seen.keys()]) if (!keys.has(k)) seen.delete(k);
  for (const k of [...told.keys()]) if (!keys.has(k)) told.delete(k);
  const p = plugin();
  if (!p || !SETTINGS.prefs().tripNotice || (!news && !undone)) return;
  if (!told.size) { void p.cancel({ id: CHANGE_ID }).catch(() => {}); return; }
  const all = [...told.values()].sort((a, b) => a.i - b.i);
  const title = all.some((x) => x.cancelled) ? 'Ride cancelled' : 'Platform changed';
  void p.schedule({ id: CHANGE_ID, at: Date.now(), title, body: all.map((x) => x.text).join(' '), ask: false }).catch(() => {});
}

let asked = false;
export function startedFollowing() {
  cancelLeave();
  pendingStopAck = false;
  const p = plugin();
  const prefs = SETTINGS.prefs();
  if (p && !prefs.tripNotice) void p.clearOngoing?.().catch(() => {});
  if (asked || !p?.requestPermissions || !((prefs.tripNotice && p.ongoing) || prefs.alightBuzz)) return;
  asked = true;
  void p.requestPermissions({ permissions: ['notifications'] }).then(() => {
    ongoing = '';
    if (lastLine && following()) syncOngoing(lastLine, lastStale);
  }, () => {});
}

export function cancelReminders(alsoLeave = true) {
  cancelStops();
  clearOngoing();
  seen.clear();
  told.clear();
  if (alsoLeave) cancelLeave();
}

export function start() {
  const p = plugin();
  if (!p) return;
  const kept = KEPT.get();
  leave = kept.leave && kept.leave.fireAt > Date.now() ? kept.leave : null;
  if (kept.leave && !leave) void p.cancel({ id: LEAVE_ID }).catch(() => {});
  stopsSet = kept.stops;
  keep();
  if (document.visibilityState === 'visible') cancelStops();
  void p.clearOngoing?.().catch(() => {});
  const row = document.getElementById('setNoticeRow');
  if (row && p.ongoing) row.hidden = false;
  SETTINGS.onChange((patch) => { if ('tripNotice' in patch && !patch.tripNotice) clearOngoing(); });
  LAYERS.onChange(ackStop);
  void p.addListener?.('stopFollowing', () => {
    pendingStopAck = true;
    ongoing = '';
    dispatchEvent(new Event('app:stop-following'));
    ackStop();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') { scheduleStops(); noteRides(); }
    else { cancelStops(); told.clear(); void p.cancel({ id: CHANGE_ID }).catch(() => {}); }
  });
  addEventListener('app:live-changed', liveChanged);
}
