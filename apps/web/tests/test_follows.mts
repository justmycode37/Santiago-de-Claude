// What the map is told of who it may go along with (apps/web/src/app/follows.ts). What it makes of it is tested where it is: engine/rust/crates/map/src/along.rs
//   node --experimental-test-module-mocks apps/web/tests/test_follows.mts
import { assert, deepEq, eq, fakeModule, finish, group, loadMod, testAsync } from './test-util.mts';
import { fakeMap, mapModule } from './fake-map.mts';

const now = { dot: null as number[] | null, here: true, heading: null as number | null, asks: false, allows: true };
let fix = () => {},
  compass = () => {},
  page: (p: string) => void = () => {};
const classes = () => {
    const has = new Set<string>();
    return {
      has,
      toggle: (c: string, is: boolean) => void (is ? has.add(c) : has.delete(c)),
      contains: (c: string) => has.has(c),
    };
  },
  attrs: Record<string, string> = {},
  body = classes(),
  look = classes(),
  button = { classList: look, setAttribute: (k: string, v: string) => (attrs[k] = v) },
  north = {
    hidden: true,
    querySelector: () => ({ style: {} }),
    addEventListener: (_: string, fn: () => void) => (toNorth = fn),
  };
let toNorth = () => {};
Object.assign(globalThis, {
  requestAnimationFrame: (fn: () => void) => setTimeout(fn, 0),
  document: { hidden: false, body: { classList: body }, addEventListener() {}, getElementById: () => north },
});
const map = fakeMap({ follows: 0 as number, room: { bottom: 0 } }),
  room = (bottom: number) => ({ left: 0, top: 0, right: 0, bottom });
Object.assign(map, { cover: (r: object) => Object.assign(map, { room: r }) });
fakeModule('map.ts', mapModule({ map }));
fakeModule('location.ts', {
  hereNow: () => now.here && [7.44, 46.95],
  isOutside: () => false,
  takenFix: () => ({ acc: 6, speed: 1 }),
  onFix: (fn: () => void) => (fix = fn),
  onForgotten() {},
  askForCompass: async () => now.allows,
  userLngLat: [7.44, 46.95],
});
fakeModule('follow.ts', { lastView: () => now.dot && { dot: now.dot } });
fakeModule('map-cover.ts', { mapCover: () => room(200) });
fakeModule('../compass.ts', {
  compassNow: () => (now.heading == null ? null : { deg: now.heading, spread: 10 }),
  onCompass: (fn: () => void) => (compass = fn),
  sensorNeedsAsking: () => now.asks,
});
fakeModule('../shell/pages.ts', { currentSize: () => 'phone', onPage: (fn: typeof page) => (page = fn) });
fakeModule('../shell/look.ts', { lookIs13: () => true });
const { start, press } = await loadMod('follows.ts');
start(button);
const follows = (who: number) => ((map.follows = who), map.tell('follows', who)),
  rest = () => new Promise((done) => setTimeout(done, 5)),
  said = () => map.told.splice(0).flatMap(([name, what]) => (name === 'goAlong' ? [what] : [])),
  HERE = { here: { at: [46.95, 7.44], acc: 6, speed: 1 } },
  facing = (deg: number) => ({ compass: { deg, spread: 10 } });

group('Who the map goes along with');
await testAsync(
  'a press says where they are first; from then on each fix, and what lies over the map counts',
  async () => {
    fix();
    await rest();
    deepEq(said(), [], 'nobody asks yet');
    await press();
    deepEq(said(), [HERE, { compass: null }, 'press']);
    follows(1);
    assert(look.has.has('on') && body.has.has('following-here'));
    eq(map.room.bottom, 200);
    fix();
    await rest();
    deepEq(said(), [HERE]);
    now.dot = [46.96, 7.45];
    fix();
    await rest();
    now.dot = null;
    deepEq(said(), [{ here: { ...HERE.here, at: [46.96, 7.45] } }], 'on the way of the trip that is followed');
    follows(0);
    assert(!look.has.has('on') && !body.has.has('following-here'));
    eq(map.room.bottom, 0, 'as before');
  },
);
await testAsync('the compass is told while the map turns with the phone, and on a trip', async () => {
  for (const [who, tells] of [
    [1, false],
    [2, true],
    [3, false],
    [4, true],
    [6, false],
  ] as const) {
    now.heading = 90;
    follows(who);
    said();
    now.heading = 100;
    compass();
    deepEq(said(), tells ? [facing(100)] : [], String(who));
  }
  assert(!body.has.has('following-position'), 'a hand has the map of the trip');
  follows(0);
});
await testAsync('a compass that must be asked for turns it once it says something; refused, all stays', async () => {
  Object.assign(now, { heading: null, asks: true });
  for (const allows of [true, false]) {
    now.allows = allows;
    now.heading = null;
    follows(1);
    said();
    await press();
    deepEq(said(), []);
    now.heading = 45;
    compass();
    deepEq(said(), allows ? [HERE, facing(45), 'press'] : []);
    follows(0);
  }
});
await testAsync('without a compass the button leads back to them, and north is north', async () => {
  Object.assign(now, { heading: null, asks: false });
  follows(1);
  eq(attrs['aria-label'], 'Show my location');
  said();
  await press();
  deepEq(said(), [{ follow: { who: 'here' } }]);
  follows(2);
  said();
  toNorth();
  deepEq(said(), [{ follow: { who: 'here' } }]);
  page('now');
  deepEq(said(), [{ follow: { who: 'nobody' } }], 'nobody looks at it');
});
finish('follows');
