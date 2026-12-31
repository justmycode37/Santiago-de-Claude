// The map kept for tunnels and abroad on the web: the page's part (src/app/geo-core.ts, map-keep.ts) and the service worker's (src/sw/sw.ts) together, with
// the shared rules as they are. The browser's position and permission, Cache Storage and the network are the test's own, and waits are 1000 times as short.
//
//   node --experimental-test-module-mocks apps/web/tests/test_map_keep.mts
import {
  SRC_URL,
  eq,
  fakeClassList,
  fakeModule,
  finish,
  loadMod,
  memStorage,
  ok,
  testAsync,
  withRules,
} from './test-util.mts';

const ORIGIN = 'https://app.test',
  SCOPE = `${ORIGIN}/`,
  realTimeout = setTimeout,
  g = globalThis as Record<string, unknown>;
withRules();

class MemoryCache {
  entries = new Map<string, { body: ArrayBuffer; init: ResponseInit }>();
  async match(key: string | Request) {
    const e = this.entries.get(typeof key === 'string' ? key : key.url);
    return e && new Response([204, 304].includes(e.init.status!) ? null : e.body.slice(0), e.init);
  }
  async put(key: string | Request, res: Response) {
    const body = await res.arrayBuffer();
    this.entries.set(typeof key === 'string' ? key : key.url, {
      body,
      init: { status: res.status, headers: res.headers },
    });
  }
  async delete(key: string | Request) {
    return this.entries.delete(typeof key === 'string' ? key : key.url);
  }
  async keys() {
    return [...this.entries.keys()].map((url) => ({ url }));
  }
}
const stores = new Map<string, MemoryCache>();
g.caches = {
  open: async (name: string) => stores.get(name) ?? stores.set(name, new MemoryCache()).get(name)!,
  keys: async () => [...stores.keys()],
  delete: async (name: string) => stores.delete(name),
};
const on = (shelf: string) => [...(stores.get(`santiago-map-${shelf}-v1`)?.entries.keys() ?? [])];

// The network of the worker. (The page's rules come from a data: address.)
const realFetch = fetch;
let asked: string[] = [],
  status = 200,
  /** What the service cannot give just now. */
  broken = '',
  isOnline = true,
  hold: Promise<void> | undefined;
g.fetch = async (input: string | { url: string }, init?: RequestInit) => {
  const url = typeof input === 'string' ? input : input.url;
  if (url.startsWith('data:')) return realFetch(url, init);
  asked.push(url);
  await hold;
  if (!isOnline) throw new TypeError('Failed to fetch');
  const kind = { type: { value: 'cors' }, url: { value: url }, redirected: { value: false } };
  const like = (r: Response): Response => {
    const clone = r.clone.bind(r);
    return Object.defineProperties(r, { ...kind, clone: { value: () => like(clone()) } });
  };
  const code = url === broken ? 503 : status;
  return like(new Response(code === 200 ? `tile ${asked.length}` : null, { status: code }));
};
g.setTimeout = (fn: () => void, ms = 0) => realTimeout(fn, ms / (ms >= 30_000 ? 100 : 1000));

type Listeners = Map<string, (event: unknown) => void>;
let worker: Listeners = new Map();
g.self = {
  location: { origin: ORIGIN },
  registration: { scope: SCOPE },
  navigator: { onLine: true },
  clients: { claim: async () => {}, matchAll: async () => [], get: async () => undefined },
  addEventListener: (type: string, fn: (event: unknown) => void) => worker.set(type, fn),
  skipWaiting: async () => {},
};
class Tab {}
g.WindowClient = Tab;
const sw = '../src/sw/sw.ts'; // (by a name tsc does not follow: the worker is checked with its own globals)
let started = 0;
/** The browser ends a worker when it likes, and starts it anew. */
async function restart() {
  worker = new Map();
  await import(`${sw}?map=${++started}`);
}
await restart();

const waits: Promise<unknown>[] = [];
const waitUntil = (p: Promise<unknown>) => void waits.push(p);
const controller = {
  postMessage: (data: unknown, ports: unknown[]) =>
    worker.get('message')!({ data, ports, source: new Tab(), waitUntil }),
};
/** What the map gets for an address, as `map-engine.ts` asks for it. */
async function get(url: string): Promise<string | number> {
  let answer: Promise<Response> | undefined;
  worker.get('fetch')!({
    request: { method: 'GET', url, mode: 'cors', headers: new Headers(), cache: 'default' },
    clientId: '',
    respondWith: (p: Promise<Response>) => {
      answer = p;
    },
    waitUntil,
  });
  const res = await answer!;
  return res.ok ? res.text() : res.status;
}
const settled = async () => {
  for (let i = 0; i < waits.length; i++) await waits[i];
  waits.length = 0;
};
/** Nothing more is asked for. */
async function still() {
  for (let n = -1; n !== asked.length; ) {
    n = asked.length;
    await new Promise((r) => realTimeout(r, 40));
  }
  await settled();
}
async function until(what: string, check: () => boolean) {
  for (let i = 0; i < 1000 && !check(); i++) await new Promise((r) => realTimeout(r, 2));
  ok(check(), what);
}

const connection = Object.assign(new EventTarget(), { saveData: false }),
  permission = Object.assign(new EventTarget(), { state: 'granted' });
let watch: ((p: object) => void) | undefined, blocked: ((e: object) => void) | undefined;
const nav = {
  userAgent: 'test',
  serviceWorker: { controller, ready: Promise.resolve() },
  onLine: true,
  connection,
  permissions: { query: async () => permission },
  geolocation: {
    getCurrentPosition: () => {},
    watchPosition: (ok: typeof watch, no: typeof blocked) => (([watch, blocked] = [ok, no]), 1),
    clearWatch: () => {},
  },
};
Object.defineProperty(globalThis, 'navigator', { value: nav, configurable: true });
const storage = memStorage();
g.localStorage = storage;
const classes = new Set<string>();
const picture = { there: true, remove: () => (picture.there = false) };
g.document = {
  body: { classList: fakeClassList(classes) },
  baseURI: SCOPE,
  hidden: false,
  addEventListener: () => {},
  documentElement: { dataset: { page: 'map' }, hasAttribute: () => false },
  getElementById: (id: string) => (id === 'mapPicture' && picture.there ? picture : null),
};
let bodyChanged = () => {};
g.MutationObserver = class {
  fn: () => void;
  constructor(fn: () => void) {
    this.fn = fn;
  }
  observe() {
    const before = bodyChanged;
    bodyChanged = () => (before(), this.fn());
  }
  disconnect() {}
};
const events = new EventTarget();
g.addEventListener = events.addEventListener.bind(events);

const early = { requested: true, held: false, restart: () => {} };
Object.assign(g, { window: { isSecureContext: true, EARLY_GEO: early }, EARLY_GEO: early });
fakeModule('toast.ts', { showToast: () => {} }, SRC_URL);
const journey = { steps: [] as object[] };
fakeModule('state.ts', { journey });
await (await loadMod('rules.ts', SRC_URL)).loadRules();
const geo = await loadMod('geo-core.ts'),
  keep = await loadMod('map-keep.ts');
keep.start();
geo.startGeoCore();
/** The browser says that of the permission, at once or when the page asks. */
const allow = (state: string) => ((permission.state = state), permission.dispatchEvent(new Event('change')));

const TILES = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0',
  [BERN, ZURICH] = [`${TILES}/14/8530/5765.pbf`, `${TILES}/14/8580/5737.pbf`];
const bern: LngLat = [7.4391, 46.9488],
  zurich: LngLat = [8.5403, 47.3779];
const pause = (ms = 30) => new Promise((r) => realTimeout(r, ms));
const fix = ([longitude, latitude]: LngLat) => ({
  coords: { longitude, latitude, accuracy: 5, speed: 1 },
  timestamp: Date.now(),
});
const LAST = 'lastLocation',
  PICTURE = 'map-picture';

await testAsync('the map round them is there where it was never seen', async () => {
  await until('the page may know the position', () => !!watch && storage.getItem('map-granted-v1') === '1');
  geo.simulatePosition({ ...fix(zurich), simulated: true });
  geo.restorePosition();
  await pause(1);
  geo.onPosition(fix(bern));
  await until('it is on its way', () => asked.length > 0);
  await still();
  ok(on('place').length > 50 && on('place').length === asked.length, 'it is all there');
  const all = [...asked];
  ok(all.includes(BERN) && all.some((a) => a.includes('.relief.vt/')) && !all.includes(ZURICH), 'both files of a tile');
  await pause();
  geo.onPosition(fix(bern));
  await pause();
  eq(asked.length, all.length, 'loaded once');
  isOnline = false;
  await restart();
  for (const a of all) ok(String(await get(a)).startsWith('tile'), a);
  eq(asked.length, all.length, 'without the network');
  isOnline = true;
});

const routeDrawn = () => events.dispatchEvent(new Event('app:route-drawn'));
const toZurich = { type: 'ride', path: [bern, zurich], depLL: bern, arrLL: zurich };
await testAsync('with Data Saver nothing is loaded ahead, and all of it once that is off', async () => {
  asked = [];
  connection.saveData = true;
  journey.steps = [toZurich];
  classes.add('following');
  bodyChanged();
  await pause(60);
  eq([asked.length, on('journey').includes(ZURICH)], [0, false]);
  connection.saveData = false;
  connection.dispatchEvent(new Event('change'));
  await until('the way to Zürich', () => on('journey').includes(ZURICH) && on('journey').includes(BERN));
  await still();
  ok(!asked.includes(BERN), 'what was there round them was not loaded again');
});

const toBasel: LngLat[] = [bern, [7.5896, 47.5474]];
await testAsync(
  'a journey begun without a network is loaded once there is one, without being drawn again',
  async () => {
    asked = [];
    isOnline = nav.onLine = false;
    journey.steps = [{ type: 'ride', path: toBasel, depLL: toBasel[0], arrLL: toBasel[1] }];
    routeDrawn();
    await pause(60);
    ok(!asked.length && on('journey').includes(ZURICH), 'the last one stays until then');
    isOnline = nav.onLine = true;
    events.dispatchEvent(new Event('online'));
    await until('there', () => asked.length > 10 && !on('journey').includes(ZURICH));
    await still();
  },
);

await testAsync('one tile that fails is tried again by itself, and the others do not wait for it', async () => {
  asked = [];
  const line: LngLat[] = [
    [6.63, 46.516],
    [6.64, 46.517],
  ];
  journey.steps = [{ type: 'walk', lines: [line] }];
  routeDrawn();
  await until('its turn', () => asked.length > 0);
  await still();
  const first = asked.filter((a) => a.includes('.base.vt/') && a.includes('/14/'));
  ok(first.length > 1, 'more than one');
  // (once more, with the one that is asked for first broken)
  broken = first[0];
  for (const cache of stores.values()) cache.entries.clear();
  asked = [];
  journey.steps = [toZurich];
  routeDrawn();
  await pause(1);
  journey.steps = [{ type: 'walk', lines: [line.slice()] }];
  routeDrawn();
  await until('the others are there', () => on('journey').includes(first[1]));
  ok(!on('journey').includes(broken), 'without the broken one');
  const again = broken;
  broken = '';
  await until('and it is', () => on('journey').includes(again));
  await still();
  eq(asked.filter((a) => a === again).length, 2);
  eq(asked.filter((a) => a === first[1]).length, 1, 'the others are not loaded again');
});

await testAsync('another way of the same journey is loaded, the same one drawn again is not', async () => {
  asked = [];
  const round: LngLat[] = [
    [6.63, 46.516],
    [6.66, 46.53],
  ];
  journey.steps = [{ type: 'walk', lines: [round] }];
  routeDrawn();
  await until('the new way', () => asked.length > 0);
  await still();
  asked = [];
  for (let i = 0; i < 3; i++) routeDrawn();
  journey.steps = [{ type: 'walk', lines: [round.slice()] }];
  routeDrawn();
  await pause(60);
  eq(asked.length, 0);
});

await testAsync('the way of a journey looked at is not kept, and one not followed any more is given up', async () => {
  classes.delete('following');
  bodyChanged();
  asked = [];
  journey.steps = [toZurich];
  routeDrawn();
  await pause(60);
  eq(asked.length, 0);
  isOnline = nav.onLine = false;
  classes.add('following');
  bodyChanged();
  await pause(60);
  classes.delete('following');
  bodyChanged();
  isOnline = nav.onLine = true;
  events.dispatchEvent(new Event('online'));
  await pause(60);
  eq(asked.length, 0, 'also when it waited for a network');
  classes.add('following');
  bodyChanged();
  await until('followed', () => on('journey').includes(ZURICH) && on('journey').includes(BERN));
  await still();
});

await testAsync('without the permission what tells of a place goes, and the journey stays', async () => {
  const seen = `${TILES}/14/8000/5700.pbf`,
    coming = `${TILES}/14/8001/5700.pbf`;
  await get(seen);
  await settled();
  ok(on('vector').includes(seen), 'seen while the page may know the position');
  let go = () => {};
  hold = new Promise((r) => {
    go = r;
  });
  const late = get(coming);
  await until('on its way', () => asked.includes(coming));
  storage.setItem(PICTURE, '{}');
  eq(JSON.parse(storage.getItem(LAST)!), [7.4391, 46.9488], 'the next start would open there');
  allow('denied');
  eq([storage.getItem(LAST), storage.getItem(PICTURE), picture.there], [null, null, false], 'and does not');
  eq([geo.userLngLat, geo.hereLately()], [null, null]);
  await until('gone', () => !stores.has('santiago-map-place-v1') && !stores.has('santiago-map-vector-v1'));
  go();
  hold = undefined;
  ok(String(await late).startsWith('tile'), 'what was on its way is shown');
  await settled();
  eq([on('place').length, on('vector').length, on('vector-seen').length], [0, 0, 0], 'and not kept');
  ok(on('journey').includes(ZURICH), 'the journey stays');
  await restart();
  asked = [];
  await get(seen);
  await settled();
  eq([on('vector-seen').join(), on('vector').length], [seen, 0], 'the worker still knows when it is started anew');
  await get(seen);
  eq(asked.length, 1);
});

await testAsync('a permission that is asked for again was taken back, one asked for each time was not', async () => {
  await until('told', () => storage.getItem('map-granted-v1') === null);
  geo.onPosition(fix(bern)); // (allowed this once)
  allow('prompt');
  await pause(60);
  await get(`${TILES}/14/8002/5700.pbf`);
  await settled();
  eq([on('vector').length, storage.getItem(LAST) !== null], [1, true], 'asked anew each time: the answer comes');
  allow('granted');
  await until('noted', () => storage.getItem('map-granted-v1') === '1');
  storage.setItem(PICTURE, '{}');
  allow('prompt');
  eq([storage.getItem(LAST), storage.getItem(PICTURE), geo.userLngLat], [null, null, null]);
  await until('gone', () => !on('vector').length && !on('place').length);
  await until('once', () => storage.getItem('map-granted-v1') === null);
});

await testAsync(
  'a tile that does not exist is remembered, a failure is not, and two who ask at once load once',
  async () => {
    const [none, broken, both] = [1, 2, 3].map((x) => `${TILES}/14/${x}/1.pbf`);
    const [empty, shut] = [
      'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/sb3_0/11/1/1.b3dm',
      `${TILES}/14/4/1.pbf`,
    ];
    status = 404;
    eq(await get(none), 404);
    status = 403;
    eq([await get(empty), await get(shut)], [403, 403]);
    status = 503;
    eq(await get(broken), 503);
    status = 200;
    await settled();
    asked = [];
    eq(await get(none), 404, 'the tile beside it need not wait');
    eq(await get(empty), 403, 'there are no buildings');
    ok(String(await get(shut)).startsWith('tile'), 'any other one may be there later');
    ok(String(await get(broken)).startsWith('tile'), 'asked for again');
    const answers = await Promise.all([get(both), get(both), get(both)]);
    eq([new Set(answers).size, asked.filter((a) => a === both).length], [1, 1]);
    await settled();
  },
);

await testAsync('the worker keeps what the shared rules say, where they say', async () => {
  const { openRules } = await loadMod('rules-door.ts', SRC_URL),
    rules = await openRules(g.__RULES__ as string);
  const shelves = { common: ['static'], seen: ['vector-seen', 'raster-seen', 'terrain-seen'] } as Record<
    string,
    string[]
  >;
  for (const address of [
    BERN.replace('8530', '8010'),
    'https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Bold/0-255.pbf',
    'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/8010/5765.jpeg',
    'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swisstlm3d-wanderwege/default/current/3857/14/8010/5765.png',
    'https://tiles.mapterhorn.com/12/2132/1441.webp',
  ]) {
    await get(address);
    await settled();
    const { shelf } = rules('map-files', { file: { address, located: false } });
    ok(
      shelves[shelf].some((s) => on(s).includes(address)),
      `${shelf}: ${address}`,
    );
  }
});

await testAsync('the next journey takes the place of the last', async () => {
  allow('granted');
  await pause();
  journey.steps = [{ type: 'walk', lines: [[bern, [7.44, 46.95]]] }];
  routeDrawn();
  await until('the last one leaves', () => !on('journey').includes(ZURICH));
  await settled();
  ok(
    on('journey').some((a) => a.includes('/14/')),
    'the new one is there',
  );
  ok(on('vector').includes(ZURICH), 'the last one is among what was seen');
});

finish();
process.exit(process.exitCode ?? 0);
