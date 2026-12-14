// The copy of the journey on show (src/app/journey-copy.ts): kept as the page goes out of sight, and shown only for the
// trip this visit planned again from its history entry, until the journey is closed. journey-copy.ts is imported as it
// is, with the page it reads (the journey, the store, the document) faked. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_journey_copy.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);

const T = Date.now();
let stored: unknown = null;
fake('../src/store.ts', { jsonKey: () => ({ get: () => stored, set: (v: unknown) => { stored = v; } }) });
fake('../src/now.ts', { nowMs: () => T });
fake('../src/line-colors.ts', { categoryMode: () => 'train' });
fake('../src/app/live-vehicles.ts', { cap: (s: string) => s, platformOf: (c: { plat: string }) => c.plat, platformWord: () => ({ word: 'Platform', country: 'ch' }) });
fake('../src/app/journey-steps.ts', {
  fmtTime: (t: number) => new Date(t).toISOString().slice(11, 16),
  journeyEnd: () => T + 3600_000,
  lineLabel: (l: { name: string }) => l.name,
  stopName: (c: { name: string }) => c.name,
});
const stop = (name: string, plat: string) => ({ name, plat });
const ride = (plat: string) => ({ type: 'ride', t0: T, t1: T + 1800_000, s: { line: { name: 'S1', category: 'S' }, from: stop('Bern', plat), to: stop('Thun', '2') } });
const journey = { dest: null as null | { title: string }, conn: null as null | object, steps: [] as object[] };
fake('../src/app/state.ts', { journey });

const docListeners: Record<string, (() => void)[]> = {};
const doc = { visibilityState: 'visible', addEventListener: (t: string, fn: () => void) => { (docListeners[t] ||= []).push(fn); } };
const winListeners: Record<string, (() => void)[]> = {};
Object.assign(globalThis, { document: doc, addEventListener: (t: string, fn: () => void) => { (winListeners[t] ||= []).push(fn); } });
const hide = () => { doc.visibilityState = 'hidden'; (docListeners.visibilitychange || []).forEach((f) => f()); };
const show = () => { doc.visibilityState = 'visible'; (docListeners.visibilitychange || []).forEach((f) => f()); };
const fire = (t: string) => (winListeners[t] || []).forEach((f) => f());

type Copy = { to: string; rides: { fromAt: string; fromCc?: string }[] } | null;
const JC: { start(): void; copyFor(to: string): Copy; reopening(to: string): void; copyGone(): void; copyLoaded(): void } =
  await import(new URL('../src/app/journey-copy.ts', import.meta.url).href);
JC.start();

console.log('kept, and shown for the trip opened again');
journey.dest = { title: 'Thun' }; journey.conn = {}; journey.steps = [ride('49')];
hide();
check((stored as Copy)?.rides[0].fromAt === 'Platform 49', 'out of sight: the journey kept');
check((stored as Copy)?.rides[0].fromCc === 'ch', 'with the stop\'s country, which its word is translated by');
// (the app started again: the trip waits for your position, nothing on show yet)
journey.dest = null; journey.conn = null; journey.steps = [];
JC.reopening('Thun');
fire('pagehide'); hide();
check(!!stored, 'gone out of sight again before the trip is planned again: the copy stays');
journey.dest = { title: 'Thun' };
check(JC.copyFor('Thun')?.rides[0].fromAt === 'Platform 49', 'the trip opened again, offline: its copy');
check(JC.copyFor('Bern') === null, 'another destination: none');

console.log('a live change out of sight');
journey.conn = {}; journey.steps = [ride('7')];
show(); fire('app:live-changed');
check(JC.copyFor('Thun')?.rides[0].fromAt === 'Platform 49', 'in sight: not kept on each change');
hide(); journey.steps = [ride('12')]; fire('app:live-changed');
check(JC.copyFor('Thun')?.rides[0].fromAt === 'Platform 12', 'out of sight: the change in the copy');

console.log('the trip opened again comes, then another is planned');
JC.copyLoaded(); // (journey-nav.ts journeyShown(): the trip opened again was shown)
check(JC.copyFor('Thun') === null, 'once the trip opened again was shown: its copy is not offered for another start or time offline');
JC.reopening('Thun');

console.log('closed');
JC.copyGone();
check(stored === null && JC.copyFor('Thun') === null, 'the journey closed: the copy goes');
journey.steps = [ride('3')]; hide();
check(!!stored && JC.copyFor('Thun') === null, 'a trip to the same place planned anew (not opened again): its copy kept, not shown');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
