// Saved journeys (src/saved-journeys.ts): soonest first, one entry per journey, gone a while after they arrive, at most
// MAX_JOURNEYS, left alone by the search history, and nothing breaks without storage. Offline; exit code 1 on any
// failure.
//
//   node tools/test_saved_journeys.mts
import * as H from '../src/search-history.ts';
import { useBackend } from '../src/store.ts';

// (by its address, as test_shared_journey.mts: the type checks would follow its types into the page's modules)
const J = await import(new URL('../src/saved-journeys.ts', import.meta.url).href);

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const fresh = () => { const s = new MemoryStorage(); useBackend(s); H.rememberWhen(() => true); return s; };
const HOUR = 3600;
const T0 = Date.UTC(2026, 11, 13, 8); // now, in ms
const S0 = T0 / 1000;
const BERN = { title: 'Bern', lngLat: [7.4391, 46.9490] as [number, number], kanteId: 'st:8507000' };
const ZURICH = { title: 'Zürich HB', lngLat: [8.5402, 47.3782], kanteId: 'st:8503000' };
const BASEL = { title: 'Basel SBB', lngLat: [7.5895, 47.5476] };
/** A journey leaving `dep` seconds from now, on rides `rides`. */
const trip = (rides: string, dep: number, to: object = ZURICH) => ({ from: BERN, to, mode: 'dep', at: S0 + dep, rides,
  description: `${rides} · IC 8\n…` });
const add = (rides: string, dep: number, to: object = ZURICH): boolean => J.add(trip(rides, dep, to), S0 + dep, S0 + dep + HOUR, T0);
const rides = (now = T0) => J.list(now).map((e: { j: { rides: string } }) => e.j.rides).join(', ');

console.log('saving, soonest first');
fresh();
check(J.count(T0) === 0, 'none at first');
check(add('ic|1', 3 * HOUR) && add('ic|2', HOUR) && add('ic|3', 2 * HOUR, BASEL), 'three saved');
check(rides() === 'ic|2, ic|3, ic|1', `soonest departure first: ${rides()}`);
check(J.find(trip('ic|3', 2 * HOUR, BASEL), T0)?.dep === S0 + 2 * HOUR, 'found by its rides and ends');
check(!J.find(trip('ic|3', 2 * HOUR), T0), 'the same rides to another place are another journey');

console.log('one journey, one entry');
check(!add('ic|2', HOUR) && J.count(T0) === 3, 'saved again: still one');
const moved = { ...trip('ic|2', HOUR), from: { ...BERN, title: 'Your location', lngLat: [7.43912, 46.94902], kanteId: undefined } };
check(J.find(moved, T0) !== null, 'the same ends within a few metres, by another name: the same journey');

const quay = { ...trip('ic|2', HOUR), from: { ...BERN, lngLat: [7.4395, 46.9485] } }; // another platform, some 60 m off
check(J.find(quay, T0) !== null, 'a start at the same station, on another platform: the same journey');
check(J.find({ ...quay, from: { ...quay.from, kanteId: undefined } }, T0) === null, 'that far off without the station: another journey');

console.log('through a via station: its station and stay make another journey');
{
  const MID = { title: 'Olten', lngLat: [7.9077, 47.3519] as [number, number], kanteId: 'st:8500218' };
  const via = (stayS: number) => ({ ...trip('ic|2', HOUR), via: { ...MID, stayS } });
  check(J.find(via(300), T0) === null, 'the same rides through a via: not the one saved without it');
  check(J.add(via(300), S0 + HOUR, S0 + 2 * HOUR, T0) && J.find(via(300), T0) !== null, 'saved through it with a 5 min stay: found so');
  check(J.find(via(1800), T0) === null && J.add(via(1800), S0 + HOUR, S0 + 2 * HOUR, T0), 'a 30 min stay there: another journey, saved beside it');
  check(J.find(trip('ic|2', HOUR), T0)?.j.via === undefined, 'the one without a via still found as itself');
  // a via place (no station: "via_place") is told apart by where it is
  const at = (lng: number) => ({ ...trip('ic|2', HOUR), via: { title: 'Dropped pin', lngLat: [lng, 46.48] as [number, number], stayS: 300 } });
  check(J.find(at(7.56), T0) === null && J.add(at(7.56), S0 + HOUR, S0 + 2 * HOUR, T0) && J.find(at(7.56), T0) !== null, 'through a dropped pin: saved, found so');
  check(J.find(at(7.57), T0) === null, 'through another point: another journey');
  // opened from a #r= link (or a reload): the place's id dropped, its position to 6 decimals
  const place = { ...trip('ic|2', HOUR), via: { title: 'Kunsthaus', lngLat: [7.5612345678, 46.4812345678] as [number, number], kanteId: 'pl:123', stayS: 600 } };
  check(J.add(place, S0 + HOUR, S0 + 2 * HOUR, T0), 'through a place with an id: saved');
  check(J.find({ ...place, via: { title: 'Kunsthaus', lngLat: [7.561235, 46.481235] as [number, number], stayS: 600 } }, T0) !== null,
    'the same place back from a link, without its id and rounded: found');
  check(J.find({ ...place, via: { ...place.via, stayS: 300 } }, T0) === null, 'with another stay there: another journey');
  // a pin dropped right on the via station: another via (the station is planned through, the pin walked to)
  check(J.find({ ...via(300), via: { title: 'Dropped pin', lngLat: MID.lngLat, stayS: 300 } }, T0) === null, 'a pin on the via station: not the station');
  check(J.find({ ...via(300), via: { ...MID, lngLat: [7.9085, 47.3525] as [number, number], stayS: 300 } }, T0) !== null, 'the same station, elsewhere on it: found');
}

console.log('a clock set right by the engine\'s (fractions of a ms)');
fresh();
check(J.add(trip('ic|1', HOUR), S0 + HOUR, S0 + 2 * HOUR, T0 + 0.25) && J.count(T0) === 1, 'saved all the same');
check(Number.isSafeInteger(J.list(T0)[0]?.t) && !J.list(T0)[0]?.id.includes('.'), 'kept in whole ms, its id too');

console.log('a delay keeps it longer');
{
  const e = J.list(T0)[0];
  const late = S0 + 2 * HOUR + 600;
  check(J.extend(e.id, late, T0) && J.list(T0)[0].arr === late, 'arriving later: kept until a while after that');
  check(J.extend(e.id, S0 + HOUR, T0) && J.list(T0)[0].arr === late, 'never earlier');
  check(J.list(T0 + (2 * HOUR + 600 + J.KEEP_AFTER_S - 60) * 1000).length === 1, 'still there after the time it first arrived');
}

console.log('two tabs saving in the same ms');
{
  fresh();
  // (each a fresh module, as a tab just opened)
  const tab = (n: number) => import(new URL(`../src/saved-journeys.ts?tab${n}`, import.meta.url).href);
  (await tab(1)).add(trip('ic|1', HOUR), S0 + HOUR, S0 + 2 * HOUR, T0);
  (await tab(2)).add(trip('ic|2', 2 * HOUR), S0 + 2 * HOUR, S0 + 3 * HOUR, T0);
  const ids = J.list(T0).map((e: { id: string }) => e.id);
  check(ids.length === 2 && ids[0] !== ids[1], `both kept, by other ids: ${ids.join(', ')}`);
}
fresh();
add('ic|1', 3 * HOUR); add('ic|2', HOUR); add('ic|3', 2 * HOUR, BASEL);

console.log('removing');
const e = J.find(trip('ic|1', 3 * HOUR), T0)!;
check(J.remove(e.id, T0) && rides() === 'ic|2, ic|3', 'removed');
check(J.remove('nope', T0) && J.count(T0) === 2, 'removing what is not there changes nothing');

console.log('gone a while after they arrive');
fresh();
check(!add('ic|0', -3 * HOUR), 'one that arrived 2 h ago is not saved');
add('ic|1', -HOUR / 2); // under way
add('ic|2', -2 * HOUR); // arrived an hour ago
add('ic|3', HOUR);
check(rides() === 'ic|2, ic|1, ic|3', `on the way and just after: kept, soonest first: ${rides()}`);
check(rides(T0 + HOUR * 1000) === 'ic|1, ic|3', `${J.KEEP_AFTER_S / HOUR} h after it arrived: gone`);
check(J.gone({ arr: S0 - J.KEEP_AFTER_S }, T0) && !J.gone({ arr: S0 - J.KEEP_AFTER_S + 60 }, T0), 'gone() says so');

console.log('at most MAX_JOURNEYS');
fresh();
for (let i = 0; i < J.MAX_JOURNEYS; i++) add(`ic|${i}`, HOUR + i * 60);
check(J.count(T0) === J.MAX_JOURNEYS && !add('ic|more', HOUR) && J.count(T0) === J.MAX_JOURNEYS, `${J.MAX_JOURNEYS}, then no more`);

console.log('the search history and the settings leave them alone');
fresh();
add('ic|1', HOUR);
H.record({ k: 'p', p: { title: 'Bern', sub: '', kind: 'station', origin: 'kante', ll: BERN.lngLat } }, T0);
check(H.clear() && J.count(T0) === 1, '"Clear search history" keeps them');
H.rememberWhen(() => false);
check(add('ic|2', 2 * HOUR) && J.count(T0) === 2, '"Remember searches" off: still saved');
H.rememberWhen(() => true);

console.log('kept across a reload');
{
  const s = fresh();
  J.add({ ...trip('ic|1', HOUR), options: { walkSpeed: 1.2 }, core: 'ic|1' }, S0 + HOUR, S0 + 2 * HOUR, T0);
  const raw = s.getItem(J.SAVED_JOURNEYS.KEY.name)!;
  const again = new MemoryStorage();
  again.setItem(J.SAVED_JOURNEYS.KEY.name, raw);
  useBackend(again);
  const [read] = J.list(T0);
  check(read?.j.description === 'ic|1 · IC 8\n…' && read.j.options?.walkSpeed === 1.2 && read.arr === S0 + 2 * HOUR, 'read back whole (description, settings, times)');
  const stored = JSON.parse(raw);
  check(stored.v === 1 && Object.keys(stored.items[0]).sort().join() === 'arr,dep,id,j,t', 'version 1, nothing else per entry');
}

console.log('stored data that is not right');
const bad = fresh();
const ok = { id: 'a', j: trip('ic|1', HOUR), dep: S0 + HOUR, arr: S0 + 2 * HOUR, t: T0 };
bad.setItem(J.SAVED_JOURNEYS.KEY.name, JSON.stringify({ v: 1, items: [
  ok,
  { ...ok, id: 'b' },                                                  // the same journey again
  { ...ok, id: 'c', j: { ...trip('ic|2', HOUR), rides: '' } },         // a walk
  { ...ok, id: 'd', j: { ...trip('ic|3', HOUR), description: undefined } },
  { ...ok, id: 'e', j: { ...trip('ic|4', HOUR), from: { title: 'x', lngLat: [999, 46] } } },
  { ...ok, id: 'f', j: 'ic|5' },
  { ...ok, id: 'g', j: trip('ic|6', HOUR), arr: S0 },                  // arrives before it leaves
  { ...ok, id: 'h', j: trip('ic|7', HOUR), dep: 'soon' },
  { ...ok, id: '', j: trip('ic|8', HOUR) },
  { ...ok, id: 'i', j: trip('ic|9', HOUR), arr: 1e16 },               // no date (dayLabel() would throw)
  { ...ok, id: 'j', j: trip('ic|10', HOUR), dep: S0 + 0.5 },          // not whole seconds
  { ...ok, id: 'k', j: trip('ic|11', HOUR), t: Infinity },
  null, 7,
] }));
check(rides() === 'ic|1', `only what is right is read: ${rides()}`);
bad.setItem(J.SAVED_JOURNEYS.KEY.name, '{not json');
check(J.list(T0).length === 0 && add('ic|1', HOUR) && J.count(T0) === 1, 'unreadable data: empty, and written anew');

console.log('through a via station');
fresh();
const OLTEN = { title: 'Olten', lngLat: [7.9077, 47.3519], kanteId: 'st:8500218', stayS: 600 };
check(J.add({ ...trip('ic|1', HOUR), via: OLTEN }, S0 + HOUR, S0 + 2 * HOUR, T0), 'saved');
check(JSON.stringify(J.list(T0)[0]?.j.via) === JSON.stringify(OLTEN), 'read back with its via station and stay');

console.log('storage blocked');
useBackend(null);
check(!add('ic|1', HOUR) && J.list(T0).length === 0, 'no storage: nothing kept, nothing thrown');
const throwing = { getItem(): string { throw new Error('SecurityError'); }, setItem(): void { throw new Error('QuotaExceeded'); }, removeItem(): void { throw new Error('SecurityError'); } };
useBackend(throwing);
check(!add('ic|1', HOUR) && J.list(T0).length === 0 && J.find(trip('ic|1', HOUR), T0) === null, 'storage that throws: false and empty');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
