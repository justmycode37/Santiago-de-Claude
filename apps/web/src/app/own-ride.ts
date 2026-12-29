// The followed journey and the vehicle the traveller sits in (own-vehicle.ts): which ride it is to be, the times it makes, when they are off it, and the word
// "Get off now". All of it is worked out in this page, and only while the page runs: a locked phone lets it sleep.
import { journey, tracking } from './state.ts';
import { OWN, ownKey, ownOn } from './own-vehicle.ts';
import { corrected, isNews, lngLat, planOf, tripKey } from '../own.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { lengthOf, makeOf } from '../live.ts';
import { Mode, ll, type Trip } from '../kante-api.ts';
import { engineNow, nowMs } from '../now.ts';
import { rulesNow } from '../rules.ts';
import { stopName, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { tripLayout, tripLive, wasOnRide } from './tracking.ts';
import { rideTrouble } from './ride-trouble.ts';
import { fixAge, takenFix } from './geo-core.ts';
import { isClose, lastSpeed, waitingToBoard } from './live-line.ts';
import { ownTimesCame } from './live-engine.ts';
import { showToast } from '../toast.ts';
import { distM } from '../geo.ts';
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
  const t = tracking.track,
    from = t && !t.off ? t.i : 0,
    key = ownKey(),
    off = offAt(),
    rides = journey.steps.flatMap((st, i) => (isRideStep(st) && i > off ? [{ st, i }] : [])),
    st = (rides.find(({ st }) => st.s.legs.some((l) => tripKey(l) === key)) ?? rides.find(({ i }) => i >= from))?.st;
  if (!st) return null;
  const now = engineNow(),
    { legs, live } = st.s,
    ends = (n: number) =>
      live[n].trip?.calls.find((c) => c.seq === legs[n].to?.seq)?.arr ?? legs[n].to?.arr ?? Infinity,
    n = legs.findIndex((_, n) => n === legs.length - 1 || ends(n) > now);
  return { s: st.s, n };
}
function plan() {
  const at = rideNow();
  OWN.follow(
    at && planOf(at.s, at.n, answered(at.s.live[at.n].trip), lengthOf(makeOf(at.s.legs[at.n].line ?? at.s.line))),
  );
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
      const is1 = tripKey(leg) === got?.id && isNews(trip, got.times);
      if (is1 ? !isNews(has, got.times) : has === trip) return;
      const next = is1 ? workedOut(corrected(trip, got.times, got.isSeen), trip) : trip,
        { fails } = k;
      // (when the engine was last heard of stays as it is)
      if (KanteJourney.take(s, n, { trips: [next], realtime: false }, nowMs())) [is, k.fails] = [true, fails];
    });
  return is;
}

// MARK: They are off it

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
  st.got ??= {
    at: nowMs() + (off.t - engineNow()) * 1000,
    ll: off.at ? lngLat(off.at) : (st.arrLL ?? ll(st.s.to.quay?.pos)),
  };
}

// MARK: "Get off now"

type Order = { book: { key: string; at: number | null } } | { cancel: { key: string } };
const POOR_ACC = 50,
  FRESH_MS = 15000;
/** So late (s) it still comes as it was booked; later than that the page slept, and what is known now decides, up to so long after the arrival. */
const LATE_S = 3,
  STALE_S = 90;
let notices: Record<string, unknown> | null = null,
  about: JourneyRide[] | null = null;
/** When each is to be said (s, the engine's clock): looked at each second, so that none comes that does not hold any more. */
const booked = new Map<string, number>();

/** They have got off at the stop of that ride, and not at one before it: the vehicle's place says so, or theirs; without a fix, that it should be there by now. */
function hasGotOffThere(st: JourneyRideStep) {
  if (tracking.gotOff === st.s) return true;
  const fix = fixAge() <= 30000 ? takenFix() : null,
    left = fix && fix.acc <= POOR_ACC ? distM(fix.ll, ll(st.s.to?.quay?.pos)) : NaN;
  if (Number.isNaN(left)) return nowMs() >= st.t1! - 8000;
  return left < (st.s.legs.at(-1)!.line?.mode === Mode.RAIL ? 300 : 150) + fix!.acc;
}
/** For how long the phone has stood still, by the fixes' speed (s). */
let stoodSince: number | null = null;
const stoodS = (now: number) => (stoodSince == null ? null : now - stoodSince);
function looks() {
  const t = tracking.track,
    i = t && !t.off ? t.i : -1,
    now = engineNow(),
    stands = OWN.status?.stands,
    off = offAt(),
    speed = fixAge() < 5000 ? takenFix()?.speed : null,
    isFresh = fixAge() < FRESH_MS && (takenFix()?.acc ?? Infinity) <= POOR_ACC;
  stoodSince = speed != null && speed < 0.5 ? (stoodSince ?? now) : null;
  return journey.steps.flatMap((st, k) => {
    if (!isRideStep(st) || st.t1 == null) return [];
    const leg = st.s.legs.at(-1)!,
      isPast = !!t?.arrived || k < i || k <= off,
      isOn = i === k && isFresh && !t!.missed && !t!.guess && !waitingToBoard(st, t!.kmIn, nowMs());
    return [
      {
        key: `${tripKey(leg)}|${leg.to?.seq}`,
        ride: st.s,
        arrives: now + (st.t1 - nowMs()) / 1000,
        isAhead: following() && !isPast && !t?.off && !t?.missed && !rideTrouble(st.s),
        wasOn: following() && isPast && wasOnRide(st) && hasGotOffThere(st),
        isThere: !isPast && !!stands && ownKey() === tripKey(leg) && stands.seq === leg.to?.seq,
        isFar: isOn && !isClose(st, t!.kmIn),
        seen: isOn
          ? {
              left: Math.max(0, tripLayout().lens[k] - t!.kmIn) * 1000,
              speed: Math.max(0, takenFix()?.speed ?? 0),
              usual: lastSpeed(st),
              stood: !ownKey() && leg.line?.mode === Mode.RAIL ? stoodS(now) : null,
            }
          : null,
      },
    ];
  });
}
type Look = ReturnType<typeof looks>[number];
/** Those whose time has come. */
function come(all: Look[], now: number) {
  for (const [key, at] of booked) {
    if (at > now) continue;
    booked.delete(key);
    const l = all.find((l) => l.key === key);
    if (!l?.isAhead) continue;
    const holds = !l.isFar && l.arrives - now < 10 && now - l.arrives <= STALE_S;
    if (now - at <= LATE_S || holds) say(l.ride);
    else delete notices?.[key]; // (as if it had never been booked)
  }
}
/** Once for each ride: as its vehicle comes into their stop. */
function notice() {
  const rules = rulesNow();
  if (!rules) return;
  const rides = journey.steps.filter(isRideStep).map((st) => st.s);
  if (!journey.conn || (about && !rides.some((s) => about!.includes(s)))) {
    booked.clear();
    if (tracking.getOff) unsay(tracking.getOff);
    [notices, about] = [null, null];
  }
  if (!journey.conn) return;
  const all = looks(),
    now = engineNow();
  about = rides;
  // (off it, off the route, or left behind)
  for (const l of all) if (!l.isAhead) unsay(l.ride);
  come(all, now);
  const { state, orders } = rules<{ state: Record<string, unknown>; orders: Order[] }>('get-off', {
    sync: { state: notices ?? undefined, looks: all.map(({ ride: _, ...l }) => l), isAnew: false, now },
  });
  notices = state;
  for (const o of orders) {
    const key = 'book' in o ? o.book.key : o.cancel.key,
      ride = all.find((l) => l.key === key)?.ride;
    booked.delete(key);
    if ('book' in o && ride && o.book.at == null) say(ride);
    else {
      // (what was said was too early)
      if (ride) unsay(ride);
      if ('book' in o && ride) booked.set(key, o.book.at!);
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
  if (!document.hidden || !SETTINGS.prefs().alightBuzz || globalThis.Notification?.permission !== 'granted') return;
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
}
