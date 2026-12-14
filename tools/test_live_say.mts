// Tests for what a screen reader is told of a journey's live data (src/app/live-say.ts): only a change that matters,
// once. live-say.ts is imported as it is, with the parts of the page it imports stubbed; a ride is a plain object with
// its departure's minutes late and platform. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_live_say.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);

interface FakeStop { dep: number; late: number; plat: string }
interface FakeRide { type: 'ride'; line: { category: string; label: string }; from: FakeStop; legs: { cancelled?: boolean }[]; live: { trip?: { cancelled?: boolean } }[] }
let now = 1_000_000_000_000;
const said: string[] = [];
const journey = { list: false };
fake('../src/app/journey-steps.ts', {
  isRide: (p: { type: string }) => p.type === 'ride',
  liveMs: (c: FakeStop) => c.dep + c.late * 60000,
  lateMin: (c: FakeStop) => c.late,
  lineLabel: (l: { label: string }) => l.label,
  modeOf: (cat: string) => cat,
  fmtTime: (ms: number) => new Date(ms).toISOString().slice(11, 16),
});
fake('../src/app/live-vehicles.ts', { platformOf: (c: FakeStop) => c.plat, platformWord: () => ({ word: 'Platform', country: 'ch' }) });
fake('../src/app/state.ts', { journey });
fake('../src/announce.ts', { announce: (t: string | { text: string }[]) => said.push(typeof t === 'string' ? t : t.map((p) => p.text).join(' ')) });
fake('../src/now.ts', { nowMs: () => now });
Object.assign(globalThis, { document: { hidden: false } });

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const LS: { seeLive(c: object): void; sayLiveChanges(c: object, cancelled: (s: object, n: number) => boolean | null): void } =
  await import(new URL('../src/app/live-say.ts', import.meta.url).href);

const ride = (category: string, label: string, inMin: number, plat: string): FakeRide =>
  ({ type: 'ride', line: { category, label }, from: { dep: now + inMin * 60000, late: 0, plat }, legs: [{}], live: [{}] });
const tram = ride('tram', '7', 10, 'B'), train = ride('train', 'S44', 40, '1');
const conn = { parts: [{ type: 'walk' }, tram, { type: 'walk' }, train] };
const none = (_s: object) => false;
// a poll: what it finds is set between seeLive() and sayLiveChanges(), as live-engine.ts does
const poll = (change: () => void, cancelled: (s: object) => boolean | null = none) => { said.length = 0; LS.seeLive(conn); change(); LS.sayLiveChanges(conn, cancelled); return said.join(' '); };

check(poll(() => {}) === '', 'nothing new: nothing said');
check(poll(() => { tram.from.late = 1; }) === '', '1 min late: not said (the sheet shows it)');
check(poll(() => { tram.from.late = 3; }) === 'Tram 7 is 3 min late, leaves at ' + new Date(tram.from.dep + 180000).toISOString().slice(11, 16) + '.', '3 min late: said, with the time');
check(poll(() => {}) === '', 'the same 3 min at the next poll (every 30 s): not said again');
check(poll(() => { tram.from.late = 4; }) === '', '4 min: within 2 min of what was said, not said');
check(/Tram 7 is 6 min late/.test(poll(() => { tram.from.late = 6; })), '6 min: said');
check(/Tram 7 is on time again/.test(poll(() => { tram.from.late = 0; })), 'back on time: said');
check(poll(() => { train.from.plat = '3'; }) === 'S44 now leaves from platform 3.', 'a platform changed: said, the train by its line');
check(poll(() => {}) === '', 'the new platform at the next poll: not said again');
check(poll(() => {}, (s) => s === train) === 'S44 is cancelled.', 'cancelled by its live data: said');
check(poll(() => {}, (s) => s === train) === '', 'still cancelled: not said again');
// (the engine's answer is kept as the ride's live data: live-engine.ts)
train.live[0].trip = { cancelled: true };
check(poll(() => {}, (s) => (s === train ? null : false)) === '', 'no recent answer for it (the network gone): nothing said');
check(poll(() => {}, (s) => s === train) === '', 'the answers back, still cancelled: not said again');
// another journey on show, then this one again: what the live data said before is not said again
LS.seeLive({ parts: [ride('bus', '3', 5, 'A')] });
check(poll(() => {}, (s) => s === train) === '', 'this journey shown again, still cancelled: not said again');
train.live[0].trip = {};
check(poll(() => {}) === '', 'no longer cancelled: nothing said');
check(poll(() => { train.from.plat = '–'; }) === '', 'a poll that names no platform: nothing said');
check(poll(() => { train.from.plat = '3'; }) === '', 'the platform named again, as before: not said as a change');
check(poll(() => { train.from.plat = '5'; }) === 'S44 now leaves from platform 5.', 'then another platform: said');
now = tram.from.dep + 15 * 60000; // the tram has left (9 min late, 15 min after its time)
check(poll(() => { tram.from.late = 9; }) === '', 'a ride already gone: nothing said of it');
journey.list = true;
check(poll(() => { train.from.plat = '4'; }, (s) => s === train) === '', 'the journeys list on show (not one journey opened): nothing said');
journey.list = false;
// another journey: what is said starts again from it
const other = { parts: [ride('bus', '12', 5, 'C')] };
said.length = 0;
LS.seeLive(other);
(other.parts[0] as FakeRide).from.late = 2;
LS.sayLiveChanges(other, none);
check(said.join(' ').startsWith('Bus 12 is 2 min late'), 'another journey: its own changes, from its own start');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
