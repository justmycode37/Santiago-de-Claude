// Favourite stops and pinned lines (src/favourite-stops.ts): what is kept and how it is ordered and capped, that a
// pin goes with its stop, which departures the home screen shows for a stop, and that nothing breaks without storage
// or with stored data that is not right. Offline; exit code 1 on any failure.
//
//   node tools/test_favourite_stops.mts
import * as F from '../src/favourite-stops.ts';
import { changedElsewhere, useBackend } from '../src/store.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const fresh = () => { const s = new MemoryStorage(); useBackend(s); return s; };
const T0 = Date.UTC(2026, 10, 29, 12);
const MIN = 60e3;
const BERN = { id: '8507000', name: 'Bern', mode: 'train' };
const BAHNHOF = { id: '8590001', name: 'Bern, Bahnhof', mode: 'tram' };
const names = () => F.list().map((e) => e.name).join(', ');

console.log('keeping stops');
fresh();
check(F.count() === 0 && !F.has('8507000'), 'none at first');
check(F.add(BERN, T0) && F.has('8507000') && F.get('8507000')?.name === 'Bern', 'a stop is kept');
check(!F.add(BERN, T0 + MIN) && F.count() === 1, 'one stop is kept once');
check(F.add(BAHNHOF, T0 + 2 * MIN) && names() === 'Bern, Bern, Bahnhof', 'kept in the order starred');
check(!F.add({ id: 'x', name: 'Nowhere', mode: 'bus' }) && !F.add({ id: '8500001', name: ' ', mode: 'bus' }), 'not a stop without a number or a name');
check(F.remove('8507000') && !F.has('8507000') && F.count() === 1, 'removed');
check(F.remove('8507000'), 'removing one that is not kept is not a failure');

console.log('the cap');
fresh();
for (let i = 0; i < F.MAX_STOPS; i++) F.add({ id: String(8500000 + i), name: `Stop ${i}`, mode: 'bus' }, T0 + i);
check(F.count() === F.MAX_STOPS, `${F.MAX_STOPS} stops are kept`);
check(!F.add({ id: '8509999', name: 'One too many', mode: 'bus' }) && F.count() === F.MAX_STOPS, 'one more is refused');
check(F.remove('8500000') && F.add({ id: '8509999', name: 'Now there is room', mode: 'bus' }), 'room again after removing one');

console.log('ordering');
fresh();
for (const [i, n] of ['A', 'B', 'C'].entries()) F.add({ id: String(8500100 + i), name: n, mode: 'bus' }, T0 + i);
check(F.move('8500102', -1) && names() === 'A, C, B', 'moved up');
check(F.move('8500100', 1) && names() === 'C, A, B', 'moved down');
check(!F.move('8500102', -1) && !F.move('8500101', 1) && !F.move('9', 1) && names() === 'C, A, B', 'not past either end, nor a stop that is not kept');
check(F.FAV_STOPS.KEY.get().map((e) => e.name).join('') === 'CAB', 'the order kept is the one you set, not the time starred');

console.log('pinned lines');
fresh();
F.add(BAHNHOF, T0);
const L9 = { line: '9', to: 'Wabern' };
check(!F.toggleLine('1234567', L9), 'no pin at a stop that is not kept');
check(F.toggleLine(BAHNHOF.id, L9) && F.hasLine(BAHNHOF.id, L9), 'pinned');
check(F.hasLine(BAHNHOF.id, { line: ' 9 ', to: 'wabern' }), 'the same line whatever its case or spacing');
check(!F.hasLine(BAHNHOF.id, { line: '9', to: 'Güterbahnhof' }), 'another destination is another pin');
check(F.toggleLine(BAHNHOF.id, L9) && !F.hasLine(BAHNHOF.id, L9) && F.get(BAHNHOF.id)!.lines === undefined, 'a second toggle takes it away, with none left the stop has no lines');
for (let i = 0; i < F.MAX_LINES; i++) F.toggleLine(BAHNHOF.id, { line: String(i + 1), to: '' });
check(F.get(BAHNHOF.id)!.lines!.length === F.MAX_LINES && !F.toggleLine(BAHNHOF.id, { line: '99', to: '' }), 'a line too many is refused');
check(F.toggleLine(BAHNHOF.id, { line: '1', to: '' }) && F.get(BAHNHOF.id)!.lines!.length === F.MAX_LINES - 1, 'a pin can still be taken away when full');
F.remove(BAHNHOF.id);
F.add(BAHNHOF, T0 + MIN);
check(F.get(BAHNHOF.id)!.lines === undefined, 'a stop removed and kept again has no pins left');

console.log('which departures to show');
const NOW = T0;
const dep = (min: number, line: string, to: string, extra: Partial<F.FavDep> = {}): F.FavDep => ({ time: NOW + min * MIN, line, to, ...extra });
const board = [dep(12, '9', 'Wabern'), dep(2, '10', 'Ostring'), dep(-1, '9', 'Wabern'), dep(5, '9', 'Güterbahnhof'), dep(7, '9', 'Wabern', { cancelled: true }),
  dep(1, '9', 'Wabern'), dep(9, '10', 'Ostring'), dep(30, 'S7', 'Worb Dorf')];
const text = (rows: F.FavDep[]) => rows.map((d) => `${d.line}>${d.to}@${(d.time - NOW) / MIN}`).join(' ');
check(text(F.pick({}, board, NOW)) === '9>Wabern@1 10>Ostring@2 9>Güterbahnhof@5', 'no pins: the next three of all lines, soonest first, none gone or cancelled');
check(text(F.pick({}, board, NOW, 5)).split(' ').length === 5, 'as many as asked for');
check(text(F.pick({ lines: [{ line: '10', to: '' }] }, board, NOW)) === '10>Ostring@2 10>Ostring@9', 'a line pinned wherever it goes: only that line');
check(text(F.pick({ lines: [{ line: '9', to: 'Wabern' }] }, board, NOW)) === '9>Wabern@1 9>Wabern@12', 'a line pinned towards a place: only those going there');
check(text(F.pick({ lines: [{ line: '9', to: 'Wabern' }, { line: 'S7', to: '' }] }, board, NOW)) === '9>Wabern@1 9>Wabern@12 S7>Worb Dorf@30', 'several pins together');
check(F.pick({ lines: [{ line: '11', to: '' }] }, board, NOW).length === 0, 'a pinned line with no departure: none (not the others)');
check(F.pick({}, [], NOW).length === 0, 'an empty board: none');
check(F.pick({}, board, NOW + 100 * MIN).length === 0, 'all gone: none');
check(F.minutesTo(NOW + 3 * MIN + 59e3, NOW) === 3 && F.minutesTo(NOW + 20e3, NOW) === 0 && F.minutesTo(NOW - MIN, NOW) === 0, 'minutes to go, whole, never below 0');

console.log('how often to ask, when to grey');
check(F.due(0, NOW) && !F.due(NOW - 10e3, NOW) && F.due(NOW - F.REFRESH_MS, NOW) && F.due(NOW + 5e3, NOW), 'asked again after the board’s own 30 s, at once when never asked or the clock went back');
check(!F.stale(NOW - 60e3, NOW) && F.stale(NOW - F.STALE_MS - 1, NOW), 'an answer is greyed once it is older than a minute and a half');

// a board seen 50 s ago, taken in as it is, is due 30 s after it was asked: 10 s later; and "back online" asks nothing more
// for a stop asked 5 s ago (the same check as at any tick)
check(!F.due(NOW - 50e3, NOW - 50e3 + 20e3) && F.due(NOW - 50e3, NOW - 50e3 + F.REFRESH_MS), 'a board taken in with the time it was asked is due 30 s after that');
check(!F.due(NOW - 5e3, NOW) && !F.due(NOW - 5e3, NOW + 1), 'a stop asked 5 s ago is not asked again because the connection came back');

console.log('storage');
const s = fresh();
F.add(BERN, T0);
s.data.set('favourite-stops-v1', JSON.stringify({ v: 1, items: [
  { id: '8507000', name: 'Bern', mode: 'train', t: T0, lines: [{ line: '9', to: 'Wabern' }, { line: '9', to: 'wabern' }, { line: '', to: 'x' }, 5] },
  { id: '8507000', name: 'Bern again', mode: 'train', t: T0 },
  { id: 'abc', name: 'Bad id', mode: 'bus', t: T0 }, { id: '8590001', name: '', mode: 'bus', t: T0 }, { id: '8590002', name: 'No time', mode: 'bus' }, 'junk', null,
  { id: '8590003', name: 'Fine', mode: 'bus', t: T0 }] }));
check(names() === 'Bern, Fine' && F.get('8507000')!.lines!.length === 1, 'what is not right is left out, a stop once, a pin once');
s.data.set('favourite-stops-v1', 'not json');
check(F.count() === 0, 'text that is not JSON: none');
useBackend(null);
check(F.count() === 0 && !F.add(BERN) && !F.move('8507000', 1) && !F.toggleLine('8507000', L9), 'storage blocked: nothing kept, nothing thrown, false');
fresh();
let heard = 0, elsewhere = 0;
const off = F.FAV_STOPS.KEY.onChange((e) => { heard++; if (e) elsewhere++; });
F.add(BERN, T0);
changedElsewhere('favourite-stops-v1');
off();
F.add(BAHNHOF, T0);
check(heard === 2 && elsewhere === 1, 'a change here and one in another tab are heard');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
