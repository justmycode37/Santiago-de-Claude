// ---- Reminders on the phone that come with its screen off or the app out of sight (the Android app's Remind plugin:
//      an alarm, then a notification). A browser cannot wake a page at a set time, so there none is offered.
//      - Leave: the bell beside "Leave in 12 min" in the journey's head. A notification a minute before it is time to
//        go, moved as the live times move the trip while the app is open; gone with the journey, or once you press
//        Start.
//      - Your stop: while you follow a trip with "Vibrate before your stop" on (Settings), and the app goes out of
//        sight (the screen off, another app), a notification two minutes before each ride reaches your stop. In
//        sight, the app buzzes itself as the stop comes next (alight-buzz.ts), so these are taken back.
//      - The trip under way: while you follow a trip with "Trip on the lock screen" on, a quiet notification that
//        stays, with the journey's live line (its next step), changed in place as that changes. Its "Stop following"
//        comes here as the event 'app:stop-following' on the window (main.ts: as Back from following). ----
import { SETTINGS } from '../settings.ts';
import { CLOCK, nowMs } from '../now.ts';
import { jsonKey } from '../store.ts';
import { journey, tracking } from './state.ts';
import { fmtTime, journeyEnd, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';

interface RemindPlugin {
  /** ask: false, the permission to notify is not asked for (refused instead; not in the first Android apps that
   *  had reminders, which ask). */
  schedule(o: { id: number; at: number; title: string; body: string; ask?: boolean }): Promise<unknown>;
  cancel(o: { id: number }): Promise<unknown>;
  /** (not in the first Android apps that had reminders) */
  ongoing?(o: { title: string; body: string; until: number }): Promise<unknown>;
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

/** The notifications' ids: leaving, and each ride's stop (STOP_ID + the ride's place among the steps). */
const LEAVE_ID = 1, STOP_ID = 100;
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
function cancelStops() {
  if (!stopsSet.length) return;
  const p = plugin();
  for (const id of stopsSet) void p?.cancel({ id }).catch(() => {});
  stopsSet = [];
  keep();
}
/** As the app goes out of sight: a notification before each ride still ahead reaches your stop (not the rides behind
 *  you by GPS, nor once you have arrived; not one that is cancelled). Booked without asking for the permission to
 *  notify (no dialog can be answered now): Start asks. */
function scheduleStops() {
  const p = plugin();
  cancelStops();
  const t = tracking.track;
  if (!p || !following() || !SETTINGS.prefs().alightBuzz || t?.arrived) return;
  const now = nowMs(), from = t && !t.off ? t.i : 0;
  journey.steps.forEach((st, i) => {
    if (i < from || st.type !== 'ride' || st.t1 == null || st.t1 - STOP_LEAD <= now) return;
    // (cancelled as planned, or by the live data last heard for it: live-engine.ts)
    if (st.s.legs.some((l, n) => l.cancelled || st.s.live[n]?.trip?.cancelled)) return;
    const id = STOP_ID + i;
    stopsSet.push(id);
    void p.schedule({ id, at: onPhone(st.t1 - STOP_LEAD), title: `Next: ${stopName(st.s.to)}`, ask: false,
      body: `Get off the ${lineLabel(st.s.line)} at ${stopName(st.s.to)} (${fmtTime(st.t1)})` }).catch(() => {});
  });
  keep();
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
let lastLine: Element | null = null;
export function syncOngoing(line: Element) {
  lastLine = line;
  const p = plugin();
  if (!p?.ongoing || !journey.conn) return;
  if (!SETTINGS.prefs().tripNotice) { clearOngoing(); return; }
  const end = journeyEnd(), title = `${journey.dest?.title ?? 'Your trip'} · ${fmtTime(end)}`;
  const text = lineText(line);
  if (!text || title + text === ongoing) return;
  ongoing = title + text;
  // (until: it goes by itself 10 minutes after the trip ends, should the app be closed before it is taken away)
  void p.ongoing({ title, body: text, until: onPhone(end + 10 * 60_000) }).catch(() => {});
}
export function clearOngoing() {
  if (!ongoing) return;
  ongoing = '';
  void plugin()?.clearOngoing?.().catch(() => {});
}

let asked = false;
/** Start pressed: you are on your way, so the bell's reminder goes; and the trip on the lock screen and your stop
 *  with the screen off need Android's permission to notify, asked for once a visit (on this tap, while a dialog can
 *  be answered; the bell asks too). */
export function startedFollowing() {
  cancelLeave();
  const p = plugin(), prefs = SETTINGS.prefs();
  if (asked || !p?.requestPermissions || !((prefs.tripNotice && p.ongoing) || prefs.alightBuzz)) return;
  asked = true;
  // (allowed: shown at once, not only when the line next changes)
  void p.requestPermissions({ permissions: ['notifications'] }).then(() => { ongoing = ''; if (lastLine && following()) syncOngoing(lastLine); }, () => {});
}
/** The journey closed, or no longer followed: its reminders go. */
export function cancelReminders(alsoLeave = true) {
  cancelStops();
  clearOngoing();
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
  void p.addListener?.('stopFollowing', () => { ongoing = ''; dispatchEvent(new Event('app:stop-following')); }); // (gone already)
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') scheduleStops();
    else cancelStops();
  });
}
