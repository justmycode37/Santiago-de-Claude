// Kante engine and routing benchmarks.
//   node tools/perf/kante.mts <boards|latency|plans|first-ask|platforms-pass|station-route> [args...]
// Note: `boards` requires `--experimental-test-module-mocks`.
import { create, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError, type CallOptions } from '@connectrpc/connect';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { gunzipSync } from 'node:zlib';
import { PlanResponseSchema } from '../../src/gen/kante/v1/engine_pb.js';
import { coord, Hills, ll, Stairs, type PlanResponse } from '../../src/kante-api.ts';
import { PlatformIndex, type PlatformEdge, type PlatformStop } from '../../src/platform-index.ts';
import { packPlatforms, stopMode, stopName, unpackPlatforms, type PlatformPack } from '../../src/platform-pack.ts';
import type { StationRouteEndpoint } from '../../src/station-route.ts';
import { platformKey } from '../../src/util.ts';
import { kanteClient } from '../lib.mts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const pct = (xs: number[], p: number) =>
  xs.slice().sort((a, b) => a - b)[Math.min(xs.length - 1, Math.floor(p * xs.length))] ?? NaN;
const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / xs.length;
const benchNow = () => Math.floor((process.env.KANTE_BENCH_AT ? Date.parse(process.env.KANTE_BENCH_AT) : Date.now()) / 1000);
const routing = (stairs = Stairs.OK) => ({
  walkSpeed: 1.306, stairs, escalators: true, wheelchair: false,
  hills: Hills.NORMAL, flatterChanges: true, transferMarginS: 0, maxWalkMin: 20,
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
  const { mock } = await import('node:test');
  const [url = 'http://127.0.0.1:8080', sample = '40'] = argv;
  const k = kanteClient(url);
  const TIMES = ['2026-12-14T08:00:00+01:00', '2026-12-14T22:30:00+01:00', '2026-12-15T01:30:00+01:00'];
  let at = 0;
  let oneCall = false;
  let calls = 0;
  let quayCalls = 0;
  const KANTE = {
    stationIdOf: (uic: string | number) => {
      const n = Number(uic);
      return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null;
    },
    failure: (e: unknown) => (ConnectError.from(e).code === Code.InvalidArgument ? 'refused' : 'down'),
    has: (f: string) => oneCall && f === 'departures-top-up',
    departures: (req: Parameters<typeof k.departures>[0]) => {
      calls++;
      if (req.at?.case === 'quay') quayCalls++;
      return k.departures({ ...req, time: at });
    },
  };
  mock.module(new URL('../../src/engine.ts', import.meta.url).href, { exports: { KANTE } });
  mock.module(new URL('../../src/now.ts', import.meta.url).href, { exports: { nowS: () => at, nowMs: () => at * 1000 } });
  type BoardMod = { KANTE_BOARD: { load(uic: string, stop: PlatformStop, edge?: number | null): Promise<unknown[]> } };
  const { KANTE_BOARD } = (await import(new URL('../../src/engine-departures.ts', import.meta.url).href)) as BoardMod;
  const file = fs.readdirSync('dist').find((f) => /^platforms-.*\.bin$/.test(f));
  if (!file) throw new Error('no dist/platforms-*.bin: run npm run build');
  const pack = unpackPlatforms(new Uint8Array(gunzipSync(fs.readFileSync(`dist/${file}`))));
  if (!pack) throw new Error(`cannot read dist/${file}`);
  const PLATFORMS = new PlatformIndex();
  PLATFORMS.load(pack);
  const named = ['Bern', 'Bern Wankdorf', 'Zürich HB', 'Gümligen', 'Bern, Zytglogge', 'Zürich, Central'];
  const all = [...PLATFORMS].filter(([id]) => KANTE.stationIdOf(id));
  const stops: [string, PlatformStop][] = named
    .map((n) => all.find(([, s]) => s.name === n))
    .filter((x): x is [string, PlatformStop] => !!x);
  const rest = all.filter(([, s]) => s.edges.length > 1 && !named.includes(s.name));
  for (let i = 0; i < Number(sample); i++) stops.push(rest[Math.floor((i * 7919) % rest.length)]);
  let boards = 0;
  let differ = 0;
  let topped = 0;
  const per = { one: { calls: 0, quays: 0 }, two: { calls: 0, quays: 0 } };
  for (const t of TIMES) {
    at = Math.floor(Date.parse(t) / 1000);
    for (const [id, st] of stops) {
      for (const edge of [null, ...st.edges.map((_, i) => i)]) {
        const board = async (one: boolean) => {
          oneCall = one;
          calls = 0;
          quayCalls = 0;
          const b = JSON.stringify(await KANTE_BOARD.load(id, st, edge));
          const p = per[one ? 'one' : 'two'];
          p.calls += calls;
          p.quays += quayCalls;
          return [b, quayCalls] as const;
        };
        const [two, asked] = await board(false);
        const [one] = await board(true);
        boards++;
        if (asked) topped++;
        if (one !== two) {
          differ++;
          console.log(`DIFFERENT: ${st.name} (${id}) edge ${edge ?? 'whole'} at ${t}`);
        }
      }
    }
  }
  const lead = stops.slice(0, named.length).map(([, s]) => s.name).join(', ');
  console.log(
    `${stops.length} stops (${lead} and ${stops.length - named.length} more), ${TIMES.length} times: `
    + `${boards} boards, ${topped} with quays asked by themselves the old way`,
  );
  console.log(`calls: old way ${per.two.calls} (${per.two.quays} for quays), one call ${per.one.calls} (${per.one.quays} for quays)`);
  console.log(differ ? `${differ} boards differ` : 'every board the same, byte for byte');
  process.exit(differ ? 1 : 0);
}

async function cmdLatency(argv: string[]) {
  const [base = 'https://kante.omniroute.app', runsArg = '10', only = ''] = argv;
  const runs = Number(runsArg);
  const k = kanteClient(base);
  const now = benchNow();
  const bern: [number, number] = [7.4391, 46.9490];
  const box = { $typeName: 'kante.v1.BBox' as const, southWest: coord([7.40, 46.93]), northEast: coord([7.48, 46.97]) };
  let trip: Promise<{ tripId: string; serviceDate: string }> | null = null;
  const aTrip = () =>
    (trip ??= k.departures({ at: { case: 'station', value: '8507000' }, time: now, limit: 5 }).then((r) => r.departures[0]));
  const planFrom = (from: [number, number], to: [number, number]) => (o: CallOptions) =>
    k.plan({ start: { case: 'from', value: { pos: coord(from) } }, to: { pos: coord(to) }, time: now }, o);
  const calls: [string, (o: CallOptions) => Promise<unknown>][] = [
    ['GetMeta', (o) => k.getMeta({}, o)],
    ['Search "bahnhof"', (o) => k.search({ q: 'bahnhof', near: coord(bern), limit: 10 }, o)],
    ['Search "Zürich HB"', (o) => k.search({ q: 'Zürich HB', near: coord(bern), limit: 10 }, o)],
    ['Search "restaurant"', (o) => k.search({ q: 'restaurant', near: coord(bern), limit: 10 }, o)],
    ['Departures Bern', (o) => k.departures({ at: { case: 'station', value: '8507000' }, time: now, limit: 40 }, o)],
    ['GetTrip', async (o) => {
      const d = await aTrip();
      return k.getTrip({ id: d.tripId, date: d.serviceDate, t: now }, o);
    }],
    ['Vehicles Bern 8 km', (o) => k.vehicles({ bbox: box, t: now }, o)],
    ['Plan Bern → Zürich HB', planFrom(bern, [8.5402, 47.3782])],
    ['Plan Bern → Ostermundigen', planFrom([7.4474, 46.9479], [7.4876, 46.9563])],
    ['Plan Lausanne → St. Gallen', planFrom([6.6291, 46.5167], [9.3700, 47.4232])],
  ];
  for (const [name, fn] of calls.filter(([n]) => n.includes(only))) {
    const ms: number[] = [];
    const took: number[] = [];
    const server: number[] = [];
    const o = timingOpt((d) => server.push(d));
    try {
      await fn(o);
      server.length = 0;
      for (let i = 0; i < runs; i++) {
        const t0 = performance.now();
        const r = (await fn(o)) as { tookMs?: number };
        ms.push(performance.now() - t0);
        if (r && typeof r.tookMs === 'number') took.push(r.tookMs);
      }
      const fmt = (xs: number[], p: number, w: number) => pct(xs, p).toFixed(0).padStart(w);
      const engine = took.length ? `  search median ${fmt(took, 0.5, 4)} ms` : '';
      const own = server.length ? `  server median ${fmt(server, 0.5, 4)} ms p90 ${fmt(server, 0.9, 4)} ms` : '';
      console.log(`${name.padEnd(28)} median ${fmt(ms, 0.5, 5)} ms  p90 ${fmt(ms, 0.9, 5)} ms${own}${engine}`);
    } catch (e) {
      console.log(`${name.padEnd(28)} failed: ${(e as Error).message}`);
    }
  }
}

async function cmdPlans(argv: string[]) {
  const [url = 'http://127.0.0.1:8080', out = 'kante-plans', at = '2026-12-14T08:00:00+01:00'] = argv;
  const k = kanteClient(url);
  const t = Math.floor(Date.parse(at) / 1000);
  fs.mkdirSync(out, { recursive: true });
  const trips: [string, [number, number], [number, number], string?][] = [
    ['bern-zuerichhb', [7.4391, 46.9490], [8.5402, 47.3782], 'st:Parentch:1:sloid:3000'],
    ['bern-ostermundigen', [7.4474, 46.9479], [7.4876, 46.9563]],
    ['lausanne-stgallen', [6.6291, 46.5167], [9.3700, 47.4232]],
    ['zuerich-oerlikon-wiedikon', [8.5440, 47.4111], [8.5180, 47.3713]],
    ['basel-luzern', [7.5890, 47.5596], [8.3093, 47.0502]],
    ['geneve-cornavin-plainpalais', [6.1423, 46.2102], [6.1416, 46.1985]],
    ['wankdorf-bruennen', [7.4643, 46.9628], [7.3763, 46.9439]],
    ['chur-arosa', [9.5297, 46.8538], [9.6793, 46.7833]],
    ['lugano-bellinzona', [8.9468, 46.0037], [9.0236, 46.1956]],
    ['zermatt-brig', [7.7491, 46.0244], [7.9883, 46.3194]],
  ];
  const ms: Record<string, number[]> = { first: [], later: [], again: [], stepfree: [] };
  const timed = async <T,>(what: string, fn: () => Promise<T>) => {
    const t0 = performance.now();
    const r = await fn();
    ms[what].push(performance.now() - t0);
    return r;
  };
  for (let i = 0; i < 3; i++) {
    await k.plan({
      start: { case: 'from', value: { pos: coord([7.6300, 46.7550]) } },
      to: { pos: coord([7.6810, 46.6870]) }, time: t, options: routing(),
    }).catch(() => null);
  }
  for (const [name, a, b, id] of trips) {
    const ask = (stairs = Stairs.OK) => ({
      start: { case: 'from' as const, value: { pos: coord(a) } },
      to: { pos: coord(b), ...(id ? { id } : {}) }, time: t, options: routing(stairs),
    });
    try {
      const first = await timed('first', () => k.plan(ask()));
      keepPlan(`${out}/${name}.bin`, first);
      if (first.later) keepPlan(`${out}/${name}.later.bin`, await timed('later', () => k.plan({ ...ask(), page: first.later })));
      keepPlan(`${out}/${name}.again.bin`, await timed('again', () => k.plan(ask())));
      keepPlan(`${out}/${name}.stepfree.bin`, await timed('stepfree', () => k.plan(ask(Stairs.NEVER))));
      console.log(`${name.padEnd(28)} ${ms.first.at(-1)!.toFixed(0).padStart(5)} ms first, ${first.journeys.length} journeys`);
    } catch (e) {
      console.log(`${name.padEnd(28)} failed: ${(e as Error).message}`);
    }
  }
  for (const [what, xs] of Object.entries(ms)) {
    const tot = xs.reduce((x, y) => x + y, 0).toFixed(0).padStart(6);
    console.log(`${what.padEnd(9)} median ${pct(xs, 0.5).toFixed(0).padStart(5)} ms  total ${tot} ms  (${xs.length})`);
  }
}

async function cmdFirstAsk(argv: string[]) {
  const [base = 'http://127.0.0.1:9471', out] = argv;
  if (out) fs.mkdirSync(out, { recursive: true });
  const k = kanteClient(base);
  const now = benchNow();
  const options = routing();
  const names = [
    'Zürich HB', 'Bern', 'Basel SBB', 'Genève', 'Lausanne', 'Luzern', 'Winterthur', 'Zürich Oerlikon', 'Zürich Stadelhofen', 'St. Gallen',
    'Olten', 'Biel/Bienne', 'Zug', 'Fribourg/Freiburg', 'Lugano', 'Chur', 'Thun', 'Aarau', 'Baden', 'Zürich Hardbrücke',
  ];
  const stations: { name: string; id: string; ll: [number, number] }[] = [];
  for (const n of names) {
    const h = (await k.search({ q: n, limit: 1 })).results[0];
    if (h?.pos && h.id.startsWith('st:')) stations.push({ name: n, id: h.id, ll: ll(h.pos) as [number, number] });
  }
  const aside = ([lon, lat]: [number, number]): [number, number] => [
    lon + 42 / (111320 * Math.cos((lat * Math.PI) / 180)), lat + 42 / 111320,
  ];
  const starts: [string, (s: (typeof stations)[0]) => [number, number]][] = [
    ['station point', (s) => s.ll],
    ['60 m away', (s) => aside(s.ll)],
  ];
  for (const [label, start] of starts) {
    const server: number[] = [];
    for (const [i, s] of stations.entries()) {
      const to = stations[(i + 7) % stations.length];
      let dur = NaN;
      const req = { start: { case: 'from' as const, value: { pos: coord(start(s)) } }, to: { pos: coord(to.ll), id: to.id }, options, time: now };
      const r = await k.plan(req, timingOpt((d) => { dur = d; }));
      server.push(dur);
      if (out) keepPlan(`${out}/${label.replace(/ /g, '-')}-${i}.bin`, r);
    }
    const stats = `engine median ${pct(server, 0.5).toFixed(0)} ms, mean ${mean(server).toFixed(0)} ms, p90 ${pct(server, 0.9).toFixed(0)} ms`;
    console.log(`${label.padEnd(14)} ${server.length} first plans: ${stats}`);
  }
}

function cmdPlatformsPass(argv: string[]) {
  const passes = Number(argv[0]) || 200;
  const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
  vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'platforms.js'), 'utf8'), sandbox);
  const pack = unpackPlatforms(packPlatforms(sandbox.window.PLATFORM_DATA!))!;
  const mapOf = (p: PlatformPack) => {
    const MODES: Record<string, PlatformStop['mode']> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
    const keys = new Map<string, string>();
    const out = new Map<string, PlatformStop>();
    const keyOf = (ref: string) => {
      let v = keys.get(ref);
      if (v == null) keys.set(ref, (v = platformKey(ref)));
      return v;
    };
    for (let s = 0; s < p.uic.length; s++) {
      const edges: PlatformEdge[] = [];
      for (let e = p.first[s]; e < p.first[s + 1]; e++) {
        const ref = p.refNames[p.ref[e]];
        edges.push({
          ref, key: keyOf(ref), bearing: p.bearing[e] < 0 ? null : p.bearing[e],
          level: p.level.get(e) ?? null, ll: [p.x[e] / 1e5, p.y[e] / 1e5],
        });
      }
      out.set(String(p.uic[s]), { name: stopName(p, s), mode: MODES[stopMode(p, s)] || 'bus', edges });
    }
    return out;
  };
  const M_PER_DEG = 111320;
  const here: LngLat = [7.4391, 46.9489];
  const distM = (a: LngLat, b: LngLat) =>
    Math.hypot((a[0] - b[0]) * M_PER_DEG * Math.cos((a[1] * Math.PI) / 180), (a[1] - b[1]) * M_PER_DEG);
  const pass = (stops: Iterable<[string, PlatformStop]>) => {
    const dLat = 601 / M_PER_DEG;
    const lat0 = here[1] - dLat;
    const lat1 = here[1] + dLat;
    let found = 0;
    for (const [, st] of stops) {
      let best = Infinity;
      st.edges.forEach((e) => {
        if (e.ll[1] >= lat0 && e.ll[1] <= lat1) {
          const d = distM(here, e.ll);
          if (d < best) best = d;
        }
      });
      if (best <= 600) found++;
    }
    return found;
  };
  const ms = (f: () => unknown) => {
    const t = performance.now();
    f();
    return performance.now() - t;
  };
  const round = (v: number) => +v.toFixed(2);
  const made: Record<string, Iterable<[string, PlatformStop]>> = {};
  const kinds: [string, () => Iterable<[string, PlatformStop]>][] = [
    ['Map (before)', () => mapOf(pack)],
    ['PlatformIndex', () => {
      const i = new PlatformIndex();
      i.load(pack);
      return i;
    }],
  ];
  for (const [name, make] of kinds) {
    const madeMs = ms(() => { made[name] = make(); });
    let found = 0;
    const firstPassMs = ms(() => { found = pass(made[name]); });
    console.log(JSON.stringify({ name, madeMs: round(madeMs), firstPassMs: round(firstPassMs), found }));
  }
  const later: Record<string, number[]> = Object.fromEntries(kinds.map(([n]) => [n, []]));
  for (let i = 0; i < passes; i++) {
    for (const [n] of kinds) later[n].push(ms(() => pass(made[n])));
  }
  for (const [n] of kinds) {
    console.log(JSON.stringify({ name: n, passMs: round(pct(later[n], 0.5)), minMs: round(Math.min(...later[n])) }));
  }
}

async function cmdStationRoute(argv: string[]) {
  const srMod = await import(process.env.SRC ? path.resolve(process.env.SRC) : '../../src/station-route.ts');
  const SR = srMod.StationRoute as typeof import('../../src/station-route.ts').StationRoute;
  const g = globalThis as unknown as { window: typeof globalThis; STATION3D?: Record<string, StationModel> };
  g.window = globalThis;
  const files = fs
    .readdirSync(path.join(ROOT, 'stations3d'))
    .filter((f) => f.endsWith('.js') && !f.includes('solid') && !f.startsWith('_') && f !== 'index.js');
  const hashes: Record<string, string> = {};
  for (const f of files) {
    const before = new Set(Object.keys(g.STATION3D || {}));
    vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', f), 'utf8'), { filename: f });
    const key = Object.keys(g.STATION3D || {}).find((k) => !before.has(k));
    if (!key) continue;
    const m = g.STATION3D![key];
    const stops = (m.stops || []).filter((s) => s.ref != null).slice(0, 25);
    const ents = (m.entrances || []).map((e) => e.name).filter((x) => x != null).slice(0, 6);
    const stop = (s: StationStop): StationRouteEndpoint => ({ stop: { uic: s.uic, ref: s.ref } });
    const answers: unknown[] = [];
    const times: number[] = [];
    if (process.env.WARM) SR.warm(m, { date: '2026-12-10' });
    const go = (a: StationRouteEndpoint, b: StationRouteEndpoint, prefs: Parameters<typeof SR.route>[3]) => {
      const t = performance.now();
      answers.push(SR.route(m, a, b, prefs));
      times.push(performance.now() - t);
    };
    for (let i = 0; i < stops.length; i++) {
      for (let j = 0; j < stops.length; j += 3) {
        if (i !== j) go(stop(stops[i]), stop(stops[j]), { date: '2026-12-10' });
      }
    }
    for (const s of stops.slice(0, 10)) {
      for (const e of ents.slice(0, 3)) {
        answers.push(SR.sectorTimes(m, stop(s), { entrance: e }, { date: '2026-12-10' }));
        answers.push(SR.why(m, stop(s), { entrance: e }, { stepFree: true, date: '2026-12-20' }));
      }
    }
    for (const s of stops.slice(0, 8)) {
      for (const e of ents) {
        go(stop(s), { entrance: e }, { date: '2026-12-20' });
        go({ entrance: e }, stop(s), { wheelchair: true, date: '2026-12-10' });
      }
    }
    hashes[key] = crypto.createHash('sha1').update(JSON.stringify(answers)).digest('hex');
    const rest = times.slice(1).reduce((a, b) => a + b, 0);
    const firstMs = (times[0] ?? 0).toFixed(1).padStart(6);
    console.log(`${key.padEnd(16)} first ${firstMs} ms   ${times.length - 1} more ${rest.toFixed(0).padStart(5)} ms   ${hashes[key].slice(0, 12)}`);
  }
  if (argv[0]) fs.writeFileSync(argv[0], JSON.stringify(hashes));
}

const CMDS: Record<string, (argv: string[]) => unknown> = {
  boards: cmdBoards, latency: cmdLatency, plans: cmdPlans,
  'first-ask': cmdFirstAsk, 'platforms-pass': cmdPlatformsPass, 'station-route': cmdStationRoute,
};
const [cmd, ...rest] = process.argv.slice(2);
if (!CMDS[cmd]) {
  console.error(`usage: node tools/perf/kante.mts <${Object.keys(CMDS).join('|')}> [args...]`);
  process.exit(2);
}
await CMDS[cmd](rest);
