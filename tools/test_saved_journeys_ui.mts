// Tests for the bookmark in a journey's action bar (src/app/saved-journeys-ui.ts): what a tap keeps of the journey
// on show (toKeep(), seen in what it hands SAVED_JOURNEYS.add()), a delay keeping it longer, and what a tap does when
// saved, not saved, over, full or removed meanwhile. saved-journeys-ui.ts is imported as it is, with the parts of the
// page it imports stubbed; SAVED_JOURNEYS is a tiny fake that keeps its entries in an array. Offline; exit code 1 on
// any failure.
//
//   node --experimental-test-module-mocks tools/test_saved_journeys_ui.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};

const T0 = Date.UTC(2026, 11, 13, 7); // now, in ms: 07:00 UTC
const MIN = 60_000, HOUR = 60 * MIN;
let now = T0;
const toasts: string[] = [];
type Entry = { id: string; j: { rides: string }; dep: number; arr: number };
let saved: Entry[] = [], extended: [string, number][] = [];
const MAX = 2;
const gone = (e: { arr: number }, at: number) => e.arr + 7200 <= at / 1000;
fake('../src/saved-journeys.ts', { MAX_JOURNEYS: MAX, SAVED_JOURNEYS: {
  KEY: { onChange: nothing }, gone,
  find: (j: { rides: string }) => saved.find((e) => e.j.rides === j.rides) ?? null,
  add: (j: { rides: string }, dep: number, arr: number) => saved.length < MAX && !!saved.push({ id: j.rides, j, dep, arr }),
  remove: (id: string) => { saved = saved.filter((e) => e.id !== id); return true; },
  extend: (id: string, arr: number) => { extended.push([id, arr]); saved.find((e) => e.id === id)!.arr = arr; return true; },
  count: () => saved.length, list: () => saved,
} });
fake('../src/toast.ts', { showToast: (m: string) => toasts.push(m) });
fake('../src/now.ts', { nowMs: () => now });

// the journey on show: a walk, then a ride boarded at Bern at 07:10 (timetabled 07:08: late), arriving at 08:00
let shown: Record<string, unknown> | null = null;
let start = T0, end = T0 + HOUR;
const BERN = { title: 'Bern', lngLat: [7.44, 46.95] };
const quay = { stationId: 'st:8507000', stationName: 'Bern', pos: { lonE7: 74390000, latE7: 469500000 } };
const ride = { type: 'ride', t0: T0 + 10 * MIN, depLL: [7.4391, 46.949] as number[] | undefined, s: { from: { quay, planned: T0 + 8 * MIN } } };
const journey = { conn: {}, steps: [{ type: 'walk' }, ride], sharedBySender: null as object | null };
fake('../src/app/state.ts', { journey, searchState: {} });
fake('../src/app/journey-actions.ts', { shownJourney: () => shown, journeyDescription: () => '07:00 · IC 8\nwalk 10 min' });
let viaAt: { i: number; walk?: string } | null = null; // where viaStep() finds the via
fake('../src/app/journey-steps.ts', { dayLabel: () => 'Today', kDur: (s: number) => `${s / 60} min`, journeyStart: () => start, journeyEnd: () => end, viaStep: () => viaAt,
  fmtTime: (ms: number) => new Date(ms).toISOString().slice(11, 16),
  stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
  planMs: (c: { planned: number }, which: string) => (which === 'dep' ? c.planned : null) });
interface FakeButton { on: boolean; removed: boolean; tap(): void; isConnected: boolean;
  classList: { toggle(c: string, on: boolean): void; contains(c: string): boolean }; setAttribute(): void; remove(): void }
fake('../src/app/sheet.ts', { kIcon: nothing, kBtn: (_c: string, _l: string, onClick: () => void): FakeButton => {
  const b: FakeButton = { on: false, removed: false, tap: onClick, isConnected: true,
    classList: { toggle: (_: string, on: boolean) => { b.on = on; }, contains: () => b.on },
    setAttribute: nothing, remove: () => { b.removed = true; } };
  return b;
} });
fake('../src/app/search.ts', { inputs: {}, list: { append: nothing, classList: { add: nothing } } });
fake('../src/app/search-pins.ts', { onTap: nothing, render: nothing });
/** Each row of the list drawn: its title and the text of its second line. */
const rows: { title: string; sub: string }[] = [];
const text = (xs: ({ textContent?: string } | string)[]) => xs.map((x) => (typeof x === 'string' ? x : x.textContent)).join('');
fake('../src/app/search-history-ui.ts', { head: nothing, listRow: (_i: unknown, title: string[], sub: { textContent: string }[]) => { rows.push({ title: text(title), sub: text(sub) }); } });
fake('../src/app/saved-places-ui.ts', { settingRole: () => null });
fake('../src/app/journey-nav.ts', { openSaved: nothing });

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const ui: { saveButton(): FakeButton | null; refreshSave(): void; renderSavedJourneys(field: string): void } =
  await import(new URL('../src/app/saved-journeys-ui.ts', import.meta.url).href);
type Kept = { from: { title: string; lngLat: number[]; kanteId?: string }; at: number; description: string; options?: unknown; via?: { kanteId?: string } };
/** Saves the journey `s` with a tap: what is kept, and when it leaves and arrives. */
function keep(s: object) {
  saved = []; toasts.length = 0; shown = { rides: 'ic|1', to: { title: 'Thun' }, options: { walk: 2 }, ...s };
  ui.saveButton()!.tap();
  return saved[0] as Entry & { j: Kept };
}
const AT = T0 / 1000 - 600;

console.log('what is kept');
let k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT });
check(k.j.from.title === 'Bern' && k.j.from.lngLat.join() === '7.4391,46.949' && k.j.from.kanteId === 'st:8507000',
  'from "Your location": the first boarded stop, named, at its departure point, with its station');
check(k.dep === (T0 + 10 * MIN) / 1000 && k.arr === (T0 + HOUR) / 1000, 'leaves when the ride does, arrives when the journey does');
check(k.j.at === (T0 + 8 * MIN) / 1000 - 60, 'planned from a minute before the timetabled departure');
check(k.j.description === '07:10 · IC 8\nwalk 10 min', `the headline from the station: ${k.j.description.split('\n')[0]}`);
check(k.j.options === undefined, 'options not kept when not found at the sender\'s pace');
const via = (kanteId: string) => ({ title: 'V', lngLat: [7, 46], kanteId, stayS: 600 });
k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT, via: via('st:8507000') });
check(k.j.from.title === 'Your location' && k.j.from.lngLat.join() === '7.43,46.94' && k.j.via?.kanteId === 'st:8507000' && k.j.at === AT,
  'walked to the via station from "Your location": the start stays where you were, so the via and its stay do');
k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT, via: via('st:8503000') });
check(k.j.via?.kanteId === 'st:8503000', 'a via further on is kept');
k = keep({ from: BERN, mode: 'dep', at: AT, via: via('st:8507000') });
check(k.j.via?.kanteId === 'st:8507000', 'from a named start: the via is kept as asked');
// a via place walked to before the first ride (the walk to it its first step): the start stays, and the via
const pin = { title: 'Dropped pin', lngLat: [7.56, 46.48], stayS: 600 };
viaAt = { i: 0, walk: 'to' };
k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT, via: pin });
check((k.j.via as { title?: string } | undefined)?.title === 'Dropped pin' && k.j.from.title === 'Your location', 'a via place walked to before the first station, from "Your location": kept, from where you were');
k = keep({ from: BERN, mode: 'dep', at: AT, via: pin });
check(k.j.via?.kanteId === undefined && 'via' in k.j, 'from a named start: kept');
viaAt = { i: 2, walk: 'to' };
k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT, via: pin });
check('via' in k.j, 'a via place after the first ride: kept');
// the first stop known by no station id: a via place (no id either) is not that station
const sid = quay.stationId;
(quay as { stationId?: string }).stationId = undefined;
k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT, via: pin });
check('via' in k.j, 'a via place after a first stop with no station id: kept');
quay.stationId = sid;
viaAt = null;
// planned again while staying at the via place (from there without it, pill.ts `since`: no step of it goes there; its
// start the via itself, shownJourney()): kept from there, not from the station it boards at first, 200 m on
k = keep({ from: { title: 'Your location', lngLat: [7.001, 46.001] }, mode: 'dep', at: AT, via: { ...pin, since: AT * 1000 } as typeof pin });
check(k.j.from.title === 'Your location' && k.j.from.lngLat.join() === '7.001,46.001' && 'via' in k.j, `planned again at the via place, its stay running: from there, the via kept (${k.j.from.title})`);
ride.depLL = undefined; quay.stationId = 'ch:1:sloid:7000';
k = keep({ from: { title: 'Map centre', lngLat: [7.43, 46.94] }, mode: 'arr', at: AT });
check(k.j.from.title === 'Bern' && k.j.from.lngLat.join() === '7.439,46.95' && !('kanteId' in k.j.from),
  'from "Map centre": the quay\'s position, no kanteId for a stop that is not a station');
check(k.j.at === AT, 'arriving by: the time asked is kept');
ride.depLL = [7.4391, 46.949]; quay.stationId = 'st:8507000';
journey.sharedBySender = { walk: 2 };
k = keep({ from: BERN, mode: 'dep', at: AT });
check(k.j.from === BERN, 'a named start is kept as it is');
check(k.j.at === AT && k.dep === T0 / 1000, 'from a named start: the time asked, leaving when the journey starts');
check(k.j.description.startsWith('07:00 '), 'the headline from the start');
check(!!k.j.options, 'options kept when found at the sender\'s pace');
journey.sharedBySender = null;

console.log('a tap');
saved = []; toasts.length = 0;
let b = ui.saveButton()!;
check(!b.on, 'not saved: the bookmark is empty');
b.tap();
check(saved.length === 1 && b.on && /^Journey saved/.test(toasts[0]), 'saves it, fills the bookmark, says where to find it');
b.tap();
check(saved.length === 0 && !b.on && toasts.length === 1, 'tapped again: removed, no toast');
b.tap(); saved = [];
b.tap();
check(saved.length === 0 && !b.on && toasts.length === 2, 'filled but removed meanwhile: only the bookmark empties, not saved again');
saved = [{ id: 'a', j: { rides: 'a' }, dep: 0, arr: 0 }, { id: 'b', j: { rides: 'b' }, dep: 0, arr: 0 }];
b.tap();
check(saved.length === MAX && !b.on && /up to 2 journeys/.test(toasts[2]), 'full: says how many can be saved');
saved = []; now = T0 + 3 * HOUR;
b.tap();
check(b.removed && saved.length === 0 && /is over/.test(toasts[3]), 'over by now: the bookmark goes, and says why');
now = T0;

console.log('late');
b = ui.saveButton()!;
b.tap();
end += 5 * MIN;
ui.refreshSave();
check(extended.length === 1 && extended[0][1] === (T0 + 65 * MIN) / 1000 && b.on, 'a delay keeps it until a while after it arrives now');
ui.refreshSave();
check(extended.length === 1, 'kept as late already: not extended again');

console.log('the list: a row through a via says so');
{
  Object.assign(globalThis, { document: { createElement: () => ({}) } });
  const j = (via?: object) => ({ rides: 'ic|9', from: { title: 'Bern' }, to: { title: 'Thun' }, description: '07:00 · IC 8\n…', ...(via ? { via } : {}) });
  saved = [{ id: 'a', j: j({ title: 'Olten', stayS: 300 }), dep: 1, arr: 2 }, { id: 'b', j: j({ title: 'Pin', stayS: 0 }), dep: 1, arr: 2 }, { id: 'c', j: j(), dep: 1, arr: 2 }];
  rows.length = 0;
  ui.renderSavedJourneys('to');
  check(rows[0]?.title === 'Bern → Olten → Thun' && rows[0].sub === 'Today · Stay 5 min · 07:00 · IC 8', `the via and its stay: ${JSON.stringify(rows[0])}`);
  check(rows[1]?.title === 'Bern → Pin → Thun' && rows[1].sub === 'Today · 07:00 · IC 8', `no stay: none said (${rows[1]?.sub})`);
  check(rows[2]?.title === 'Bern → Thun' && rows[2].sub === 'Today · 07:00 · IC 8', `no via: as before (${rows[2]?.title})`);
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
