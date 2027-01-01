// The map that goes along with your own dot (apps/web/src/app/here-follow.ts), on a map and an engine that only note what they are told.
//   node --experimental-test-module-mocks apps/web/tests/test_here_follow.mts
import { assert, eq, fakeModule, finish, group, loadMod, testAsync } from './test-util.mts';
import { fakeMap } from './fake-map.mts';

type Said = { hand?: object; who?: string };
type Lead = { center: [number, number]; bearing?: number; zoom?: number; seconds: number };
const flown: { to: { center: [number, number]; zoom: number }; data?: Said | string }[] = [],
  led: { to: Lead; data?: Said | string }[] = [],
  now = {
    at: [7.44, 46.95] as [number, number] | null,
    heading: null as number | null,
    asks: false,
    allows: true,
    zoom: 13,
    bearing: 0,
    left: 0,
    vehicle: false,
  };
let fix = () => {},
  compass = () => {},
  page: (p: string) => void = () => {};
const listeners: Record<string, () => void> = {},
  classes = () => {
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
  button = { classList: look, setAttribute: (k: string, v: string) => (attrs[k] = v) };
Object.assign(globalThis, {
  requestAnimationFrame: (fn: () => void) => setTimeout(fn, 0),
  cancelAnimationFrame: clearTimeout,
  document: {
    hidden: false,
    body: { classList: body },
    addEventListener: (type: string, fn: () => void) => (listeners[type] = fn),
  },
});
const map = fakeMap({
  get zoom() {
    return now.zoom;
  },
  get bearing() {
    return now.bearing;
  },
  fly: (to: (typeof flown)[0]['to'], _ms: number | undefined, data?: string) => void flown.push({ to, data }),
  follow: (to: Lead, data: string) => void led.push({ to, data }),
  letGo: () => now.left++,
});
fakeModule('map.ts', { map });
fakeModule('location.ts', {
  headingFor: () => (now.heading == null ? null : { deg: now.heading, spread: 10 }),
  hereNow: () => now.at,
  isOutside: () => false,
  onFix: (fn: () => void) => (fix = fn),
  askForCompass: async () => now.allows,
  userMarker: {
    get at() {
      return now.at;
    },
  },
});
fakeModule('map-cover.ts', { mapCover: () => ({ left: 0, top: 0, right: 0, bottom: 200 }) });
fakeModule('vehicle-follow.ts', { vehicleFollowing: () => now.vehicle });
fakeModule('../compass.ts', {
  angDiff: (a: number, b: number) => ((b - a + 540) % 360) - 180,
  onCompass: (fn: () => void) => (compass = fn),
  sensorNeedsAsking: () => now.asks,
});
fakeModule('../shell/pages.ts', { currentSize: () => 'phone', onPage: (fn: typeof page) => (page = fn) });
const { begin, hereFollowing, start, stop, turn } = await loadMod('here-follow.ts');
start(button);
const fire = (type: string, e: object = {}) => map.tell(type, e),
  rest = () => new Promise((done) => setTimeout(done, 5));
/** On the way with the dot, as after a tap on the button. */
async function along(heading: number | null = null) {
  stop();
  Object.assign(now, { at: [7.44, 46.95], heading, asks: false, allows: true, bearing: 0, left: 0, vehicle: false });
  begin(now.at);
  fire('starts', { who: 'here' });
  fire('rests');
  await rest();
  flown.length = led.length = 0;
}

group('Along with your own dot');
await testAsync('the way there is not cut short; from then on it goes with each fix, as near as it is', async () => {
  begin(now.at);
  eq(flown.length, 1);
  eq(flown[0].to.zoom, 16);
  eq(attrs['aria-label'], 'Show my location', 'nothing says yet which way you face');
  fix();
  await rest();
  eq(led.length, 0, 'still on the way');
  fire('rests');
  now.at = [7.441, 46.95];
  fix();
  await rest();
  eq(led.length, 1);
  eq(led[0].to.center, [7.441, 46.95]);
  eq([led[0].to.zoom, led[0].to.bearing], [undefined, undefined]);
  assert(look.has.has('on') && body.has.has('following-here'), 'the button and the position know it');
  fix();
  await rest();
  eq(led.length, 1, 'who stands still moves no map');
});
await testAsync('a second tap turns it the way you face, a third north up', async () => {
  await along(90);
  compass();
  eq(attrs['aria-label'], 'Turn the map the way I face');
  await turn();
  await rest();
  eq([hereFollowing(), led.at(-1)!.to.bearing], ['facing', 90]);
  now.heading = 91;
  compass();
  await rest();
  eq(led.length, 1, 'a compass is never still');
  now.heading = 100;
  compass();
  await rest();
  eq(led.at(-1)!.to.bearing, 100);
  now.bearing = 100;
  await turn();
  await rest();
  eq([hereFollowing(), led.at(-1)!.to.bearing], ['place', 0]);
  now.at = [7.442, 46.95];
  fix();
  await rest();
  eq(led.at(-1)!.to.bearing, 0, 'the next fix does not stop it on the way');
  now.bearing = 0;
  await rest();
});
await testAsync('a compass that must be asked for turns it once it says something; refused, all stays', async () => {
  await along();
  now.asks = true;
  await turn();
  eq(hereFollowing(), 'place', 'it has said nothing yet');
  now.heading = 45;
  compass();
  eq(hereFollowing(), 'facing');
  await along();
  Object.assign(now, { asks: true, allows: false });
  await turn();
  now.heading = 45;
  compass();
  eq(hereFollowing(), 'place');
});
await testAsync('without a compass the button leads back to you', async () => {
  await along();
  await turn();
  eq([flown.length, hereFollowing()], [1, 'place']);
});
await testAsync('a finger that moves or turns the map ends it, two that zoom do not', async () => {
  for (const [does, goes] of [
    ['zooms', true],
    ['drags', false],
    ['turns', false],
  ] as const) {
    await along(10);
    fire('hand', { does });
    eq(hereFollowing() !== 'off', goes, does);
    eq(now.left, goes ? 0 : 1);
  }
  eq(attrs['aria-label'], 'Show my location');
  assert(!look.has.has('on') && !body.has.has('following-here'));
});
await testAsync("others' movements end it; its own, a new size and the map that settles in 3D do not", async () => {
  await along();
  fire('starts', { who: 'here' });
  fire('starts', { who: 'settles' });
  fire('starts');
  fire('resized');
  await rest();
  eq(hereFollowing(), 'place');
  fire('starts');
  await new Promise((done) => setTimeout(done, 20));
  eq(hereFollowing(), 'off');
});
await testAsync('a vehicle takes the camera over and keeps it', async () => {
  await along();
  now.vehicle = true;
  fire('starts', { who: 'vehicle' });
  await rest();
  eq([hereFollowing(), now.left], ['off', 0]);
});
await testAsync('another page over the map ends it, and so does a lost position', async () => {
  await along();
  page('now');
  eq(hereFollowing(), 'off');
  await along();
  now.at = null;
  fix();
  await rest();
  eq(hereFollowing(), 'off');
});
finish('here_follow');
