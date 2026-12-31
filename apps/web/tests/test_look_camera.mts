// The new look's camera (apps/web/src/app/map13-camera.ts) on a map that only notes what it is told: following a vehicle goes on, and stays in 3D.
//   node --experimental-test-module-mocks apps/web/tests/test_look_camera.mts
import { assert, eq, fakeModule, finish, group, loadMod, test, testAsync } from './test-util.mts';
import { fakeMap } from './fake-map.mts';

type To = { zoom?: number; pitch?: number };
const moved: { to: To; who?: string }[] = [],
  at = { zoom: 12.5, pitch: 0, moving: false, camera: false };
Object.assign(globalThis, { matchMedia: () => ({ matches: false }) });
// (the engine's own rule is tested where it is: engine/rust/crates/map/src/touch.rs)
let tilted = true;
const map = fakeMap({
  get zoom() {
    return at.zoom;
  },
  get pitch() {
    return at.pitch;
  },
  get moves() {
    return at.moving;
  },
  go: (to: To, _ms: number, who?: string) => void moved.push({ to, who }),
  tilt: (v: boolean) => (tilted = v),
  lies: (zoom: number) => (tilted && zoom >= 14 ? 45 : 0),
});
fakeModule('map.ts', { map });
fakeModule('follow-cam.ts', { followCamOn: () => at.camera });
const { in3D, set3D, start } = await loadMod('map13-camera.ts');
start();
const rest = async () => {
    map.tell('rests', {});
    await new Promise((done) => setTimeout(done, 5));
  },
  byFingers = (on: boolean) => map.tell('tilted', on);
/** The engine knows how far it lies tilted at the zoom it ends at: no number is asked for. */
const asItLies = (why: string) => assert(Number.isNaN(moved.at(-1)!.to.pitch), why);
const reset = (zoom: number, pitch: number) => {
  moved.length = 0;
  Object.assign(at, { zoom, pitch, moving: false, camera: false });
};

group('Following a vehicle in the new look');
await testAsync(
  "the map that lies down or tilts by itself is not somebody else's movement, which would end it",
  async () => {
    for (const [zoom, pitch] of [
      [16, 0],
      [12.5, 45],
    ]) {
      reset(zoom, pitch);
      await rest();
      eq(moved.length, 1, `at zoom ${zoom}`);
      eq(moved[0].who, 'settles');
    }
    reset(16, 45);
    set3D(false);
    asItLies('the switch for 3D');
    eq(moved.at(-1)!.who, 'settles');
    set3D(true);
  },
);
await testAsync('while somebody moves it, or has the camera of a trip, it is left alone', async () => {
  for (const held of ['moving', 'camera'] as const) {
    reset(16, 0);
    at[held] = true;
    await rest();
    eq(moved.length, 0, held);
  }
});
test('fingers that lay the map flat turn 3D off, but not while a trip has the camera', () => {
  reset(16, 45);
  at.camera = true;
  byFingers(false);
  assert(in3D());
  at.camera = false;
  byFingers(false);
  assert(!in3D());
  byFingers(true);
  assert(in3D());
});
finish('look_camera');
