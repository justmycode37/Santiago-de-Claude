// The followed journey and the vehicle the traveller sits in (own-vehicle.ts): which ride it is to be, the times it makes, when they are off it, and the word
// "Get off now". All of it is worked out in this page, and only while the page runs: a locked phone lets it sleep.
import { journey, tracking } from './state.ts';
import { OWN, ownKey, ownMap, ownOn } from './own-vehicle.ts';
import { onForgotten, takenFix } from './geo-core.ts';
import { lngLat, tripKey } from '../own.ts';
import { onMotion } from '../motion.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { ll, type Trip } from '../kante-api.ts';
import { engineNow, nowMs } from '../now.ts';
import { rulesNow } from '../rules.ts';
import { stopName, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { forgetTrack, passedAt, trackingView, tripLive } from './tracking.ts';
import { ownTimesCame } from './live-engine.ts';
import { showToast } from '../toast.ts';
import { flagKey } from '../store.ts';
import { SETTINGS } from '../settings.ts';
import { answered, workedOut } from '../said.ts';

const isRideStep = (st: JourneyStep): st is JourneyRideStep => st.type === 'ride';
const following = () => document.body.classList.contains('following');
/** The step they have got off from (-1: none). */
const offAt = () =>
  tracking.gotOff ? journey.steps.findIndex((st) => isRideStep(st) && st.s === tracking.gotOff) : -1;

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
    { off: Math.max(offAt(), passedAt()), from: t && !t.off ? t.i : 0, now: engineNow() },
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

/** Where and when they got off, as the place of the vehicle has it. */
let left: JourneyRideStep['got'] | null = null;
function letGo() {
  const off = OWN.status?.gotOff,
    k = off
      ? journey.steps.findIndex(
          (st) => isRideStep(st) && tripKey(st.s.legs.at(-1)!) === off.id && st.s.legs.at(-1)!.to?.seq === off.seq,
        )
      : -1,
    st = journey.steps[k];
  if (!off || !st || !isRideStep(st)) return;
  // (they are in it again)
  if (ownKey() === off.id) return void (tracking.gotOff === st.s && (tracking.gotOff = null));
  // (or have got off a later one since)
  if (offAt() >= k) return;
  tracking.gotOff = st.s;
  if (st.got) return;
  left = st.got = {
    at: nowMs() + (off.t - engineNow()) * 1000,
    ll: off.at ? lngLat(off.at) : (st.arrLL ?? ll(st.s.to.quay?.pos)),
  };
}
/** Steps are listened for near the stop where they get off, and at no other time: there fixes are rough, or none come. */
let unlisten: (() => void) | null = null;
function listen(is: boolean) {
  if (is === !!unlisten) return;
  unlisten?.();
  unlisten = is ? onMotion((felt) => OWN.felt(felt)) : null;
}
/** Where they were counts no more (`onForgotten`; the vehicle is forgotten already): the ride goes by the engine's times, and nothing is said of a place. What was said already is not said again by the times alone, unless it was of a simulated ride. */
function forgotten(switched: boolean) {
  for (const st of journey.steps) if (left && st.got === left) st.got = undefined;
  tracking.gotOff = left = null;
  listen(false);
  forgetTrack(switched);
  if (tracking.getOff) unsay(tracking.getOff);
  if (switched) notices = null;
  ownTimesCame(true);
}

// MARK: "Get off now"

type Order = { book: { key: string; at: number | null } } | { cancel: { key: string } };
let notices: Record<string, unknown> | null = null,
  about: JourneyRide[] | null = null;
function looks() {
  const now = nowMs(),
    view = trackingView(now),
    wanted = following() && SETTINGS.prefs().alightBuzz;
  return view?.exits.map((x) => {
    const st = journey.steps[x.i] as JourneyRideStep,
      leg = st.s.legs.at(-1)!;
    return {
      key: `${tripKey(leg)}|${leg.to?.seq}`,
      ride: st.s,
      arrives: engineNow() + (x.arrives - now) / 1000,
      isAhead: wanted && x.isAhead,
      wasOn: wanted && x.wasOn,
      isThere: x.isThere,
      isFar: x.isFar,
    };
  });
}
/** Once for each ride: as its vehicle comes into their stop, for who wants it ("Vibrate before your stop"): else neither the header, nor a voice, nor the browser says it. */
function notice() {
  const rules = rulesNow();
  if (!rules) return;
  const rides = journey.steps.filter(isRideStep).map((st) => st.s);
  if (!journey.conn || (about && !rides.some((s) => about!.includes(s)))) {
    if (tracking.getOff) unsay(tracking.getOff);
    [notices, about] = [null, null];
  }
  if (!journey.conn) return;
  const all = looks(),
    now = engineNow();
  if (!all) return;
  about = rides;
  // (off it, off the route, or left behind)
  for (const l of all) if (!l.isAhead) unsay(l.ride);
  const input = all.map(({ ride: _, ...l }) => l);
  if (notices) {
    const reply = rules<{ state: Record<string, unknown>; due: string[] }>('get-off', {
      due: { state: notices, looks: input, now },
    });
    notices = reply.state;
    for (const key of reply.due) say(all.find((l) => l.key === key)!.ride);
  }
  const { state, orders } = rules<{ state: Record<string, unknown>; orders: Order[] }>('get-off', {
    sync: { state: notices ?? undefined, looks: input, isAnew: false, now },
  });
  notices = state;
  for (const o of orders) {
    const key = 'book' in o ? o.book.key : o.cancel.key,
      ride = all.find((l) => l.key === key)?.ride;
    if ('book' in o && ride && o.book.at == null) say(ride);
    else {
      // (what was said was too early)
      if (ride) unsay(ride);
    }
  }
}
const TAG = 'get-off';
let shown: Notification | null = null;
/** The header says it, aloud too, and the phone buzzes (sheet-content.ts). Another tab or app in front of this page: the browser's own notice, where that has been allowed. */
function say(ride: JourneyRide) {
  if (offAt() >= journey.steps.findIndex((st) => isRideStep(st) && st.s === ride)) return;
  tracking.getOff = ride;
  tracking.getOffNo++;
  ownTimesCame(false);
  if (!document.hidden || globalThis.Notification?.permission !== 'granted') return;
  const title = `${translated('Get off now')}: ${stopName(ride.to)}`,
    how: NotificationOptions & { renotify: boolean } = { tag: TAG, renotify: true, icon: 'icons/icon-192.png' },
    here = () => void (shown = new Notification(title, how));
  // (on Android only the service worker may show one)
  const worker = navigator.serviceWorker?.getRegistration();
  if (!worker) return here();
  worker.then((r) => (r ? r.showNotification(title, how) : here())).catch(() => {});
}
/** It does not hold any more: off the header, and the notice goes. */
function unsay(ride: JourneyRide) {
  if (tracking.getOff !== ride) return;
  tracking.getOff = null;
  ownTimesCame(false);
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
    // (another journey than the one they got off in)
    if (offAt() < 0) tracking.gotOff = null;
    // (somebody who only looks on at a simulated ride walks about somewhere else)
    listen(!!journey.conn && !!OWN.status?.isNearExit && !takenFix()?.simulated);
    if (!journey.conn && !ownKey()) return void (about && notice());
    tellOnce();
    OWN.look();
    letGo();
    plan();
    if (journey.conn && Date.now() - timesAt >= TIMES_MS) (timesAt = Date.now()), ownTimesCame(true);
    notice();
  } catch (e) {
    console.error('own ride', (e as Error).name); // (what went wrong may say where they are)
  }
}
export function start() {
  if (!ownOn) return;
  setInterval(tick, LOOKS_MS);
  onForgotten(forgotten);
  // (switched off as it is being said, it goes at once)
  SETTINGS.onChange(() => {
    if (tracking.getOff && !SETTINGS.prefs().alightBuzz) tick();
  });
}
