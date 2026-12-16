// ---- Notifications on the web (Web Push; docs/notifications.md): the page's side. The Android app reminds you by
//      itself (trip-reminders.ts); a page cannot run with the screen off, so here the engine watches the trip
//      (WatchTrip) and sends what is due to this browser, which the service worker shows (src/sw/sw.ts):
//      - the bell beside "Leave in 12 min": time to leave, as the Android app's;
//      - while you follow a trip with Settings › "Notifications while you travel" on: your stop next (with "Vibrate
//        before your stop" on), a ride cancelled, on another platform or leaving late.
//      The browser is asked for its permission only on a tap on one of those two, never as the page loads. On an
//      iPhone Web Push only comes to the app added to the Home Screen (iOS 16.4+): the tap says how, instead. The
//      watch goes when following ends, the bell is taken back, the journey closes or the setting goes off; after
//      the trip the engine ends it by itself. When to offer
//      and what to ask are the pure rules of src/push-watch.ts. ----
import { KANTE } from '../engine.ts';
import { CLOCK, nowMs } from '../now.ts';
import { SETTINGS } from '../settings.ts';
import { textKey } from '../store.ts';
import { sharedJourneyUrl } from '../shared-journey.ts';
import { showToast } from '../toast.ts';
import { categoryMode } from '../line-colors.ts';
import { QuayNoun } from '../kante-api.ts';
import {
  fromB64url, isIOS, pushOffer, sameKey, wanted, watchRequest, watchSig, watchStep,
  type PushOffer, type WatchRide, type WatchTrip,
} from '../push-watch.ts';
import { journey, tracking } from './state.ts';
import { journeyEnd, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { canRemind, leaveTime, tripId } from './trip-reminders.ts';
import { shownJourney } from './journey-actions.ts';

/** The trip the bell is set for (tripId()), kept for a reload: the engine keeps its watch meanwhile. */
const BELL = textKey('web-bell');

function permission(): 'default' | 'granted' | 'denied' {
  return typeof Notification === 'undefined' ? 'default' : Notification.permission;
}
/** How a tap on the bell or the setting goes in this browser now (src/push-watch.ts). */
export function offer(): PushOffer {
  const nav = navigator as Navigator & { standalone?: boolean };
  return pushOffer({
    android: canRemind(),
    engine: !!KANTE?.pushKey(),
    webPush: 'PushManager' in window && 'serviceWorker' in navigator && typeof Notification !== 'undefined' && window.isSecureContext,
    ios: isIOS(nav.userAgent, nav.platform, nav.maxTouchPoints || 0),
    standalone: nav.standalone === true || matchMedia('(display-mode: standalone)').matches,
    permission: permission(),
  });
}
/** The bell (and the setting) are offered: a tap either asks, or says why it cannot. */
export const offered = () => offer() !== 'none' && !CLOCK.simulated(); // (the engine watches real time, not a simulated one)

const following = () => document.body.classList.contains('following');
export const bellSet = () => { const t = tripId(); return !!t && BELL.get() === t; };

/** Platform (trains, cable cars), Pier (boats), Bay (buses and trams), as trip-reminders.ts names them. */
const nounOf = (st: JourneyRideStep) => {
  const m = categoryMode(st.s.line.category);
  return m === 'train' || m === 'cable' ? QuayNoun.TRACK : m === 'boat' ? QuayNoun.PIER : QuayNoun.BAY;
};
/** The rides of the journey as the engine watches them: each of the engine's legs (a ride stayed on board into is
 *  `seated`), with the words and times shown. */
function watchRides(): WatchRide[] {
  const out: WatchRide[] = [];
  for (const st of journey.steps) {
    if (st.type !== 'ride') continue;
    const legs = st.s.legs, last = legs.length - 1;
    legs.forEach((l, i) => {
      if (!l.from || !l.to) return;
      // where you board and get off: the ride's own calls (live data is written into them); between: the legs'
      const from = i === 0 ? st.s.from : l.from, to = i === last ? st.s.to : l.to;
      const dep = i === 0 && st.t0 != null ? st.t0 / 1000 : from.dep ?? from.aimedDep ?? 0;
      const arr = i === last && st.t1 != null ? st.t1 / 1000 : to.arr ?? to.aimedArr ?? dep;
      out.push({
        tripId: l.tripId, serviceDate: l.serviceDate, fromSeq: l.from.seq, toSeq: l.to.seq,
        line: lineLabel(st.s.line), fromName: stopName(from), toName: stopName(to),
        platform: i === 0 ? from.quay?.label || '' : '', noun: nounOf(st),
        delayMin: from.dep != null && from.aimedDep != null ? (from.dep - from.aimedDep) / 60 : 0,
        dep, arr, seated: i > 0,
      });
    });
  }
  return out.slice(0, 8);
}
/** The journey's link, as its history entry has it (journey-nav.ts): what a tap on a notification opens. Made from
 *  the journey, not read from the address, which is another while Settings or a step is open. */
function linkOf(): string {
  const s = shownJourney();
  return s ? new URL(sharedJourneyUrl(location.href, s)).hash : '';
}
/** What the engine is to watch now, or null for nothing. */
function current(): WatchTrip | null {
  if (!offered() || !journey.conn) return null;
  const prefs = SETTINGS.prefs(), now = nowMs();
  const over = !!tracking.track?.arrived || now > journeyEnd() + 120_000;
  const at = leaveTime();
  // (the time to leave gone by: not asked for again, as after a reload)
  const bell = bellSet() && at != null && at > now;
  const want = wanted({ following: following(), bell, setting: prefs.webPush, alightBuzz: prefs.alightBuzz, over });
  const rides = want ? watchRides() : [];
  if (!want || !rides.length) return null;
  return {
    rides, want,
    leaveBeforeS: at != null ? Math.max(0, rides[0].dep - at / 1000) : 0,
    lang: KANTE?.sxLang() || 'en',
    link: linkOf(),
  };
}

/** The service worker's registration, once it is running (it is registered as the page has loaded: main.ts). */
async function registration(): Promise<ServiceWorkerRegistration | null> {
  if (!('serviceWorker' in navigator)) return null;
  const late = new Promise<null>((ok) => setTimeout(() => ok(null), 8000));
  return Promise.race([navigator.serviceWorker.ready, late]).catch(() => null);
}
/** Its PushManager: none in a browser without Web Push (Safari's tab on an iPhone, iOS before 16.4, Android's
 *  WebView), where a service worker may still be. */
async function pushManager(): Promise<PushManager | null> {
  if (!('PushManager' in window)) return null;
  return (await registration())?.pushManager ?? null;
}
/** This browser's subscription with the engine's key: made if there is none (allowed already), made again if it was
 *  made with another key. */
async function subscription(pm: PushManager): Promise<PushSubscription | null> {
  const k = KANTE?.pushKey();
  if (!k) return null;
  const key = fromB64url(k);
  let s = await pm.getSubscription().catch(() => null);
  if (s && !sameKey(s.options.applicationServerKey, key)) { await s.unsubscribe().catch(() => false); s = null; }
  return s ?? pm.subscribe({ userVisibleOnly: true, applicationServerKey: key }).catch(() => null);
}

/** The watch this browser asked for last, in any of its tabs (watchSig()): the engine keeps one a subscription, and
 *  the tabs share it, so a tab takes back only its own (watchStep()). */
const LAST = textKey('web-push-watch');
/** The watch this page asked for ('' none). */
let sent = '';
let queue: Promise<boolean> = Promise.resolve(true);
/** A failed request is tried again after this long (at once on a tap). */
const RETRY_MS = 30_000;
let failedAt = 0, failedSig = '', retryEnd = false, retryTimer = 0;
/** What a sync is: `end`, the bell taken back, following stopped, the journey closed or the setting switched off
 *  (the watch goes when nothing else is wanted); `user`, a tap (no waiting after a failure). */
interface Occasion { end?: boolean; user?: boolean }
/** Brings the engine's watch in line with what is wanted now. Cheap when nothing changed (called as the journey's
 *  head is drawn); one request at a time. true: the engine has what is wanted. */
export function sync(o: Occasion = {}): Promise<boolean> {
  const run = () => apply(o);
  queue = queue.then(run, run);
  return queue;
}
async function apply({ end = false, user = false }: Occasion): Promise<boolean> {
  const t = current();
  const sig = t ? watchSig(t) : '';
  const step = watchStep({ sig, sent, last: LAST.get(), end });
  if (step === 'none') return true;
  if (!user && sig === failedSig && Date.now() - failedAt < RETRY_MS) return false;
  const failed = () => {
    failedAt = Date.now(); failedSig = sig;
    // (tried again by itself too: an end not taken back would leave the engine saying things for a closed trip)
    retryEnd = step === 'unwatch';
    clearTimeout(retryTimer);
    retryTimer = window.setTimeout(() => void sync({ end: retryEnd }), RETRY_MS + 1000);
    return false;
  };
  if (!KANTE) return failed();
  const pm = await pushManager();
  if (step === 'unwatch') {
    const s = pm && (await pm.getSubscription().catch(() => null));
    // (no subscription any more: no watch either, the push service has told the engine or will)
    if (s) { try { await KANTE.unwatchTrip(s.endpoint); } catch { return failed(); } }
    if (LAST.get() === sent) LAST.set(null);
    sent = '';
    return true;
  }
  if (offer() !== 'ready' || !pm) return failed();
  const s = await subscription(pm);
  const req = s && t && watchRequest(s.toJSON(), t);
  if (!req) return failed();
  try { await KANTE.watchTrip(req); } catch { return failed(); }
  sent = sig;
  LAST.set(sig);
  return true;
}
/** The engine watches what this page wants now. */
const watching = () => { const t = current(); return !!t && sent === watchSig(t); };

/** Why a tap could not switch the notifications on: 'blocked' (the browser blocks them for the site), 'ios-home' (an
 *  iPhone in Safari's tab), 'ios-old', 'declined' (the question answered no), 'failed' (the engine or the push service
 *  could not be reached). */
export type PushRefusal = 'blocked' | 'ios-home' | 'ios-old' | 'declined' | 'failed';
/** Asks for the permission if it has not been given: called in a tap, before anything else waits (Safari asks only
 *  then). */
function allow(): Promise<PushRefusal | null> {
  const o = offer();
  if (o === 'ios-home' || o === 'ios-old') return Promise.resolve(o);
  if (o === 'denied') return Promise.resolve('blocked');
  if (o === 'ready') return Promise.resolve(null);
  if (o !== 'ask') return Promise.resolve('failed');
  return Notification.requestPermission().then((p) => (p === 'granted' ? null : p === 'denied' ? 'blocked' : 'declined'), () => 'failed' as const);
}
/** Says why (a toast). */
export function explain(r: PushRefusal) {
  const text = {
    'ios-home': 'On iPhone, notifications need Santiago on the Home Screen: tap Share, then “Add to Home Screen”, and open it from there (iOS 16.4 or later).',
    'ios-old': 'Notifications need iOS 16.4 or later.',
    blocked: 'Notifications are blocked for this site: allow them in the browser’s settings.',
    declined: 'Notifications are off: nothing will be sent.',
    failed: 'Notifications could not be switched on. Try again later.',
  }[r];
  showToast(text, r === 'ios-home' ? 12000 : 8000);
}

/** The bell, in a browser: on (asking for the permission on this tap), or off again. */
export async function toggleBell(): Promise<PushRefusal | void> {
  if (bellSet()) { bellOff(); return; }
  const trip = tripId();
  if (!trip) return;
  const why = await allow();
  if (why) return why;
  if (tripId() !== trip) return; // (another trip on show meanwhile)
  BELL.set(trip);
  // (set only once the engine has it: a bell shown as set that nothing rings is worse than none)
  if ((await sync({ user: true })) && watching()) return;
  if (BELL.get() === trip) { BELL.set(null); void sync({ end: true }); }
  return 'failed';
}
/** The bell's reminder taken back (another trip, Start pressed, the journey closed). */
export function bellOff() {
  if (BELL.get() == null) return;
  BELL.set(null);
  void sync({ end: true });
}
/** Another trip planned (pill.ts): the bell of a trip to another place goes, as the Android app's. */
export function plannedTo(dest: string) {
  const b = BELL.get();
  if (b && b.split('|')[0] !== dest) bellOff();
}

export function start() {
  // the setting is a tap too: it asks, and goes off again when it cannot be had
  SETTINGS.onChange((patch, by) => {
    if (!('webPush' in patch)) return;
    if (!patch.webPush) { void sync({ end: true }); return; }
    if (by) { void sync(); return; }
    void allow().then((why) => {
      if (!why) { void sync({ user: true }); return; }
      explain(why);
      SETTINGS.set({ webPush: false }, 'auto');
    });
  });
  const row = document.getElementById('setWebPushRow'), hint = document.getElementById('webPushHint');
  const input = row?.querySelector('input');
  const show = () => {
    const o = offered() ? offer() : 'none';
    if (row) row.hidden = o === 'none';
    if (hint) hint.hidden = o !== 'ios-home';
    // (the line under the switch is read with it only where it is shown)
    input?.setAttribute('aria-describedby', o === 'ios-home' ? 'setWebPushD webPushHint' : 'setWebPushD');
    // the permission taken back in the browser's settings meanwhile: the switch shows it off (a tap asks again, or
    // says where to allow them), and the watch goes
    if (o !== 'none' && o !== 'ready' && SETTINGS.prefs().webPush) SETTINGS.set({ webPush: false }, 'auto');
    if (o === 'ready') void sync();
  };
  KANTE?.onMeta(show);
  SETTINGS.onOpen(show);
  show();
}
