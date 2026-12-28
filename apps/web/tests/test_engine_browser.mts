// Who answers a question when the engine also runs in the browser: apps/web/src/engine-rpc.ts, apps/web/src/engine.ts.
import { mock } from 'node:test';
import { create, toBinary } from '@bufbuild/protobuf';
import { Code } from '@connectrpc/connect';
import { engineRpc, type EngineAsk, type EngineSaid, type WorkerLike } from '../src/engine-rpc.ts';
import {
  DeparturesResponseSchema,
  MetaSchema,
  PlanRequestSchema,
  PlanResponseSchema,
  SearchResponseSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import { loadRules } from '../src/rules.ts';
import { useBackend } from '../src/store.ts';
import {
  SRC_URL,
  assert,
  deepEq,
  defer,
  eq,
  finish,
  group,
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
} as const;
const frame = (flag: number, b: Uint8Array) => [
  flag,
  ...new Uint8Array(new Uint32Array([b.length]).buffer).reverse(),
  ...b,
];
const META = create(MetaSchema, { validFrom: '2026-12-13', realtime: {} });

/** A page with both engines. `here`: what the browser's says; the server is `up`, hangs or is gone. */
function both(here: (m: EngineAsk & { type: 'ask' }) => Partial<EngineSaid & { type: 'answer' }> | null) {
  const st = {
    server: 'up' as 'up' | 'hangs' | 'gone',
    /** One that hangs answers. */
    late: () => {},
    fetched: [] as string[],
    asked: [] as string[],
    stopped: 0,
    alone: 0,
    workers: 0,
    told: [] as string[],
    skew: 0,
    status: 0,
  };
  const fetch = (async (url: unknown, init?: RequestInit) => {
    const method = String(url).split('/').at(-1)!;
    st.fetched.push(method);
    if (st.server === 'gone') throw new TypeError('Failed to fetch');
    if (st.server === 'hangs')
      await new Promise<void>((ok, no) => {
        st.late = ok;
        init?.signal?.addEventListener('abort', () => no(new DOMException('aborted', 'AbortError')));
      });
    const body = method === 'GetMeta' ? toBinary(MetaSchema, META) : new Uint8Array();
    return new Response(
      new Uint8Array([...frame(0, body), ...frame(0x80, new TextEncoder().encode(`grpc-status: ${st.status}\r\n`))]),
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
      st.asked.push(m.method + (m.alone ? ' alone' : ''));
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
  rpc.local!.start();
  say({ type: 'ready' });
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

group('The engine in the browser and the server');
withRules();
await testAsync('while the rules load the server can already answer', () =>
  stillTime(async (pass) => {
    const download = defer<Response>();
    let loads = 0;
    await withGlobals({ fetch: () => (loads++, download.p) }, async () => {
      try {
        const { client, took } = both(done);
        eq(loads, 1, 'the worker started the download');
        let result = '';
        void code(client.departures(AT)).then((c) => (result = c));
        await pass(1);
        deepEq([result, took()], ['answered', ['Departures', '']]);
      } finally {
        download.res(new Response(null, { status: 503 }));
        await pass(1);
      }
    });
  }),
);
await loadRules();
await testAsync('departures ask both at once, a plan gives the server a head start, and the first answer counts', () =>
  stillTime(async (pass) => {
    let id = 0;
    const { st, client, took, say, local } = both((m) => ((id = m.id), null));
    await client.departures(AT);
    deepEq([took(), st.stopped], [['Departures', 'Departures'], 1], 'the server: the browser stops');
    st.server = 'hangs';
    const p = client.plan({});
    await pass(342);
    deepEq(took(), ['Plan', '']);
    await pass(1);
    deepEq(took(), ['', 'Plan']);
    say({ type: 'answer', id, live: true, ...done({ method: 'Plan' } as EngineAsk & { type: 'ask' }) });
    await p;
    assert(!local.alone() && !st.alone, 'the browser: with delays');
  }),
);
await testAsync('a plan answered or canceled during the head start never reaches the browser', () =>
  stillTime(async (pass) => {
    const { st, client, took } = both(done),
      ctl = new AbortController();
    await client.plan({});
    st.server = 'hangs';
    const pending = code(client.plan({}, { signal: ctl.signal }));
    await pass(100);
    ctl.abort();
    eq(await pending, 'Canceled');
    await pass(8000);
    deepEq(took(), ['Plan,Plan', '']);
  }),
);
await testAsync('a plan that misses live data still gets its full wait before trying the timetable', () =>
  stillTime(async (pass) => {
    const { st, client, took, local } = both((m) => (m.alone ? { ...done(m), live: false } : {}));
    st.server = 'hangs';
    const p = client.plan({});
    await pass(343);
    await pass(6656);
    deepEq(took(), ['Plan', 'Plan']);
    await pass(1);
    deepEq(took(), ['', 'Plan alone']);
    await p;
    assert(local.alone());
  }),
);
await testAsync('of two answers in the same moment one counts, also for what is said of it', async () => {
  const { st, client, local } = both((m) => ({ ...done(m), live: false }));
  st.server = 'gone';
  await client.departures(AT);
  eq(st.alone, 1);
  local.online();
  st.server = 'up';
  for (let i = 0; i < 5; i++) {
    // (its answer comes as soon as the server's)
    await client.departures(AT);
    st.alone = 0;
    await tick(1);
    eq(st.alone, 0);
  }
});
await testAsync('that one has no answer or says no is not the end while the other may have one', () =>
  stillTime(async (pass) => {
    let id = 0;
    const { st, client, took, say } = both((m) => ((id = m.id), null)),
      ask = () => code(client.departures(AT));
    // The browser has none, the server is there a little later.
    for (const says of [{}, { code: 'NotFound' }, { code: 'InvalidArgument' }, { elsewhere: true }]) {
      st.server = 'hangs';
      const p = ask();
      await pass(100);
      say({ type: 'answer', id, live: true, ...says });
      await pass(100);
      st.late();
      eq(await p, 'answered', JSON.stringify(says));
      deepEq(took(), ['Departures', 'Departures']);
    }
    // The other way round.
    st.server = 'up';
    for (const status of [8, 5]) {
      st.status = status;
      const p = ask();
      await pass(100);
      say({ type: 'answer', id, live: true, ...done({ method: 'Departures' } as EngineAsk & { type: 'ask' }) });
      eq(await p, 'answered', `status ${status}`);
      deepEq(took(), ['Departures', 'Departures']);
      await pass(31e3);
    }
    const p = ask();
    await pass(100);
    say({ type: 'answer', id, live: true });
    eq(await p, 'NotFound', 'neither has one');
  }),
);
await testAsync('without the server a refusal by the browser is what counts', async () => {
  const { st, client, took } = both(() => ({ code: 'NotFound', message: 'no' }));
  st.server = 'gone';
  eq(await code(client.departures(AT)), 'NotFound');
  deepEq(took(), ['Departures', 'Departures']);
  // (known to be away it is asked second)
  eq(await code(client.departures(AT)), 'NotFound');
  deepEq(took(), ['Departures', 'Departures alone']);
});
await testAsync(
  'a server that is asked too much is not away: the browser answers, and it is asked again the next time',
  async () => {
    const { st, client, took, local } = both((m) => (m.alone ? { ...done(m), live: false } : {}));
    st.server = 'up';
    st.status = Code.ResourceExhausted;
    for (let i = 0; i < 2; i++) {
      eq(await code(client.departures(AT)), 'answered');
      deepEq([took(), local.alone()], [['Departures', 'Departures,Departures alone'], true]);
    }
    st.status = 0;
    eq(await code(client.departures(AT)), 'answered');
    deepEq([took()[0], local.alone()], ['Departures', false]);
  },
);
await testAsync('a server that is late gets the timetable beside it, and is still waited for', () =>
  stillTime(async (pass) => {
    let hasIt = true;
    const { st, client, took, local } = both((m) => (m.alone && hasIt ? { ...done(m), live: false } : {})),
      out: string[] = [],
      ask = () => void code(client.departures(AT)).then((c) => out.push(c));
    st.server = 'hangs';
    ask();
    await pass(3400);
    deepEq([out, took()], [[], ['Departures', 'Departures']], 'not yet');
    await pass(200);
    deepEq([out, took(), st.alone], [['answered'], ['', 'Departures alone'], 1]);
    await pass(31e3);
    // Where there is no timetable either.
    hasIt = false;
    ask();
    await pass(3600);
    await pass(4000);
    deepEq([out.length, took()], [1, ['Departures', 'Departures,Departures alone']]);
    st.late();
    await pass(1);
    deepEq([out.length, local.alone()], [2, false]);
  }),
);
await testAsync('a server that was away is asked second, soon enough for whoever waits', () =>
  stillTime(async (pass) => {
    const { st, client, took, local } = both(() => null),
      out: string[] = [],
      ask = () => void code(client.departures(AT)).then((c) => out.push(c));
    st.server = 'gone';
    void code(client.reverse({}));
    await pass(100);
    took();
    st.server = 'up';
    ask();
    await pass(1700);
    deepEq([out, took()], [[], ['', 'Departures alone']]);
    await pass(100);
    deepEq([out, took()], [['answered'], ['Departures', '']], 'and the browser is not cut short for it');
    // The device has a connection again.
    st.server = 'gone';
    void code(client.reverse({}));
    await pass(100);
    took();
    st.server = 'up';
    local.online();
    ask();
    await pass(1);
    deepEq(took()[0], 'Departures');
  }),
);
await testAsync('a ride whose delay is known is not answered by the timetable', () =>
  stillTime(async (pass) => {
    const { st, rpc, took } = both((m) => (m.alone ? { ...done(m), live: false } : {})),
      out: string[] = [];
    for (let i = 0; i < 2; i++) {
      // (the second time the server is known to have been late or away)
      st.server = 'hangs';
      void code(rpc.liveTrip({ id: 't' })).then((c) => out.push(c));
      await pass(4000);
      st.late();
      await pass(1);
      deepEq([out.splice(0), took()], [['answered'], ['GetTrip', 'GetTrip']]);
      st.server = 'gone';
      eq(await code(rpc.liveTrip({ id: 't' })), 'Unknown');
      deepEq(took(), ['GetTrip', 'GetTrip']);
    }
  }),
);
await testAsync('a timetable sent in reply to a live request cannot replace a known delay', async () => {
  const { st, rpc, took, local } = both(() => ({ done: new Uint8Array(), live: false }));
  st.server = 'gone';
  eq(await code(rpc.liveTrip({ id: 't' })), 'Unknown');
  deepEq(took(), ['GetTrip', 'GetTrip']);
  assert(!local.alone() && !st.alone);
});
await testAsync('what cannot be read is no answer, and other failures of the server than its refusals are none', () =>
  stillTime(async (pass) => {
    const { st, client, took } = both((m) => (m.method === 'Departures' ? { done: new Uint8Array([255]) } : null)),
      out: string[] = [];
    st.server = 'hangs';
    void code(client.departures(AT)).then((c) => out.push(c));
    await pass(100);
    deepEq(out, []);
    st.late();
    await pass(1);
    deepEq(out, ['answered']);
    took();
    st.server = 'gone';
    eq(await code(client.departures(AT)), 'Unknown');
    deepEq(took(), ['Departures', 'Departures'], 'an unreadable answer is not tried again');
    const { st: other, client: asks } = both((m) => (m.alone ? done(m) : {}));
    other.status = Code.DataLoss;
    eq(await code(asks.plan({})), 'answered');
  }),
);
await testAsync('a browser that comes to no end is not waited for', () =>
  stillTime(async (pass) => {
    const { st, client } = both(() => null),
      out: string[] = [];
    st.server = 'gone';
    void code(client.reverse({})).then((c) => out.push(c));
    await pass(2100);
    eq(st.stopped, 0);
    await pass(200);
    eq(st.stopped, 1, 'and by the timetable');
    await pass(60e3);
    deepEq(out, ['Unknown']);
  }),
);
await testAsync('a search and a trip through other places are for the server', async () => {
  const { client, took } = both(done);
  await client.search({ q: 'Bern' });
  await client.plan(create(PlanRequestSchema, { via: [{ station: 'st:1' }] }));
  deepEq(took(), ['Search,Plan', '']);
});
await testAsync(
  'without the server the browser answers, says so once, and the server is tried again after half a minute',
  () =>
    stillTime(async (pass) => {
      const { st, client, took, local } = both((m) => ({ ...done(m), live: false }));
      st.server = 'gone';
      await client.search({ q: 'Bern' });
      deepEq(took(), ['Search', 'Search alone']);
      assert(local.alone() && st.alone === 1, 'told');
      await client.search({ q: 'Thun' });
      deepEq(took(), ['', 'Search alone'], 'the server is left alone');
      eq(st.alone, 1, 'told once');
      st.server = 'up';
      await pass(31e3);
      await client.search({ q: 'Thun' });
      deepEq(took(), ['Search', '']);
      assert(!local.alone(), 'back');
    }),
);
await testAsync('a server that hangs is not waited for', () =>
  stillTime(async (pass) => {
    const { st, client, took, local } = both((m) => ({ ...done(m), live: false }));
    st.server = 'hangs';
    const p = client.search({ q: 'Bern' });
    await pass(699);
    deepEq(took(), ['Search', '']);
    await pass(1);
    deepEq(took(), ['', 'Search alone']);
    await p;
    assert(!local.alone() && !st.alone, 'a search has no delays to lack');
  }),
);
await testAsync('a trip through other places is given its time, and what only the server does is not cut short', () =>
  stillTime(async (pass) => {
    const { st, client, took } = both(done),
      ctl = new AbortController(),
      out: string[] = [];
    st.server = 'hangs';
    void code(client.vehicles({}, { signal: ctl.signal })).then((c) => out.push(`vehicles ${c}`));
    const p = client.plan(create(PlanRequestSchema, { via: [{ station: 'st:1' }] })).then(() => out.push('plan'));
    await pass(11e3);
    deepEq([out, took()], [[], ['Vehicles,Plan', '']], 'still waiting');
    await pass(1100);
    await p;
    deepEq([out, took()], [['plan'], ['', 'Plan alone']]);
    ctl.abort();
    await pass(1);
    eq(out[1], 'vehicles Canceled');
  }),
);
await testAsync('a question that is called off stops both', async () => {
  const { st, client, took } = both(() => null),
    ctl = new AbortController();
  st.server = 'hangs';
  const p = code(client.departures(AT, { signal: ctl.signal }));
  await tick(5);
  ctl.abort();
  eq(await p, 'Canceled');
  deepEq([took(), st.stopped], [['Departures', 'Departures'], 1]);
});
await testAsync('when the browser gives up, the server is there', async () => {
  const { st, client, took, say, local } = both(() => null);
  st.server = 'hangs';
  const p = client.departures(AT);
  await tick(5);
  say({ type: 'off', why: 'no files', isSoon: false });
  st.late();
  await p;
  st.server = 'up';
  await client.departures(AT);
  deepEq(took(), ['Departures,Departures', 'Departures']);
  assert(!local.ready());
});
await testAsync('where it could not be opened it is tried again later, with a question', () =>
  stillTime(async (pass) => {
    const { st, client, say, local } = both(done),
      ask = () => client.departures(AT);
    for (const [isSoon, ms] of [
      [true, 61e3],
      [false, 31 * 60e3],
    ] as const) {
      const were = st.workers;
      say({ type: 'off', why: 'no answer', isSoon });
      await pass(ms / 2);
      await ask();
      deepEq([st.workers - were, local.on()], [0, false]);
      await pass(ms / 2);
      await ask();
      deepEq([st.workers - were, local.on()], [1, true]);
      say({ type: 'ready' });
      assert(local.ready());
    }
  }),
);
await testAsync('after a crash another one takes over, but not when it goes on like that', () =>
  stillTime(async (pass) => {
    const { st, client, took, say, local } = both(() => null),
      ask = () => client.departures(AT);
    st.server = 'hangs';
    const p = ask();
    await pass(5);
    say({ type: 'broke' });
    st.late();
    await p;
    st.server = 'up';
    deepEq([took(), st.workers, local.ready()], [['Departures', 'Departures'], 2, true], 'not asked the same');
    say({ type: 'ready' });
    await pass(60e3);
    say({ type: 'broke' });
    deepEq([st.workers, local.ready(), local.on()], [2, false, false]);
    await pass(31 * 60e3);
    await ask();
    eq(st.workers, 3);
  }),
);
await testAsync(
  'a worker whose memory has grown too much makes room for another one, and nothing is lost',
  async () => {
    let ended = false;
    const { st, client, took, say, local } = both((m) => (ended ? done(m) : null));
    await client.getMeta({});
    took();
    st.server = 'gone';
    // Asked while the first one ends: it does not answer any more.
    const p = client.departures(AT);
    await tick(5);
    [st.told, ended] = [[], true];
    say({ type: 'anew' });
    await p;
    deepEq(
      [st.workers, st.told],
      [2, ['start', 'meta', 'ask']],
      'the second is asked again, and told what the first may not have kept',
    );
    deepEq(took(), ['Departures', 'Departures,Departures']);
    // And what comes before it is open waits for it there.
    assert(local.ready());
    await client.departures(AT);
    deepEq([took()[1], (await client.getMeta({})).validFrom], ['Departures alone', '2026-12-13']);
  },
);
await testAsync('what the browser ended over is not asked of the next one, nor of none', () =>
  stillTime(async (pass) => {
    for (const end of [{ type: 'broke' }, { type: 'off', why: 'no memory', isSoon: false }] as const) {
      const { st, client, took, say } = both(() => null);
      st.server = 'gone';
      const p = code(client.departures(AT));
      await pass(600);
      say(end);
      eq(await p, 'Unknown', end.type);
      deepEq(took(), ['Departures', 'Departures']);
    }
  }),
);
await testAsync('what only the server can answer is not asked of the browser twice', async () => {
  const { st, client, took } = both(() => ({ elsewhere: true }));
  st.server = 'gone';
  eq(await code(client.departures(AT)), 'Unknown');
  deepEq(took(), ['Departures', 'Departures']);
});
await testAsync('GetMeta without the server: the last one, less its live data', async () => {
  const { st, client, local } = both(done);
  eq(await code(client.getMeta({})), 'answered');
  st.server = 'gone';
  const m = await client.getMeta({});
  deepEq([m.realtime, m.validFrom, local.metaKept(), local.alone()], [undefined, '2026-12-13', true, true]);
  st.server = 'up';
  await client.getMeta({});
  assert(!local.metaKept() && !local.alone());
});
await testAsync('what only the server knows fails without it', async () => {
  const { st, client } = both(done);
  st.server = 'gone';
  eq(await code(client.vehicles({})), 'Unknown');
});

group('On by default');
await testAsync("the browser's engine starts where there is room for it", async () => {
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
  eq(await start('?engine=browser', { kanteInBrowser: false }), 1, '?engine=browser');
  eq(await start('', { kanteInBrowser: false }), 0, 'config.js');
  eq(await start('?engine=server', {}), 0, '?engine=server');
  eq(await start('', {}, { deviceMemory: 2 }), 0, 'little memory');
  eq(await start('', {}, { connection: { saveData: true } }), 0, 'data saving');
  const area = () =>
    ((m) => ({
      getItem: (k: string) => m.get(k) ?? null,
      setItem: (k: string, v: string) => void m.set(k, v),
      removeItem: (k: string) => void m.delete(k),
    }))(new Map<string, string>());
  const unknown = { deviceMemory: undefined },
    tab = (n = area()) => useBackend(n, 'session'),
    shared = area(),
    first = area();
  useBackend(shared);
  tab(first);
  eq(await start('?a', {}, unknown), 1);
  tab();
  eq(await start('?b', {}, unknown), 1);
  tab();
  eq(await start('?c', {}, unknown), 1, 'other tabs with it open are no sign of anything');
  tab(first);
  deepEq(
    [await start('?d', {}, unknown), await start('?e', {}, unknown), await start('?f', {})],
    [1, 0, 1],
    'a tab that ended twice with it',
  );
  eq(await start('?engine=browser&g', {}, unknown), 1, 'asked for all the same');
  shared.setItem('browser-engine', JSON.stringify({ times: 2, at: Date.now() - 8 * 86400e3 }));
  tab();
  deepEq(
    [await start('?h', {}, unknown), await start('?i', {}, unknown), await start('?j', {}, unknown)],
    [1, 1, 0],
    'a week later it is tried again, and counted again',
  );
  useBackend(undefined, 'session');
  useBackend(undefined);
});
finish();
