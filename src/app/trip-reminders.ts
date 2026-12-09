// ---- Reminders on the phone that come with its screen off or the app out of sight (the Android app's Remind plugin:
//      an alarm, then a notification). A browser cannot wake a page at a set time, so there none is offered.
//      - Leave: the bell beside "Leave in 12 min" in the journey's head. A notification a minute before it is time to
//        go, moved as the live times move the trip while the app is open; gone with the journey, or once you press
//        Start.
//      - Your stop: while you follow a trip with "Vibrate before your stop" on (Settings), and the app goes out of
//        sight (the screen off, another app), a notification two minutes before each ride reaches your stop. In
//        sight, the app buzzes itself as the stop comes next (alight-buzz.ts), so these are taken back. ----
import { SETTINGS } from '../settings.ts';
import { nowMs } from '../now.ts';
import { journey } from './state.ts';
import { fmtTime, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';

interface RemindPlugin {
  schedule(o: { id: number; at: number; title: string; body: string }): Promise<unknown>;
  cancel(o: { id: number }): Promise<unknown>;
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

const rides = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
/** The trip as it stays while live times move it: the first ride's line and stop, and where it goes. */
function tripId(): string | null {
  const ride = rides()[0];
  if (!journey.conn) return null;
  return [journey.dest?.title ?? '', ride ? lineLabel(ride.s.line) : '', ride ? stopName(ride.s.from) : ''].join('|');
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

// ---- Leave ----
let leave: { trip: string; at: number } | null = null;

/** Whether the bell is offered now (the Android app, a trip that has not started, leaving still some minutes off). */
export function offerLeave(now = nowMs()): boolean {
  const at = leaveTime();
  return canRemind() && !!journey.conn && at != null && (at - now > OFFER_AHEAD || leaveSet());
}
export const leaveSet = () => !!leave && leave.trip === tripId();

/** The bell: on, or off again. */
export async function toggleLeave(): Promise<void> {
  const p = plugin();
  if (!p) return;
  if (leaveSet()) { leave = null; await p.cancel({ id: LEAVE_ID }).catch(() => {}); return; }
  const at = leaveTime(), trip = tripId();
  if (at == null || !trip) return;
  const { title, body } = leaveText();
  // (refused: the notifications are not allowed; the bell stays off)
  await p.schedule({ id: LEAVE_ID, at: at - LEAVE_LEAD, title, body }).then(() => { leave = { trip, at }; }, () => {});
}

/** As the trip on show changes: the reminder follows its live times, and goes with it. Cheap; called as the
 *  journey's head is drawn. */
export function syncLeave() {
  const p = plugin();
  if (!leave || !p) return;
  const at = leaveTime();
  if (leave.trip !== tripId() || at == null) { leave = null; void p.cancel({ id: LEAVE_ID }).catch(() => {}); return; }
  if (Math.abs(at - leave.at) < MOVE_MS) return;
  leave.at = at;
  const { title, body } = leaveText();
  void p.schedule({ id: LEAVE_ID, at: at - LEAVE_LEAD, title, body }).catch(() => {});
}

// ---- Your stop, while the app is out of sight ----
let stopsSet: number[] = [];
function cancelStops() {
  const p = plugin();
  for (const id of stopsSet) void p?.cancel({ id }).catch(() => {});
  stopsSet = [];
}
function scheduleStops() {
  const p = plugin();
  cancelStops();
  if (!p || !document.body.classList.contains('following') || !SETTINGS.prefs().alightBuzz) return;
  const now = nowMs();
  journey.steps.forEach((st, i) => {
    if (st.type !== 'ride' || st.t1 == null || st.t1 - STOP_LEAD <= now) return;
    const id = STOP_ID + i;
    stopsSet.push(id);
    void p.schedule({ id, at: st.t1 - STOP_LEAD, title: `Next: ${stopName(st.s.to)}`,
      body: `Get off the ${lineLabel(st.s.line)} at ${stopName(st.s.to)} (${fmtTime(st.t1)})` }).catch(() => {});
  });
}

/** Start pressed: you are on your way, so the bell's reminder goes. */
export function cancelLeave() {
  if (leave) { leave = null; void plugin()?.cancel({ id: LEAVE_ID }).catch(() => {}); }
}
/** The journey closed, or no longer followed: its reminders go. */
export function cancelReminders(alsoLeave = true) {
  cancelStops();
  if (alsoLeave) cancelLeave();
}

export function start() {
  if (!canRemind()) return;
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') scheduleStops();
    else cancelStops();
  });
}
