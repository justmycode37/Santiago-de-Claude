// Tests for the category chips and a category's places (src/app/categories.ts): the chips' order by the time of day
// in Switzerland (after midnight: the night's), and which messages a category's load hides (only its own "Finding…",
// never a newer load's or an error). categories.ts is imported as it is, with the parts of the page it imports
// stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_categories.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};

// a tiny DOM: elements keep what is appended to them
interface El { children: unknown[]; style: object; classList: { add(): void; remove(): void }; append(...x: unknown[]): void; appendChild(x: unknown): void; [k: string]: unknown }
const el = (): El => {
  const e: El = { children: [], style: {}, classList: { add: nothing, remove: nothing }, append: (...x) => { e.children.push(...x); }, appendChild: (x) => { e.children.push(x); } };
  return e;
};
(globalThis as Record<string, unknown>).document = { createElement: el };
const list = el();

// the toast: what it says and whether it shows
const toast = { textContent: '', shown: false, classList: { add: () => { toast.shown = true; }, remove: () => { toast.shown = false; } } };
// as toast.ts: an id a message, and hideToast() hides only the newest
let toastId = 0;
const showToast = (m: string) => { toast.textContent = m; toast.shown = true; return ++toastId; };
const hideToast = (id: number) => { if (id === toastId) toast.shown = false; };
const shows = (m: string | RegExp) => toast.shown && (typeof m === 'string' ? toast.textContent === m : m.test(toast.textContent));

// what a load waits for, answered by the test
type Defer<T> = { promise: Promise<T>; resolve(v: T): void };
const defer = <T,>(): Defer<T> => { let resolve!: (v: T) => void; const promise = new Promise<T>((r) => { resolve = r; }); return { promise, resolve }; };
let online: Defer<{ results: unknown[] } | null>, sheet: Defer<object | null>;
const nextLoad = () => { online = defer(); sheet = defer(); };
nextLoad();

let clock = 0;
const searchState: { category: unknown; results: unknown[]; reqId: number } = { category: null, results: [], reqId: 0 };
const icon = { color: '', svg: '' };
fake('../src/app/map.ts', { map: { getBounds: () => ({ getWest: () => 0, getSouth: () => 0, getEast: () => 0, getNorth: () => 0, contains: () => true }) } });
fake('../src/app/overlays.ts', { refreshOverlays: nothing });
fake('../src/toast.ts', { showToast, hideToast });
fake('../src/app/search.ts', { KIND: new Proxy({}, { get: () => icon }), inputs: { to: { value: '' } }, list });
fake('../src/app/search-places.ts', { NEAR_PHRASE: /$^/, fold: (s: string) => s.toLowerCase(), searchOrigin: () => [7.44, 46.95],
  searchPlaces: () => ({ kinds: [] }), searchPlacesOnline: () => online.promise });
fake('../src/app/search-pins.ts', { areaChip: {}, clearPlacePins: nothing, loadPlaceSheet: () => sheet.promise, onTap: nothing });
fake('../src/app/trip-ends.ts', { closeSearch: nothing, setField: nothing });
fake('../src/app/map-places.ts', { loadPlaces: () => Promise.resolve() });
fake('../src/geo.ts', { distKm: () => 0 });
fake('../src/app/routing.ts', { endJourney: nothing });
fake('../src/app/search-history-ui.ts', { rememberCategory: nothing });
fake('../src/app/state.ts', { journey: {}, searchState });
fake('../src/places.ts', { PlaceSearch: { wantsDetails: () => false, matchCategory: () => null }, nearestPool: () => [] });
fake('../src/settings.ts', { SETTINGS: { prefs: () => ({}) } });
fake('../src/extensions/slots.ts', { SLOTS: { list: () => [] } });
fake('../src/layers.ts', { LAYERS: { kind: () => ({ open: nothing, closed: nothing }) } });
fake('../src/app/platforms.ts', { openNearestBoard: () => Promise.resolve(false) });
fake('../src/app/location.ts', { userLngLat: null });
fake('../src/now.ts', { nowMs: () => clock });

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
interface Cat { key: string; label: string; query?: string }
const cats: { renderCategories(): void; enterCategory(c: Cat): void; exitCategory(): void; loadCategory(c: Cat, areaOnly: boolean): Promise<void> } =
  await import(new URL('../src/app/categories.ts', import.meta.url).href);

// ---- the chips' order by the hour in Switzerland (December: UTC+1) ----
console.log('the chips by the time of day');
const firstChips = (swissHour: number) => {
  clock = Date.UTC(2026, 11, 10, swissHour - 1, 30);
  list.children.length = 0;
  cats.renderCategories();
  const row = (list.children[0] as El).children[1] as El; // li: title, row
  return row.children.map((b) => (b as El).children[1]).filter((t) => t !== 'Departures').slice(0, 3).join(', ');
};
const NIGHT = 'Bars, Restaurants, Hotels', MORNING = 'Cafés, Bakeries, Supermarkets', MIDDAY = 'Restaurants, Cafés, Supermarkets';
check(firstChips(23) === NIGHT, `23:30: the night's (${firstChips(23)})`);
for (const h of [0, 1, 2, 3, 4]) check(firstChips(h) === NIGHT, `0${h}:30: the night's, not lunchtime's (${firstChips(h)})`);
check(firstChips(5) === MORNING, `05:30: the morning's (${firstChips(5)})`);
check(firstChips(12) === MIDDAY, `12:30: lunchtime's (${firstChips(12)})`);

// ---- which messages a load hides ----
console.log('the messages of a category');
const A: Cat = { key: 'cafes', label: 'Cafés', query: 'cafe' }, B: Cat = { key: 'bars', label: 'Bars', query: 'bar' };
const tick = () => new Promise((r) => setTimeout(r, 0));
const load = (c: Cat) => { searchState.category = c; nextLoad(); const r = { online, sheet, done: cats.loadCategory(c, false) }; return r; };
const finish = async (l: ReturnType<typeof load>, mod: object | null = {}, res: { results: unknown[] } | null = { results: [] }) => {
  l.online.resolve(res); l.sheet.resolve(mod); await l.done; await tick();
};

// another category tapped meanwhile: the first one's answer does not hide the second one's "Finding…"
let a = load(A); const b = load(B);
check(shows('Finding the best bars here…'), 'the newer load says it is finding');
await finish(a);
check(shows('Finding the best bars here…'), "a stale load leaves the newer load's \"Finding…\"");
// …nor an error shown after it
await finish(b);
a = load(A); load(B);
showToast('Something went wrong.');
await finish(a);
check(shows('Something went wrong.'), 'a stale load leaves an error shown after it');

// "Search this area" again, same category: the first answer leaves the second's "Finding…"; also translated
a = load(A); const a2 = load(A);
toast.textContent = 'Suche die besten Cafés hier…'; // (translate.ts rewrites the toast in place)
await finish(a);
check(shows('Suche die besten Cafés hier…'), 'a stale load of the same category leaves the newer "Finding…"');
await finish(a2);
check(!/Suche/.test(toast.textContent) || !toast.shown, 'the current load hides its own "Finding…", also once translated');

// the place sheet could not be loaded: its own error (search-pins.ts loadPlaceSheet()) stays
a = load(A);
a.online.resolve(null);
showToast('The places could not be shown. Check the connection and try again.');
a.sheet.resolve(null);
await a.done; await tick();
check(shows(/could not be shown/), "the place sheet's error stays when it could not be loaded");

// the current load with nothing to show hides its own "Finding…" (and says nothing was found)
a = load(A);
await finish(a);
check(shows('No cafés found here.'), 'the current load with no places says so');
// left meanwhile (Back): its own "Finding…" goes
a = load(A);
cats.exitCategory();
await finish(a);
check(!toast.shown, 'a category left while loading takes its "Finding…" away');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
