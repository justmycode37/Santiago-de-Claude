// The map's host (apps/web/src/map-engine/map-engine.ts) round a program that only notes what it is told: who hears of which movement, what is told anew on
// a new canvas, and what is asked for.   node apps/web/tests/test_map_host.mts
import { assert, deepEq, eq, finish, group, loadMod, SRC_URL, settle, test, testAsync } from './test-util.mts';
import type { MapEngine as Host } from '../src/map-engine/map-engine.ts';

type View = [number, number, number, number, number];
/** What the engine would do is given by hand. */
class Program {
  static all: Program[] = [];
  told: unknown[][] = [];
  view: View;
  covered = [0, 0, 0, 0];
  flags = 0;
  state = 0;
  takes = 0;
  lost = false;
  events_: unknown[][] = [];
  asks_: { id: number; address?: string }[] = [];
  answers: [number, string | undefined, boolean][] = [];
  constructor(view: Float64Array) {
    this.view = [...view] as View;
    Program.all.push(this);
  }
  static start = async (_c: unknown, _style: string, view: Float64Array) => new Program(view);
  now = () => Float64Array.of(...this.view, 400, 800, ...this.covered, 0, 0, 0, this.state, this.flags, 0);
  frame(): boolean {
    if (this.lost) throw new Error('the chip is gone');
    return this.flags > 0;
  }
  travel(view: Float64Array, covered: Float64Array, how: number, seconds: number): number {
    this.told.push(['travel', how, seconds]);
    if (!this.takes) this.view = this.view.map((v, i) => (Number.isNaN(view[i]) ? v : view[i])) as View;
    this.covered = [...covered];
    return this.takes;
  }
  update = (channel: string, json: string) => (this.told.push(['update', channel, json]), true);
  style = (s: string) => void this.told.push(['style', s]);
  cover = (c: Float64Array) => void (this.told.push(['cover', [...c]]), (this.covered = [...c]));
  show(
    places: Float64Array,
    apart: Float64Array,
    nearest: number,
    bearing: number,
    covered: Float64Array,
    how: number,
    seconds: number,
  ): number {
    this.told.push(['show', [...places], [...apart], nearest, bearing, [...covered], how, seconds]);
    return this.takes;
  }
  choose = (...a: unknown[]) => void this.told.push(['choose', ...a]);
  grip = (...a: unknown[]) => (this.told.push(['grip', ...a.slice(0, 3)]), true);
  pointer = (kind: number) => void this.told.push(['pointer', kind]);
  events = () => this.events_.splice(0);
  asks = () => this.asks_.splice(0);
  answer = (id: number, file: Uint8Array | undefined, failed: boolean) =>
    void this.answers.push([id, file && new TextDecoder().decode(file), failed]);
  bounds = () => Float64Array.of(7, 46, 8, 47);
  place = () => Float64Array.of(...this.view.slice(0, 2));
  job = () => undefined;
  resize() {}
  calm() {}
  tilt() {}
  free() {}
}
Object.assign(globalThis, { MapProgram: Program });
const page = (name: string) => `data:text/javascript,${encodeURIComponent(name)}`,
  frames: FrameRequestCallback[] = [],
  fetched: [string, HeadersInit | undefined][] = [];
class Canvas extends EventTarget {
  style = {};
  closest = () => null;
  remove() {}
}
class Box extends EventTarget {
  style: Record<string, string> = {};
  clientWidth = 400;
  clientHeight = 800;
  prepend() {}
  getBoundingClientRect = () => ({ left: 0, top: 0 });
}
let comes = 0;
Object.assign(globalThis, {
  document: { baseURI: 'http://localhost/', createElement: () => new Canvas() },
  location: { href: 'http://localhost/' },
  devicePixelRatio: 2,
  matchMedia: () => ({ matches: false }),
  requestAnimationFrame: (fn: FrameRequestCallback) => frames.push(fn),
  cancelAnimationFrame: (n: number) => void delete frames[n - 1],
  addEventListener() {},
  removeEventListener() {},
  ResizeObserver: class {
    observe() {}
    disconnect() {}
  },
  Worker: class {
    postMessage() {}
  },
  fetch: async (url: string | URL, how?: RequestInit) => {
    if (String(url) === 'wasm') {
      if (comes-- > 0) throw new TypeError('offline');
      return new Response();
    }
    fetched.push([String(url), how?.headers]);
    return new Response('0123456789', { status: String(url).endsWith('none') ? 404 : 200 });
  },
});
WebAssembly.compileStreaming = async (r) => (await r, {} as WebAssembly.Module);
const { MapEngine, LIES } = (await loadMod('map-engine/map-engine.ts', SRC_URL)) as {
  MapEngine: typeof Host;
  LIES: number;
};
let knows = async (_question: Uint8Array) => new Uint8Array();
const script = page(
    'export default async () => {}; export const WebMap = globalThis.MapProgram; export const WebTiles = null;',
  ),
  make = () =>
    new MapEngine(new Box() as never, {
      script,
      wasm: 'wasm',
      worker: 'w',
      style: 'light',
      view: [7, 47, 15, 0, 0],
      input: true,
      vehicles: (question) => knows(question),
    }),
  next = () => frames.splice(0).forEach((fn) => fn?.(performance.now())),
  /** What is heard of it, in short. */
  listen = (map: Host) => {
    const said: string[] = [];
    for (const e of ['starts', 'rests'] as const) map.hear(e, ({ hand }) => said.push(e + (hand ? '*' : '')));
    map.hear('hand', ({ does }) => said.push(does));
    return () => said.splice(0).join(', ');
  };

group('The host of the map');
await testAsync('while the program is on its way the map moves flat, and the engine begins there', async () => {
  const map = make(),
    news = listen(map);
  map.update('scenery', '{}');
  map.go({ center: [8, 46], zoom: 14, room: { bottom: 200 } }, 500);
  eq(news(), 'starts, rests');
  deepEq([map.center, map.zoom, map.room.bottom, map.isThere], [[8, 46], 14, 200, false]);
  // (what is under the middle of what is left free)
  const { x, y } = map.spot([8, 46]);
  deepEq([Math.round(x), Math.round(y)], [200, 300]);
  await settle();
  const engine = Program.all.at(-1)!;
  deepEq([map.isThere, engine.view, engine.covered], [true, [8, 46, 14, 0, 0], [0, 0, 0, 200]]);
  deepEq(engine.told[0], ['update', 'scenery', '{}']);
});
const map = make(),
  news = listen(map);
await settle();
const engine = Program.all.at(-1)!,
  frame = (view: View, moves: boolean) => (([engine.view, engine.flags] = [view, moves ? 1 : 0]), map.wake(), next());
test('a movement is heard of once at its start and once at its end', () => {
  frame([7, 47, 15, 0, 0], false);
  news();
  engine.takes = 0.6;
  map.go({ center: [8.1, 46.1] }, 600);
  for (const x of [7.5, 7.8]) frame([x, 46.5, 15, 0, 0], true);
  eq(news(), 'starts');
  frame([8.1, 46.1, 15, 0, 0], false);
  eq(news(), 'rests');
  engine.takes = 0;
  map.go({ zoom: 12, pitch: LIES }, 0);
  eq(news(), 'starts, rests');
  eq(map.zoom, 12, 'at once is at once');
  frame([8.1, 46.1, 12.1, 0, 0], false);
  eq(news(), 'starts, rests', 'what it does by itself is nobody’s');
});
test("a hand ends the app's movement, and a movement of the app that of a hand", () => {
  engine.takes = 2;
  map.fly({ center: [9, 47] });
  frame([8.5, 46.6, 12, 0, 0], true);
  engine.events_ = [['taken', 'drags']];
  frame([8.51, 46.6, 12, 0, 0], true);
  frame([8.52, 46.6, 12, 0, 0], true);
  eq(news(), 'starts, rests, starts*, drags');
  map.go({ zoom: 13 }, 300);
  eq(news(), 'rests*, starts');
  frame([8.52, 46.6, 13, 0, 0], false);
  eq(news(), 'rests');
});
test('it says who it may go along with, each thing once, and hears at once with whom it does', () => {
  const heard: number[] = [];
  map.hear('follows', (who) => heard.push(who));
  engine.told = [];
  map.goAlong({ here: { at: [46.6, 8.6], acc: 5 } });
  map.goAlong({ here: { at: [46.6, 8.6], acc: 5 } });
  engine.events_ = [['follows', 1]];
  map.goAlong('press');
  map.goAlong('press');
  deepEq([heard, map.follows], [[1], 1]);
  map.goAlong({ trip: '{"trip":{"here":null}}' });
  deepEq(
    engine.told.map(([, channel, json]) => [channel, json]),
    [
      ['along', '{"here":{"at":[46.6,8.6],"acc":5}}'],
      ['along', '"press"'],
      ['along', '"press"'],
      ['along', '{"trip":{"here":null}}'],
    ],
  );
  map.goAlong({ follow: { who: 'here' } });
  frame([8.6, 46.6, 13, 0, 0], true);
  frame([8.6, 46.6, 13, 0, 0], false);
  eq(news(), 'starts, rests');
});
test('what the live vehicles go by is told as it changes, and a loss of the map is no reason to say more', () => {
  engine.told = [];
  map.tellLive({ on: true, seen: 'yes', open: null });
  map.tellLive({ on: true, seen: 'away' });
  map.tellLive({ seen: 'away' });
  map.beginAnew();
  const own = '{"own":{"id":"a"}}';
  assert(map.carry(own));
  deepEq(
    engine.told.map(([, channel, json]) => [channel, json]),
    [
      ['live', '{"on":true,"seen":"yes","open":null}'],
      ['live', '{"seen":"away"}'],
      ['live', '{"anew":true}'],
      ['live', own],
    ],
  );
  let changes = 0;
  map.hear('vehicles', () => changes++);
  engine.events_ = [['vehicles']];
  frame([8.6, 46.6, 13, 0, 0], false);
  eq(changes, 1);
  news();
});
test('a pin under the pointer goes along with it, and is put down or goes back', () => {
  const heard: unknown[] = [],
    down = Object.assign(new Event('pointerdown'), {
      pointerId: 1,
      pointerType: 'touch',
      button: 0,
      clientX: 9,
      clientY: 8,
    });
  Object.defineProperty(down, 'target', { value: map.ground });
  map.hear('down', ({ at, byMouse }) => heard.push(at, map.grip([8.6, 46.6], byMouse, map.room)));
  map.hear('carried', (at) => heard.push(at));
  map.hear('dropped', (at) => heard.push(at));
  engine.told = [];
  map.face.dispatchEvent(down);
  deepEq(engine.told, [
    ['pointer', 0],
    ['grip', 8.6, 46.6, 1],
  ]);
  engine.events_ = [
    ['carried', 8.61, 46.6],
    ['dropped', 8.62, 46.6],
    ['put back', false],
  ];
  frame([8.6, 46.6, 13, 0, 0], false);
  deepEq(heard, [{ x: 9, y: 8 }, true, [8.61, 46.6], [8.62, 46.6], undefined]);
  news();
});
await testAsync('files are the network’s or the site’s own, whole or some bytes of them', async () => {
  engine.asks_ = [
    { id: 1, address: 'https://tiles.test/1' },
    { id: 2, address: 'app:stations/stops.bin#2-5' },
    { id: 3, address: 'https://tiles.test/none' },
  ];
  frame([8.6, 46.6, 13, 0, 0], false);
  await settle();
  deepEq(fetched.splice(0), [
    ['https://tiles.test/1', {}],
    ['http://localhost/stations/stops.bin', { Range: 'bytes=2-4' }],
    ['https://tiles.test/none', {}],
  ]);
  // (this server knows no ranges; and what is not there is no failure)
  deepEq(
    engine.answers.sort(([a], [b]) => a - b),
    [
      [1, '0123456789', false],
      [2, '234', false],
      [3, undefined, false],
    ],
  );
});
await testAsync('a question for vehicles goes to the engine on this device, not to the network', async () => {
  const questions: number[][] = [];
  engine.answers = [];
  fetched.length = 0;
  knows = async (q) => {
    questions.push([...q]);
    if (questions.length > 1) throw new Error('not now');
    return new TextEncoder().encode('them');
  };
  for (const id of [4, 5]) {
    engine.asks_ = [{ id, address: 'kante:vehicles/-_8B' }];
    frame([8.6, 46.6, 13, 0, 0], false);
    await settle();
  }
  deepEq([questions[0], fetched.length], [[0xfb, 0xff, 0x01], 0]);
  deepEq(engine.answers, [
    [4, 'them', false],
    [5, undefined, true],
  ]);
  news();
});
await testAsync('it is whole once all is drawn and nothing moves', async () => {
  let whole = 0;
  map.whenWhole(() => whole++);
  engine.state = 2;
  frame([8.6, 46.6, 13, 0, 0], true);
  eq(whole, 0);
  frame([8.6, 46.6, 13, 0, 0], false);
  eq(whole, 1);
  assert(map.isWhole);
});
await testAsync('a chip that is taken away gets all it was told again, but not for ever', async () => {
  const { error } = console,
    failed: unknown[] = [];
  console.error = () => {};
  map.hear('failed', (e) => failed.push(e));
  map.update('scenery', '{"houses":true}');
  const count = Program.all.length;
  for (let i = 0; i < 4; i++) {
    Program.all.at(-1)!.lost = true;
    map.wake();
    next();
    await settle();
  }
  console.error = error;
  eq(Program.all.length, count + 3);
  assert(Program.all.at(-1)!.told.some(([what, , json]) => what === 'update' && json === '{"houses":true}'));
  eq(failed.length, 1);
  assert(map.failed);
  // (and whom it went along with)
  const along = Program.all.at(-1)!.told.filter(([, channel]) => channel === 'along');
  deepEq(
    along.map(([, , json]) => json),
    ['{"here":{"at":[46.6,8.6],"acc":5}}', '{"trip":{"here":null}}', '{"follow":{"who":"here"}}'],
  );
  // (nor did it forget what the vehicles go by; where they are in one is told with the next frame)
  const live = Program.all.at(-1)!.told.filter(([, channel]) => channel === 'live');
  deepEq(
    live.map(([, , json]) => json),
    ['{"on":true,"seen":"away","open":null}'],
  );
  let later = 0;
  map.whenWhole(() => later++);
  eq(later, 1, 'who asks later hears at once');
});
await testAsync('a program that does not come is asked for again, and that is said once', async () => {
  const { error } = console,
    timer = globalThis.setTimeout,
    again: [() => void, number][] = [];
  console.error = () => {};
  comes = 2;
  Object.assign(globalThis, { setTimeout: (fn: () => void, ms: number) => again.push([fn, ms]) });
  const late = make();
  let failures = 0;
  late.hear('failed', () => failures++);
  const wait = () => new Promise<void>((done) => timer(done, 5));
  await wait();
  again.shift()![0]();
  await wait();
  eq(again[0][1], 4000, 'each time later');
  again.shift()![0]();
  await wait();
  Object.assign(globalThis, { setTimeout: timer });
  console.error = error;
  eq(failures, 1);
  assert(late.isThere);
  late.wake();
  next();
  assert(!late.failed);
});
await testAsync(
  'what was to be shown while the program was on its way is shown once it is there, and what is chosen stays it',
  async () => {
    const late = make();
    late.choose([8, 46], true);
    late.show(
      [
        [7, 46],
        [8, 47],
      ],
      { apart: { top: 40 }, nearest: 15 },
      700,
    );
    await settle();
    deepEq(Program.all.at(-1)!.told.slice(-2), [
      ['choose', 8, 46, false],
      ['show', [7, 46, 8, 47], [0, 40, 0, 0], 15, 0, [0, 0, 0, 0], 2, 0.7],
    ]);
  },
);
finish('map_host');
