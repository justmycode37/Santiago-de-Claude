// ---- Reminders on the phone that come with its screen off or the app out of sight (the Android app's Remind plugin:
//      an alarm, then a notification). A browser cannot wake a page at a set time, so there none is offered.
//      - Leave: the bell beside "Leave in 12 min" in the journey's head. A notification a minute before it is time to
//        go, moved as the live times move the trip while the app is open; gone with the journey, or once you press
//        Start.
//      - Your stop: while you follow a trip with "Vibrate before your stop" on (Settings), and the app goes out of
//        sight (the screen off, another app), a notification two minutes before each ride reaches your stop, moved
//        as the live times move the trip meanwhile (taken back for a ride cancelled). In sight, the app buzzes itself
//        as the stop comes next (alight-buzz.ts), so these are taken back.
//      - The trip under way: while you follow a trip with "Trip on the lock screen" on, a quiet notification that
//        stays, with the journey's live line (its next step), changed in place as that changes. Its "Stop following"
//        comes here as the event 'app:stop-following' on the window (main.ts: as Back from following).
//      - A change while you follow the trip with the app out of sight (and "Trip on the lock screen" on): a ride
//        that is cancelled, or leaves from another platform than the one shown when you last looked. ----
import { SETTINGS } from '../settings.ts';
import { CLOCK, nowMs } from '../now.ts';
import { jsonKey } from '../store.ts';
import { journey, tracking } from './state.ts';
import { fmtTime, journeyEnd, journeyStart, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { categoryMode } from '../line-colors.ts';
import { LAYERS } from '../layers.ts';

interface RemindPlugin {
  /** ask: false, the permission to notify is not asked for (refused instead; not in the first Android apps that
   *  had reminders, which ask). */
  schedule(o: { id: number; at: number; title: string; body: string; ask?: boolean }): Promise<unknown>;
  cancel(o: { id: number }): Promise<unknown>;
  /** (not in the first Android apps that had reminders) */
  ongoing?(o: { title: string; body: string; until: number; chip?: string }): Promise<unknown>;
  clearOngoing?(): Promise<unknown>;
  /** Capacitor's own, for the permissions a plugin declares. */
  requestPermissions?(o: { permissions: string[] }): Promise<unknown>;
  /** Capacitor's own, for a plugin's events: 'stopFollowing', the trip's notification's "Stop following" (not in
   *  the first Android apps that had the notification). */
  addListener?(event: 'stopFollowing', fn: () => void): unknown;
}
const plugin = () => (window as unknown as { Capacitor?: { Plugins?: { Remind?: RemindPlugin } } }).Capacitor?.Plugins?.Remind;
/** Whether this app can remind you (the Android app). */
export const canRemind = () => !!plugin();

/** The notifications' ids: leaving, each ride's stop (STOP_ID + the ride's place among the steps), and the changes to
 *  the trip since you last looked (one notification, said again with each new one). (900: the trip under way, the
 *  app's own.) */
const LEAVE_ID = 1, STOP_ID = 100, CHANGE_ID = 950;
/** How long before leaving the reminder comes, and before a ride reaches your stop. */
const LEAVE_LEAD = 60_000, STOP_LEAD = 120_000;
/** The bell is offered while leaving is at least this far off. */
const OFFER_AHEAD = 3 * 60_000;
/** A reminder is moved when the time it is for has moved more than this. */
const MOVE_MS = 30_000;

/** A time on the page's clock (the timetable's: the phone's set right by the engine's, or the simulated one) on the
 *  phone's, which its alarms go by; in whole ms. */
const onPhone = (t: number) => Math.round(t - CLOCK.offset());
const following = () => document.body.classList.contains('following');

const rides = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
/** The trip, as it stays while live times move it: where it goes, and its first ride as that one departure (the
 *  timetable's trip on its day: the same line an hour later is another), or for a trip on foot when it starts. */
function tripId(): string | null {
  const c = journey.conn;
  if (!c) return null;
  const ride = rides()[0], leg = ride?.s.legs[0];
  return [journey.dest?.title ?? '', leg ? `${leg.tripId}@${leg.serviceDate}` : String(c.t0), ride ? stopName(ride.s.from) : ''].join('|');
}
/** When to leave: when the first walk starts, or the first ride leaves. */
function leaveTime(): number | null {
  const first = journey.steps[0], ride = rides()[0];
  return (first && first.type === 'walk' ? first.t0 : ride?.t0) ?? null;
}
function leaveText(): { title: string; body: string } {
  const first = journey.steps[0], ride = rides()[0];
  if (!ride) return { title: 'Time to leave', body: `Walk to ${journey.dest?.title ?? 'your destination'}` };
  const what = `${lineLabel(ride.s.line)} at ${fmtTime(ride.t0)} from ${stopName(ride.s.from)}`;
  return first && first.type === 'walk'
    ? { title: 'Time to leave', body: `Leave now for the ${what}` }
    : { title: 'Your ride leaves soon', body: `The ${what}` };
}

// ---- What is set, kept: Android may end the app in the background while its alarms stay, so the app that starts
//      again can still take them back (the journey closed, another planned) ----
/** trip, at (the page's clock) and body as tripId(), leaveTime() and leaveText() gave them; fireAt: when the alarm
 *  comes, on the phone's clock (as Android keeps it: compared with the phone's clock, which needs no engine). */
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

// ---- Leave ----
/** Whether the bell is offered now (the Android app, a trip that has not started, leaving still some minutes off;
 *  or set, until it is time to leave). */
export function offerLeave(now = nowMs()): boolean {
  const at = leaveTime();
  if (!canRemind() || !journey.conn || at == null) return false;
  return at - now > OFFER_AHEAD || (leaveSet() && at > now);
}
export const leaveSet = () => !!leave && leave.trip === tripId();

/** A tap's reminder under way (Android may be asking for the permission to notify): another tap waits for it; and
 *  taken back meanwhile (the journey closed, Start pressed: gen moves on), it is not kept. */
let busy = false, gen = 0;
/** The bell: on, or off again. 'refused': Android does not let the app notify (not allowed, or turned off). */
export async function toggleLeave(): Promise<'refused' | void> {
  const p = plugin();
  if (!p || busy) return;
  if (leaveSet()) { cancelLeave(); return; }
  const at = leaveTime(), trip = tripId();
  if (at == null || !trip) return;
  const { title, body } = leaveText();
  busy = true;
  const mine = ++gen, fireAt = onPhone(Math.max(nowMs(), at - LEAVE_LEAD));
  const ok = await p.schedule({ id: LEAVE_ID, at: fireAt, title, body }).then(() => true, () => false);
  busy = false;
  if (mine !== gen || tripId() !== trip) { // (no longer wanted, or another trip on show: none)
    if (ok) void p.cancel({ id: LEAVE_ID }).catch(() => {});
    if (leave) { leave = null; keep(); } // (its alarm was this one's id: replaced)
    return;
  }
  if (!ok) return 'refused';
  leave = { trip, at, body, fireAt };
  keep();
}

/** As the trip on show changes: the reminder follows its live times. Cheap; called as the journey's head is drawn.
 *  Another trip on show leaves it as it is (it goes with the journey, another one planned, or Start). */
export function syncLeave() {
  const p = plugin();
  if (!leave || !p || leave.trip !== tripId()) return;
  const at = leaveTime(), now = nowMs();
  // (come already: not again; Android would give one set in the past at once)
  if (at == null || leave.at - LEAVE_LEAD <= now) return;
  const { title, body } = leaveText();
  if (Math.abs(at - leave.at) < MOVE_MS && body === leave.body) return;
  const fireAt = onPhone(Math.max(now, at - LEAVE_LEAD));
  leave = { ...leave, at, body, fireAt };
  keep();
  void p.schedule({ id: LEAVE_ID, at: fireAt, title, body, ask: false }).catch(() => {}); // (no dialog without a tap)
}

/** Another trip planned (pill.ts): the bell's reminder goes, unless it is to the same place: the trip planned again
 *  (a reload, the app started again by Android, "Try again", another time) keeps it for its departure, until the
 *  journey is closed. */
export function plannedTo(dest: string) {
  if (leave && leave.trip.split('|')[0] !== dest) cancelLeave();
}

/** The bell's reminder taken back (one being set too). */
export function cancelLeave() {
  gen++;
  if (!leave) return;
  leave = null;
  keep();
  void plugin()?.cancel({ id: LEAVE_ID }).catch(() => {});
}

// ---- Your stop, while the app is out of sight ----
/** For each stop's notification set: the arrival (the page's clock) it was set for, so live times can move it. */
const stopAt = new Map<number, number>();
function cancelStops() {
  stopAt.clear();
  if (!stopsSet.length) return;
  const p = plugin();
  for (const id of stopsSet) void p?.cancel({ id }).catch(() => {});
  stopsSet = [];
  keep();
}
/** The rides a notification is for, by its id: each ride still ahead that reaches your stop after `after` (not the
 *  rides behind you by GPS, nor once you have arrived; not one that is cancelled). None with the setting off. */
function stopRides(after: number): Map<number, JourneyRideStep & { t1: number }> {
  const want = new Map<number, JourneyRideStep & { t1: number }>(), t = tracking.track;
  if (!following() || !SETTINGS.prefs().alightBuzz || t?.arrived) return want;
  const from = t && !t.off ? t.i : 0;
  journey.steps.forEach((st, i) => {
    if (i < from || st.type !== 'ride' || st.t1 == null || st.t1 <= after) return;
    // (cancelled as planned, or by the live data last heard for it: live-engine.ts)
    if (!isCancelled(st)) want.set(STOP_ID + i, st as JourneyRideStep & { t1: number });
  });
  return want;
}
/** One stop's notification, set (again: the same id replaces the alarm) two minutes before its ride arrives, or now
 *  if that has passed. */
function bookStop(p: RemindPlugin, id: number, st: JourneyRideStep & { t1: number }, now: number) {
  stopAt.set(id, st.t1);
  void p.schedule({ id, at: onPhone(Math.max(now, st.t1 - STOP_LEAD)), title: `Next: ${stopName(st.s.to)}`, ask: false,
    body: `Get off the ${lineLabel(st.s.line)} at ${stopName(st.s.to)} (${fmtTime(st.t1)})` }).catch(() => {});
}
/** As the app goes out of sight: a notification before each ride still ahead reaches your stop (not one that
 *  arrives within those two minutes). Booked without asking for the permission to notify (no dialog can be answered
 *  now): Start asks. */
function scheduleStops() {
  const p = plugin();
  cancelStops();
  if (!p) return;
  const now = nowMs();
  for (const [id, st] of stopRides(now + STOP_LEAD)) { stopsSet.push(id); bookStop(p, id, st, now); }
  keep();
}
/** New live data while the app is out of sight: a stop's notification follows its ride. Set again when the arrival
 *  has moved, taken back when the ride is cancelled (or behind you, or the setting off), set for one ahead that has
 *  none (no longer cancelled). One that has come already is left as it is. */
function moveStops() {
  const p = plugin();
  if (!p) return;
  const now = nowMs(), want = stopRides(now);
  let changed = false;
  for (const [id, at] of [...stopAt]) {
    if (at - STOP_LEAD <= now) continue; // (come already)
    const st = want.get(id);
    if (!st) {
      stopAt.delete(id);
      stopsSet = stopsSet.filter((x) => x !== id);
      void p.cancel({ id }).catch(() => {});
      changed = true;
    } else if (Math.abs(st.t1 - at) > MOVE_MS) { bookStop(p, id, st, now); changed = true; }
  }
  for (const [id, st] of want) {
    if (stopAt.has(id) || st.t1 - STOP_LEAD <= now) continue;
    stopsSet.push(id);
    bookStop(p, id, st, now);
    changed = true;
  }
  if (changed) keep();
}

// ---- The trip under way ----
let ongoing = '';
/** What a part of the line says, a space between its pieces (a badge, a delay: "IC 6 in 2 min +1 min", not
 *  "IC 6in 2 min+1 min"); not its buttons ("Replan"). */
function textOf(node: Node): string {
  if (node.nodeType === Node.TEXT_NODE) return (node as Text).data;
  if (!(node instanceof Element) || node.getAttribute('aria-hidden') === 'true' || node.tagName === 'BUTTON') return '';
  return ' ' + [...node.childNodes].map(textOf).join('') + ' ';
}
const tidy = (t: string) => t.replace(/\s+/g, ' ').replace(/\s+([,.])/g, '$1').replace(/\s*·\s*/g, ' · ').replace(/^[\s·]+|[\s·]+$/g, '');
/** The line as one sentence: its parts (what to do, the time to spare, the platform) with a dot between them. */
export const lineText = (line: Element) => [...line.children].map((c) => tidy(textOf(c))).filter(Boolean).join(' · ');
/** While you follow the trip: its live line in the notification, when it has changed. Cheap; called as the journey's
 *  head is drawn. */
let lastLine: Element | null = null, lastStale: string | null = null;
/** stale: the live times have stopped coming ("No connection · last live update 09:28": liveStale()), said after the line. */
export function syncOngoing(line: Element, stale?: string | null) {
  lastLine = line; lastStale = stale ?? null;
  const p = plugin();
  if (!p?.ongoing || !journey.conn) return;
  if (!SETTINGS.prefs().tripNotice) { clearOngoing(); return; }
  const end = journeyEnd(), title = `${journey.dest?.title ?? 'Your trip'} · ${fmtTime(end)}`;
  const now = nowMs(), line1 = lineText(line), chip = chipText(now), start = journeyStart();
  // An hour or more before it starts the line has no time, only the platform ("Starts 04:59 · Platform 13"), or
  // nothing (a stop without bays): when it starts, then. A line with its own time or minutes ("IC 6 in 90 min") as it is.
  const early = start - now >= 3600_000 && !/\b\d{1,2}:\d{2}\b|\bmin\b/.test(line1);
  const said = early ? (line1 ? `Starts ${fmtTime(start)} · ${line1}` : `Starts ${fmtTime(start)}`) : line1;
  const text = said && stale ? `${said} · ${stale}` : said;
  if (!text || title + text + chip === ongoing) return;
  ongoing = title + text + chip;
  // (until: it goes by itself 10 minutes after the trip ends, should the app be closed before it is taken away)
  void p.ongoing({ title, body: text, until: onPhone(end + 10 * 60_000), chip }).catch(() => {});
}
/** The chip in Android 16's status bar (a Live Update, RemindPlugin.java): how long until what comes next, the next
 *  ride leaving, or while you are on one your stop; after the last, the arrival. "4 min"; an hour or more off, the
 *  time ("14:05"); "Now". A few characters: the chip shows no more. '' (the notification without a chip) once you
 *  have arrived or the trip is over, and when the ride it would count to is cancelled (the notification says so). */
export function chipText(now: number) {
  if (tracking.track?.arrived || now > journeyEnd() + 60_000) return '';
  let at: number | null = null;
  for (const st of rides()) {
    if (st.t0 == null || st.t1 == null) continue;
    if (now < st.t0 || now <= st.t1) {
      if (isCancelled(st)) return '';
      at = now < st.t0 ? st.t0 : st.t1; // (waiting for it; on it: to your stop)
      break;
    }
  }
  at ??= journeyEnd();
  const m = Math.round((at - now) / 60000); // (as the live line counts: "in 4 min", "leaving now")
  return m <= 0 ? 'Now' : m < 60 ? `${m} min` : fmtTime(at);
}
let pendingStopAck = false;
function ackStop() {
  if (!pendingStopAck || following()) return;
  pendingStopAck = false;
  // Wait for all synchronous LAYERS.onChange listeners (including resume.ts:keep()) to persist the unfollowed state
  // before clearing native STOPPED.
  queueMicrotask(() => { if (!following()) void plugin()?.clearOngoing?.().catch(() => {}); });
}
export function clearOngoing() {
  if (!ongoing) return;
  ongoing = '';
  void plugin()?.clearOngoing?.().catch(() => {});
}

// ---- A change to the trip while you follow it out of sight ----
/** What each ride was when last seen in sight (or said by a notification since): its platform, and whether it is
 *  cancelled; by the ride's first trip (the same departure while live times move it). */
const seen = new Map<string, { plat: string; cancelled: boolean }>();
/** What the notification says, since you last looked: a sentence for each ride that changed (its latest change), in
 *  the journey's order. */
const told = new Map<string, { i: number; text: string; cancelled: boolean }>();
const rideKey = (st: JourneyRideStep) => { const l = st.s.legs[0]; return l ? `${l.tripId}@${l.serviceDate}` : `${st.t0}`; };
/** Cancelled as planned, or by the live data last heard for it (live-engine.ts). */
const isCancelled = (st: JourneyRideStep) => st.s.legs.some((l, n) => l.cancelled || st.s.live[n]?.trip?.cancelled);
/** Platform (trains, cable cars), Pier (boats), Bay (buses and trams): as live-vehicles.ts nounOf(). */
const noun = (st: JourneyRideStep) => { const m = categoryMode(st.s.line.category); return m === 'train' || m === 'cable' ? 'Platform' : m === 'boat' ? 'Pier' : 'Bay'; };
/** A ride as it is now; a platform the live data leaves out keeps the one known (not a change when it comes back). */
const stateOf = (st: JourneyRideStep, was?: { plat: string }) => ({ plat: st.s.from.quay?.label || was?.plat || '', cancelled: isCancelled(st) });
/** A ride is still ahead until this long after its departure (live, else as planned): a train not come yet at its
 *  time, then cancelled, is still the one you wait for. */
const AHEAD_MS = 2 * 60_000;
/** What each ride is now, as you see it (the app going out of sight). */
function noteRides() {
  seen.clear();
  told.clear();
  seeRides();
}
/** Before live data is asked for (live-engine.ts), while you follow the trip: the rides not noted yet (a journey
 *  planned again under way, or opened again while out of sight) as they are now, so that what the answer changes is a
 *  change. */
export function seeRides() {
  if (!following() || !journey.conn) return;
  for (const st of rides()) { const key = rideKey(st); if (!seen.has(key)) seen.set(key, stateOf(st)); }
}
/** New live data: in sight, what you see is noted; out of sight, what changed since is said, for the rides still
 *  ahead of you. */
function liveChanged() {
  if (!following() || !journey.conn) { seen.clear(); told.clear(); return; }
  const hidden = document.visibilityState === 'hidden', now = nowMs();
  if (hidden) moveStops(); // (your stop's notifications follow the live times: a train late, one cancelled)
  const t = tracking.track, from = t && !t.off ? t.i : 0;
  let news = false, undone = false;
  const keys = new Set<string>();
  journey.steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    const key = rideKey(st), was = seen.get(key), is = stateOf(st, was);
    keys.add(key);
    seen.set(key, is);
    // (behind you, or left: no longer news, and not said again with the next)
    if (i < from || st.t0 == null || st.t0 + AHEAD_MS < now) { told.delete(key); return; }
    // (a cancellation taken back: the notification must not go on saying it)
    if (told.get(key)?.cancelled && !is.cancelled) { told.delete(key); undone = true; }
    if (!hidden || !was) return; // (in sight: the sheet says it)
    const what = `The ${lineLabel(st.s.line)} at ${fmtTime(st.t0)} from ${stopName(st.s.from)}`;
    if (is.cancelled && !was.cancelled) told.set(key, { i, cancelled: true, text: `${what} is cancelled. Open the app for another way.` });
    else if (!is.cancelled && is.plat && was.plat && is.plat !== was.plat) told.set(key, { i, cancelled: false, text: `${what} leaves from ${noun(st)} ${is.plat}, not ${was.plat}.` });
    else return;
    news = true;
  });
  // (the rides of a journey no longer followed, or planned again without them)
  for (const k of [...seen.keys()]) if (!keys.has(k)) seen.delete(k);
  for (const k of [...told.keys()]) if (!keys.has(k)) told.delete(k);
  const p = plugin();
  if (!p || !SETTINGS.prefs().tripNotice || (!news && !undone)) return;
  if (!told.size) { void p.cancel({ id: CHANGE_ID }).catch(() => {}); return; } // (nothing left to say)
  // (one notification for all of them: a platform changed later does not hide a ride cancelled before)
  const all = [...told.values()].sort((a, b) => a.i - b.i);
  const title = all.some((x) => x.cancelled) ? 'Ride cancelled' : 'Platform changed';
  void p.schedule({ id: CHANGE_ID, at: Date.now(), title, body: all.map((x) => x.text).join(' '), ask: false }).catch(() => {});
}

let asked = false;
/** Start pressed: you are on your way, so the bell's reminder goes; and the trip on the lock screen and your stop
 *  with the screen off need Android's permission to notify, asked for once a visit (on this tap, while a dialog can
 *  be answered; the bell asks too). */
export function startedFollowing() {
  cancelLeave();
  pendingStopAck = false;
  const p = plugin(), prefs = SETTINGS.prefs();
  if (p && !prefs.tripNotice) void p.clearOngoing?.().catch(() => {});
  if (asked || !p?.requestPermissions || !((prefs.tripNotice && p.ongoing) || prefs.alightBuzz)) return;
  asked = true;
  // (allowed: shown at once, not only when the line next changes)
  void p.requestPermissions({ permissions: ['notifications'] }).then(() => { ongoing = ''; if (lastLine && following()) syncOngoing(lastLine, lastStale); }, () => {});
}
/** The journey closed, or no longer followed: its reminders go. */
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
  // what an app before this one set (ended by Android in the background, or reloaded): its stops are taken back in
  // sight; a reminder to leave stays, for its journey, until its time
  const kept = KEPT.get();
  leave = kept.leave && kept.leave.fireAt > Date.now() ? kept.leave : null;
  if (kept.leave && !leave) void p.cancel({ id: LEAVE_ID }).catch(() => {}); // (come, or about to: nothing left to take back)
  stopsSet = kept.stops;
  keep();
  if (document.visibilityState === 'visible') cancelStops();
  void p.clearOngoing?.().catch(() => {}); // (one left behind: no trip is followed yet)
  const row = document.getElementById('setNoticeRow');
  if (row && p.ongoing) row.hidden = false; // (a setting only this app has)
  SETTINGS.onChange((patch) => { if ('tripNotice' in patch && !patch.tripNotice) clearOngoing(); });
  LAYERS.onChange(ackStop);
  void p.addListener?.('stopFollowing', () => { pendingStopAck = true; ongoing = ''; dispatchEvent(new Event('app:stop-following')); ackStop(); }); // (gone already)
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') { scheduleStops(); noteRides(); }
    else { cancelStops(); told.clear(); void p.cancel({ id: CHANGE_ID }).catch(() => {}); } // (in sight, the sheet says it)
  });
  addEventListener('app:live-changed', liveChanged);
}
