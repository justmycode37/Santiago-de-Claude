// A change to a followed trip while the app is out of sight (src/app/trip-reminders.ts): a ride that is cancelled, or
// leaves from another platform than the one shown when you last looked, comes as a notification; in sight, nothing
// is said (the sheet shows it), nor for a ride behind you, nor with "Trip on the lock screen" off. trip-reminders.ts
// is imported as it is, with the page it reads (the journey, the settings, the Android app's Remind plugin, the
// document) faked. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_trip_changes.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};

// ---- The page ----
const T = Date.UTC(2026, 11, 10, 5, 0);
const prefs = { tripNotice: true, alightBuzz: false };
fake('../src/settings.ts', { SETTINGS: { prefs: () => prefs, onChange: nothing } });
let now = T;
fake('../src/now.ts', { CLOCK: { offset: () => 0 }, nowMs: () => now });
/** What the reminders keep (store.ts jsonKey(): read through clean(), not kept when empty). */
let kept: string | null = null;
interface Spec { clean(saved: unknown): unknown; default(): unknown; empty?(v: unknown): boolean }
fake('../src/store.ts', { jsonKey: (_name: string, spec: Spec) => ({
  get: () => (kept == null ? spec.default() : spec.clean(JSON.parse(kept)) ?? spec.default()),
  set: (v: unknown) => { kept = spec.empty?.(v) ? null : JSON.stringify(v); },
}) });
const stop = (name: string, label: string) => ({ quay: { stationName: name, label } });
interface Ride { type: 'ride'; t0: number; t1: number; s: { line: { category: string; name: string }; from: ReturnType<typeof stop>; to: ReturnType<typeof stop>;
  legs: { tripId: string; serviceDate: string; cancelled?: boolean }[]; live: { trip?: { cancelled?: boolean } }[] } }
const ride = (line: string, category: string, from: string, plat: string, t0: number, trip: string): Ride => ({
  type: 'ride', t0, t1: t0 + 30 * 60_000,
  s: { line: { category, name: line }, from: stop(from, plat), to: stop('Thun', '4'), legs: [{ tripId: trip, serviceDate: '2026-12-10' }], live: [{}] },
});
const journey = { conn: { t0: T }, dest: { title: 'Thun' }, steps: [] as (Ride | { type: 'walk' })[] };
const tracking = { track: null as null | { i: number; off?: boolean; arrived?: boolean; missed?: Ride | null } };
fake('../src/app/state.ts', { journey, tracking });
fake('../src/app/journey-steps.ts', {
  fmtTime: (t: number) => new Date(t).toISOString().slice(11, 16),
  journeyEnd: () => T + 3600_000,
  journeyStart: () => T,
  lineLabel: (l: { name: string }) => l.name,
  stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
});
fake('../src/line-colors.ts', { categoryMode: (c: string) => (c === 'B' ? 'bus' : 'train') });

const scheduled: { id: number; at: number; title: string; body: string }[] = [];
const cancelled: number[] = [];
const g = globalThis as Record<string, unknown>;
g.window = { Capacitor: { Plugins: { Remind: {
  schedule: (o: { id: number; at: number; title: string; body: string }) => { scheduled.push(o); return Promise.resolve(); },
  cancel: (o: { id: number }) => { cancelled.push(o.id); return Promise.resolve(); },
  ongoing: () => Promise.resolve(), clearOngoing: () => Promise.resolve(),
} } } };
const docListeners: Record<string, (() => void)[]> = {};
const classes = new Set<string>(['following']);
const doc = {
  visibilityState: 'visible',
  body: { classList: { contains: (c: string) => classes.has(c) } },
  getElementById: () => null,
  addEventListener: (type: string, fn: () => void) => { (docListeners[type] ||= []).push(fn); },
};
g.document = doc;
const winListeners: Record<string, (() => void)[]> = {};
g.addEventListener = (type: string, fn: () => void) => { (winListeners[type] ||= []).push(fn); };
const setVisible = (visible: boolean) => { doc.visibilityState = visible ? 'visible' : 'hidden'; (docListeners.visibilitychange || []).forEach((f) => f()); };
/** A poll (live-engine.ts): the rides noted as they are before it (seeRides()), what it finds, then 'app:live-changed'. */
const live = (change: () => void = nothing) => { reminders.seeRides(); change(); (winListeners['app:live-changed'] || []).forEach((f) => f()); };

type Reminders = { start(): void; seeRides(): void; chipText(now: number): string };
let reminders: Reminders = await import(new URL('../src/app/trip-reminders.ts', import.meta.url).href);
reminders.start();

// ---- The trip: a walk, the S1 from Bern on platform 49, then the bus 8 from Thun on bay B ----
const s1 = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, 'ch:s1');
const bus = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:b8');
journey.steps = [{ type: 'walk' }, s1, bus];
const last = () => scheduled[scheduled.length - 1];

console.log('in sight');
live();
live(() => { s1.s.from.quay.label = '7'; });
check(scheduled.length === 0, 'a platform changed while the app is in sight: nothing said (the sheet shows it)');

console.log('out of sight');
setVisible(false);
live();
check(scheduled.length === 0, 'new live data with nothing changed since you looked: nothing');
live(() => { s1.s.from.quay.label = ''; });
check(scheduled.length === 0, 'a poll that names no platform: nothing (not a change)');
live(() => { s1.s.from.quay.label = '12'; });
check(scheduled.length === 1 && scheduled[0].id === 950 && scheduled[0].title === 'Platform changed'
  && scheduled[0].body === 'The S1 at 05:10 from Bern leaves from Platform 12, not 7.', `a platform changed: said, from the one you saw, past a poll without one (${scheduled[0]?.body})`);
live();
check(scheduled.length === 1, 'the same live data again: not said twice');
live(() => { bus.s.live[0].trip = { cancelled: true }; });
check(scheduled.length === 2 && last().title === 'Ride cancelled'
  && last().body === 'The S1 at 05:10 from Bern leaves from Platform 12, not 7. The 8 at 05:50 from Thun is cancelled. Open the app for another way.',
  `a ride cancelled: said, with the change before it (one notification) (${last()?.body})`);
live(() => { s1.s.from.quay.label = '13'; });
check(scheduled.length === 3 && last().title === 'Ride cancelled' && /Platform 13, not 12\. The 8 at 05:50 from Thun is cancelled/.test(last().body),
  `a platform changed after a ride was cancelled: the cancellation is still said (${last()?.body})`);
live(() => { bus.s.live[0].trip = {}; });
check(scheduled.length === 4 && last().title === 'Platform changed' && last().body === 'The S1 at 05:10 from Bern leaves from Platform 13, not 12.',
  `a ride no longer cancelled: the notification no longer says it is (${last()?.body})`);
setVisible(true);
setVisible(false);
live(() => { bus.s.from.quay.label = 'C'; });
check(scheduled.length === 5 && last().title === 'Platform changed' && last().body === 'The 8 at 05:50 from Thun leaves from Bay C, not B.', `a bus: its bay; what you saw since is not said again (${last()?.body})`);

console.log('behind you, gone, off, not followed');
tracking.track = { i: 2 }; // (on the bus now: the S1 is behind you)
live(() => { s1.s.from.quay.label = '14'; });
check(scheduled.length === 5, 'a ride behind you: nothing');
tracking.track = null;
s1.t0 = T - 60_000; // (due a minute ago, not come yet)
live(() => { s1.s.live[0].trip = { cancelled: true }; });
check(scheduled.length === 6 && /The S1 at 04:59 from Bern is cancelled/.test(last().body), `a ride due a minute ago, then cancelled: said (you may still be waiting for it) (${last()?.body})`);
s1.s.live[0].trip = {};
s1.t0 = T - 3 * 60_000;
live(() => { s1.s.from.quay.label = '15'; });
check(scheduled.length === 6, 'a ride that left some minutes ago: nothing');
s1.t0 = T + 10 * 60_000;
prefs.tripNotice = false;
live(() => { s1.s.from.quay.label = '16'; });
check(scheduled.length === 6, '"Trip on the lock screen" off: nothing');
prefs.tripNotice = true;
classes.delete('following');
live(() => { s1.s.from.quay.label = '17'; });
check(scheduled.length === 6, 'the trip no longer followed: nothing');

console.log('back in sight');
classes.add('following');
setVisible(true);
check(cancelled.includes(950), 'in sight again: the notification of a change is taken away (the sheet says it)');

console.log('a journey planned again while out of sight');
setVisible(false); // (noted: still the journey before)
const s2 = ride('S2', 'S', 'Bern', '3', T + 20 * 60_000, 'ch:s2');
journey.steps = [{ type: 'walk' }, s2]; // (the new journey, before its first poll)
live(() => { s2.s.from.quay.label = '5'; });
check(scheduled.length === 7 && last().body === 'The S2 at 05:20 from Bern leaves from Platform 5, not 3.', `its first poll changes a platform: said (${last()?.body})`);
check(!/S1|The 8/.test(last().body), `the rides of the journey before are not said with it (${last()?.body})`);

console.log('a ride that has left');
setVisible(true);
setVisible(false);
live(() => { s2.s.from.quay.label = '6'; });
const before = scheduled.length;
s2.t0 = T - 3 * 60_000; // (it left)
const s3 = ride('S3', 'S', 'Bern', '9', T + 30 * 60_000, 'ch:s3');
journey.steps = [{ type: 'walk' }, s2, s3];
live();
live(() => { s3.s.from.quay.label = '10'; });
check(scheduled.length === before + 1 && last().body === 'The S3 at 05:30 from Bern leaves from Platform 10, not 9.', `a later change: the ride that left is not said again (${last()?.body})`);

console.log('the Live Update chip: how long until what comes next');
{
  const a = ride('S1', 'S', 'Bern', '49', T + 4 * 60_000, 'ch:c1'), b = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:c2');
  journey.steps = [{ type: 'walk' }, a, b];
  check(reminders.chipText(T) === '4 min', `waiting: the minutes to the next ride (${reminders.chipText(T)})`);
  check(reminders.chipText(T + 4 * 60_000 + 10_000) === '30 min', `on it: the minutes to your stop (${reminders.chipText(T + 4 * 60_000 + 10_000)})`);
  check(reminders.chipText(T + 34 * 60_000 + 30_000) === '16 min', `between rides: the next one (${reminders.chipText(T + 34 * 60_000 + 30_000)})`);
  check(reminders.chipText(T + 50 * 60_000 - 20_000) === 'Now', `leaving: "Now" (${reminders.chipText(T + 50 * 60_000 - 20_000)})`);
  check(reminders.chipText(T - 70 * 60_000) === '05:04', `an hour or more off: the time (${reminders.chipText(T - 70 * 60_000)})`);
  check(reminders.chipText(T + 60 * 60_000 + 30_000) === '20 min', `on the last ride: the minutes to your stop (${reminders.chipText(T + 60 * 60_000 + 30_000)})`);
  check(reminders.chipText(T + 81 * 60_000) === '', `the trip over: no chip (${reminders.chipText(T + 81 * 60_000)})`);
  tracking.track = { i: 2, arrived: true };
  check(reminders.chipText(T) === '', `arrived: no chip (${reminders.chipText(T)})`);
  tracking.track = null;
  (a.s.legs[0] as { cancelled?: boolean }).cancelled = true;
  check(reminders.chipText(T) === '', `the next ride cancelled: no chip, not a count to it (${reminders.chipText(T)})`);
  check(reminders.chipText(T + 34 * 60_000 + 30_000) === '16 min', `the cancelled ride behind: the next one (${reminders.chipText(T + 34 * 60_000 + 30_000)})`);
}

console.log('your stop with the screen off: the notifications follow the live times');
const stops = () => scheduled.filter((o) => o.id >= 100 && o.id < 900);
const at = (id: number) => stops().filter((o) => o.id === id).at(-1)?.at;
const booked = (id: number, since: number) => stops().slice(since).filter((o) => o.id === id);
const keptStops = () => (kept ? (JSON.parse(kept) as { stops: { id: number; state: string }[] }).stops : []);
let trips = 0;
/** A trip (the S1 reaching your stop at T+40, the bus at T+80) followed in sight, then the screen off at T; n, c: the
 *  notifications set and taken back before. */
function screenOff(a1 = T + 40 * 60_000) {
  now = T;
  tracking.track = null;
  setVisible(true);
  const a = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, `ch:a${++trips}`), b = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, `ch:b${trips}`);
  a.t1 = a1;
  journey.steps = [{ type: 'walk' }, a, b];
  const n = stops().length, c = cancelled.length;
  setVisible(false);
  return { a, b, n, c };
}
prefs.alightBuzz = true;
{
  const { a, b } = screenOff();
  check(stops().length === 2 && at(101) === a.t1 - 120_000 && at(102) === b.t1 - 120_000, `out of sight: one for each ride, two minutes before your stop (${stops().length})`);
  let n = stops().length;
  live();
  check(stops().length === n, 'new live data, the times as they were: not set again');
  live(() => { a.t1 += 6 * 60_000; });
  check(stops().length === n + 1 && at(101) === a.t1 - 120_000, `the S1 6 min late: its notification moved with it (${at(101) === undefined ? '' : new Date(at(101)!).toISOString().slice(11, 16)})`);
  n = stops().length;
  live(() => { a.t1 += 10_000; });
  live(() => { a.t1 += 10_000; });
  live(() => { a.t1 += 10_000; });
  check(stops().length === n, 'moved 10 s three times (30 s): left as it is');
  live(() => { a.t1 += 10_000; });
  check(stops().length === n + 1 && at(101) === a.t1 - 120_000, 'moved 10 s once more (40 s since it was set): set again');
  n = stops().length;
  const c = cancelled.length;
  live(() => { b.s.live[0].trip = { cancelled: true }; });
  check(cancelled.slice(c).includes(102) && stops().length === n, 'the bus cancelled: its notification taken back');
  check(keptStops().find((x) => x.id === 102)?.state === 'off', 'the bus cancelled: kept as taken back (an app started again does not take it back twice)');
  live(() => { b.s.live[0].trip = {}; });
  check(stops().length === n + 1 && at(102) === b.t1 - 120_000, 'the bus no longer cancelled: set again');
  check(keptStops().find((x) => x.id === 102)?.state === 'set' && keptStops().length === 2, `the bus no longer cancelled: kept as set, once (${kept})`);
  n = stops().length;
  live(() => { a.t1 = T + 60_000; });
  check(stops().length === n + 1 && at(101) === T, 'the S1 caught up, now under two minutes from your stop: it comes now');
  n = stops().length;
  live(() => { a.t1 = T + 40 * 60_000; });
  check(stops().length === n, 'one that has come: not set again');
  const c2 = cancelled.length;
  setVisible(true);
  check(cancelled.slice(c2).includes(101) && cancelled.slice(c2).includes(102), 'in sight again: taken back (the app buzzes itself)');
}
{
  const { a } = screenOff();
  now = T + 39 * 60_000; // (come at 05:38)
  const n = stops().length, c = cancelled.length;
  live(() => { a.t1 += 5 * 60_000; });
  live(() => { a.s.live[0].trip = { cancelled: true }; });
  tracking.track = { i: 2 };
  live();
  check(stops().length === n && !cancelled.slice(c).includes(101), 'one that has come, then late, cancelled, behind you: left as it is');
}
{
  const { a, n } = screenOff();
  now = T + 37.5 * 60_000; // (a poll late: the S1 is now due at 05:37, before this one)
  live(() => { a.t1 = T + 37.4 * 60_000; });
  check(booked(101, n).length === 2 && at(101) === now, `the arrival moved into the past before it came: it comes now, not taken back (${booked(101, n).length})`);
}
{
  const { a, n } = screenOff(T + 60_000);
  check(booked(101, n).length === 0 && booked(102, n).length === 1, 'out of sight with the S1 within two minutes of your stop: none for it (the app buzzed)');
  live(() => { a.t1 = T + 10 * 60_000; });
  check(booked(101, n).length === 0, 'that S1 then 9 min late: still none (not a second one)');
}
{
  const { a, n } = screenOff();
  live(() => { a.s.live[0].trip = { cancelled: true }; });
  now = T + 39 * 60_000;
  live(() => { a.s.live[0].trip = {}; });
  check(booked(101, n).length === 2 && at(101) === now, 'cancelled, then no longer cancelled within the two minutes: it comes now (it never came)');
}
{
  const { a, b, n, c } = screenOff();
  now = T + 39 * 60_000; // (the S1's has come)
  const x = ride('IR 15', 'IR', 'Bern', '6', T + 30 * 60_000, 'ch:x1');
  x.t1 = T + 45 * 60_000;
  journey.steps = [{ type: 'walk' }, x, a]; // (Update route while out of sight: the IR first, the S1 now in the bus's place)
  live();
  const mine = booked(101, n).at(-1);
  check(booked(101, n).length === 2 && /IR 15/.test(mine?.body ?? '') && mine?.at === T + 43 * 60_000, `another ride in the S1's place: its own notification (${mine?.body})`);
  check(!cancelled.slice(c).includes(101), 'the S1\'s, come already: not taken back');
  check(cancelled.slice(c).includes(102) && booked(102, n).length === 1, 'the bus gone: its notification taken back; the S1 now in its place: not said again');
  void b;
}
{
  const { a, n, c } = screenOff();
  tracking.track = { i: 1, missed: a }; // (it left without you)
  live();
  check(cancelled.slice(c).includes(101) && booked(101, n).length === 1, 'a ride you missed: its notification taken back');
  tracking.track = null;
}

console.log('the app started again by Android while out of sight');
{
  now = T;
  tracking.track = null;
  setVisible(true);
  const a = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, 'ch:k1'), b = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:k2');
  journey.steps = [{ type: 'walk' }, a, b];
  // what the app before set: the S1's (with its ride), and the bus's as the first apps kept it (its id only)
  kept = JSON.stringify({ leave: null, stops: [{ id: 101, key: 'ch:k1@2026-12-10>Thun', at: a.t1, fire: a.t1 - 120_000, state: 'set' }, 102, 102] });
  for (const k of Object.keys(docListeners)) delete docListeners[k];
  for (const k of Object.keys(winListeners)) delete winListeners[k];
  doc.visibilityState = 'hidden';
  reminders = await import(new URL('../src/app/trip-reminders.ts?again', import.meta.url).href);
  reminders.start();
  check(keptStops().map((x) => x.id).join() === '101,102', `kept as it was, without the same id twice (${keptStops().map((x) => x.id)})`);
  const n = stops().length, c = cancelled.length;
  live(() => { a.t1 += 5 * 60_000; b.s.live[0].trip = { cancelled: true }; });
  check(booked(101, n).length === 1 && at(101) === a.t1 - 120_000, 'the S1 5 min late: its notification moved');
  check(cancelled.slice(c).includes(102), 'the bus cancelled: the notification the app before set taken back');
  check(keptStops().map((x) => x.id).join() === '101', `kept: the S1's, once; the bus's no longer (${keptStops().map((x) => x.id)})`);
}
prefs.alightBuzz = false;

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
