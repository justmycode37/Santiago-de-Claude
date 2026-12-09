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
  lineLabel: (l: { name: string }) => l.name,
  stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
});
fake('../src/line-colors.ts', { categoryMode: (c: string) => (c === 'B' ? 'bus' : 'train') });

const scheduled: { id: number; title: string; body: string }[] = [];
const cancelled: number[] = [];
const g = globalThis as Record<string, unknown>;
g.window = { Capacitor: { Plugins: { Remind: {
  schedule: (o: { id: number; title: string; body: string }) => { scheduled.push(o); return Promise.resolve(); },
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
const live = () => (winListeners['app:live-changed'] || []).forEach((f) => f());

const reminders: { start(): void } = await import(new URL('../src/app/trip-reminders.ts', import.meta.url).href);
reminders.start();

// ---- The trip: a walk, the S1 from Bern on platform 49, then the bus 8 from Thun on bay B ----
const s1 = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, 'ch:s1');
const bus = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:b8');
journey.steps = [{ type: 'walk' }, s1, bus];

console.log('in sight');
s1.s.from.quay.label = '7';
live();
check(scheduled.length === 0, 'a platform changed while the app is in sight: nothing said (the sheet shows it)');

console.log('out of sight');
setVisible(false);
live();
check(scheduled.length === 0, 'new live data with nothing changed since you looked: nothing');
s1.s.from.quay.label = '12';
live();
check(scheduled.length === 1 && scheduled[0].id === 950 && scheduled[0].title === 'Platform changed'
  && scheduled[0].body === 'The S1 at 05:10 from Bern leaves from Platform 12, not 7.', `a platform changed: said, from the one you saw (${scheduled[0]?.body})`);
live();
check(scheduled.length === 1, 'the same live data again: not said twice');
bus.s.live[0].trip = { cancelled: true };
live();
check(scheduled.length === 2 && scheduled[1].title === 'Ride cancelled' && scheduled[1].body === 'The 8 at 05:50 from Thun is cancelled. Open the app for another way.',
  `a ride cancelled: said (${scheduled[1]?.body})`);
bus.s.live[0].trip = {};
bus.s.from.quay.label = 'C';
live();
check(scheduled.length === 3 && scheduled[2].body === 'The 8 at 05:50 from Thun leaves from Bay C, not B.', `a bus: its bay (${scheduled[2]?.body})`);

console.log('behind you, off, not followed');
tracking.track = { i: 2 }; // (on the bus now: the S1 is behind you)
s1.s.from.quay.label = '13';
live();
check(scheduled.length === 3, 'a ride behind you: nothing');
tracking.track = null;
prefs.tripNotice = false;
s1.s.from.quay.label = '14';
live();
check(scheduled.length === 3, '"Trip on the lock screen" off: nothing');
prefs.tripNotice = true;
classes.delete('following');
s1.s.from.quay.label = '15';
live();
check(scheduled.length === 3, 'the trip no longer followed: nothing');

console.log('back in sight');
classes.add('following');
setVisible(true);
check(cancelled.includes(950), 'in sight again: the notification of a change is taken away (the sheet says it)');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
