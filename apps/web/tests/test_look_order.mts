// The order of the map's layers in 3D: the levels of a station (levels/pit.ts) and the vehicles (model-layer.ts) each keep their own place, and want the same.
//   node --experimental-test-module-mocks apps/web/tests/test_look_order.mts
import type { Scene } from '../src/app/levels/scene.ts';
import { deepEq, eq, fakeModule, fakePkg, finish, group, loadMod, nothing, testAsync } from './test-util.mts';

type Layer = { id: string };
let layers: Layer[] = [],
  moves = 0,
  changed = false;
const heard: (() => void)[] = [],
  put = (l: Layer, before?: string) => {
    const at = layers.findIndex((x) => x.id === before);
    layers.splice(at < 0 ? layers.length : at, 0, l);
    changed = true;
  };
const order = () => layers.map((l) => l.id);
const map = {
  on: (what: string, fn: () => void) => what === 'styledata' && heard.push(fn),
  style: { _loaded: true },
  getLayersOrder: order,
  getLayer: (id: string) => layers.find((l) => l.id === id),
  addLayer: put,
  moveLayer(id: string, before?: string) {
    const l = layers.find((x) => x.id === id)!;
    layers = layers.filter((x) => x !== l);
    put(l, before);
    moves++;
  },
  triggerRepaint: nothing,
};
/** Each change of the layers is told once, with the next picture; how many pictures it goes on, 20 at most. */
function settle() {
  let pictures = 0;
  for (; changed && pictures < 20; pictures++) {
    changed = false;
    for (const fn of heard) fn();
  }
  return pictures;
}

Object.assign(globalThis, {
  window: { innerWidth: 400, innerHeight: 800 },
  document: { baseURI: 'http://x/' },
  fetch: () => new Promise(nothing),
});
fakePkg('maplibre-gl', { MercatorCoordinate: class {} });
fakeModule('map.ts', { map });
fakeModule('terrain.ts', {
  MODEL_LAYERS: ['landmarks', 'vehicles'],
  drawnLand: () => null,
  drawnLandVersion: () => 0,
  overDraped: () => 'names',
  ramp: () => 1,
});
fakeModule('scenery.ts', { LAYER: 'buildings', replaceHouses: nothing });
fakeModule('gl-layer.ts', {
  ON_PHOTO: {},
  ease: (x: number) => x,
  eye: () => ({}),
  lookNow: () => ({}),
  makeBuf: () => ({}),
  makeVao: () => ({}),
  placeAt: nothing,
  program: () => ({ p: {}, u: {} }),
  setUniforms: nothing,
});
fakeModule('bridge-layer.ts', { LAYER: 'bridges', bridgesGiveWay: nothing });
fakeModule('vehicle-3d.ts', { groundAt: () => 0, view3D: () => null });
fakeModule('../theme.ts', { currentTheme: () => 'light' });
const models = await loadMod('model-layer.ts'),
  pit = await loadMod('levels/pit.ts');

group('The layers of the map in 3D');
await testAsync('a level of a station and the vehicles find their places, and stay there', async () => {
  const ground = ['land', 'trees', 'bridges', 'buildings', 'tunnel-portals', 'names'],
    right = [...['land', 'trees', 'landmarks', 'bridges', 'buildings', 'levels', 'vehicles', 'levels-front'], 'names'];
  layers = ground.map((id) => ({ id }));
  models.start(() => null);
  pit.start();
  pit.stand({ key: 'Bern' } as Scene);
  const solid = () => order().filter((id) => id !== 'levels-land' && id !== 'tunnel-portals');
  // However they came to lie: as they are added, and from any order of the three that move.
  const three = ['levels', 'vehicles', 'levels-front'],
    turns = [
      ...[null, [0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]],
      ...[[0], [1], [2], [0, 1], [1, 0], [1, 2], [0, 2]],
    ];
  for (const turn of turns)
    for (const under of turn ? ['trees', 'tunnel-portals', 'names'] : ['']) {
      if (turn) {
        const moved = turn.map((n) => layers.find((l) => l.id === three[n])!);
        layers = layers.filter((l) => !three.includes(l.id));
        layers.splice(order().indexOf(under), 0, ...moved);
        changed = true;
      }
      const name = `${turn} before ${under}`;
      eq(settle() < 6, true, `${name}: it comes to rest`);
      deepEq(solid(), right, name);
      moves = 0;
      for (const fn of heard) fn();
      eq(moves, 0, `${name}: nothing moves again`);
      changed = false;
    }
});
finish('look_order');
