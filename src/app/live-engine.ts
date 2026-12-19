// ---- Live data from the Kante engine (kante/docs/LIVE-API.md). Every ride of the journey knows its trips (the
//      engine planned it), so each one is asked of GetTrip every 30 s while the trip is on: measured and forecast
//      times, platform changes, cancellations, and where the vehicle is. Without the engine nothing here runs. ----
import { applyLiveTimes, fmtTime, isRide, liveMs, syncEnds, viaStep } from './journey-steps.ts';
import { tripLive } from './tracking.ts';
import { platformOf, vehUpdate } from './live-vehicles.ts';
import { queueSheet, renderHead, renderSheet } from './sheet-content.ts';
import { updatePillTimes, updateProgress } from './pill.ts';
import { refineWalks } from './routing.ts';
import { journey, tracking } from './state.ts';
let polling = 0; // live requests on their way (liveStale(): not stale while they are)
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { nowMs } from '../now.ts';
import type { Trip } from '../kante-api.ts';
import { seeLive, sayLiveChanges } from './live-say.ts';
import { seeRides } from './trip-reminders.ts';
let kanteRetryTimer: number | null = null;
// GetMeta: an engine that can't be reached when the page loads is asked again every 30 s (and when the tab
// comes back), so it is not off for the rest of the visit
function kanteConnect(force?: boolean) {
  if (!KANTE || !KANTE.base) return;
  clearTimeout(kanteRetryTimer);
  KANTE.ready(force).then((m) => {
    if (m) { vehUpdate(); if (journey.conn) livePoll(); return; }
    clearTimeout(kanteRetryTimer);
    if (!document.hidden) kanteRetryTimer = setTimeout(kanteConnect, KANTE!.RETRY_MS + 500);
  });
}
// The engine's answer for trip n of a ride, while it is recent (100 s) and (unless anyState) has live data
export function rideTrip(s: JourneyRide | null | undefined, n: number, anyState?: boolean) {
  const k = s && s.live[n];
  if (!k || !k.trip || nowMs() - k.at > 100000) return null;
  return anyState || KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(k.trip)) ? k.trip : null;
}
// Fresh live data for every ride still to come or under way; out of sight only while you follow the trip (its line on
// the lock screen, and a changed platform or a cancelled ride said by a notification: trip-reminders.ts)
export async function livePoll() {
  if (!journey.conn || (document.hidden && !document.body.classList.contains('following')) || !tripLive() || !KANTE || !KANTE.base) return;
  const id = journey.req, now = nowMs();
  // rides already behind you keep their last answer
  const rides = journey.conn.parts.filter(isRide).filter((s) => (liveMs(s.to, 'arr') || 0) > now - 120000);
  const todo = rides.flatMap((s) => s.legs.map((leg, n) => ({ s, leg, n }))).filter(({ s, n }) => !s.live[n].busy);
  if (!todo.length) return;
  const before = liveSig();
  const conn = journey.conn;
  seeLive(conn); // (what a screen reader is told of the changes: live-say.ts)
  seeRides(); // (and a notification of them while you follow it out of sight: trip-reminders.ts)
  polling++;
  try { await Promise.all(todo.map(async ({ s, leg, n }) => {
    const k = s.live[n];
    k.busy = true; // one request per trip at a time
    let trip: Trip | null = null;
    try { trip = await KANTE!.trip(leg.tripId, leg.serviceDate); } catch (e) { trip = null; }
    k.busy = false;
    if (id !== journey.req) return;
    if (!trip) { k.fails++; return; }
    Object.assign(k, { trip, at: nowMs(), fails: 0 });
    KanteJourney.applyTrip(s, n, trip); // its live times and boarding points, into the ride's stops
  })); } finally { polling--; }
  if (id !== journey.req) return;
  liveUpdated(before);
  renderHead(); // (the times the same: whether they are fresh again, liveStale(), all the same)
  if (journey.conn === conn) sayLiveChanges(conn, (s, n) => { const t = rideTrip(s, n, true); return t ? !!t.cancelled : null; });
  refineWalks(id, true); // a walk routed again that had no answer is asked again
}
// Live times that have stopped coming (no connection, a tunnel, the engine not answering), for the header: "No
// connection · last live update 09:28". Null while they come (asked every 30 s: over 75 s old is two answers missed),
// when none ever came, or while the trip is not on (tripLive(): nothing is asked then).
export function liveStale(now: number): string | null {
  if (!journey.conn || !tripLive(now) || tracking.track?.arrived) return null;
  const offline = navigator.onLine === false;
  if (!offline && polling) return null; // (asked again just now: the page shown again, back online)
  // the rides still to come or under way, and their answers with live data (a ride with its timetable alone has none
  // to go stale)
  const ahead = journey.conn.parts.filter(isRide).filter((s) => (liveMs(s.to, 'arr') || 0) > now);
  const at = Math.max(0, ...ahead.flatMap((s) => s.live.filter((k) => k.trip && KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(k.trip))).map((k) => k.at)));
  if (!at || (!offline && now - at < 75000)) return null;
  return `${offline ? 'No connection · last' : 'Last'} live update ${fmtTime(at)}`;
}
const liveSig = () => journey.conn!.parts.filter(isRide)
  .map((s) => [liveMs(s.from, 'dep'), liveMs(s.to, 'arr'), platformOf(s.from), platformOf(s.to), s.from.quay?.id, s.to.quay?.id,
    s.legs.map((_, n) => (rideTrip(s, n, true)?.cancelled ? 1 : 0)).join('')].join()).join(';')
  // (and where it goes through the via station: its stop skipped now, it does not)
  + (journey.via ? `|${JSON.stringify(viaStep(journey.steps, journey.via.kanteId))}` : '');
// New live times are in: time the trip again; a changed platform also moves the boarding point and its walk
export const platSig = () => journey.conn!.parts.filter(isRide).map((s) => [platformOf(s.from), platformOf(s.to)].join()).join(';');
function liveUpdated(before: string) {
  if (!journey.conn || liveSig() === before) return;
  // the engine names the boarding points itself: move the rides' ends (and the walks to them) there
  const id = journey.req;
  const moved = () => {
    if (id !== journey.req) return;
    syncEnds(journey.steps);
    refineWalks(id, true); // the moved walks again on the network (older answers are dropped by their revision)
    tracking.geoVersion++; journey.routeKey = ''; queueSheet(); updateProgress();
  };
  KanteJourney.requay(journey.steps, moved);
  // a platform named anew where the engine's boarding point stays: its walks again too (to the platform by name)
  if (platSig() !== journey.platKey) { journey.platKey = platSig(); moved(); }
  applyLiveTimes(journey.steps);
  renderSheet();
  updatePillTimes();
  updateProgress();
  globalThis.dispatchEvent?.(new Event('app:live-changed')); // (trip-reminders.ts; none in the tests' node)
}

export function start() {
  kanteConnect();
  // the features arrive (the first ask, a retry, or the background ask after an answer): the vehicles, the live stream
  // and the check for "on another vehicle" depend on them, so they are drawn now, not at the next poll
  KANTE?.onMeta(() => vehUpdate());
  // the connection lost (the header says since when the times are: liveStale()), or back: live times at once
  // (the header alone: the list or the steps below keep the focus)
  addEventListener('offline', () => { if (journey.conn) renderHead(); });
  addEventListener('online', () => {
    if (KANTE && !KANTE.ok()) kanteConnect(true); // the page started offline: the features are asked for now, not in 30 s
    if (!journey.conn) return;
    livePoll(); renderHead();
  });
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && KANTE && !KANTE.ok()) kanteConnect(true); // the engine was unreachable: ask again now
    vehUpdate();
    if (document.hidden || !journey.conn) return;
    livePoll();
    updateProgress();
  });
}
