// The clear surface over the map (apps/web/src/map-engine/production.ts): the engine alone moves the camera, and the app hears of each
// movement once.   node --experimental-test-module-mocks apps/web/tests/test_map_host.mts
import { deepEq, eq, fakeModule, fakePkg, finish, group, loadMod, SRC_URL, test } from './test-util.mts';

type View = number[];
type Data = { originalEvent?: object; tag?: string };
type To = {
  center?: [number, number];
  zoom?: number;
  bearing?: number;
  pitch?: number;
  padding?: Record<string, number>;
};
interface How {
  onFrame(goesOn: boolean): void;
  onFingers(e: unknown[]): void;
  onInput(e: object): void;
  onFail(e: unknown): void;
}
let how!: How;
const asked: unknown[][] = [],
  said: string[] = [];
/** What the engine would do is given by hand. */
type Look = { view: View; covered: number[] };
const engine = {
  look: undefined as Look | undefined,
  moves: false,
  covered: false,
  elevation: 0,
  failed: false,
  takes: 0,
  travel(view: View, covered: number[] | undefined, way: number, seconds: number, aside: number[]): number {
    asked.push(['travel', view, covered, way, seconds, aside]);
    if (engine.look && !engine.takes) engine.put(view, covered);
    return engine.takes;
  },
  put(view: View, covered?: number[]) {
    const was: Look | undefined = this.look;
    this.look = { view: view.map((v, i) => (Number.isNaN(v) ? was!.view[i] : v)), covered: covered ?? was!.covered };
  },
  follow: (to: object | null) => void asked.push(['follow', to]),
  recentre: (covered: number[]) => void asked.push(['recentre', covered]),
  draw() {},
  update() {},
  remove() {},
};
fakeModule(
  'map-engine/map-engine.ts',
  {
    MapEngine: function (_: unknown, h: How) {
      return ((how = h), engine);
    },
  },
  SRC_URL,
); // prettier-ignore
fakePkg('maplibre-gl', {
  LngLat: Object.assign(function () {}, { convert: ([lng, lat]: number[]) => ({ lng, lat }) }),
  LngLatBounds: {},
});
Object.assign(globalThis, {
  document: { baseURI: 'http://localhost/' },
  __MAP_SCRIPT__: 'a.js',
  __MAP_WASM__: 'a.wasm',
  __TILES_WORKER__: 'b.js',
  MouseEvent: class {},
  WheelEvent: class {},
});

/** MapLibre, as far as it says that it moves. */
const at = {
    view: [7, 47, 15, 0, 0] as View,
    pad: { left: 0, top: 0, right: 0, bottom: 0 },
    data: null as Data | null,
  },
  on = new Map<string, (() => void)[]>(),
  fire = (type: string, e?: Data | null) => (
    said.push(type + (e?.originalEvent ? '*' : '') + (e?.tag ? ` ${e.tag}` : '')), on.get(type)?.forEach((fn) => fn())
  );
const put = ({ center = [at.view[0], at.view[1]], zoom, bearing, pitch, padding }: To) => {
  at.view = [...center, zoom ?? at.view[2], bearing ?? at.view[3], pitch ?? at.view[4]];
  Object.assign(at.pad, padding);
  on.get('move')?.forEach((fn) => fn());
};
const camera = {
  easeTo(to: To, data?: Data) {
    if (!at.data) fire('movestart', (at.data = data ?? {}));
    put(to);
  },
  flyTo: (to: To, _data?: Data) => put(to),
  jumpTo(to: To, data?: Data) {
    this.stop();
    fire('movestart', data);
    put(to);
    fire('moveend', data);
  },
  stop() {
    const { data } = at;
    at.data = null;
    if (data) fire('moveend', data);
  },
  cameraForBounds: () => undefined,
};
const map = {
  _camera: camera,
  getCanvasContainer: () => ({ addEventListener() {} }),
  getCanvas: () => ({}),
  getContainer: () => ({ clientWidth: 400, clientHeight: 800 }),
  getCenter: () => ({ lng: at.view[0], lat: at.view[1] }),
  getZoom: () => at.view[2],
  getBearing: () => at.view[3],
  getPitch: () => at.view[4],
  getPadding: () => at.pad,
  getCenterElevation: () => engine.elevation,
  setCenterClampedToGround() {},
  setTransformCameraUpdate() {},
  redraw() {},
  triggerRepaint() {},
  fire,
  once() {},
  on: (type: string, fn: () => void) => void on.set(type, [...(on.get(type) ?? []), fn]),
};
const { mountGround } = await loadMod('map-engine/production.ts', SRC_URL);
const host = mountGround(map as never, 'light'),
  frame = (view: View, moves: boolean) => (engine.put(view), (engine.moves = moves), how.onFrame(moves)),
  news = () => said.splice(0).join(', '),
  last = () => asked.splice(0).at(-1)!;

group('The clear surface over the map');
test('while the program is on its way the surface moves by itself, and the engine begins there', () => {
  camera.jumpTo({ center: [8, 46], zoom: 14 });
  deepEq(last().slice(0, 3), ['travel', [8, 46, 14, 0, 0], [0, 0, 0, 0]]);
  eq(news(), 'movestart, moveend');
  engine.look = { view: [8, 46, 14, 0, 0], covered: [0, 0, 0, 0] };
});
test('the app asks the engine, which is not told of its own frames again', () => {
  engine.takes = 0.6;
  camera.easeTo({ center: [8.1, 46.1], zoom: 15 }, { tag: 'mine' });
  deepEq(last(), ['travel', [8.1, 46.1, 15, NaN, 0], [0, 0, 0, 0], 1, 0.5, [0, 0]]);
  for (const x of [8.02, 8.05, 8.09]) frame([x, 46.05, 14.5, 0, 0], true);
  eq(asked.length, 0);
  eq(news(), 'movestart mine');
  frame([8.1, 46.1, 15, 0, 0], false);
  eq(news(), 'moveend mine');
  deepEq(at.view, [8.1, 46.1, 15, 0, 0]);
});
test('at once is at once', () => {
  engine.takes = 0;
  camera.jumpTo({ center: [8.2, 46.2], padding: { bottom: 300 } }, { tag: 'jump' });
  eq(news(), 'movestart jump, moveend jump');
  deepEq([at.view.slice(0, 2), at.pad.bottom], [[8.2, 46.2], 300]);
});
test("a hand ends the app's movement, and a movement of the app that of a hand", () => {
  engine.takes = 2;
  camera.flyTo({ center: [9, 47] }, { tag: 'far' });
  frame([8.5, 46.6, 12, 0, 0], true);
  how.onInput({});
  how.onFingers(['taken', 'drags']);
  frame([8.51, 46.6, 12, 0, 0], true);
  frame([8.52, 46.6, 12, 0, 0], true);
  eq(news(), 'movestart far, moveend far, movestart*, dragstart*');
  camera.easeTo({ zoom: 13 }, { tag: 'mine' });
  eq(news(), 'moveend*, movestart mine');
  frame([8.52, 46.6, 13, 0, 0], false);
  eq(news(), 'moveend mine');
  frame([8.53, 46.6, 13, 0, 0], false);
  eq(news(), 'movestart, moveend', 'what it does by itself is nobody’s');
});
test('it goes along with something, and what covered the map before does so again', () => {
  const [bottom, padding, ride] = [at.pad.bottom, { left: 0, top: 90, right: 0, bottom: 420 }, { tag: 'ride' }];
  host.follow({ center: [8.6, 46.6], padding, seconds: 0.9 }, ride);
  deepEq(last(), [
    'follow',
    { at: [8.6, 46.6], zoom: undefined, bearing: undefined, covered: [0, 90, 0, 420], seconds: 0.9 },
  ]);
  engine.put([8.55, 46.6, 13, 0, 0], [0, 40, 0, 400]);
  engine.moves = true;
  how.onFrame(true);
  eq(news(), 'movestart ride');
  host.follow({ center: [8.7, 46.6], padding, seconds: 0.5 }, ride);
  eq(news(), '', 'one movement as long as it goes along');
  asked.length = 0;
  host.letGo();
  deepEq(asked.splice(0), [
    ['follow', null],
    ['recentre', [0, 0, 0, bottom]],
  ]);
  host.letGo();
  eq(asked.length, 0);
});
test('an engine that cannot draw is said, also to who asks later', () => {
  const { error } = console;
  console.error = () => {};
  let [now, later] = [0, 0];
  host.onFailed(() => now++);
  how.onFail(new Error('no graphics'));
  console.error = error;
  engine.failed = true;
  host.onFailed(() => later++);
  deepEq([now, later], [1, 1]);
});
finish('map_host');
