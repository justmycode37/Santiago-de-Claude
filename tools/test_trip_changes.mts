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
fake('../src/now.ts', { CLOCK: { offset: () => 0 }, nowMs: () => T });
fake('../src/store.ts', { jsonKey: () => ({ get: () => ({ leave: null, stops: [] }), set: nothing }) });
const stop = (name: string, label: string) => ({ quay: { stationName: name, label } });
interface Ride { type: 'ride'; t0: number; t1: number; s: { line: { category: string; name: string }; from: ReturnType<typeof stop>; to: ReturnType<typeof stop>;
  legs: { tripId: string; serviceDate: string; cancelled?: boolean }[]; live: { trip?: { cancelled?: boolean } }[] } }
const ride = (line: string, category: string, from: string, plat: string, t0: number, trip: string): Ride => ({
  type: 'ride', t0, t1: t0 + 30 * 60_000,
  s: { line: { category, name: line }, from: stop(from, plat), to: stop('Thun', '4'), legs: [{ tripId: trip, serviceDate: '2026-12-10' }], live: [{}] },
});
const journey = { conn: { t0: T }, dest: { title: 'Thun' }, steps: [] as (Ride | { type: 'walk' })[] };
const tracking = { track: null as null | { i: number; off?: boolean; arrived?: boolean } };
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

const reminders: { start(): void; seeRides(): void; chipText(now: number): string } = await import(new URL('../src/app/trip-reminders.ts', import.meta.url).href);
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
{
  const a = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, 'ch:a1'), b = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:a2');
  journey.steps = [{ type: 'walk' }, a, b];
  tracking.track = null;
  setVisible(true);
  prefs.alightBuzz = true;
  const stops = () => scheduled.filter((o) => o.id >= 100 && o.id < 900);
  const at = (id: number) => stops().filter((o) => o.id === id).at(-1)?.at;
  setVisible(false);
  check(stops().length === 2 && at(101) === a.t1 - 120_000 && at(102) === b.t1 - 120_000, `out of sight: one for each ride, two minutes before your stop (${stops().length})`);
  let n = stops().length;
  live();
  check(stops().length === n, 'new live data, the times as they were: not set again');
  live(() => { a.t1 += 6 * 60_000; });
  check(stops().length === n + 1 && at(101) === a.t1 - 120_000, `the S1 6 min late: its notification moved with it (${at(101) === undefined ? '' : new Date(at(101)!).toISOString().slice(11, 16)})`);
  n = stops().length;
  live(() => { a.t1 += 10_000; });
  check(stops().length === n, 'moved 10 s: left as it is');
  const c = cancelled.length;
  live(() => { b.s.live[0].trip = { cancelled: true }; });
  check(cancelled.slice(c).includes(102) && stops().length === n, 'the bus cancelled: its notification taken back');
  live(() => { b.s.live[0].trip = {}; });
  check(stops().length === n + 1 && at(102) === b.t1 - 120_000, 'the bus no longer cancelled: set again');
  n = stops().length;
  live(() => { a.t1 = T + 60_000; });
  check(stops().length === n + 1 && at(101) === T, 'the S1 caught up, now under two minutes from your stop: it comes now');
  n = stops().length;
  live(() => { a.t1 = T + 40 * 60_000; });
  check(stops().length === n, 'one that has come: not set again');
  setVisible(true);
  check(cancelled.includes(101) && cancelled.includes(102), 'in sight again: taken back (the app buzzes itself)');
  prefs.alightBuzz = false;
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
