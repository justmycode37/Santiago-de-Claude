// The followed journey and the vehicle the traveller sits in (own-vehicle.ts): which ride it is to be, the times it makes, and the word
// "Get off now" (when it is said: follow.ts). All of it is worked out in this page, and only while the page runs: a locked phone lets it sleep.
import { journey, tracking } from './state.ts';
import { OWN, ownKey, ownMap, ownOn } from './own-vehicle.ts';
import { onForgotten, takenFix } from './geo-core.ts';
import { tripKey } from '../own.ts';
import { onMotion } from '../motion.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { ll, type Trip } from '../kante-api.ts';
import { engineNow, nowMs } from '../now.ts';
import { stopName, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { follow, hosts, lastView } from './follow.ts';
import { tripLive } from './tracking.ts';
import { ownTimesCame } from './live-engine.ts';
import { showToast } from '../toast.ts';
import { flagKey } from '../store.ts';
import { SETTINGS } from '../settings.ts';
import { answered, workedOut } from '../said.ts';

const isRideStep = (st: JourneyStep): st is JourneyRideStep => st.type === 'ride';
const following = () => document.body.classList.contains('following');

// MARK: Which ride

/** The ride of the journey that they are in, or get into next. With a train change they sit through, its next train once that one leaves. */
function rideNow(): { s: JourneyRide; n: number } | null {
  if (!journey.conn || journey.list || !tripLive()) return null;
  const t = tracking.track;
  const choices = journey.steps.flatMap((st, step) =>
    isRideStep(st)
      ? st.s.legs.map((leg, n) => ({
          s: st.s,
          n,
          leg: {
            id: tripKey(leg),
            step,
            group: step,
            end: st.s.live[n].trip?.calls.find((c) => c.seq === leg.to?.seq)?.arr ?? leg.to?.arr,
            cancelled: st.s.live[n].trip?.cancelled ?? leg.cancelled ?? false,
          },
        }))
      : [],
  );
  const k = OWN.select(
    choices.map((x) => x.leg),
    { off: lastView()?.passed ?? -1, from: t && !t.off ? t.i : 0, now: engineNow() },
  );
  return k == null ? null : choices[k];
}
function plan() {
  const at = rideNow();
  if (!at) return OWN.follow(null);
  const { s, n } = at,
    { tripId, serviceDate, line = s.line, from } = s.legs[n];
  // (as long as it is drawn: the rules take the length of this one from its plan alone)
  const length = ownMap.lengthOf({ tripId, serviceDate, line }, ll(from!.quay?.pos));
  OWN.follow(OWN.planOf(s, n, answered(s.live[n].trip), length));
}

// MARK: Its times

/** The followed ride goes by the place of its vehicle: at each answer, and as that place makes other times. Where it makes none any more the engine's own hold again. Whether anything is other than before. */
export function correctTimes(rides: JourneyRide[]): boolean {
  if (!ownOn) return false;
  const got = OWN.times();
  let is = false;
  for (const s of rides)
    s.legs.forEach((leg, n) => {
      const k = s.live[n],
        has = k.trip,
        trip = answered(has);
      if (!has || !trip) return;
      const is1 = tripKey(leg) === got?.id && OWN.isNews(trip, got.times);
      if (is1 ? !OWN.isNews(has, got.times) : has === trip) return;
      const next = is1 ? workedOut(OWN.corrected(trip, got.times, got.isSeen), trip) : trip,
        { fails } = k;
      // (when the engine was last heard of stays as it is)
      if (KanteJourney.take(s, n, { trips: [next], realtime: false }, nowMs())) [is, k.fails] = [true, fails];
    });
  return is;
}

// MARK: They are off it

/** Steps are listened for near the stop where they get off, and at no other time: there fixes are rough, or none come. */
let unlisten: (() => void) | null = null;
function listen(is: boolean) {
  if (is === !!unlisten) return;
  unlisten?.();
  unlisten = is ? onMotion((felt) => OWN.felt(felt)) : null;
}
// MARK: "Get off now"

const TAG = 'get-off';
let shown: Notification | null = null;
let said: JourneyRide | null = null;
/** The header says it, aloud too, and the phone buzzes (sheet-content.ts). Another tab or app in front of this page: the browser's own notice, where that has been allowed. */
function getOffSaid(ride: JourneyRide | null, rings: boolean) {
  const was = said;
  if (ride === was && !rings) return;
  tracking.getOff = said = ride;
  if (rings) tracking.getOffNo++;
  ownTimesCame(false);
  if (was) hush();
  if (!ride || !rings || !document.hidden || globalThis.Notification?.permission !== 'granted') return;
  const title = `${translated('Get off now')}: ${stopName(ride.to)}`,
    how: NotificationOptions & { renotify: boolean } = { tag: TAG, renotify: true, icon: 'icons/icon-192.png' },
    here = () => void (shown = new Notification(title, how));
  // (on Android only the service worker may show one)
  const worker = navigator.serviceWorker?.getRegistration();
  if (!worker) return here();
  worker.then((r) => (r ? r.showNotification(title, how) : here())).catch(() => {});
}
/** It does not hold any more: the notice goes. */
function hush() {
  shown?.close();
  shown = null;
  if (globalThis.Notification?.permission !== 'granted') return;
  void navigator.serviceWorker
    ?.getRegistration()
    .then((r) => r?.getNotifications({ tag: TAG }))
    .then((all) => all?.forEach((n) => n.close()))
    .catch(() => {});
}
let translated = (text: string) => text;
const learnWords = () =>
  (globalThis as { APP_LANG?: { say?(t: string, fn: (s: string) => void): void } }).APP_LANG?.say?.(
    'Get off now',
    (t) => (translated = (text) => (text === 'Get off now' ? t : text)),
  );

/** Said once on this device: what the page can do, and what it cannot. */
const TOLD = flagKey('stayOpenTold');
let wasFollowing = false;
function tellOnce() {
  const is = following();
  if (is && !wasFollowing) {
    learnWords();
    if (SETTINGS.prefs().alightBuzz && !TOLD.get()) {
      TOLD.set(true);
      showToast('Keep this page open. With the phone locked it cannot tell you when to get off.', 8000);
    }
  }
  wasFollowing = is;
}

const LOOKS_MS = 1000,
  TIMES_MS = 5000;
let timesAt = 0;
function tick() {
  try {
    if (!journey.conn) OWN.follow(null);
    // (somebody who only looks on at a simulated ride walks about somewhere else)
    listen(!!journey.conn && !!OWN.status?.isNearExit && !takenFix()?.simulated);
    if (!journey.conn && !ownKey()) return;
    tellOnce();
    OWN.look();
    plan();
    if (journey.conn && Date.now() - timesAt >= TIMES_MS) (timesAt = Date.now()), ownTimesCame(true);
    if (journey.conn) follow();
  } catch (e) {
    console.error('own ride', (e as Error).name); // (what went wrong may say where they are)
  }
}
export function start() {
  if (!ownOn) return;
  hosts.getOff = getOffSaid;
  setInterval(tick, LOOKS_MS);
  // (the vehicle is forgotten already: the ride goes by the engine's times)
  onForgotten(() => (listen(false), ownTimesCame(true)));
}
