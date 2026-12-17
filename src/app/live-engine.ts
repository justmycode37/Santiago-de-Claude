import { applyLiveTimes, fmtTime, isRide, liveMs, syncEnds } from './journey-steps.ts';
import { tripLive } from './tracking.ts';
import { platformOf, vehUpdate } from './live-vehicles.ts';
import { queueSheet, renderHead, renderSheet } from './sheet-content.ts';
import { updatePillTimes, updateProgress } from './pill.ts';
import { refineWalks } from './routing.ts';
import { journey, tracking } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { nowMs } from '../now.ts';
import { seeLive, sayLiveChanges } from './live-say.ts';
import { seeRides } from './trip-reminders.ts';

let polling = 0, kanteRetryTimer: number | null = null;
const rides = () => journey.conn!.parts.filter(isRide);
const liveSig = () => rides().map((s) => [
  liveMs(s.from, 'dep'), liveMs(s.to, 'arr'), platformOf(s.from), platformOf(s.to),
  s.from.quay?.id, s.to.quay?.id, s.legs.map((_, n) => (rideTrip(s, n, true)?.cancelled ? 1 : 0)).join(''),
].join()).join(';');
export const platSig = () => rides().map((s) => `${platformOf(s.from)},${platformOf(s.to)}`).join(';');

function kanteConnect(force?: boolean) {
  if (!KANTE?.base) return;
  clearTimeout(kanteRetryTimer);
  KANTE.ready(force).then((m) => {
    if (m) {
      vehUpdate();
      if (journey.conn) livePoll();
    } else if (!document.hidden) {
      clearTimeout(kanteRetryTimer);
      kanteRetryTimer = setTimeout(kanteConnect, KANTE.RETRY_MS + 500);
    }
  });
}
export function rideTrip(s: JourneyRide | null | undefined, n: number, anyState?: boolean) {
  const k = s?.live[n];
  return k?.trip && nowMs() - k.at <= 100000 && (anyState || KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(k.trip))) ? k.trip : null;
}
export async function livePoll() {
  if (!journey.conn || (document.hidden && !document.body.classList.contains('following')) || !tripLive() || !KANTE?.base) return;
  const id = journey.req, now = nowMs(), conn = journey.conn;
  const todo = rides().filter((s) => (liveMs(s.to, 'arr') || 0) > now - 120000)
    .flatMap((s) => s.legs.map((leg, n) => ({ s, leg, n }))).filter(({ s, n }) => !s.live[n].busy);
  if (!todo.length) return;
  const before = liveSig();
  seeLive(conn);
  seeRides();
  polling++;
  try {
    await Promise.all(todo.map(async ({ s, leg, n }) => {
      const k = s.live[n];
      k.busy = true;
      const trip = await KANTE.trip(leg.tripId, leg.serviceDate).catch(() => null);
      k.busy = false;
      if (id !== journey.req) return;
      if (!trip) k.fails++;
      else {
        Object.assign(k, { trip, at: nowMs(), fails: 0 });
        KanteJourney.applyTrip(s, n, trip);
      }
    }));
  } finally { polling--; }
  if (id !== journey.req) return;
  if (journey.conn && liveSig() !== before) {
    const moved = () => {
      if (id !== journey.req) return;
      syncEnds(journey.steps);
      refineWalks(id, true);
      [tracking.geoVersion, journey.routeKey] = [tracking.geoVersion + 1, ''];
      queueSheet();
      updateProgress();
    };
    KanteJourney.requay(journey.steps, moved);
    if (platSig() !== journey.platKey) {
      journey.platKey = platSig();
      moved();
    }
    applyLiveTimes(journey.steps);
    renderSheet();
    updatePillTimes();
    updateProgress();
    globalThis.dispatchEvent?.(new Event('app:live-changed'));
  }
  renderHead();
  if (journey.conn === conn) {
    sayLiveChanges(conn, (s, n) => {
      const t = rideTrip(s, n, true);
      return t ? !!t.cancelled : null;
    });
  }
  refineWalks(id, true);
}
export function liveStale(now: number): string | null {
  if (!journey.conn || !tripLive(now) || tracking.track?.arrived) return null;
  const offline = navigator.onLine === false;
  if (!offline && polling) return null;
  const at = Math.max(0, ...rides().filter((s) => (liveMs(s.to, 'arr') || 0) > now)
    .flatMap((s) => s.live.filter((k) => k.trip && KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(k.trip))).map((k) => k.at)));
  return at && (offline || now - at >= 75000) ? `${offline ? 'No connection · last' : 'Last'} live update ${fmtTime(at)}` : null;
}
export function start() {
  kanteConnect();
  addEventListener('offline', () => journey.conn && renderHead());
  addEventListener('online', () => {
    if (!journey.conn) return;
    livePoll();
    renderHead();
  });
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && KANTE && !KANTE.ok()) kanteConnect(true);
    vehUpdate();
    if (!document.hidden && journey.conn) {
      livePoll();
      updateProgress();
    }
  });
}
