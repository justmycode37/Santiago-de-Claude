// Kante engine and routing benchmarks.
//   node tools/perf/kante.mts <boards|latency|plans|first-ask|platforms-pass|station-route> [args...]
// Note: `boards` requires `--experimental-test-module-mocks`.
import { create, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError, type CallOptions } from '@connectrpc/connect';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import vm from 'node:vm';
import { gunzipSync } from 'node:zlib';
import { PlanResponseSchema } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { coord, Hills, ll, Stairs, type PlanResponse } from '../../apps/web/src/kante-api.ts';
import {
  PlatformIndex,
  packPlatforms,
  stopMode,
  stopName,
  unpackPlatforms,
  type PlatformEdge,
  type PlatformPack,
  type PlatformStop,
} from '../../apps/web/src/platform-pack.ts';
import type { StationRouteEndpoint } from '../../apps/web/src/station-route.ts';
import { platformKey } from '../../apps/web/src/util.ts';
import { ENGINE_URL, ensure, kanteClient, loadPlatforms, mean, metres, quantile, runCmd, sha1, sum } from '../lib.mts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const benchNow = () =>
  Math.floor((process.env.KANTE_BENCH_AT ? Date.parse(process.env.KANTE_BENCH_AT) : Date.now()) / 1000);
const routing = (stairs = Stairs.OK) => ({
  walkSpeed: 1.306,
  stairs,
  escalators: true,
  wheelchair: false,
  hills: Hills.NORMAL,
  flatterChanges: true,
  transferMarginS: 0,
  maxWalkMin: 20,
});
const planReq = (
  from: LngLat,
  to: LngLat,
  time: number,
  extra: { id?: string; options?: ReturnType<typeof routing> } = {},
) => ({
  start: { case: 'from' as const, value: { pos: coord(from) } },
  to: { pos: coord(to), ...(extra.id && { id: extra.id }) },
  time,
  ...(extra.options && { options: extra.options }),
});
const keepPlan = (file: string, r: PlanResponse) =>
  fs.writeFileSync(file, toBinary(PlanResponseSchema, create(PlanResponseSchema, { ...r, tookMs: 0 })));
const timingOpt = (onDur: (ms: number) => void): CallOptions => ({
  onHeader: (h) => {
    const m = /engine;dur=([\d.]+)/.exec(h.get('server-timing') ?? '');
    if (m) onDur(Number(m[1]));
  },
});

async function cmdBoards(argv: string[]) {
  const { mock } = await import('node:test'),
    [url = 'http://127.0.0.1:8080', sample = '40'] = argv,
    k = kanteClient(url);
  const TIMES = ['2026-12-14T08:00:00+01:00', '2026-12-14T22:30:00+01:00', '2026-12-15T01:30:00+01:00'];
  let at = 0,
    oneCall = false,
    calls = 0,
    quayCalls = 0;
  const KANTE = {
    stationIdOf: (uic: string | number) =>
      Number(uic) > 8500000 && Number(uic) < 8600000 ? 'st:Parentch:1:sloid:' + (Number(uic) - 8500000) : null,
    failure: (e: unknown) => (ConnectError.from(e).code === Code.InvalidArgument ? 'refused' : 'down'),
    has: (f: string) => oneCall && f === 'departures-top-up',
    departures: (req: Parameters<typeof k.departures>[0]) => {
      calls++;
      if (req.at?.case === 'quay') quayCalls++;
      return k.departures({ ...req, time: at });
    },
  };
  mock.module(new URL('../../apps/web/src/engine.ts', import.meta.url).href, { exports: { KANTE } });
  mock.module(new URL('../../apps/web/src/now.ts', import.meta.url).href, {
    exports: { nowS: () => at, nowMs: () => at * 1000 },
  });
  const { KANTE_BOARD } = (await import(new URL('../../apps/web/src/engine-departures.ts', import.meta.url).href)) as {
    KANTE_BOARD: { load(uic: string, stop: PlatformStop, edge?: number | null): Promise<unknown[]> };
  };
  const file = fs.readdirSync('apps/web/dist').find((f) => /^platforms-.*\.bin$/.test(f));
  const pack = file && unpackPlatforms(new Uint8Array(gunzipSync(fs.readFileSync(`apps/web/dist/${file}`))));
  if (!pack)
    throw new Error(file ? `cannot read apps/web/dist/${file}` : 'no apps/web/dist/platforms-*.bin: run npm run build');
  const PLATFORMS = new PlatformIndex();
  PLATFORMS.load(pack);
  const named = ['Bern', 'Bern Wankdorf', 'Zürich HB', 'Gümligen', 'Bern, Zytglogge', 'Zürich, Central'];
  const all = [...PLATFORMS].filter(([id]) => KANTE.stationIdOf(id)),
    rest = all.filter(([, s]) => s.edges.length > 1 && !named.includes(s.name));
  const stops = named.map((n) => all.find(([, s]) => s.name === n)).filter((x): x is [string, PlatformStop] => !!x);
  for (let i = 0; i < Number(sample); i++) stops.push(rest[Math.floor((i * 7919) % rest.length)]);
  let boards = 0,
    differ = 0,
    topped = 0;
  const per = { one: { calls: 0, quays: 0 }, two: { calls: 0, quays: 0 } };
  for (const t of TIMES) {
    at = Math.floor(Date.parse(t) / 1000);
    for (const [id, st] of stops)
      for (const edge of [null, ...st.edges.map((_, i) => i)]) {
        const board = async (one: boolean) => {
          oneCall = one;
          calls = quayCalls = 0;
          const b = JSON.stringify(await KANTE_BOARD.load(id, st, edge)),
            p = per[one ? 'one' : 'two'];
          [p.calls, p.quays] = [p.calls + calls, p.quays + quayCalls];
          return [b, quayCalls] as const;
        };
        const [two, asked] = await board(false),
          [one] = await board(true);
        boards++;
        if (asked) topped++;
        if (one !== two) {
          differ++;
          console.log(`DIFFERENT: ${st.name} (${id}) edge ${edge ?? 'whole'} at ${t}`);
        }
      }
  }
  const lead = stops
    .slice(0, named.length)
    .map(([, s]) => s.name)
    .join(', ');
  console.log(
    `${stops.length} stops (${lead} and ${stops.length - named.length} more), ${TIMES.length} times: ` +
      `${boards} boards, ${topped} with quays asked by themselves the old way`,
  );
  console.log(
    `calls: old way ${per.two.calls} (${per.two.quays} for quays), one call ${per.one.calls} (${per.one.quays} for quays)`,
  );
  console.log(differ ? `${differ} boards differ` : 'every board the same, byte for byte');
  process.exit(differ ? 1 : 0);
}

async function cmdLatency(argv: string[]) {
  const [base = ENGINE_URL, runsArg = '10', only = ''] = argv;
  const runs = Number(runsArg),
    k = kanteClient(base),
    now = benchNow(),
    bern: LngLat = [7.4391, 46.949];
  const box = { $typeName: 'kante.v1.BBox' as const, southWest: coord([7.4, 46.93]), northEast: coord([7.48, 46.97]) };
  let trip: Promise<{ tripId: string; serviceDate: string }> | null = null;
  const aTrip = () =>
    (trip ??= k
      .departures({ at: { case: 'station', value: '8507000' }, time: now, limit: 5 })
      .then((r) => r.departures[0]));
  const calls: [string, (o: CallOptions) => Promise<unknown>][] = [
    ['GetMeta', (o) => k.getMeta({}, o)],
    ...(['bahnhof', 'Zürich HB', 'restaurant'] as const).map((q): [string, (o: CallOptions) => Promise<unknown>] => [
      `Search "${q}"`,
      (o) => k.search({ q, near: coord(bern), limit: 10 }, o),
    ]),
    ['Departures Bern', (o) => k.departures({ at: { case: 'station', value: '8507000' }, time: now, limit: 40 }, o)],
    ['GetTrip', async (o) => k.getTrip({ id: (await aTrip()).tripId, date: (await aTrip()).serviceDate, t: now }, o)],
    ['Vehicles Bern 8 km', (o) => k.vehicles({ bbox: box, t: now }, o)],
    ['Plan Bern → Zürich HB', (o) => k.plan(planReq(bern, [8.5402, 47.3782], now), o)],
    ['Plan Bern → Ostermundigen', (o) => k.plan(planReq([7.4474, 46.9479], [7.4876, 46.9563], now), o)],
    ['Plan Lausanne → St. Gallen', (o) => k.plan(planReq([6.6291, 46.5167], [9.37, 47.4232], now), o)],
  ];
  const fmt = (xs: number[], p: number, w: number) => quantile(xs, p).toFixed(0).padStart(w);
  for (const [name, fn] of calls.filter(([n]) => n.includes(only))) {
    const ms: number[] = [],
      took: number[] = [],
      server: number[] = [],
      o = timingOpt((d) => server.push(d));
    try {
      await fn(o);
      server.length = 0;
      for (let i = 0; i < runs; i++) {
        const t0 = performance.now(),
          r = (await fn(o)) as { tookMs?: number };
        ms.push(performance.now() - t0);
        if (r && typeof r.tookMs === 'number') took.push(r.tookMs);
      }
      const own = server.length ? `  server median ${fmt(server, 0.5, 4)} ms p90 ${fmt(server, 0.9, 4)} ms` : '';
      const eng = took.length ? `  search median ${fmt(took, 0.5, 4)} ms` : '';
      console.log(`${name.padEnd(28)} median ${fmt(ms, 0.5, 5)} ms  p90 ${fmt(ms, 0.9, 5)} ms${own}${eng}`);
    } catch (e) {
      console.log(`${name.padEnd(28)} failed: ${(e as Error).message}`);
    }
  }
}

async function cmdPlans(argv: string[]) {
  const [url = 'http://127.0.0.1:8080', out = 'kante-plans', at = '2026-12-14T08:00:00+01:00'] = argv;
  const k = kanteClient(url),
    t = Math.floor(Date.parse(at) / 1000);
  fs.mkdirSync(out, { recursive: true });
  const trips: [string, LngLat, LngLat, string?][] = [
    ['bern-zuerichhb', [7.4391, 46.949], [8.5402, 47.3782], 'st:Parentch:1:sloid:3000'],
    ['bern-ostermundigen', [7.4474, 46.9479], [7.4876, 46.9563]],
    ['lausanne-stgallen', [6.6291, 46.5167], [9.37, 47.4232]],
    ['zuerich-oerlikon-wiedikon', [8.544, 47.4111], [8.518, 47.3713]],
    ['basel-luzern', [7.589, 47.5596], [8.3093, 47.0502]],
    ['geneve-cornavin-plainpalais', [6.1423, 46.2102], [6.1416, 46.1985]],
    ['wankdorf-bruennen', [7.4643, 46.9628], [7.3763, 46.9439]],
    ['chur-arosa', [9.5297, 46.8538], [9.6793, 46.7833]],
    ['lugano-bellinzona', [8.9468, 46.0037], [9.0236, 46.1956]],
    ['zermatt-brig', [7.7491, 46.0244], [7.9883, 46.3194]],
  ];
  const ms: Record<string, number[]> = { first: [], later: [], again: [], stepfree: [] };
  const timed = async <T,>(what: string, fn: () => Promise<T>) => {
    const t0 = performance.now(),
      r = await fn();
    ms[what].push(performance.now() - t0);
    return r;
  };
  for (let i = 0; i < 3; i++)
    await k.plan(planReq([7.63, 46.755], [7.681, 46.687], t, { options: routing() })).catch(() => null);
  for (const [name, a, b, id] of trips) {
    const ask = (stairs = Stairs.OK) => planReq(a, b, t, { id, options: routing(stairs) });
    try {
      const first = await timed('first', () => k.plan(ask()));
      keepPlan(`${out}/${name}.bin`, first);
      if (first.later)
        keepPlan(`${out}/${name}.later.bin`, await timed('later', () => k.plan({ ...ask(), page: first.later })));
      keepPlan(`${out}/${name}.again.bin`, await timed('again', () => k.plan(ask())));
      keepPlan(`${out}/${name}.stepfree.bin`, await timed('stepfree', () => k.plan(ask(Stairs.NEVER))));
      console.log(
        `${name.padEnd(28)} ${ms.first.at(-1)!.toFixed(0).padStart(5)} ms first, ${first.journeys.length} journeys`,
      );
    } catch (e) {
      console.log(`${name.padEnd(28)} failed: ${(e as Error).message}`);
    }
  }
  for (const [what, xs] of Object.entries(ms)) {
    console.log(
      `${what.padEnd(9)} median ${quantile(xs, 0.5).toFixed(0).padStart(5)} ms  total ${sum(xs).toFixed(0).padStart(6)} ms  (${xs.length})`,
    );
  }
}

async function cmdFirstAsk(argv: string[]) {
  const [base = 'http://127.0.0.1:9471', out] = argv;
  if (out) fs.mkdirSync(out, { recursive: true });
  const k = kanteClient(base),
    now = benchNow(),
    options = routing();
  const names = [
    'Zürich HB',
    'Bern',
    'Basel SBB',
    'Genève',
    'Lausanne',
    'Luzern',
    'Winterthur',
    'Zürich Oerlikon',
    'Zürich Stadelhofen',
    'St. Gallen',
    'Olten',
    'Biel/Bienne',
    'Zug',
    'Fribourg/Freiburg',
    'Lugano',
    'Chur',
    'Thun',
    'Aarau',
    'Baden',
    'Zürich Hardbrücke',
  ];
  const stations: { name: string; id: string; ll: LngLat }[] = [];
  for (const n of names) {
    const h = (await k.search({ q: n, limit: 1 })).results[0];
    if (h?.pos && h.id.startsWith('st:')) stations.push({ name: n, id: h.id, ll: ll(h.pos) as LngLat });
  }
  const aside = ([lon, lat]: LngLat): LngLat => [
    lon + 42 / (111320 * Math.cos((lat * Math.PI) / 180)),
    lat + 42 / 111320,
  ];
  for (const [label, start] of [
    ['station point', (s: (typeof stations)[0]) => s.ll],
    ['60 m away', (s: (typeof stations)[0]) => aside(s.ll)],
  ] as const) {
    const server: number[] = [];
    for (const [i, s] of stations.entries()) {
      const to = stations[(i + 7) % stations.length];
      let dur = NaN;
      const r = await k.plan(
        planReq(start(s), to.ll, now, { id: to.id, options }),
        timingOpt((d) => (dur = d)),
      );
      server.push(dur);
      if (out) keepPlan(`${out}/${label.replace(/ /g, '-')}-${i}.bin`, r);
    }
    console.log(
      `${label.padEnd(14)} ${server.length} first plans: engine median ${quantile(server, 0.5).toFixed(0)} ms, ` +
        `mean ${mean(server).toFixed(0)} ms, p90 ${quantile(server, 0.9).toFixed(0)} ms`,
    );
  }
}

function cmdPlatformsPass(argv: string[]) {
  const passes = Number(argv[0]) || 200,
    pack = unpackPlatforms(packPlatforms(loadPlatforms(path.join(ROOT, 'data/stops/platforms.js'))))!;
  const mapOf = (p: PlatformPack) => {
    const MODES: Record<string, PlatformStop['mode']> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
    const keys = new Map<string, string>(),
      out = new Map<string, PlatformStop>();
    for (let s = 0; s < p.uic.length; s++) {
      const edges: PlatformEdge[] = [];
      for (let e = p.first[s]; e < p.first[s + 1]; e++) {
        const ref = p.refNames[p.ref[e]];
        edges.push({
          ref,
          key: ensure(keys, ref, () => platformKey(ref)),
          bearing: p.bearing[e] < 0 ? null : p.bearing[e],
          level: p.level.get(e) ?? null,
          ll: [p.x[e] / 1e5, p.y[e] / 1e5],
        });
      }
      out.set(String(p.uic[s]), { name: stopName(p, s), mode: MODES[stopMode(p, s)] || 'bus', edges });
    }
    return out;
  };
  const here = { lat: 46.9489, lon: 7.4391 },
    dLat = 601 / 111320,
    round = (v: number) => +v.toFixed(2);
  const pass = (stops: Iterable<[string, PlatformStop]>) => {
    let found = 0;
    for (const [, st] of stops) {
      let best = Infinity;
      for (const e of st.edges)
        if (e.ll[1] >= here.lat - dLat && e.ll[1] <= here.lat + dLat)
          best = Math.min(best, metres(here, { lat: e.ll[1], lon: e.ll[0] }));
      if (best <= 600) found++;
    }
    return found;
  };
  const ms = (f: () => unknown) => {
    const t = performance.now();
    f();
    return performance.now() - t;
  };
  const made: Record<string, Iterable<[string, PlatformStop]>> = {};
  const kinds: [string, () => Iterable<[string, PlatformStop]>][] = [
    ['Map (before)', () => mapOf(pack)],
    [
      'PlatformIndex',
      () => {
        const i = new PlatformIndex();
        i.load(pack);
        return i;
      },
    ],
  ];
  for (const [name, make] of kinds) {
    let found = 0;
    const madeMs = ms(() => (made[name] = make())),
      firstPassMs = ms(() => (found = pass(made[name])));
    console.log(JSON.stringify({ name, madeMs: round(madeMs), firstPassMs: round(firstPassMs), found }));
  }
  const later: Record<string, number[]> = Object.fromEntries(kinds.map(([n]) => [n, []]));
  for (let i = 0; i < passes; i++) for (const [n] of kinds) later[n].push(ms(() => pass(made[n])));
  for (const [n] of kinds)
    console.log(
      JSON.stringify({ name: n, passMs: round(quantile(later[n], 0.5)), minMs: round(Math.min(...later[n])) }),
    );
}

async function cmdStationRoute(argv: string[]) {
  const { withRules } = await import('../../apps/web/tests/test-util.mts');
  withRules();
  await (await import('../../apps/web/src/rules.ts')).loadRules();
  const srMod = await import(
    process.env.SRC ? pathToFileURL(process.env.SRC).href : '../../apps/web/src/station-route.ts'
  );
  const SR = srMod.StationRoute as typeof import('../../apps/web/src/station-route.ts').StationRoute;
  const g = globalThis as unknown as { window: typeof globalThis; STATION3D?: Record<string, StationModel> };
  g.window = globalThis;
  const files = fs
    .readdirSync(path.join(ROOT, 'data/stations3d'))
    .filter((f) => f.endsWith('.js') && !f.includes('solid') && !f.startsWith('_') && f !== 'index.js');
  const hashes: Record<string, string> = {};
  for (const f of files) {
    const before = new Set(Object.keys(g.STATION3D || {}));
    vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'data/stations3d', f), 'utf8'), { filename: f });
    const key = Object.keys(g.STATION3D || {}).find((k) => !before.has(k));
    if (!key) continue;
    const m = g.STATION3D![key],
      stops = (m.stops || []).filter((s) => s.ref != null).slice(0, 25);
    const ents = (m.entrances || [])
      .map((e) => e.name)
      .filter((x) => x != null)
      .slice(0, 6);
    const stop = (s: StationStop): StationRouteEndpoint => ({ stop: { uic: s.uic, ref: s.ref } }),
      answers: unknown[] = [],
      times: number[] = [];
    if (process.env.WARM) SR.warm(m, { date: '2026-12-10' });
    const go = (a: StationRouteEndpoint, b: StationRouteEndpoint, prefs: Parameters<typeof SR.route>[3]) => {
      const t = performance.now();
      answers.push(SR.route(m, a, b, prefs));
      times.push(performance.now() - t);
    };
    for (let i = 0; i < stops.length; i++)
      for (let j = 0; j < stops.length; j += 3) if (i !== j) go(stop(stops[i]), stop(stops[j]), { date: '2026-12-10' });
    for (const s of stops.slice(0, 10))
      for (const e of ents.slice(0, 3)) {
        answers.push(
          SR.sectorTimes(m, stop(s), { entrance: e }, { date: '2026-12-10' }),
          SR.why(m, stop(s), { entrance: e }, { stepFree: true, date: '2026-12-20' }),
        );
      }
    for (const s of stops.slice(0, 8))
      for (const e of ents) {
        go(stop(s), { entrance: e }, { date: '2026-12-20' });
        go({ entrance: e }, stop(s), { wheelchair: true, date: '2026-12-10' });
      }
    hashes[key] = sha1(JSON.stringify(answers));
    const first = (times[0] ?? 0).toFixed(1).padStart(6),
      more = sum(times.slice(1)).toFixed(0).padStart(5);
    console.log(
      `${key.padEnd(16)} first ${first} ms   ${times.length - 1} more ${more} ms   ${hashes[key].slice(0, 12)}`,
    );
  }
  if (argv[0]) fs.writeFileSync(argv[0], JSON.stringify(hashes));
}

await runCmd(
  {
    boards: cmdBoards,
    latency: cmdLatency,
    plans: cmdPlans,
    'first-ask': cmdFirstAsk,
    'platforms-pass': cmdPlatformsPass,
    'station-route': cmdStationRoute,
  },
  'usage: node tools/perf/kante.mts <boards|latency|plans|first-ask|platforms-pass|station-route> [args...]',
  2,
);
