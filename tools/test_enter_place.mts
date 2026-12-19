// Tests for Enter in the search (src/app/trip-ends.ts start()): one place found opens its card once the place sheet
// has loaded, unless something else was asked for meanwhile (searchState.reqId, as a tapped row does in
// search-pins.ts pick()). trip-ends.ts is imported as it is; what it imports is stubbed by a stand-in that takes any
// call. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_enter_place.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
// anything: every property, call and `new` of it gives it again (the parts of the page this test does not look at)
const any: unknown = new Proxy(function () {}, {
  get: (_t, k) => (k === 'then' ? undefined : k === Symbol.toPrimitive ? () => 0 : any),
  apply: () => any, construct: () => any as object,
});
const fake = (file: string, names: string[], exports: Record<string, unknown> = {}) => {
  const all = { ...Object.fromEntries(names.map((n) => [n, any])), ...exports };
  mock.module(new URL(file, import.meta.url).href, (hasExports ? { exports: all } : { namedExports: all }) as Parameters<typeof mock.module>[1]);
};
(globalThis as Record<string, unknown>).document = any;
(globalThis as Record<string, unknown>).window = any;
(globalThis as Record<string, unknown>).HTMLElement = class {};
(globalThis as Record<string, unknown>).ResizeObserver = any;

let submit: ((e: object) => Promise<void>) | null = null;
const form = { addEventListener: (type: string, fn: (e: object) => Promise<void>) => { if (type === 'submit') submit = fn; } };
const searchState: Record<string, unknown> = { field: 'to', reqId: 0, results: [], last: null, placeCategory: null };
let sheet!: (mod: object | null) => void;
const place = { title: 'Café Fédéral', origin: 'place' };
fake('../src/app/map.ts', ['map']);
fake('../src/theme.ts', ['root']);
fake('../src/app/menu.ts', ['setMenu']);
fake('../src/app/location.ts', [], { userLngLat: null });
fake('../src/app/search.ts', ['clears', 'destMarker', 'list', 'startMarker', 'toks', 'viaMarker', 'wrap'],
  { FIELDS: ['from', 'via', 'to'], form, inputs: { from: any, via: any, to: { value: 'cafe federal', blur() {}, addEventListener() {} } }, isPlaceResult: (r: { origin?: string }) => r.origin === 'place' });
fake('../src/app/search-places.ts', ['search', 'searchKept', 'typeAhead', 'typeAheadOff']);
fake('../src/app/search-pins.ts', ['areaChip', 'clearPlacePins', 'filled', 'pins', 'render', 'showPlacesOnMap'],
  { loadPlaceSheet: () => new Promise((r) => { sheet = r; }) });
fake('../src/app/pins.ts', ['armPin', 'pinMenu']);
fake('../src/app/platforms.ts', ['closeBoard']);
fake('../src/app/categories.ts', ['enterCategory'], { categoryForText: () => null });
fake('../src/app/map-places.ts', ['loadPlaces']);
fake('../src/app/sheet.ts', ['nameSpan', 'overSearch', 'placeSheet', 'sheetDetent']);
fake('../src/app/sheet-content.ts', ['renderFoot', 'renderHead', 'renderSheet']);
fake('../src/app/pill.ts', ['startJourney']);
fake('../src/app/tracking.ts', ['viaTooClose']);
fake('../src/app/routing.ts', ['endJourney']);
fake('../src/app/follow-cam.ts', ['stopFollowCam']);
fake('../src/app/search-history-ui.ts', ['rememberChoice', 'rememberTrip'], { pickTypedHistory: () => false });
fake('../src/app/saved-places-ui.ts', ['endSetting', 'saveChoice'], { settingRole: () => null });
fake('../src/app/state.ts', ['placeView', 'planOrigin'], { journey: {}, searchState });
const back: Record<string, () => void> = {};
fake('../src/layers.ts', [], { LAYERS: { kind(name: string, spec: { close: () => void }) {
  back[name] = spec.close;
  return any;
} } });
fake('../src/app/journey-nav.ts', ['followLayer', 'planLayer', 'viaDropped']);
fake('../src/toast.ts', ['showToast']);
// (no distances here: the same place only by the engine's id, as with distKm stubbed before)
fake('../src/geo.ts', ['distKm'], { sameEnds: (a?: { kanteId?: string }, b?: { kanteId?: string }) => !!a?.kanteId && a.kanteId === b?.kanteId,
  samePlace: (a?: { kanteId?: string }, b?: { kanteId?: string }) => !!a?.kanteId && a.kanteId === b?.kanteId });
fake('../src/app/wake-lock.ts', ['keepScreenOn']);
fake('../src/engine.ts', ['KANTE']);
fake('../src/app/journey-copy.ts', ['planChanged']);
fake('../src/app/trip-reminders.ts', ['cancelReminders', 'startedFollowing']);
fake('../src/app/journey-notes.ts', ['kDur']);
fake('../src/app/time-picker.ts', ['updateWhenChip']);

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const ends: { start(): void } = await import(new URL('../src/app/trip-ends.ts', import.meta.url).href);
ends.start();
check(!!submit, 'Enter (the form\'s submit) is listened to');

const shown: unknown[] = [];
const mod = { showPlace: (r: unknown) => shown.push(r) };
const enter = async () => {
  searchState.results = [place];
  searchState.last = { field: 'to', text: 'cafe federal' }; // searched already: no new search
  await submit!({ preventDefault() {} });
};

// nothing else meanwhile: the card opens
await enter();
sheet(mod);
await new Promise((r) => setTimeout(r, 0));
check(shown.length === 1 && shown[0] === place, 'Enter on one place opens its card once the sheet is loaded');

// The cold download can finish after going Back from the pick.
await enter();
back['opening-places']();
sheet(mod);
await new Promise((r) => setTimeout(r, 0));
check(shown.length === 1, 'Back cancels a place card that is still loading');

// another row tapped (or another search) while the sheet loads: the old card does not open on top
await enter();
(searchState.reqId as number)++;
sheet(mod);
await new Promise((r) => setTimeout(r, 0));
check(shown.length === 1, `a card asked for after Enter is not covered by Enter's (${shown.length - 1} opened late)`);

// a search still due from typing (the same text again) fires while the sheet loads: Enter's card still opens
await enter();
searchState.debounce = setTimeout(() => { (searchState.reqId as number)++; }, 0);
await enter();
await new Promise((r) => setTimeout(r, 5));
sheet(mod);
await new Promise((r) => setTimeout(r, 0));
check(shown.length === 2, 'a search still due from typing does not cancel Enter\'s own card');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
