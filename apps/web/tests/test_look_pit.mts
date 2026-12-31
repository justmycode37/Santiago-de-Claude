// The levels of a station on the map (src/app/levels/), with a map and a graphics chip that are not there: one station after another, a chip that forgets all, a station that does not come.
//   node --experimental-test-module-mocks apps/web/tests/test_look_pit.mts
import { loadRules } from '../src/rules.ts';
import { assert, deepEq, eq, fakeModule, fakePkg, finish, group, loadMod, nothing } from './test-util.mts';
import { testAsync, withRules } from './test-util.mts';

// (they say when the map is near enough)
withRules();
await loadRules();

// A chip that knows what it was given, until it forgets all; the calls that need something of it throw, as nothing is drawn with it then
let known = new Set<object>();
const calls: Record<string, number> = {},
  alive = { textures: 0 };
const gl: unknown = new Proxy({} as Record<string, unknown>, {
  get(_t, k) {
    const name = String(k);
    if (/^[A-Z]/.test(name)) return name === 'TEXTURE0' ? 33984 : 1;
    if (name === 'drawingBufferWidth') return 800;
    if (name === 'drawingBufferHeight') return 1600;
    return (...a: unknown[]) => {
      calls[name] = (calls[name] ?? 0) + 1;
      if (name === 'isContextLost') return false;
      if (/^is(Program|Texture|Buffer|VertexArray)$/.test(name)) return known.has(a[0] as object);
      if (/^create/.test(name)) {
        const made = { name };
        known.add(made);
        if (name === 'createTexture') alive.textures++;
        return made;
      }
      if (name === 'deleteTexture' && a[0]) alive.textures--;
      if (/^(useProgram|bindVertexArray|bindTexture)$/.test(name)) {
        const it = a.at(-1) as object | null;
        assert(!it || known.has(it), `${name}: the chip has forgotten this`);
      }
      return undefined;
    };
  },
});
const made = () => {
  const it = {};
  known.add(it);
  return it;
};

type Layer = {
  id: string;
  onAdd?(m: unknown, g: unknown): void;
  prerender?(g: unknown, a: unknown): void;
  render(g: unknown, a: unknown): void;
};
let layers: Layer[] = [];
const heard = new Map<string, Set<(e?: unknown) => unknown>>(),
  tell = (what: string, e?: unknown) => Promise.all([...(heard.get(what) ?? [])].map((fn) => fn(e)));
let centre: LngLat = [8, 47],
  zoom = 17;
const flown: unknown[] = [],
  map = {
    terrain: null,
    on: (what: string, fn: () => void) => void heard.set(what, (heard.get(what) ?? new Set()).add(fn)),
    off: (what: string, fn: () => void) => void heard.get(what)?.delete(fn),
    get zoom() {
      return zoom;
    },
    get center() {
      return centre;
    },
    hear: (what: string, fn: () => void) => (map.on(what, fn), () => map.off(what, fn)),
    style: { _loaded: true },
    getLayersOrder: () => layers.map((l) => l.id),
    getLayer: (id: string) => layers.find((l) => l.id === id),
    addLayer(l: Layer) {
      layers.push(l);
      l.onAdd?.(null, gl);
    },
    moveLayer: nothing,
    triggerRepaint: nothing,
    isMoving: () => false,
    getZoom: () => zoom,
    getPitch: () => 60,
    getCenter: () => ({ lng: centre[0], lat: centre[1] }),
    getCanvas: () => ({ clientWidth: 400, clientHeight: 800, focus: nothing }),
    fly: (o: { center: LngLat }) => (flown.push(o.center), (centre = o.center)),
  };
let isCalm = false,
  now = 1000;
performance.now = () => now;
const page = new EventTarget();
Object.assign(globalThis, {
  matchMedia: () => ({ matches: isCalm }),
  document: { documentElement: { dataset: {} }, body: { classList: { contains: () => false } }, baseURI: 'http://x/' },
  window: globalThis,
  addEventListener: page.addEventListener.bind(page),
  __STATION_LAYOUTS__: 'x',
});
fakePkg('maplibre-gl', { MercatorCoordinate: class {} });
fakeModule('map.ts', { map });
fakeModule('terrain.ts', {
  drawnLand: () => null,
  drawnLandVersion: () => 0,
  overDraped: () => undefined,
  ramp: () => 1,
});
fakeModule('gl-layer.ts', {
  ease: (x: number) => x,
  eye: () => ({ east: 0, north: 0, up: 500, focal: 1 }),
  makeBuf: made,
  makeVao: made,
  placeAt: nothing,
  program: () => ({ p: made(), u: {} }),
  setUniforms: nothing,
});
fakeModule('../theme.ts', { currentTheme: () => 'light' });
fakeModule('levels/rim.ts', {
  isOff: () => false,
  rimOf: () => ({ indices: new Uint32Array(3), vertices: new Uint8Array(0) }),
});
const cuts: ({ was: number; now: number; share: number } | null)[] = [];
fakeModule('levels/cut.ts', {
  EARTH_M: 4e7,
  BAYER: '',
  CUT_EDGE: '0.5',
  setCut: (c: (typeof cuts)[number]) => cuts.push(c),
});

/** A station with so many floors, the street the uppermost. */
function station(key: string, floors: number, at: LngLat = [8, 47]) {
  const grid = { low: [-20, -20], cell: 1, width: 40, height: 40 },
    size = grid.width * grid.height,
    masks = new Uint8Array(size * 2).fill(255, size);
  return {
    ...{
      key,
      name: key,
      origin: at,
      grid,
      masks,
      signs: [],
      rails: [],
      onward: [],
    },
    ...{ vertices: new Uint8Array(20), indices: new Uint32Array(3), tracks: new Float32Array(0), stops: [] },
    ...{ doors: new Float32Array(0), street: 0 },
    floors: Array.from({ length: floors }, (_, n) => ({
      ...{ id: n - floors + 1, number: n - floors + 1, tag: `${n - floors + 1}`, name: `Level ${n}` },
      ...{ z: (n - floors + 1) * 5, top: (n - floors + 1) * 5 + 3, soil: -40, field: 1, room: 0, near: 0 },
      ...{ solid: [0, 3], glass: [0, 0], under: [], rings: { points: new Float32Array(0), sizes: [] } },
    })),
  };
}
const pit = await loadMod('levels/pit.ts'),
  args = { defaultProjectionData: { mainMatrix: new Float32Array(16) } };
function frames(n = 1) {
  for (; n; n--) {
    now += 40;
    for (const l of layers) l.prerender?.(gl, args);
    for (const l of layers) l.render(gl, args);
  }
}
const warned: unknown[] = [],
  warn = console.warn;
console.warn = (...a) => void warned.push(a);
const isFine = () => deepEq([pit.isBroken(), warned.splice(0)], [false, []]);

group('The pit');
await testAsync('after a large station a small one opens: nothing of the first one’s floors is left', async () => {
  pit.stand(station('large', 6));
  frames();
  pit.show(5);
  frames(20);
  eq(pit.shown().floor, 5);
  pit.show(null);
  frames(20);
  pit.stand(station('small', 2));
  frames(3);
  isFine();
  pit.show(0);
  frames(20);
  deepEq([pit.shown().scene.key, pit.shown().floor], ['small', 0]);
  // (and at once, with the level still open, and without any going over)
  isCalm = true;
  pit.stand(station('large', 6));
  frames(3);
  pit.show(4);
  frames(3);
  pit.stand(station('small', 2));
  frames(3);
  isFine();
  eq(pit.shown(), null);
  isCalm = false;
});
await testAsync(
  'the land’s picture is taken only as long as one looks under it, and is given back with the station',
  async () => {
    const taken = (n: number) => {
      const before = calls.copyTexSubImage2D ?? 0;
      frames(n);
      return (calls.copyTexSubImage2D ?? 0) - before;
    };
    const before = alive.textures;
    pit.show(0);
    eq(taken(5), 5);
    pit.show(1);
    assert(taken(30) < 20, 'while it goes over, not after');
    eq(taken(5), 0);
    pit.show(null);
    frames(20);
    pit.stand(null);
    frames(2);
    assert(alive.textures < before + 1, 'one more is left than there was');
    isFine();
  },
);
for (const open of [null, 0])
  await testAsync(
    `the chip forgets all with ${open === null ? 'no level' : 'a level'} open: all is made anew`,
    async () => {
      pit.stand(station(`lost ${open}`, 3));
      frames(2);
      pit.show(open);
      frames(20);
      known = new Set();
      const had = layers;
      layers = [];
      for (const l of had) map.addLayer(l);
      frames(3);
      isFine();
      pit.show(1);
      frames(20);
      eq(pit.shown().floor, 1);
      isFine();
    },
  );

group('A station from the list');
const toasts: string[] = [],
  opened: (string | null)[] = [],
  done: string[] = [];
fakeModule('../announce.ts', { announce: nothing });
fakeModule('../toast.ts', { showToast: (t: string) => toasts.push(t) });
fakeModule('../engine-journey.ts', { rideLegs: () => [] });
fakeModule('../station3d.ts', { readySolid: async () => {}, hasSolid: () => false });
fakeModule('follow-cam.ts', { pauseFollowCam: () => done.push('camera') });
fakeModule('vehicle-follow.ts', { stopFollowing: () => done.push('vehicle') });
fakeModule('journey-steps.ts', { modeOf: () => 'train' });
fakeModule('state.ts', { journey: { steps: [], conn: null }, tracking: {} });
fakeModule('tracking.ts', { aboardNow: () => false, journeyProgress: () => null });
fakeModule('levels/button.ts', { start: nothing, openAt: (k: string | null) => opened.push(k) });
fakeModule('levels/labels.ts', { start: nothing });
fakeModule('levels/vehicles.ts', { start: nothing });
fakeModule('../lazy.ts', {
  load: async () => {
    if (++tries < 3) throw new Error('no connection');
    return loadMod('levels/index.ts');
  },
});
let tries = 0;
globalThis.fetch = (async () =>
  new Response(
    JSON.stringify([
      ['far', 'Far', 9, 47, 50],
      ['near', 'Near', 8, 47, 50],
    ]),
  )) as typeof fetch;
const places = await loadMod('levels/places.ts');
await testAsync(
  'the first look asks again after a download that failed, one at a time, and stops once it is there',
  async () => {
    const clock = Date.now;
    let at = clock();
    Date.now = () => at;
    places.start(map);
    await Promise.all([tell('whole'), tell('whole')]);
    eq(tries, 1);
    await tell('whole');
    eq(tries, 1, 'not in the same moment');
    for (let n = 2; n <= 3; n++) {
      at += 60_000;
      await tell('whole');
      eq(tries, n);
    }
    at += 60_000;
    await tell('whole');
    eq(tries, 3);
    Date.now = clock;
    warned.splice(0);
  },
);
await testAsync(
  'one whose model does not come: that is said, it does not open later on, and is asked for again with the connection',
  async () => {
    const index = await loadMod('levels/index.ts');
    await index.goTo('far');
    await new Promise((r) => setTimeout(r, 20));
    deepEq(done, ['camera', 'vehicle']);
    deepEq(flown, [[9, 47]]);
    deepEq(opened, ['far', null]);
    deepEq(toasts, ['The levels of this station could not be loaded.']);
    const before = warned.splice(0).length;
    assert(before > 0);
    await tell('whole');
    await new Promise((r) => setTimeout(r, 5));
    eq(warned.length, 0, 'not at every rest of the map');
    page.dispatchEvent(new Event('online'));
    await new Promise((r) => setTimeout(r, 20));
    eq(warned.splice(0).length, 1);
    eq(toasts.length, 1, 'and nobody is told twice');
  },
);
console.warn = warn;
finish('look_pit');
