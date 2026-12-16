// ---- Notifications on the web (Web Push, docs/notifications.md): what the browser and the engine are asked, as pure
//      functions, for src/app/web-push.ts (the page) and the tests (tools/test_push.mts). A page cannot follow a trip
//      with the screen off, so the engine does (WatchTrip) and sends what the Android app's own reminders say: time to
//      leave (the bell), your stop next, and a ride cancelled, on another platform or late. Nothing here touches the
//      page. ----

/** Whether this browser is offered the notifications, and how a tap on them goes:
 *  - 'none': not offered (the Android app, which has its own; an engine without push; a browser without Web Push);
 *  - 'ios-home': an iPhone or iPad in Safari's tab: Web Push only comes to the app added to the Home Screen
 *    (iOS 16.4 and later), so the tap says how;
 *  - 'ios-old': added to the Home Screen, but an iOS before 16.4 (no PushManager): the tap says it needs a newer one;
 *  - 'denied': the browser blocks notifications for the site: the tap says where to allow them;
 *  - 'ask': the tap asks for the permission (never asked without one);
 *  - 'ready': allowed. */
export type PushOffer = 'none' | 'ios-home' | 'ios-old' | 'denied' | 'ask' | 'ready';

export interface PushEnv {
  /** The Android app (its Remind plugin: trip-reminders.ts), which notifies by itself: never both. */
  android: boolean;
  /** The engine sends push messages (meta feature "push" and its key). */
  engine: boolean;
  /** window.PushManager, navigator.serviceWorker and window.Notification are there. */
  webPush: boolean;
  ios: boolean;
  /** Started from the Home Screen (display-mode: standalone, or iOS's navigator.standalone). */
  standalone: boolean;
  /** Notification.permission ('default' when there is none). */
  permission: 'default' | 'granted' | 'denied';
}

export function pushOffer(e: PushEnv): PushOffer {
  if (e.android || !e.engine) return 'none';
  if (e.ios && !e.standalone) return 'ios-home';
  if (!e.webPush) return e.ios ? 'ios-old' : 'none';
  return e.permission === 'denied' ? 'denied' : e.permission === 'granted' ? 'ready' : 'ask';
}

/** An iPhone, iPod or iPad (iPadOS says it is a Mac, but one with touch). */
export const isIOS = (ua: string, platform: string, touchPoints: number) =>
  /\b(iPhone|iPad|iPod)\b/.test(ua) || (platform === 'MacIntel' && touchPoints > 1);

/** What the engine is to say for the trip on show. */
export interface Want { leave: boolean; alight: boolean; changes: boolean }

/** What is wanted of the engine now, or null for no watch at all:
 *  - the bell set for this trip, before you start: time to leave;
 *  - following it with "Notifications while you travel" on: the changes, and your stop next with "Vibrate before your
 *    stop" on (as the Android app notifies your stop with the screen off);
 *  - nothing once the trip is over. */
export function wanted(o: { following: boolean; bell: boolean; setting: boolean; alightBuzz: boolean; over: boolean }): Want | null {
  if (o.over) return null;
  const leave = o.bell && !o.following;
  const changes = o.following && o.setting;
  const alight = changes && o.alightBuzz;
  return leave || changes ? { leave, alight, changes } : null;
}

/** One ride of the trip as the engine watches it (WatchedRide): seconds, minutes, the API's QuayNoun. */
export interface WatchRide {
  tripId: string; serviceDate: string; fromSeq: number; toSeq: number;
  line: string; fromName: string; toName: string;
  platform: string; noun: number; delayMin: number;
  /** Unix seconds, as shown. */
  dep: number; arr: number;
  /** On board already as it starts (the leg before goes on as this trip). */
  seated: boolean;
}
export interface WatchTrip {
  rides: WatchRide[];
  /** The walk before the first ride, seconds (the bell's "time to leave" comes that much and a minute before it). */
  leaveBeforeS: number;
  want: Want;
  /** 'de', 'fr', 'it' or 'en'. */
  lang: string;
  /** What a tap on a notification opens: the journey's link ('#r=…'), or '' for the app. */
  link: string;
}
/** A browser's subscription as PushSubscription.toJSON() gives it. */
export interface SubJSON { endpoint?: string; keys?: Record<string, string> }

/** The WatchTrip request for `t`, for the subscription `sub`; null when the subscription has no keys. */
export function watchRequest(sub: SubJSON, t: WatchTrip) {
  const p256dh = sub.keys?.p256dh, auth = sub.keys?.auth;
  if (!sub.endpoint || !p256dh || !auth) return null;
  return {
    subscription: { endpoint: sub.endpoint, p256dh, auth },
    rides: t.rides.map((r) => ({
      tripId: r.tripId, serviceDate: r.serviceDate, fromSeq: r.fromSeq, toSeq: r.toSeq,
      line: clip(r.line), fromName: clip(r.fromName), toName: clip(r.toName), platform: clip(r.platform),
      noun: r.noun, delayMin: Math.round(r.delayMin), dep: Math.round(r.dep), arr: Math.round(r.arr), seated: r.seated,
    })),
    leaveBeforeS: t.want.leave ? Math.max(0, Math.round(t.leaveBeforeS)) : undefined,
    alight: t.want.alight,
    changes: t.want.changes,
    lang: t.lang,
    link: t.link.startsWith('#') && t.link.length <= 2000 ? t.link : '',
  };
}
/** Words as the engine takes them: no control characters, 200 at most. */
const clip = (s: string) => s.replace(/\p{Cc}/gu, ' ').slice(0, 200);

/** What makes a watch another one: its rides (trips and stops), what is wanted and the language;
 *  not the live times, which the engine follows itself. */
export const watchSig = (t: WatchTrip) => JSON.stringify([
  t.rides.map((r) => [r.tripId, r.serviceDate, r.fromSeq, r.toSeq, r.seated]),
  t.want, t.lang, t.want.leave ? Math.round(t.leaveBeforeS / 60) : 0,
]);

/** What to do so that the engine watches what is wanted (one watch a subscription, so one for all the tabs of a
 *  browser): `sig` the watch wanted now ('' none), `sent` the one this page asked for ('' none), `last` the one the
 *  browser asked for last, in any tab (store.ts), `end` whether this is an end (the bell taken back, following
 *  stopped, the journey closed, the setting switched off):
 *  - 'watch': another trip, or something else wanted of it;
 *  - 'unwatch': at an end, the watch this page asked for, while it is still the browser's;
 *  - 'none': nothing else. Nothing wanted is no end by itself: a page just opened, another tab on the map, a reload
 *    before the journey is planned again, another connection looked at while the bell is set for one; each leaves
 *    the watch as it is (the engine ends it an hour after the trip at the latest). */
export function watchStep(o: { sig: string; sent: string; last: string | null; end: boolean }): 'watch' | 'unwatch' | 'none' {
  if (o.sig) return o.sig === o.sent ? 'none' : 'watch';
  return o.end && !!o.sent && o.sent === o.last ? 'unwatch' : 'none';
}

/** base64url → bytes (the engine's VAPID key, for PushManager.subscribe()). */
export function fromB64url(s: string): Uint8Array<ArrayBuffer> {
  const b64 = s.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (s.length % 4)) % 4);
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
/** Whether a subscription was made with this key (a new engine key makes the old subscriptions useless). */
export function sameKey(a: ArrayBuffer | null | undefined, key: Uint8Array): boolean {
  if (!a || a.byteLength !== key.length) return false;
  const v = new Uint8Array(a);
  return v.every((b, i) => b === key[i]);
}
