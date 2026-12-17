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
interface Leave { trip: string; at: number; body: string; fireAt: number }
interface Kept { leave: Leave | null; stops: number[] }

const plugin = () => (window as unknown as { Capacitor?: { Plugins?: { Remind?: RemindPlugin } } }).Capacitor?.Plugins?.Remind;
export const canRemind = () => !!plugin();
const hush = (p: Promise<unknown> | undefined) => { void p?.catch(() => {}); };
const ID = { leave: 1, stop: 100, change: 950 }, LEAD = { leave: 60_000, stop: 120_000, offer: 180_000, move: 30_000, ahead: 120_000 };
const onPhone = (t: number) => Math.round(t - CLOCK.offset());
const following = () => document.body.classList.contains('following');
const rides = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
const rideKey = (st: JourneyRideStep) => (st.s.legs[0] ? `${st.s.legs[0].tripId}@${st.s.legs[0].serviceDate}` : `${st.t0}`);
const isCancelled = (st: JourneyRideStep) => st.s.legs.some((l, n) => l.cancelled || st.s.live[n]?.trip?.cancelled);
const noun = (st: JourneyRideStep) => {
  const m = categoryMode(st.s.line.category);
  return m === 'train' || m === 'cable' ? 'Platform' : m === 'boat' ? 'Pier' : 'Bay';
};
const stateOf = (st: JourneyRideStep, was?: { plat: string }) => ({ plat: st.s.from.quay?.label || was?.plat || '', cancelled: isCancelled(st) });
const leaveTime = (): number | null => ((journey.steps[0]?.type === 'walk' ? journey.steps[0].t0 : rides()[0]?.t0) ?? null);
function tripId(): string | null {
  const c = journey.conn, ride = rides()[0], leg = ride?.s.legs[0];
  return c ? [journey.dest?.title ?? '', leg ? `${leg.tripId}@${leg.serviceDate}` : String(c.t0), ride ? stopName(ride.s.from) : ''].join('|') : null;
}
function leaveText(): { title: string; body: string } {
  const ride = rides()[0];
  if (!ride) return { title: 'Time to leave', body: `Walk to ${journey.dest?.title ?? 'your destination'}` };
  const what = `${lineLabel(ride.s.line)} at ${fmtTime(ride.t0)} from ${stopName(ride.s.from)}`;
  return journey.steps[0]?.type === 'walk' ? { title: 'Time to leave', body: `Leave now for the ${what}` } : { title: 'Your ride leaves soon', body: `The ${what}` };
}

const KEPT = jsonKey<Kept>('reminders', {
  clean(saved) {
    const o = saved as { leave?: Partial<Leave> | null; stops?: unknown } | null;
    if (!o || typeof o !== 'object') return undefined;
    const l = o.leave;
    return {
      leave: l && typeof l.trip === 'string' && typeof l.at === 'number'
        ? { trip: l.trip, at: l.at, body: typeof l.body === 'string' ? l.body : '', fireAt: typeof l.fireAt === 'number' ? l.fireAt : onPhone(l.at - LEAD.leave) }
        : null,
      stops: Array.isArray(o.stops) ? o.stops.filter((x): x is number => Number.isInteger(x)) : [],
    };
  },
  default: () => ({ leave: null, stops: [] }), empty: (k) => !k.leave && !k.stops.length,
});
const S = {
  leave: null as Leave | null, stopsSet: [] as number[], busy: false, gen: 0, ongoing: '',
  lastLine: null as Element | null, lastStale: null as string | null, pendingStopAck: false, asked: false,
};
const seen = new Map<string, { plat: string; cancelled: boolean }>(), told = new Map<string, { i: number; text: string; cancelled: boolean }>();
const keep = () => KEPT.set({ leave: S.leave, stops: S.stopsSet });
const saveLeave = (next: Leave | null) => {
  S.leave = next;
  keep();
};
export const leaveSet = () => !!S.leave && S.leave.trip === tripId();
export function offerLeave(now = nowMs()): boolean {
  const at = leaveTime();
  return canRemind() && !!journey.conn && at != null && (at - now > LEAD.offer || (leaveSet() && at > now));
}

export async function toggleLeave(): Promise<'refused' | void> {
  const p = plugin();
  if (!p || S.busy) return;
  if (leaveSet()) return cancelLeave();
  const at = leaveTime(), trip = tripId();
  if (at == null || !trip) return;
  const { title, body } = leaveText(), mine = ++S.gen, fireAt = onPhone(Math.max(nowMs(), at - LEAD.leave));
  S.busy = true;
  const ok = await p.schedule({ id: ID.leave, at: fireAt, title, body }).then(() => true, () => false);
  S.busy = false;
  if (mine !== S.gen || tripId() !== trip) {
    if (ok) hush(p.cancel({ id: ID.leave }));
    if (S.leave) saveLeave(null);
    return;
  }
  if (!ok) return 'refused';
  saveLeave({ trip, at, body, fireAt });
}
export function syncLeave() {
  const p = plugin(), at = leaveTime(), now = nowMs();
  if (!S.leave || !p || S.leave.trip !== tripId() || at == null || S.leave.at - LEAD.leave <= now) return;
  const { title, body } = leaveText();
  if (Math.abs(at - S.leave.at) < LEAD.move && body === S.leave.body) return;
  const fireAt = onPhone(Math.max(now, at - LEAD.leave));
  saveLeave({ ...S.leave, at, body, fireAt });
  hush(p.schedule({ id: ID.leave, at: fireAt, title, body, ask: false }));
}
export const plannedTo = (dest: string) => { if (S.leave && S.leave.trip.split('|')[0] !== dest) cancelLeave(); };
export function cancelLeave() {
  S.gen++;
  if (!S.leave) return;
  saveLeave(null);
  hush(plugin()?.cancel({ id: ID.leave }));
}
function cancelStops() {
  if (!S.stopsSet.length) return;
  for (const id of S.stopsSet) hush(plugin()?.cancel({ id }));
  S.stopsSet = [];
  keep();
}
function scheduleStops() {
  const p = plugin();
  cancelStops();
  const t = tracking.track;
  if (!p || !following() || !SETTINGS.prefs().alightBuzz || t?.arrived) return;
  const now = nowMs(), from = t && !t.off ? t.i : 0;
  journey.steps.forEach((st, i) => {
    if (i < from || st.type !== 'ride' || st.t1 == null || st.t1 - LEAD.stop <= now || isCancelled(st)) return;
    const id = ID.stop + i;
    S.stopsSet.push(id);
    hush(p.schedule({
      id, at: onPhone(st.t1 - LEAD.stop), title: `Next: ${stopName(st.s.to)}`, ask: false,
      body: `Get off the ${lineLabel(st.s.line)} at ${stopName(st.s.to)} (${fmtTime(st.t1)})`,
    }));
  });
  keep();
}

function textOf(node: Node): string {
  if (node.nodeType === Node.TEXT_NODE) return (node as Text).data;
  if (!(node instanceof Element) || node.getAttribute('aria-hidden') === 'true' || node.tagName === 'BUTTON') return '';
  return ' ' + [...node.childNodes].map(textOf).join('') + ' ';
}
const tidy = (t: string) => t.replace(/\s+/g, ' ').replace(/\s+([,.])/g, '$1').replace(/\s*·\s*/g, ' · ').replace(/^[\s·]+|[\s·]+$/g, '');
export const lineText = (line: Element) => [...line.children].map((c) => tidy(textOf(c))).filter(Boolean).join(' · ');

export function syncOngoing(line: Element, stale?: string | null) {
  Object.assign(S, { lastLine: line, lastStale: stale ?? null });
  const p = plugin();
  if (!p?.ongoing || !journey.conn) return;
  if (!SETTINGS.prefs().tripNotice) return clearOngoing();
  const end = journeyEnd(), title = `${journey.dest?.title ?? 'Your trip'} · ${fmtTime(end)}`, now = nowMs();
  const line1 = lineText(line), chip = chipText(now), start = journeyStart();
  const early = start - now >= 3600_000 && !/\b\d{1,2}:\d{2}\b|\bmin\b/.test(line1);
  const said = early ? (line1 ? `Starts ${fmtTime(start)} · ${line1}` : `Starts ${fmtTime(start)}`) : line1;
  const text = said && stale ? `${said} · ${stale}` : said;
  if (!text || title + text + chip === S.ongoing) return;
  S.ongoing = title + text + chip;
  hush(p.ongoing({ title, body: text, until: onPhone(end + 10 * 60_000), chip }));
}
export function chipText(now: number) {
  if (tracking.track?.arrived || now > journeyEnd() + 60_000) return '';
  let at: number | null = null;
  for (const st of rides()) {
    if (st.t0 != null && st.t1 != null && (now < st.t0 || now <= st.t1)) {
      if (isCancelled(st)) return '';
      at = now < st.t0 ? st.t0 : st.t1;
      break;
    }
  }
  const m = Math.round(((at ?? journeyEnd()) - now) / 60000);
  return m <= 0 ? 'Now' : m < 60 ? `${m} min` : fmtTime(at ?? journeyEnd());
}
function ackStop() {
  if (!S.pendingStopAck || following()) return;
  S.pendingStopAck = false;
  queueMicrotask(() => { if (!following()) hush(plugin()?.clearOngoing?.()); });
}
export function clearOngoing() {
  if (!S.ongoing) return;
  S.ongoing = '';
  hush(plugin()?.clearOngoing?.());
}
export function seeRides() {
  if (!following() || !journey.conn) return;
  for (const st of rides()) if (!seen.has(rideKey(st))) seen.set(rideKey(st), stateOf(st));
}

function liveChanged() {
  if (!following() || !journey.conn) {
    seen.clear();
    return told.clear();
  }
  const hidden = document.visibilityState === 'hidden', now = nowMs(), t = tracking.track, from = t && !t.off ? t.i : 0;
  let news = false, undone = false;
  const keys = new Set<string>();
  journey.steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    const key = rideKey(st), was = seen.get(key), is = stateOf(st, was);
    keys.add(key);
    seen.set(key, is);
    if (i < from || st.t0 == null || st.t0 + LEAD.ahead < now) return void told.delete(key);
    if (told.get(key)?.cancelled && !is.cancelled) {
      told.delete(key);
      undone = true;
    }
    if (!hidden || !was) return;
    const what = `The ${lineLabel(st.s.line)} at ${fmtTime(st.t0)} from ${stopName(st.s.from)}`;
    if (is.cancelled && !was.cancelled) told.set(key, { i, cancelled: true, text: `${what} is cancelled. Open the app for another way.` });
    else if (!is.cancelled && is.plat && was.plat && is.plat !== was.plat) {
      told.set(key, { i, cancelled: false, text: `${what} leaves from ${noun(st)} ${is.plat}, not ${was.plat}.` });
    } else return;
    news = true;
  });
  for (const map of [seen, told]) for (const k of [...map.keys()]) if (!keys.has(k)) map.delete(k);
  const p = plugin();
  if (!p || !SETTINGS.prefs().tripNotice || (!news && !undone)) return;
  if (!told.size) return hush(p.cancel({ id: ID.change }));
  const all = [...told.values()].sort((a, b) => a.i - b.i);
  const title = all.some((x) => x.cancelled) ? 'Ride cancelled' : 'Platform changed';
  hush(p.schedule({ id: ID.change, at: Date.now(), title, body: all.map((x) => x.text).join(' '), ask: false }));
}
export function startedFollowing() {
  cancelLeave();
  S.pendingStopAck = false;
  const p = plugin(), prefs = SETTINGS.prefs();
  if (p && !prefs.tripNotice) hush(p.clearOngoing?.());
  if (S.asked || !p?.requestPermissions || !((prefs.tripNotice && p.ongoing) || prefs.alightBuzz)) return;
  S.asked = true;
  void p.requestPermissions({ permissions: ['notifications'] }).then(() => {
    S.ongoing = '';
    if (S.lastLine && following()) syncOngoing(S.lastLine, S.lastStale);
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
  S.leave = kept.leave && kept.leave.fireAt > Date.now() ? kept.leave : null;
  if (kept.leave && !S.leave) hush(p.cancel({ id: ID.leave }));
  S.stopsSet = kept.stops;
  keep();
  if (document.visibilityState === 'visible') cancelStops();
  hush(p.clearOngoing?.());
  const row = document.getElementById('setNoticeRow');
  if (row && p.ongoing) row.hidden = false;
  SETTINGS.onChange((patch) => { if ('tripNotice' in patch && !patch.tripNotice) clearOngoing(); });
  LAYERS.onChange(ackStop);
  void p.addListener?.('stopFollowing', () => {
    Object.assign(S, { pendingStopAck: true, ongoing: '' });
    dispatchEvent(new Event('app:stop-following'));
    ackStop();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') {
      scheduleStops();
      seen.clear();
      told.clear();
      seeRides();
    } else {
      cancelStops();
      told.clear();
      hush(p.cancel({ id: ID.change }));
    }
  });
  addEventListener('app:live-changed', liveChanged);
}
