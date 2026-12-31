// What may fail in the new look's 3D without taking the map with it: a chunk that is gone, a file that never comes, an error while the vehicles are drawn.
//   node --experimental-test-module-mocks apps/web/tests/test_look_layers.mts
import fs from 'node:fs';
import { LoadError, orWithout } from '../src/lazy.ts';
import { assert, deepEq, eq, fakeModule, finish, group, loadMod, nothing, testAsync } from './test-util.mts';

group('The new look without its part of the map');
await testAsync(
  'gone after an update, or kept as failed: it is said, and the plain map is there; without a connection it is asked for again',
  async () => {
    const said: string[] = [],
      say = (e: InstanceType<typeof LoadError>) => void said.push(e.failure),
      fails = (e: Error) => orWithout(Promise.reject(e), say).catch((x) => x);
    deepEq(
      [
        await fails(new LoadError('', 'updated')),
        await fails(new LoadError('', 'stuck')),
        await orWithout(Promise.resolve(7), say),
      ],
      [null, null, 7],
    );
    const [offline, other] = [new LoadError('', 'offline'), new Error('x')];
    assert((await fails(offline)) === offline && (await fails(other)) === other);
    deepEq(said, ['updated', 'stuck']);
  },
);

group('Vehicles and landmarks');
await testAsync('a file that never comes is given up, so that the next has its turn', async () => {
  const signals: (AbortSignal | undefined)[] = [],
    page = globalThis as unknown as { postMessage: unknown; onmessage: ((e: object) => void) | null };
  const answers: { kind: string }[] = [],
    limit = AbortSignal.timeout,
    had = globalThis.fetch;
  let ms = 0;
  page.postMessage = (m: { kind: string }) => answers.push(m);
  AbortSignal.timeout = (t) => ((ms = t), limit.call(AbortSignal, 5));
  globalThis.fetch = ((_url: string, o?: RequestInit) => (
    signals.push(o?.signal ?? undefined),
    new Promise((_, no) => o?.signal?.addEventListener('abort', () => no(new Error('too long'))))
  )) as typeof fetch;
  await loadMod('models-worker.ts');
  page.onmessage!({ data: { id: 1, kind: 'vehicle', url: 'x', pages: [], side: 512 } });
  await new Promise((done) => setTimeout(done, 40));
  [AbortSignal.timeout, globalThis.fetch] = [limit, had];
  assert(!!signals[0], 'has a limit');
  assert(ms >= 10_000 && ms <= 30_000, `${ms} ms`);
  deepEq(
    answers.map((a) => a.kind),
    ['error'],
  );
});
type Layer = {
  id: string;
  prerender(g: unknown, a: unknown): void;
  render(g: unknown, a: unknown): void;
  onAdd(m: unknown, g: unknown): void;
};
await testAsync(
  'an error among them costs the map no picture: they are off, and the canvas draws the vehicles',
  async () => {
    const layers: Layer[] = [],
      warned: unknown[] = [];
    let again = 0,
      asked = 0;
    // (a graphics chip that says yes to all)
    const gl = new Proxy(
      {},
      {
        get: (_t, k) =>
          k === 'isContextLost'
            ? () => false
            : k === 'drawingBufferHeight'
              ? 800
              : /^[A-Z]/.test(String(k))
                ? 1
                : () => ({}),
      },
    );
    Object.assign(globalThis, {
      window: { innerWidth: 400, innerHeight: 800 },
      document: { baseURI: 'http://x/' },
      fetch: () => new Promise(nothing),
    });
    fakeModule('map.ts', {
      map: {
        on: nothing,
        style: { _loaded: true },
        getLayersOrder: () => layers.map((l) => l.id),
        getLayer: (id: string) => layers.find((l) => l.id === id),
        addLayer: (l: Layer) => layers.push(l),
        moveLayer: nothing,
        triggerRepaint: () => again++,
      },
    });
    fakeModule('terrain.ts', {
      MODEL_LAYERS: ['landmarks', 'vehicles'],
      drawnLand: () => null,
      overDraped: () => undefined,
      ramp: () => 1,
    });
    fakeModule('buildings.ts', {
      LAYER: 'buildings',
      ON_PHOTO: {},
      lookNow: () => ({}),
      makeBuf: () => ({}),
      program: () => ({ p: {}, u: {} }),
      replaceHouses: nothing,
      setUniforms: nothing,
    });
    fakeModule('bridge-layer.ts', { LAYER: 'bridges', bridgesGiveWay: nothing });
    fakeModule('xray.ts', { LAYER: 'xray' });
    fakeModule('vehicle-3d.ts', { groundAt: () => 0, view3D: () => null });
    fakeModule('../theme.ts', { currentTheme: () => 'light' });
    fakeModule('vehicle-meet.ts', { MeetingLayout: class {} });
    const { canDraw, start } = await loadMod('model-layer.ts'),
      warn = console.warn,
      args = { defaultProjectionData: { mainMatrix: new Float32Array(16) } };
    start(() => {
      asked++;
      throw new Error('an odd record');
    });
    const [landmarks, vehicles] = layers;
    landmarks.onAdd(null, gl);
    landmarks.prerender(gl, args);
    eq(canDraw(), true, 'ready');
    console.warn = (...a) => warned.push(a);
    again = 0;
    for (let i = 0; i < 3; i++) for (const l of [landmarks, vehicles]) l.prerender(gl, args), l.render(gl, args);
    console.warn = warn;
    deepEq([canDraw(), asked, warned.length, again], [false, 1, 1, 1]);
  },
);

group('Houses before the way');
await testAsync('they lie over the map’s own canvas: their alpha leaves out only what shines through', async () => {
  // The page lays house - a * ground, of alpha 1 - a, over the map: the house as it is, and a of what differs from the
  // bare ground there. With any other alpha the map comes on top of the house, and both turn white.
  const source = fs.readFileSync(new URL('../src/app/buildings.ts', import.meta.url), 'utf8'),
    [, colour, alpha] = source.match(/fragColor = vec4\(fragColor\.rgb - (a \* u_behind), (.+?)\);/)!,
    [, from, to] = source.match(/g\.enable\(g\.BLEND\), g\.blendFunc\(g\.(\w+), g\.(\w+)\)/)!;
  eq([colour, alpha, from, to], ['a * u_behind', '1.0 - a', 'ONE', 'ONE_MINUS_SRC_ALPHA']);
});
finish('look_layers');
