// What the map is told for the live vehicles (apps/web/src/app/live-vehicles.ts), and the card of one. What comes of it is tested in Rust
// (engine/rust/crates/rules/src/vehicle_map/live/tests.rs).   node --experimental-test-module-mocks apps/web/tests/test_live_vehicles.mts
import { create, toBinary } from '@bufbuild/protobuf';
import { base64Encode } from '@bufbuild/protobuf/wire';
import { LineSchema, TripSchema, VehicleSchema } from '../src/gen/kante/v1/engine_pb.js';
import { coord } from '../src/kante-api.ts';
import {
  APP_URL,
  SRC_URL,
  eq,
  fakeModule,
  finish,
  group,
  loadMod,
  nothing,
  settle,
  test,
  testAsync,
  withRules,
} from './test-util.mts';

const heard = new Map<string, ((e?: unknown) => void)[]>(),
  hear = (event: string, fn: () => void) => void heard.set(event, [...(heard.get(event) ?? []), fn]),
  say = (event: string, e?: unknown) => heard.get(event)?.forEach((fn) => fn(e));
let look = () => {};
const dataset: Record<string, string> = { page: 'map' };
const contrast = { matches: false, addEventListener: hear };
const document = {
  hidden: false,
  documentElement: { dataset },
  addEventListener: hear,
  getElementById: () => null,
  querySelectorAll: () => [],
  body: { classList: { contains: () => false } },
};
Object.assign(globalThis, {
  document,
  addEventListener: hear,
  matchMedia: () => contrast,
  MutationObserver: class {
    constructor(fn: () => void) {
      look = fn;
    }
    observe() {}
  },
});
const told: Record<string, unknown> = {},
  hits: Record<string, string> = {};
let begun = 0;
fakeModule('map.ts', {
  map: {
    tellLive: (news: object) => Object.assign(told, JSON.parse(JSON.stringify(news))),
    beginAnew: () => begun++,
    hit: (channel: string) => hits[channel],
    hear: (event: string, fn: () => void) => hear(`map ${event}`, fn),
  },
});
type Tap = { d: number; open(): void } | null;
let tap: (at: { x: number; y: number }) => Tap = () => null;
fakeModule('platforms.ts', { addMapTap: (fn: typeof tap) => (tap = fn), platformPopup: { remove: nothing } });
const words: unknown[] = [];
fakeModule('sheet.ts', {
  h: (_tag: string, _cls: string, ...kids: unknown[]) => (words.push(...kids), { dataset: {} }),
  kBadge: nothing,
  kBtn: (_cls: string, _label: string, run: () => void) => ({ run }),
  kSeen: nothing,
  nameSpan: (s: string) => s,
});
let covered = false;
fakeModule('map13-pace.ts', { isCovered: () => covered });
fakeModule('../shell/look.ts', { lookIs13: () => true });
fakeModule('../layers.ts', { popupLayer: nothing });
fakeModule('settings.ts', { SETTINGS: { prefs: () => prefs } }, SRC_URL);
fakeModule('map-keep.ts', { isDear: () => false });
let era = 0,
  clock = () => {};
fakeModule(
  'now.ts',
  {
    CLOCK: { era: () => era, onChange: (fn: () => void) => (clock = fn) },
    engineNow: () => 1000,
    nowMs: () => 1_000_000,
    toNow: (t: number) => t,
  },
  SRC_URL,
);
fakeModule('engine.ts', { KANTE: { available: () => there } }, SRC_URL);
let there = true;
const prefs = { liveVehicles: undefined as boolean | undefined };
const live = await loadMod('live-vehicles.ts'),
  { journey } = await loadMod('state.ts', APP_URL),
  { loadWords } = await loadMod('told.ts', SRC_URL);
withRules();
await (await loadMod('rules.ts', SRC_URL)).loadRules();
live.start();

group('What the map is told');
test('who wants them, and whether somebody sees the map', () => {
  eq([told.on, told.seen, told.trips, told.told], [true, 'yes', null, []]);
  prefs.liveVehicles = false;
  live.vehUpdate();
  eq(told.on, false);
  covered = true;
  look();
  eq(told.seen, 'no', 'another page lies over it');
  covered = false;
  look();
  Object.assign(document, { hidden: true });
  say('visibilitychange');
  eq(told.seen, 'no');
  Object.assign(document, { hidden: false });
  there = false;
  say('online');
  eq(told.seen, 'no', 'nobody can be asked');
  there = true;
  say('online');
  eq(told.seen, 'yes');
});
test('at another time all begins anew; a clock set right by a second is the same time', () => {
  clock();
  eq(begun, 0);
  era++;
  clock();
  eq(begun, 1);
});
const stop = (lon: number, lat: number) => ({ quay: { pos: coord([lon, lat]) } }),
  trip = (tripId: string) => create(TripSchema, { tripId, serviceDate: '20270102' }),
  ride = (tripId: string, lon: number, known = false) => ({
    type: 'ride',
    legs: [{ tripId, serviceDate: '20270102' }],
    stops: [stop(lon, 46.9), stop(lon + 0.1, 46.8), { quay: null }],
    live: [{ trip: known ? trip(tripId) : null }],
  });
await testAsync('the rides of the journey, the one under way first, and what is known of their trips', async () => {
  const [a, b] = [ride('a', 7.4, true), ride('b', 7.6)];
  Object.assign(journey, {
    dest: {},
    conn: { parts: [a, { type: 'walk' }, b] },
    steps: [
      { type: 'ride', s: a, t1: 900_000 },
      { type: 'ride', s: b, t1: 1_100_000 },
    ],
  });
  live.vehUpdate();
  eq(told.trips, {
    ids: ['a|20270102', 'b|20270102'],
    ways: [
      [46.8, 7.6, 46.9, 7.7],
      [46.8, 7.4, 46.9, 7.5],
    ],
  });
  await loadWords();
  await settle();
  live.vehUpdate();
  eq((told.told as string[]).length, 1);
  live.tellTrip(trip('c'));
  eq((told.told as string[]).length, 2, 'and of one that is followed');
  live.tellTrip(null);
  Object.assign(journey, { dest: null, conn: null, steps: [] });
  live.vehUpdate();
  eq([told.trips, told.told], [null, []]);
});
test('a line goes with its box as the map has places: latitude first', () => {
  live.vehLine({ key: 'tram 9', box: [7.4, 46.9, 7.5, 47] });
  eq(told.line, { key: 'tram 9', box: [46.9, 7.4, 47, 7.5] });
  eq(live.vehiclesOfLine(), null, 'nobody has answered yet');
  live.vehLine(null);
  eq(told.line, null);
});

group('The card of one');
const bus = (nextStop: string) => {
  const line = create(LineSchema, { name: '12', category: 'B' }),
    vehicle = create(VehicleSchema, { tripId: 'a', serviceDate: '20270102', headsign: 'Wankdorf', nextStop, line });
  return base64Encode(toBinary(VehicleSchema, vehicle));
};
test('it is asked for where somebody taps, and goes with its vehicle', () => {
  eq(tap({ x: 1, y: 2 }), null);
  hits.vehicles = '[{"id":"gone","distance":1},{"id":"a|20270102","distance":4}]';
  const known = { vehicle: bus('Zytglogge'), stale: false, at: [46.95, 7.44], length: 18 };
  hits['vehicles.a|20270102'] = JSON.stringify(known);
  const one = tap({ x: 1, y: 2 })!;
  eq(one.d, 4);
  one.open();
  eq(told.open, 'a|20270102');
  eq([words.includes('to Wankdorf'), words.includes('Zytglogge')], [true, true]);
  say('map vehicles');
  eq(told.open, 'a|20270102', 'it is still there');
  delete hits['vehicles.a|20270102'];
  say('map vehicles');
  eq(told.open, null);
});
test('those of a line, once an answer has them', () => {
  hits['vehicles.line'] = JSON.stringify({ answered: true, vehicles: [bus('Bern')] });
  eq(
    live.vehiclesOfLine().map((v: { nextStop: string }) => v.nextStop),
    ['Bern'],
  );
});
finish('live vehicles');
