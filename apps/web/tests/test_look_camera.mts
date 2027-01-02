// The new look's camera (apps/web/src/app/map13-camera.ts) on a map that only notes what it is told.
//   node --experimental-test-module-mocks apps/web/tests/test_look_camera.mts
import { assert, eq, fakeModule, finish, group, loadMod, test, testAsync } from './test-util.mts';
import { fakeMap, mapModule } from './fake-map.mts';

type To = { zoom?: number; pitch?: number };
const moved: { to: To }[] = [],
  at = { zoom: 12.5, pitch: 0, moving: false, follows: 0 };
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
  get follows() {
    return at.follows;
  },
  go: (to: To) => void moved.push({ to }),
  tilt: (v: boolean) => (tilted = v),
  lies: (zoom: number) => (tilted && zoom >= 14 ? 45 : 0),
});
fakeModule('map.ts', mapModule({ map }));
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
  Object.assign(at, { zoom, pitch, moving: false, follows: 0 });
};

group('The camera of the new look');
await testAsync(
  'the map lies down or tilts by itself where nobody has it, and as chosen along with somebody',
  async () => {
    for (const [zoom, pitch] of [
      [16, 0],
      [12.5, 45],
    ]) {
      reset(zoom, pitch);
      await rest();
      eq(moved.length, 1, `at zoom ${zoom}`);
    }
    reset(16, 45);
    set3D(false);
    asItLies('the switch for 3D');
    set3D(true);
    for (const held of [{ moving: true }, { follows: 1 }, { follows: 4 }]) {
      reset(16, 0);
      Object.assign(at, held);
      await rest();
      eq(moved.length, 0, JSON.stringify(held));
    }
  },
);
test('fingers that lay the map flat turn 3D off, also on a trip', () => {
  reset(16, 45);
  at.follows = 4;
  byFingers(false);
  assert(!in3D());
  byFingers(true);
  assert(in3D());
});
finish('look_camera');
