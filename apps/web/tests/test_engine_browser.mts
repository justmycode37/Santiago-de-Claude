// Local engine dispatch: apps/web/src/engine-rpc.ts, apps/web/src/engine.ts.
import { registerHooks } from 'node:module';
import { mock } from 'node:test';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Code } from '@connectrpc/connect';
import { engineRpc, type EngineAsk, type EngineSaid, type WorkerLike } from '../src/engine-rpc.ts';
import {
  DeparturesResponseSchema,
  MetaSchema,
  PlanRequestSchema,
  PlanResponseSchema,
  SearchResponseSchema,
  VehiclesResponseSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import { loadRules } from '../src/rules.ts';
import { coord } from '../src/kante-api.ts';
import {
  SRC_URL,
  assert,
  deepEq,
  eq,
  finish,
  group,
  loadMod,
  testAsync,
  tick,
  withGlobals,
  withMocks,
  withRules,
} from './test-util.mts';

const RESPONSE = {
  Departures: DeparturesResponseSchema,
  Plan: PlanResponseSchema,
  Search: SearchResponseSchema,
  Vehicles: VehiclesResponseSchema,
} as const;
const frame = (flag: number, b: Uint8Array) => [
  flag,
  ...new Uint8Array(new Uint32Array([b.length]).buffer).reverse(),
  ...b,
];
const META = create(MetaSchema, { validFrom: '2026-12-13', realtime: {} });

/** Record worker calls separately from all HTTP calls. */
function rig(
  here: (m: EngineAsk & { type: 'ask' }) => Partial<EngineSaid & { type: 'answer' }> | null,
  isStarted = true,
) {
  const st = {
    server: 'up' as 'up' | 'gone',
    fetched: [] as string[],
    asked: [] as string[],
    stopped: 0,
    alone: 0,
    workers: 0,
    told: [] as string[],
  };
  const fetch = (async (url: unknown) => {
    const method = String(url).split('/').at(-1)!;
    st.fetched.push(method);
    if (st.server === 'gone') throw new TypeError('Failed to fetch');
    const body = method === 'GetMeta' ? toBinary(MetaSchema, META) : new Uint8Array();
    return new Response(
      new Uint8Array([...frame(0, body), ...frame(0x80, new TextEncoder().encode(`grpc-status: 0\r\n`))]),
      { headers: { 'content-type': 'application/grpc-web+proto' } },
    );
  }) as typeof globalThis.fetch;
  let worker: WorkerLike;
  const open = (): WorkerLike => ({
    onmessage: null,
    onerror: null,
    postMessage(m: EngineAsk) {
      if (this !== worker) return; // (it has ended)
      st.told.push(m.type);
      if (m.type === 'abort') st.stopped++;
      if (m.type !== 'ask') return;
      st.asked.push(m.method);
      const a = here(m);
      if (a) queueMicrotask(() => say({ type: 'answer', id: m.id, live: true, ...a }));
    },
  });
  const say = (data: EngineSaid) => worker.onmessage!({ data });
  const rpc = engineRpc(
    'http://engine',
    fetch,
    () => (st.workers++, (worker = open())),
    'kante.wasm',
    () => st.alone++,
  );
  if (isStarted) {
    rpc.local!.start();
    say({ type: 'ready' });
  }
  const took = () => {
    const t = [st.fetched.splice(0).join(), st.asked.splice(0).join()];
    return t;
  };
  return { st, rpc, client: rpc.client, local: rpc.local!, say, took };
}
const done = (m: EngineAsk & { type: 'ask' }) => ({
  done: toBinary(RESPONSE[m.method as keyof typeof RESPONSE], create(RESPONSE[m.method as keyof typeof RESPONSE])),
});
const AT = { at: { case: 'station', value: 'st:1' } } as const;
const code = (p: Promise<unknown>) =>
  p.then(
    () => 'answered',
    (e) => Code[(e as { code: Code }).code],
  );
/** Time stands still but for `pass(ms)`. */
async function stillTime(fn: (pass: (ms: number) => Promise<void>) => Promise<void>) {
  const now = performance.now.bind(performance),
    settle = async () => {
      for (let i = 0; i < 20; i++) await new Promise((r) => setImmediate(r));
    };
  let skew = 0;
  mock.timers.enable({ apis: ['setTimeout'] });
  performance.now = () => now() + skew;
  try {
    await fn(async (ms) => {
      await settle();
      skew += ms;
      mock.timers.tick(ms);
      await settle();
    });
  } finally {
    // (what is cleared after the reset would take a timer of the next test with it)
    await settle();
    performance.now = now;
    mock.timers.reset();
  }
}

group('Local operations and remote metadata');
withRules();
await testAsync('every operation uses the worker even when the rules cannot load', async () => {
  await withGlobals({ fetch: async () => new Response(null, { status: 503 }) }, async () => {
    await loadRules().catch(() => {});
    const { client, took } = rig(() => ({ done: new Uint8Array() }));
    await Promise.all([
      client.search({ q: 'Bern' }),
      client.search({ tags: ['amenity:cafe'] }),
      client.reverse({}),
      client.plan({ via: [{}, {}] }),
      client.planWalk({}),
      client.reach({}),
      client.departures(AT),
      client.getTrip({}),
      client.refresh({}),
      client.vehicles({}),
      client.due({}),
      client.identify({}),
      client.match({}),
    ]);
    deepEq(took(), [
      '',
      'Search,Search,Reverse,Plan,PlanWalk,Reach,Departures,GetTrip,Refresh,Vehicles,Due,Identify,Match',
    ]);
  });
});
await loadRules();
await testAsync('missing workers, invalid replies, misses and refusals send no query over HTTP', async () => {
  const sent: string[] = [];
  const missing = engineRpc('http://engine', async (url) => {
    sent.push(String(url));
    throw Error('unexpected request');
  });
  for (const ask of [missing.client.search({ q: 'Bern' }), missing.client.plan({}), missing.client.vehicles({})]) {
    eq(await code(ask), 'Unavailable');
  }
  deepEq(sent, []);
  for (const response of [{}, { done: new Uint8Array([255]) }, { code: 'InvalidArgument' }]) {
    const { client, took } = rig(() => response);
    for (const answer of [client.search({}), client.plan({}), client.vehicles({}), client.departures(AT)]) {
      assert((await code(answer)) !== 'answered');
    }
    deepEq(took(), ['', 'Search,Plan,Vehicles,Departures']);
  }
});
await testAsync('a cold session opens once, cancelled and expired requests never reach it', () =>
  stillTime(async (pass) => {
    const { client, st, took, say } = rig(done, false);
    const stop = new AbortController();
    const plan = code(client.plan({})),
      search = code(client.search({ q: 'Bern' })),
      vehicles = code(client.vehicles({}, { signal: stop.signal }));
    await pass(500);
    stop.abort();
    await pass(14500);
    deepEq([st.workers, await search, await vehicles, took()], [1, 'Aborted', 'Canceled', ['', '']]);
    say({ type: 'ready' });
    deepEq([await plan, took()], ['answered', ['', 'Plan']]);
  }),
);
await testAsync('timeouts and crashes stop work locally without a retry over HTTP', () =>
  stillTime(async (pass) => {
    const { client, st, took, say, local } = rig(() => null);
    const expired = code(client.search({}, { timeoutMs: 100 }));
    await pass(100);
    deepEq([await expired, st.stopped, took()], ['Unavailable', 1, ['', 'Search']]);
    const plan = code(client.plan({}));
    await pass(1);
    say({ type: 'broke' });
    deepEq([await plan, st.workers, local.ready(), took()], ['Unavailable', 2, false, ['', 'Plan']]);
    say({ type: 'ready' });
    say({ type: 'broke' });
    deepEq([st.workers, local.on(), await code(client.vehicles({})), took()], [2, false, 'Unavailable', ['', '']]);
  }),
);
await testAsync('timetable answers are marked, live requests never replace delays with a schedule', async () => {
  let live = false;
  const { st, client, rpc, local, took } = rig(() => ({ done: new Uint8Array(), live }));
  await client.departures(AT);
  await client.plan({});
  assert(local.alone() && st.alone === 1);
  eq(await code(rpc.liveTrip({})), 'Unavailable');
  eq(await code(client.refresh({})), 'Unavailable');
  eq(await code(client.vehicles({})), 'Unavailable');
  live = true;
  await client.refresh({});
  assert(!local.alone());
  deepEq(took(), ['', 'Departures,Plan,GetTrip,Refresh,Vehicles,Refresh']);
});
await testAsync(
  'a worker whose memory has grown too much makes room for another one, and nothing is lost',
  async () => {
    let ended = false;
    const { st, client, took, say, local } = rig((m) => (ended ? done(m) : null));
    await client.getMeta({});
    took();
    st.server = 'gone';
    // Asked while the first one ends: it does not answer any more.
    const p = client.departures(AT);
    await tick(5);
    [st.told, ended] = [[], true];
    say({ type: 'anew' });
    say({ type: 'ready' });
    await p;
    deepEq(
      [st.workers, st.told],
      [2, ['start', 'meta', 'ask']],
      'the second is asked again, and told what the first may not have kept',
    );
    deepEq(took(), ['', 'Departures,Departures']);
    // And what comes before it is open waits for it there.
    assert(local.ready());
    await client.departures(AT);
    deepEq([took()[1], (await client.getMeta({})).validFrom], ['Departures', '2026-12-13']);
  },
);
await testAsync('GetMeta without the server: the last one, less its live data', async () => {
  const { st, client, local } = rig(done);
  eq(await code(client.getMeta({})), 'answered');
  st.server = 'gone';
  const m = await client.getMeta({});
  deepEq([m.realtime, m.validFrom, local.metaKept(), local.alone()], [undefined, '2026-12-13', true, false]);
  st.server = 'up';
  await client.getMeta({});
  assert(!local.metaKept() && !local.alone());
});
await testAsync('what only the server knows fails without it', async () => {
  const { st, client } = rig(done);
  st.server = 'gone';
  eq(await code(client.getFormation({})), 'Unknown');
});

group('Files and deadlines');
await testAsync('kept reads only disk, even on error; get asks the server, and a full disk changes nothing', () =>
  stillTime(async (pass) => {
    const tasks = [
      ['kept', 'client/r/ground/hit'],
      ['kept', 'client/r/ground/miss'],
      ['kept', 'client/r/near/error'],
      ['kept', 'client/r/near/broken'],
      ['get', 'live/vehicles'],
      // (the disk is full)
      ['get', 'client/r/shapes/0'],
      ['get', 'client/r/ground/1'],
    ];
    const network: string[] = [],
      disk: string[] = [],
      got: number[][] = [];
    class Session {
      id = 0;
      front() {}
      next() {
        const [kind, text] = tasks[this.id++] ?? ['wait', ''];
        return { kind, text, id: this.id, free() {} };
      }
      got(id: number, status: number, data: Uint8Array) {
        got[id - 1] = [status, ...data];
      }
    }
    const server = 'https://engine.test',
      self = {} as { onmessage(m: { data: EngineAsk }): void },
      cache = {
        async match(url: string) {
          if (url === '/release') return;
          disk.push(url);
          if (url.endsWith('error')) throw new Error('unreadable');
          if (url.endsWith('broken'))
            return {
              status: 200,
              arrayBuffer: async () => {
                throw new Error('bad body');
              },
            };
          if (url.endsWith('hit')) return new Response(Uint8Array.of(7));
        },
        async put() {
          throw new Error('full');
        },
      },
      fetch = async (url: string) => {
        network.push(url);
        return new Response(Uint8Array.of(9));
      };
    // The build supplies this module. Exercise the worker with a session issuing known tasks.
    const hook = registerHooks({
      resolve(name, context, next) {
        return name === 'kante-program'
          ? {
              shortCircuit: true,
              url: 'data:text/javascript,export default async () => ({});export const Session = globalThis.TestSession',
            }
          : next(name, context);
      },
    });
    try {
      await withGlobals(
        {
          self,
          fetch,
          caches: { open: async () => cache },
          TestSession: Session,
          MessageChannel: class {
            port1 = {};
          },
        },
        async () => {
          await loadMod('engine-worker.ts', SRC_URL);
          self.onmessage({ data: { type: 'start', server, wasm: 'test.wasm' } });
          await pass(1);
          deepEq(
            network,
            ['client/release.json', 'live/vehicles', 'client/r/shapes/0', 'client/r/ground/1'].map(
              (p) => `${server}/${p}`,
            ),
          );
          deepEq(
            disk,
            tasks.filter(([, path]) => path.startsWith('client/')).map(([, path]) => server + '/' + path),
          );
          deepEq(got, [[200, 7], [0], [0], [0], [200, 9], [200, 9], [200, 9]]);
        },
      );
    } finally {
      hook.deregister();
    }
  }),
);
await testAsync('local plans have a minute after opening, ordinary queries ten seconds', () =>
  stillTime(async (pass) => {
    const { client, rpc, st, took } = rig(() => null);
    const plan = code(client.plan({})),
      via = code(rpc.client.plan({ via: [{}, {}] })),
      query = code(client.search({ q: 'Bern' }));
    await pass(9999);
    eq(st.stopped, 0);
    await pass(1);
    eq(await query, 'Unavailable');
    await pass(49999);
    eq(st.stopped, 1);
    await pass(1);
    deepEq([await plan, await via, st.stopped, took()], ['Unavailable', 'Unavailable', 3, ['', 'Plan,Plan,Search']]);
  }),
);
await testAsync('requests share one opening, then each gets its full answer time', () =>
  stillTime(async (pass) => {
    const { st, rpc, took, say } = rig(() => null, false),
      stop = new AbortController(),
      plan = code(rpc.client.plan({}, { timeoutMs: 15000 })),
      via = code(rpc.client.plan({ via: [{}, {}] }, { timeoutMs: 30000 })),
      walk = code(rpc.client.planWalk({}, { signal: stop.signal }));
    await pass(12000);
    deepEq([st.workers, st.told, took()], [1, ['start'], ['', '']]);
    stop.abort();
    eq(await walk, 'Canceled');
    say({ type: 'ready' });
    await pass(14999);
    deepEq([took(), st.stopped], [['', 'Plan,Plan'], 0]);
    await pass(1);
    deepEq([await plan, st.stopped], ['Unavailable', 1]);
    await pass(15000);
    deepEq([await via, st.stopped, took()], ['Unavailable', 2, ['', '']]);
  }),
);
await testAsync('timeout or shutdown during opening releases requests without sending them later', () =>
  stillTime(async (pass) => {
    const { rpc, took, say, st } = rig(() => ({ done: new Uint8Array() }), false);
    const first = code(rpc.client.plan({}));
    await pass(60000);
    eq(await first, 'Aborted');
    say({ type: 'ready' });
    deepEq(took(), ['', '']);
    say({ type: 'broke' });
    const second = code(rpc.client.plan({}));
    await pass(1);
    say({ type: 'off', why: 'offline', isSoon: true });
    deepEq([await second, took()], ['Aborted', ['', '']]);
    await pass(61000);
    const retry = code(rpc.client.plan({}));
    await pass(1);
    deepEq([st.workers, took()], [3, ['', '']]);
    say({ type: 'ready' });
    deepEq([await retry, took()], ['answered', ['', 'Plan']]);
  }),
);
await testAsync('what is not ready yet is told apart from what cannot be had, and tried again soon', () =>
  stillTime(async (pass) => {
    const { rpc, took, say, st } = rig(() => ({ later: true }), false);
    const trip = code(rpc.client.plan({})),
      board = code(rpc.client.departures(AT));
    await pass(15000);
    eq(await board, 'Aborted');
    await pass(44999);
    deepEq(took(), ['', '']);
    await pass(1);
    eq(await trip, 'Aborted');
    say({ type: 'ready' });
    eq(await code(rpc.client.plan({})), 'Aborted');
    // The server did not answer: only that is tried again after some seconds.
    say({ type: 'off', why: 'offline', isSoon: true });
    deepEq([await code(rpc.client.plan({})), st.workers], ['Aborted', 1]);
    await pass(5001);
    const again = code(rpc.client.plan({}));
    await pass(1);
    eq(st.workers, 2);
    say({ type: 'off', why: 'no files', isSoon: false });
    eq(await again, 'Unavailable');
    await pass(5001);
    deepEq([await code(rpc.client.plan({})), st.workers], ['Unavailable', 2]);
  }),
);
await testAsync('a question never leaves the device, even after a miss or a worker restart', async () => {
  const pos = coord([7.4123456, 46.9654321]),
    req = { start: { case: 'from', value: { pos } } } as const;
  let sent = 0;
  const onlyServer = engineRpc('http://engine', async () => {
    sent++;
    throw new Error('unexpected request');
  });
  eq(await code(onlyServer.client.plan(req)), 'Unavailable');
  eq(sent, 0);
  const broken = rig(() => {
    throw new Error('worker closed');
  });
  eq(await code(broken.rpc.client.plan(req)), 'Unavailable');
  assert(!broken.local.on());
  deepEq(broken.took(), ['', 'Plan']);
  const { rpc, took, say } = rig(() => ({}));
  eq(await code(rpc.client.plan(req)), 'Unavailable');
  deepEq(took(), ['', 'Plan']);
  eq(await code(rpc.client.identify({})), 'Unavailable');
  deepEq(took(), ['', 'Identify']);
  say({ type: 'broke' });
  const retry = code(rpc.client.plan(req));
  deepEq(took(), ['', '']);
  say({ type: 'ready' });
  eq(await retry, 'Unavailable');
  deepEq(took(), ['', 'Plan']);
  for (const reply of [{}, { done: new Uint8Array([255]) }, { code: 'InvalidArgument' }]) {
    const { rpc, took } = rig(() => reply);
    assert((await code(rpc.client.plan(req))) !== 'answered');
    deepEq(took(), ['', 'Plan']);
  }
  const slow = rig(() => null);
  eq(await code(slow.rpc.client.plan(req, { timeoutMs: 5 })), 'Unavailable');
  deepEq(slow.took(), ['', 'Plan']);
  const stale = rig(() => ({ done: new Uint8Array(), live: false }));
  eq(await code(stale.rpc.client.refresh({})), 'Unavailable');
  eq(await code(stale.rpc.client.vehicles({})), 'Unavailable');
  deepEq(stale.took(), ['', 'Refresh,Vehicles']);
});
await testAsync('trips and boards can use a timetable, but a live update needs fresh data', async () => {
  const { rpc, took } = rig(() => ({ done: new Uint8Array(), live: false }));
  eq(await code(rpc.client.getTrip({ id: 'near' })), 'answered');
  eq(await code(rpc.client.departures(AT)), 'answered');
  eq(await code(rpc.liveTrip({ id: 'near' })), 'Unavailable');
  deepEq(took(), ['', 'GetTrip,Departures,GetTrip']);
});
await testAsync(
  'a plan from the traveller’s own position, and every other question, is asked of the worker alone',
  () =>
    stillTime(async (pass) => {
      const sent: string[] = [],
        local: (EngineAsk & { type: 'ask' })[] = [];
      let worker: WorkerLike;
      class RecordingWorker implements WorkerLike {
        onmessage: WorkerLike['onmessage'] = null;
        onerror = null;
        constructor() {
          worker = this;
        }
        postMessage(m: EngineAsk) {
          if (m.type !== 'ask') return;
          local.push(m);
          queueMicrotask(() =>
            this.onmessage!({ data: { type: 'answer', id: m.id, done: new Uint8Array(), live: true } }),
          );
        }
      }
      const globals = {
        location: { search: '?engine=browser' },
        APP_CONFIG: { kanteUrl: 'http://localhost:1' },
        document: { baseURI: 'http://page/', getElementById: () => null, querySelectorAll: () => [] },
        Worker: RecordingWorker,
        caches: {},
        __ENGINE_WORKER__: 'engine-worker.js',
        __KANTE_WASM__: 'kante.wasm',
        fetch: async (url: string) => {
          sent.push(String(url).split('/').at(-1)!);
          return new Response(
            new Uint8Array([
              ...frame(0, new Uint8Array()),
              ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n')),
            ]),
            { headers: { 'content-type': 'application/grpc-web+proto' } },
          );
        },
      };
      await withGlobals(globals, async () => {
        const { KANTE: k } = await import(new URL('engine.ts?asked', SRC_URL).href);
        k.load();
        await pass(100);
        const pos = coord([7.4123456, 46.9654321]),
          to = coord([8.54, 47.37]),
          body = { start: { case: 'from', value: { pos } }, to: { id: 'st:1', pos: to } };
        const failure = (p: Promise<unknown>) => p.then(() => 'answered', k.failure);
        const first = failure(k.plan(body));
        await pass(100);
        assert(!!worker, 'the first trip starts the worker without waiting five seconds');
        deepEq(sent, ['GetMeta']);
        eq(local.length, 0);
        worker!.onmessage!({ data: { type: 'ready' } });
        eq(await first, 'answered');
        await k.walk({ from: { pos, heading: 52 }, to: body.to });
        const box = { southWest: pos, northEast: to };
        await k.vehicles(box);
        await k.due({ at: { case: 'near', value: pos } });
        await k.due(AT);
        await k.reverse(pos);
        await k.refresh([]);
        await k.reverse('st:1');
        await k.trip('near', '2026-12-13');
        await k.liveTrip('near', '2026-12-13');
        await k.departures(AT);
        deepEq(
          local.map((m) => m.method),
          [
            'Plan',
            'PlanWalk',
            'Vehicles',
            'Due',
            'Due',
            'Reverse',
            'Refresh',
            'Reverse',
            'GetTrip',
            'GetTrip',
            'Departures',
          ],
        );
        const start = fromBinary(PlanRequestSchema, local[0].request).start;
        assert(start.case === 'from' && start.value.pos?.lonE7 === pos.lonE7);
        deepEq(sent, ['GetMeta']);
        worker!.onmessage!({ data: { type: 'off', isSoon: false, why: 'no memory' } });
        for (const lost of [
          k.plan(body),
          k.trip('near', '2026-12-13'),
          k.liveTrip('near', '2026-12-13'),
          k.departures(AT),
          k.search({ q: 'Bern' }),
          k.vehicles(box),
        ])
          eq(await failure(lost), 'down');
        deepEq(sent, ['GetMeta']);
        await k.formation('SBBP', '2026-12-13', '123');
        deepEq(sent, ['GetMeta', 'GetFormation']);
      });
    }),
);

group('On by default');
await testAsync('the worker opens on every supported device, ignoring retired server switches', async () => {
  const opened: string[] = [];
  class FakeWorker {
    constructor(url: string) {
      opened.push(url);
    }
    postMessage() {}
  }
  const start = async (search: string, config: object, nav = {}) => {
    opened.length = 0;
    const globals = {
      location: { search },
      APP_CONFIG: { kanteUrl: 'http://localhost:1', ...config },
      document: { baseURI: 'http://page/' },
      Worker: FakeWorker,
      caches: {},
      __ENGINE_WORKER__: 'engine-worker.js',
      __KANTE_WASM__: 'kante.wasm',
      fetch: async () =>
        new Response(
          new Uint8Array([
            ...frame(0, new Uint8Array()),
            ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n')),
          ]),
          { headers: { 'content-type': 'application/grpc-web+proto' } },
        ),
    };
    Object.defineProperty(globalThis, 'navigator', {
      configurable: true,
      writable: true,
      value: { deviceMemory: 8, ...nav },
    });
    await stillTime((pass) =>
      withGlobals(globals, () =>
        withMocks(
          [
            [
              'lazy.ts',
              { LoadError: Error, load: (_: string, part: () => Promise<unknown>) => part(), reloadNote: () => null },
              SRC_URL,
            ],
          ],
          async () => {
            const { KANTE } = await import(
              new URL(`engine.ts?${encodeURIComponent(search + JSON.stringify([config, nav]))}`, SRC_URL).href
            );
            KANTE.load();
            await pass(100);
            await pass(5100);
          },
        ),
      ),
    );
    return opened.length;
  };
  eq(await start('', {}), 1, 'by default');
  eq(await start('', { kanteInBrowser: false }), 1, 'old config.js');
  eq(await start('?engine=server', {}), 1, 'old query parameter');
  eq(await start('', {}, { deviceMemory: 2 }), 1, 'little memory');
  eq(await start('', {}, { connection: { saveData: true } }), 1, 'data saving');
  eq(await start('', {}, { connection: { effectiveType: '2g' } }), 1, 'slow connection');
  eq(await start('?kante=off', {}), 0, 'explicitly disabled');
});
finish();
