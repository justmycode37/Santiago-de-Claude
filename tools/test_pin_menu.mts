// Tests for the long press's menu on the map (src/app/pins.ts pinMenuItems()): the trip's From here / Via here / To
// here always, the add-ons' buttons below them (the ski add-on's Start here · Ski here, the bike add-on's Ride from
// here · Ride here), never in their place. The modules pins.ts imports are stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_pin_menu.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
type LngLat = [number, number];
type Item = { label: string; pin: string; run(): void };

const nothing = () => {};
const el = () => ({ hidden: false, textContent: '', classList: { add: nothing, remove: nothing, contains: () => false }, addEventListener: nothing, append: nothing });
Object.assign(globalThis, { document: { getElementById: el, createElement: el, body: el() } });
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) =>
  mock.module(file.startsWith('maplibre') ? file : new URL(file, new URL('../src/app/', import.meta.url)).href,
    (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);

/** What each add-on switched on answers a long press with (the map.press slot). */
let addons: ((ll: LngLat) => Item[] | null)[] = [];
const journey = { dest: null as object | null };
class Popup { remove() { return this; } setLngLat() { return this; } setDOMContent() { return this; } addTo() { return this; } on() { return this; } isOpen() { return false; } }
fake('maplibre-gl', { Popup });
fake('map.ts', { map: {} });
fake('../walk-pace.ts', { WALK_PACE: { drawing: () => false } });
fake('menu.ts', { setMenu: nothing });
fake('../toast.ts', { showToast: nothing });
fake('location.ts', { inSwitzerland: () => true });
fake('search.ts', { PIN_ART: () => '', destMarker: {}, form: el(), inputs: {}, startMarker: {}, toks: {} });
fake('search-pins.ts', { pins: {} });
fake('trip-ends.ts', { blurSearch: nothing, closeEmptyVia: nothing, closeSearch: nothing, pointOf: nothing, setField: nothing, setPlanOpen: nothing, setStart: nothing,
  setVia: nothing, showDestinationJourney: nothing });
fake('platforms.ts', { platformPopup: new Popup() });
fake('journey-map.ts', { journeyEl: el() });
fake('sheet.ts', { setDetent: nothing, sheetDetent: 'mid' });
fake('sheet-content.ts', { renderSheet: nothing });
fake('state.ts', { journey, searchState: {} });
fake('../engine.ts', { KANTE: { has: (f: string) => f === 'via_place' } });
fake('../places.ts', { PlaceSearch: null });
fake('../layers.ts', { LAYERS: { kind: () => ({ open: nothing, closed: nothing }) }, popupLayer: nothing });
fake('../extensions/slots.ts', { SLOTS: { render: (_slot: string, call: (fn: (ll: LngLat) => Item[] | null) => Item[] | null) => addons.map(call).filter((x): x is Item[] => !!x) } });
fake('../haptic.ts', { tick: nothing });
const { pinMenuItems }: { pinMenuItems(ll: LngLat): Item[] } = await import(new URL('../src/app/pins.ts', import.meta.url).href);

const HERE: LngLat = [8.0, 46.01];
const labels = () => pinMenuItems(HERE).map((x) => x.label).join(' · ');
const ski = () => [{ label: 'Start here', pin: 'from', run: nothing }, { label: 'Ski here', pin: 'to', run: nothing }];
const mtb = () => [{ label: 'Ride from here', pin: 'from', run: nothing }, { label: 'Ride here', pin: 'to', run: nothing }];

console.log('the long press\'s menu, a trip on show');
journey.dest = { title: 'Hut', lngLat: [8.01, 46.0] };
check(labels() === 'From here · Via here · To here', `no add-on: core's (${labels()})`);
addons = [ski];
check(labels() === 'From here · Via here · To here · Start here · Ski here', `the ski add-on on the slopes: core's with Via here, then its own (${labels()})`);
addons = [mtb];
check(labels() === 'From here · Via here · To here · Ride from here · Ride here', `the bike add-on by a trail: the same (${labels()})`);
addons = [ski, mtb];
check(labels() === 'From here · Via here · To here · Start here · Ski here · Ride from here · Ride here', `both: core's, then each add-on's (${labels()})`);
addons = [() => null, () => []];
check(labels() === 'From here · Via here · To here', `add-ons with nothing here: core's (${labels()})`);
console.log('no trip on show');
journey.dest = null;
addons = [ski];
check(labels() === 'From here · To here · Start here · Ski here', `no via without a trip (${labels()})`);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
