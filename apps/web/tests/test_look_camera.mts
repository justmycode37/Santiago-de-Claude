// The new look's camera (apps/web/src/app/map13-camera.ts) on a map that only notes what it is told: following a vehicle goes on, and stays in 3D.
//   node --experimental-test-module-mocks apps/web/tests/test_look_camera.mts
import { assert, eq, fakeModule, finish, group, loadMod, test, testAsync } from './test-util.mts';

type To = { zoom?: number; pitch?: number; center?: [number, number] };
type Moved = { to: To; data?: { vehicleFollow?: boolean } };
const moved: Moved[] = [],
  on = new Map<string, ((e: object) => void)[]>(),
  at = { zoom: 12.5, pitch: 0, moving: false, camera: false };
const go = (to: To, data?: Moved['data']) => {
  moved.push({ to, data });
  Object.assign(at, { zoom: to.zoom ?? at.zoom, pitch: to.pitch ?? at.pitch });
};
const map = {
  easeTo: go,
  flyTo: go,
  jumpTo: go,
  fitBounds: () => {},
  getZoom: () => at.zoom,
  getPitch: () => at.pitch,
  isMoving: () => at.moving,
  keyboard: { enableRotation() {} },
  getBearing: () => 0,
  getCanvasContainer: () => ({ addEventListener() {} }),
  on: (type: string, fn: (e: object) => void) => void on.set(type, [...(on.get(type) ?? []), fn]),
};
Object.assign(globalThis, { matchMedia: () => ({ matches: false }) });
// (the engine's own rule is tested where it is: engine/rust/crates/map/src/touch.rs)
let tilted = true;
const engine = { tilt: (v: boolean) => (tilted = v), lies: (zoom: number) => (tilted && zoom >= 14 ? 45 : 0) };
let byFingers: (on: boolean) => void = () => {};
fakeModule('map.ts', { map, engine, onTilted: (fn: typeof byFingers) => (byFingers = fn) });
fakeModule('follow-cam.ts', { followCamOn: () => at.camera });
const { in3D, set3D, start } = await loadMod('map13-camera.ts');
start();
const rest = async () => {
    on.get('moveend')!.forEach((fn) => fn({}));
    await new Promise((done) => setTimeout(done, 5));
  },
  OURS = { vehicleFollow: true };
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
      eq(moved[0].data?.vehicleFollow, true);
    }
    reset(16, 45);
    set3D(false);
    asItLies('the switch for 3D');
    eq(moved.at(-1)!.data?.vehicleFollow, true);
    set3D(true);
  },
);
test('its own movements tilt the map: one follows the other, so it never rests', () => {
  reset(12.5, 0);
  map.easeTo({ center: [8, 47], zoom: 16 }, OURS);
  asItLies('from far away');
  map.easeTo({ center: [8, 47] }, OURS);
  asItLies('and it stays so');
  reset(11, 45);
  map.easeTo({ center: [8, 47] }, OURS);
  asItLies('from far, too');
});
test("a tilt that is asked for is kept, others' movements and the camera of a trip are left alone", () => {
  reset(16, 30);
  map.easeTo({ pitch: 20 }, OURS);
  eq(moved.at(-1)!.to.pitch, 20);
  map.easeTo({ zoom: 15 });
  assert(!('pitch' in moved.at(-1)!.to));
  at.camera = true;
  map.easeTo({ zoom: 15 }, OURS);
  assert(!('pitch' in moved.at(-1)!.to));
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
