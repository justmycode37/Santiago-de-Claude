// Notifications on the web (docs/notifications.md): when the app offers them and asks the engine to watch a trip
// (src/push-watch.ts), and how a push message becomes the notification the service worker shows (src/push-note.ts).
// Offline; exit code 1 on any failure.
//
//   node tools/test_push.mts
import { fromB64url, isIOS, pushOffer, sameKey, wanted, watchRequest, watchSig, watchStep, type PushEnv, type WatchTrip } from '../src/push-watch.ts';
import { pushNote, windowFor } from '../src/push-note.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- whether they are offered, and how a tap goes
const env: PushEnv = { android: false, engine: true, webPush: true, ios: false, standalone: false, permission: 'default' };
check(pushOffer(env) === 'ask', 'a browser with Web Push and an engine that sends: the tap asks');
check(pushOffer({ ...env, permission: 'granted' }) === 'ready', 'allowed before: ready, no question');
check(pushOffer({ ...env, permission: 'denied' }) === 'denied', 'blocked: the tap says where to allow them');
check(pushOffer({ ...env, android: true, permission: 'granted' }) === 'none', 'the Android app notifies by itself: never twice');
check(pushOffer({ ...env, engine: false }) === 'none', 'an engine without push: not offered');
check(pushOffer({ ...env, webPush: false }) === 'none', 'a browser without Web Push: not offered');
check(pushOffer({ ...env, ios: true, webPush: false }) === 'ios-home', 'Safari on an iPhone, in a tab: how to add it to the Home Screen');
check(pushOffer({ ...env, ios: true, standalone: true, webPush: false }) === 'ios-old', 'on the Home Screen of an iOS before 16.4: needs a newer one');
check(pushOffer({ ...env, ios: true, standalone: true }) === 'ask', 'on the Home Screen of iOS 16.4+: the tap asks');
check(isIOS('Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X)', 'iPhone', 5), 'an iPhone');
check(isIOS('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)', 'MacIntel', 5), 'an iPad that says it is a Mac');
check(!isIOS('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)', 'MacIntel', 0), 'a Mac');
check(!isIOS('Mozilla/5.0 (Linux; Android 16; Pixel 9)', 'Linux armv8l', 5), 'an Android phone');

// ---- when to watch, and what
const base = { following: false, bell: false, setting: false, alightBuzz: true, over: false };
check(wanted(base) === null, 'nothing set: no watch (unsubscribed)');
check(JSON.stringify(wanted({ ...base, bell: true })) === JSON.stringify({ leave: true, alight: false, changes: false }), 'the bell: time to leave only');
check(wanted({ ...base, following: true }) === null, 'following without the setting: no watch');
check(JSON.stringify(wanted({ ...base, following: true, setting: true })) === JSON.stringify({ leave: false, alight: true, changes: true }), 'following with it: the changes and your stop');
check(JSON.stringify(wanted({ ...base, following: true, setting: true, alightBuzz: false })) === JSON.stringify({ leave: false, alight: false, changes: true }), '"Vibrate before your stop" off: no "your stop next"');
check(JSON.stringify(wanted({ ...base, following: true, setting: true, bell: true })) === JSON.stringify({ leave: false, alight: true, changes: true }), 'under way: no reminder to leave');
check(wanted({ ...base, following: true, setting: true, bell: true, over: true }) === null, 'the trip over: unsubscribed');

const trip: WatchTrip = {
  rides: [{ tripId: '1.TA.91-8', serviceDate: '2027-01-15', fromSeq: 3, toSeq: 9, line: 'IC 8', fromName: 'Bern', toName: 'Zürich HB',
    platform: '7', noun: 3, delayMin: 1.2, dep: 1_800_001_800.4, arr: 1_800_005_400, seated: false }],
  leaveBeforeS: 540.6, want: { leave: true, alight: false, changes: false }, lang: 'de', link: '#r=d1~abc',
};
const sub = { endpoint: 'https://fcm.googleapis.com/fcm/send/x', keys: { p256dh: 'BCVx', auth: 'BTBZ' } };
const req = watchRequest(sub, trip)!;
check(req.subscription.endpoint === sub.endpoint && req.subscription.p256dh === 'BCVx' && req.subscription.auth === 'BTBZ', 'the subscription as the browser gives it');
check(req.leaveBeforeS === 541 && req.rides[0].dep === 1_800_001_800 && req.rides[0].delayMin === 1, 'whole seconds and minutes');
check(req.link === '#r=d1~abc' && req.lang === 'de' && req.rides[0].noun === 3, 'the journey\'s link, the language, the platform\'s noun');
check(watchRequest(sub, { ...trip, want: { leave: false, alight: true, changes: true } })!.leaveBeforeS === undefined, 'no bell: no reminder to leave');
check(watchRequest(sub, { ...trip, link: 'https://evil.example/' })!.link === '', 'only a link within the app');
check(watchRequest(sub, { ...trip, rides: [{ ...trip.rides[0], toName: 'A\u0007B' }] })!.rides[0].toName === 'A B', 'no control characters');
check(watchRequest({ endpoint: sub.endpoint }, trip) === null, 'a subscription without keys: nothing to ask');
check(watchSig(trip) === watchSig({ ...trip, rides: [{ ...trip.rides[0], dep: trip.rides[0].dep + 300, delayMin: 5, platform: '9' }] }), 'live times and platforms do not make another watch (the engine follows them)');
check(watchSig(trip) !== watchSig({ ...trip, rides: [{ ...trip.rides[0], tripId: 'other' }] }), 'another ride does');
check(watchSig(trip) !== watchSig({ ...trip, want: { leave: false, alight: true, changes: true } }), 'so does following it');

// ---- when to ask, and when to take it back (one watch for all the tabs of a browser)
const step = (sig: string, sent: string, last: string | null, end = false) => watchStep({ sig, sent, last, end });
check(step('X', '', null) === 'watch' && step('Y', 'X', 'X') === 'watch', 'a trip wanted: asked for, again when it changes');
check(step('X', 'X', 'Y') === 'none', 'asked for already by this page: not again on each redraw (no tug of war with another tab)');
check(step('', '', 'X') === 'none', 'a page just opened, or another tab on the map: the watch stays');
check(step('', 'X', 'X') === 'none', 'another connection looked at while the bell is set for one: the watch stays');
check(step('', 'X', 'X', true) === 'unwatch', 'the bell taken back, following stopped, the journey closed: taken back');
check(step('', 'X', 'Y', true) === 'none', 'another tab asked for another since: its watch stays');
check(step('', '', 'X', true) === 'none', 'an end in a page that asked for nothing: nothing to take back');
check(step('Y', 'X', 'X', true) === 'watch', 'an end with another trip wanted: that one replaces it');

const key = fromB64url('BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8');
check(key.length === 65 && key[0] === 4, 'the engine\'s key as the bytes subscribe() takes');
check(sameKey(key.slice().buffer, key) && !sameKey(new Uint8Array(65).buffer, key) && !sameKey(null, key), 'a subscription made with another key is told apart');

// ---- a push message as the notification
const scope = 'https://example.org/Santiago-de-Claude/';
const n = pushNote(JSON.stringify({ title: 'Gleisänderung', body: 'IC 8 um 09:30 ab Bern: Gleis 9 statt 7.', tag: 'trip-Ab3dE6fG9h', url: '#r=d1~abc' }), scope, true, 'de-CH');
check(n.title === 'Gleisänderung' && n.options.body.startsWith('IC 8 um 09:30'), 'title and body as sent');
check(n.options.tag === 'trip-Ab3dE6fG9h' && n.options.renotify, 'tagged by its trip: a newer one replaces it, and still alerts');
check(n.options.data.url === scope + '#r=d1~abc', 'a tap opens the app at the trip');
check(n.options.actions?.[0].title === 'Reise anzeigen', 'a button where the browser has them, in its language');
check(!pushNote('{}', scope).options.actions, 'no buttons where it has none');
check(n.options.icon === scope + 'icons/icon-192.png', 'the app\'s icon');
const odd = pushNote(JSON.stringify({ title: 7, url: 'https://evil.example/', tag: '../x' }), scope);
check(odd.title === 'Santiago' && odd.options.data.url === scope && odd.options.tag === 'trip', 'anything else: the app\'s name, the app, one tag');
check(pushNote('not json', scope).title === 'Santiago' && pushNote(null, scope).options.body === '', 'not a message: still a notification');
check(windowFor([scope + '#settings', scope + '#r=d1~abc'], scope + '#r=d1~abc', scope) === 1, 'the window on that trip comes forward');
check(windowFor(['https://other.example/', scope + '#settings'], scope + '#r=x', scope) === 1, 'else one of the app\'s');
check(windowFor(['https://other.example/'], scope + '#r=x', scope) === -1, 'none: the app opens');

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exit(1);
