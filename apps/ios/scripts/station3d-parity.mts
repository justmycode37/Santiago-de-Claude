// Asks the web app's own code (apps/web/src/station-route.ts, apps/web/src/train-layout.ts, apps/web/src/train-formation.ts, apps/web/src/indoorloc.ts, apps/web/src/signloc.ts) about real stations and
// writes the answers to apps/ios/SantiagoTests/Station3DParityData.swift; Station3DParityTests holds the Swift port to them.
// Run from the repository root after a change to those files: node apps/ios/scripts/station3d-parity.mts
// PER=20 OUT=/tmp/big.json writes a larger set as plain JSON.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import vm from 'node:vm';
import { create } from '@bufbuild/protobuf';
import { FormationSchema } from '../../web/src/gen/kante/v1/engine_pb.js';
import { INDOORLOC } from '../../web/src/indoorloc.ts';
import { SIGNLOC } from '../../web/src/signloc.ts';
import { StationRoute as SR, loadRailLayout, stationJourneyRoute } from '../../web/src/station-route.ts';
import { doorsOf, layoutAtStop, layoutTrain, planCoach, planNearestDoor } from '../../web/src/train-layout.ts';

import { loadRules } from '../../web/src/rules.ts';
import { withRules } from '../../web/tests/test-util.mts';

withRules();
await loadRules();
const PER = Number(process.env.PER ?? 5),
  KEYS = ['bern', 'zurich', 'basel', 'luzern', 'lausanne', 'geneve', 'wankdorf', 'aarau'];
const ctx: any = { window: {} };
vm.createContext(ctx);
let seed = 11;
const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff;
const pick = <T,>(a: T[]): T => a[Math.floor(rnd() * a.length)],
  r2 = (n: number) => Math.round(n * 100) / 100,
  xy = (p: number[]) => [r2(p[0]), r2(p[1])];
const model = (key: string) => (
  ctx.window.STATION3D?.[key] || vm.runInContext(readFileSync(`data/stations3d/${key}.js`, 'utf8'), ctx),
  ctx.window.STATION3D[key]
);
const platforms = (m: any): string[] => [...new Set<string>(m.sectors.map((s: any) => s.ref))];
const names = (m: any, ref: string): string[] =>
  [...new Set<string>(m.sectors.filter((s: any) => s.ref === ref).map((s: any) => s.name))].sort();

// ---- walks ----
const point = (m: any): any => {
  const k = rnd(),
    stops = m.stops.filter((s: any) => s.ref);
  if (k < 0.6) {
    const s = pick<any>(stops),
      of = names(m, s.ref);
    return { stop: { uic: s.uic, ref: s.ref, ...(of.length && rnd() < 0.4 ? { sector: pick(of) } : {}) } };
  }
  if (k < 0.8 && m.entrances.length) return { entrance: pick<any>(m.entrances).name };
  const n = pick<any>(m.graph.nodes);
  return {
    xy: [r2(n[0] + rnd() * 16 - 8), r2(n[1] + rnd() * 16 - 8)],
    ...(rnd() < 0.5 ? { level: Math.round(n[2]) } : {}),
  };
};
const walks = KEYS.flatMap((key) =>
  Array.from({ length: PER }, () => {
    const m = model(key),
      from = point(m),
      to = point(m),
      prefs: any = { date: pick(['2026-12-08', '2027-02-01']) };
    for (const p of ['stepFree', 'fewerStairs', 'noEscalators', 'wheelchair']) if (rnd() < 0.2) prefs[p] = true;
    const r = SR.route(m, from, to, prefs);
    return {
      key,
      from,
      to,
      prefs,
      r: r && {
        s: r.seconds,
        m: r.length,
        n: r.nodes.length,
        steps: r.steps.map((s) => `${s.kind} ${s.len} ${s.seconds} ${s.text}`),
        notice: r.notice ?? null,
      },
    };
  }),
);

// ---- trains along the platforms ----
const coach = (i: number, sectors: string[], kind = 'coach', len = 26.8): any => ({
  pos: i + 1,
  number: i + 1,
  sectors,
  cls: 2,
  kind,
  len,
  id: 'c' + i,
  closed: false,
  declassed: false,
  wheelchair: false,
  bike: false,
  stroller: false,
  family: false,
  business: false,
  lowFloor: false,
  goesTo: null,
  reaches: null,
});
const shape = (L: any) =>
  L && {
    side: xy(L.side),
    level: L.level,
    guessed: L.guessed,
    approx: !!L.approx,
    narrow: !!L.narrow,
    secs: L.sectors.map((s: any) => [s.name, r2(s.s0), r2(s.s1)]),
    cars: L.cars.map((c: any) => [c.idx, r2(c.s0), r2(c.s1), ...xy(c.a), +c.noseA, +c.noseB]),
    doors: L.cars.slice(0, 2).flatMap((c: any) => doorsOf(L, c.idx).map((d) => [r2(d.s), ...xy(d.xy), d.sector])),
  };
const trains = KEYS.flatMap((key) => {
  const m = model(key),
    refs = platforms(m);
  return (PER > 5 ? refs : refs.filter((_, i) => i % 4 === 0)).map((ref) => {
    const of = names(m, ref),
      n = 3 + Math.floor(rnd() * 10),
      back = rnd() < 0.5;
    const secs = Array.from({ length: n }, (_, i) => of[Math.floor(((back ? n - 1 - i : i) * of.length) / n)]);
    const around = xy(pick<any>(m.graph.nodes));
    return {
      key,
      ref,
      secs,
      around,
      train: shape(
        layoutTrain(m, ref, {
          coaches: secs.map((s, i) => coach(i, [s], i ? 'coach' : 'loco', i ? 26.8 : 18.5)),
          sectors: [],
        }),
      ),
      fill: shape(layoutTrain(m, ref, { coaches: null, sectors: of.slice(0, 2) })),
      near: shape(layoutTrain(m, ref, { coaches: null, sectors: of, around, maxLen: 106 })),
    };
  });
});
const approx = KEYS.flatMap((key) => {
  const m = model(key),
    has = new Set(platforms(m).map(SR.platformKey));
  return m.stops
    .filter((s: any) => s.mode === 'train' && !has.has(SR.platformKey(s.ref)))
    .slice(0, 3)
    .map((s: any) => ({
      key,
      ref: s.ref,
      train: shape(layoutTrain(m, s.ref, { coaches: null, sectors: [], approx: true })),
    }));
});
const stops = KEYS.flatMap((key) => {
  const m = model(key);
  return m.stops
    .filter((s: any) => s.mode === 'tram' || s.mode === 'bus')
    .slice(0, PER)
    .map((s: any) => {
      const heading = Math.floor(rnd() * 360);
      return {
        key,
        uic: s.uic,
        ref: s.ref ?? '',
        at: xy(s.xy),
        kind: s.mode,
        heading,
        train: shape(layoutAtStop(m, s.mode, { uic: s.uic, ref: s.ref ?? '', ll: SR.toLngLat(m, s.xy), heading })),
      };
    });
});

// ---- coaches: a formation of n coaches over the sectors at each stop, turned round at the second ----
const vehicles = (f: any) =>
  create(FormationSchema, {
    vehicles: Array.from({ length: f.n }, (_, i) => ({
      position: i + 1,
      number: i || undefined,
      evn: f.id + i,
      typeCode: i ? 'IC2000' : 'Re460',
      lengthM: i ? 26.8 : 18.5,
      seatsFirst: i && i < f.first ? 60 : 0,
      seatsSecond: i >= Math.max(1, f.first) ? 110 : 0,
      stops: f.stops.map(([uic, s]: any, k: number) => ({
        uic,
        sectors: s[Math.min(s.length - 1, Math.floor(((k ? f.n - 1 - i : i) * s.length) / f.n))],
      })),
    })),
  });
const UIC: Record<string, string> = {
  bern: '8507000',
  zurich: '8503000',
  basel: '8500010',
  luzern: '8505000',
  lausanne: '8501120',
  geneve: '8501008',
};
const end = (key: string, ref: string, walk: any) => ({
  uic: UIC[key],
  ref,
  sectors: '',
  name: key,
  key,
  walk,
  ll: null,
  heading: null,
});
const endPlan = (e: any) => e && { idx: e.idx, s: e.seconds, at: e.door ? r2(e.door.s) : null };
const said = (p: any) =>
  p && {
    coach: p.coachId,
    missing: p.missing,
    weighed: p.weighed,
    nearest: p.nearest ?? null,
    board: endPlan(p.board),
    alight: endPlan(p.alight),
  };
const rides: any[] = [];
const cities = Object.keys(UIC);
for (let i = 0; i < (PER > 5 ? 30 : 8); i++) {
  const [a, b, c] = [cities[i % 6], cities[(i + 1 + Math.floor(rnd() * 5)) % 6], cities[(i + 2) % 6]].map((k) => ({
    k,
    m: model(k),
  }));
  const refs = [a, b, b, c].map(({ m }) => pick(platforms(m))),
    way = (m: any) => (m.entrances.length ? { entrance: pick<any>(m.entrances).name } : { xy: [0, 0] });
  const trains = [
    [a, refs[0], b, refs[1]],
    [b, refs[2], c, refs[3]],
  ].map(([p, pr, q, qr]: any, k) => ({
    n: 5 + Math.floor(rnd() * 5),
    first: k + 2,
    id: `t${k}v`,
    stops: [
      [UIC[p.k], names(p.m, pr)],
      [UIC[q.k], names(q.m, qr)],
    ],
  }));
  const ride = (k: number, board: any, alight: any): any => ({
    id: `r${i}.${k}`,
    mode: 'train',
    role: 'board',
    through: true,
    publicTrip: true,
    number: String(1000 * k + i),
    operator: 'SBB',
    category: 'IC',
    line: 'IC1',
    headsign: '',
    date: '2026-11-24',
    dep: null,
    board,
    alight,
    uic: board.uic,
    ref: board.ref,
    sectors: '',
  });
  const wayIn = way(a.m),
    wayOut = way(c.m);
  const one = ride(1, end(a.k, refs[0], wayIn), end(b.k, refs[1], { stop: { uic: UIC[b.k], ref: refs[2] } }));
  const two = ride(2, end(b.k, refs[2], { stop: { uic: UIC[b.k], ref: refs[1] } }), end(c.k, refs[3], wayOut));
  const cls = pick([1, 2]) as 1 | 2,
    prefs: any = { date: '2026-12-08', ...(rnd() < 0.3 ? { stepFree: true } : {}) };
  const ask: any = {
    cls,
    prefs,
    router: () => SR,
    loadModel: async (k: string) => model(k),
    engine: { base: 'x', formation: async (_e: string, _d: string, t: string) => vehicles(trains[Number(t[0]) - 1]) },
  };
  const solo = await planCoach({ ...one, id: one.id + 's' }, ask),
    chain = [one, two];
  const both = await Promise.all(chain.map((t) => planCoach({ ...t, chain }, ask)));
  // (a train nobody can reach has a plan that says so; without any plan its coaches were never looked at)
  if (![solo, ...both].every(Boolean)) throw new Error(`Ride ${i}: no plan, was its formation refused?`);
  const near = await planNearestDoor({ ...one, id: one.id + 'n' }, ask, names(a.m, refs[0]).slice(0, 2), null),
    arrival = SR.route(a.m, wayIn as any, { stop: { uic: UIC[a.k], ref: refs[0] } }, prefs)?.points.at(-1);
  const at = arrival && xy(arrival),
    byArrival = await planNearestDoor({ ...one, id: one.id + 'a' }, ask, [], (at ?? null) as any);
  rides.push({
    keys: [a.k, b.k, c.k],
    refs,
    wayIn,
    wayOut,
    trains,
    cls,
    stepFree: !!prefs.stepFree,
    solo: said(solo),
    chain: both.map(said),
    near: said(near),
    at: at ?? null,
    arrival: said(byArrival),
  });
}

if (!rides.some((r) => r.solo.coach && r.chain.every((p: any) => p.coach))) throw new Error('No ride has a coach');

// ---- stations with only a layout ----
(globalThis as any).window = ctx.window;
const packs: Record<string, any> = {};
globalThis.fetch = (async (u: any) => {
  const uic = String(u).match(/(85\d{5})\.json$/)![1],
    pack = (packs[uic.slice(0, 5)] ??= JSON.parse(
      readFileSync(`data/stations3d/layouts/${uic.slice(0, 5)}.json`, 'utf8'),
    ));
  return new Response(JSON.stringify(pack));
}) as typeof fetch;
vm.runInContext(readFileSync('data/stations3d/layouts/index.js', 'utf8'), ctx);
const ids: string[] = ctx.window.STATION_LAYOUT_IDS,
  layouts: any[] = [];
for (const uic of ids.filter((_, i) => i % (PER > 5 ? 8 : 200) === 3)) {
  const key = 'rail-' + uic;
  await loadRailLayout(key);
  const m = ctx.window.STATION3D[key],
    s = ctx.window.STATION3D_SOLID[key],
    [w, so, e, n] = m.bbox;
  const at = (x: number, y: number) => SR.toLngLat(m, [x, y]).map((v: number) => Math.round(v * 1e6) / 1e6);
  const coords = [
    [w - 60, so - 40],
    [w + (e - w) * 0.3, so + (n - so) * 0.4],
    [w + (e - w) * 0.31, so + (n - so) * 0.4],
    [w + (e - w) * 0.6, n - 2],
    [e + 80, n + 60],
  ].map(([x, y]) => at(x, y));
  const walk: any = {
    boarding: rnd() < 0.5,
    walks: [
      {
        coords,
        levels: [0, 0, -1, -1, 0],
        steps: null,
        dist: null,
        dirs: [
          { kind: 'depart', text: 'Walk along the street', coords: coords.slice(0, 2) },
          {
            kind: 'stairs-down',
            text: 'Take the stairs down',
            connector: 'stairs',
            from: 0,
            to: -1,
            coords: coords.slice(1, 3),
          },
        ],
      },
    ],
  };
  const r = stationJourneyRoute(m, walk);
  const z = (a: any[], f: (x: any) => number) => r2(a.reduce((t, x) => t + (f(x) || 0), 0));
  layouts.push({
    uic,
    name: m.name,
    note: m.layoutNote,
    by: m.attribution,
    levels: m.levels.map((l: any) => l.id).sort((a: number, b: number) => a - b),
    n: [
      s.slabs.length,
      s.walls.length,
      s.labels.length,
      s.tracks.length,
      s.connectors.length,
      s.rooms.length,
      s.shell.length,
    ],
    z: [
      z(s.slabs, (x) => x.z),
      z(s.tracks, (x) => x.z),
      z(s.shell, (x) => x.top + x.base),
      z(s.connectors, (x) => (x.zs ? x.zs[0] : x.pts[0][2] + (x.steps ?? 0))),
    ],
    walk: { coords, boarding: walk.boarding },
    r: r && {
      s: Math.round(r.seconds),
      m: Math.round(r.length),
      steps: r.steps.map((x) => `${x.kind} ${x.from}-${x.to} ${Math.round(x.len)} ${Math.round(x.seconds)} ${x.text}`),
    },
  });
}

// ---- where you are: simulated walks (tools/sim_indoorloc.cts) through the filter, with the same random numbers ----
const bern = model('bern'),
  floors: number[] = bern.levels.map((l: any) => l.id).sort((a: number, b: number) => a - b),
  M = new INDOORLOC.Model(bern, { date: '2026-12-08' }),
  tmp = mkdtempSync(`${tmpdir()}/indoor-`);
const indoor = [
  'rbs-baro',
  'lift-nobaro',
  'change-baro',
  'lost-sign',
  ...(PER > 5 ? ['p7-baro', 'bus-nobaro', 'pocket', 'magnetic', 'stress-baro'] : []),
].map((id) => {
  execFileSync('node', ['tools/sim_indoorloc.cts', '--only', id, '--seeds', '1', '--export', `${tmp}/${id}.json`], {
    stdio: 'ignore',
  });
  const log = JSON.parse(readFileSync(`${tmp}/${id}.json`, 'utf8')),
    f: any = new INDOORLOC.Filter(M, { seed: 5 }),
    out: any[] = [],
    events: any[] = [];
  const p = log.meta.prior,
    prior = p && { li: floors.indexOf(p.level), x: r2(p.x), y: r2(p.y), r: p.r };
  if (prior) f.prior({ level: p.level, x: prior.x, y: prior.y, r: p.r });
  else if (id === 'lost-sign') f.init({});
  let next = 10;
  for (const [t, type, d] of log.events) {
    if (type === 'truth') continue;
    if (type === 'step') d.heading = d.heading == null ? null : r2(d.heading);
    if (type === 'pressure') d.hPa = Math.round(d.hPa * 1e4) / 1e4;
    const [x, y] = type === 'gps' ? xy(M.fromLngLat(d.lon, d.lat)) : [];
    if (type === 'gps') {
      [d.lon, d.lat] = M.toLngLat(x, y);
      d.acc = r2(d.acc);
    }
    events.push(
      type === 'step'
        ? [t, 's', d.heading]
        : type === 'pressure'
          ? [t, 'p', d.hPa]
          : type === 'gps'
            ? [t, 'g', x, y, d.acc]
            : type === 'sign'
              ? [t, 'l', d.text]
              : [t, 't'],
    );
    if (type === 'tick') f.tick(t);
    else if (type === 'sign') SIGNLOC.apply(f, SIGNLOC.match(d.text, M), t);
    else f[type]({ t, ...d });
    if (t >= next && f.initialised) {
      next = t + 10;
      const e = f.estimate();
      out.push([t, e.level, r2(e.x), r2(e.y), r2(e.levelProb), r2(e.sigma), +e.confident]);
    }
  }
  return { id, prior, events, out };
});
const signs = [
  'Gleis 7 Sektor B',
  'Gleise 1–13 →',
  'Gl. 21-24',
  'Voie 3 secteurs A-C',
  'Kante U',
  '9 C',
  'Ausgang Bahnhofplatz',
  'Bahnhofpassage',
  'Weile Passage',
  'Welle',
  'RBS',
  'Toiletten',
  'Quai 12/13',
  'binari 2 e 3',
  'Coop',
  'Starbucks Coffee',
  'GLEIS 1O',
  'Sektor D',
  'Ausgang ↑ Gleise 5 6 7 8',
  ...bern.areas.filter((_: any, i: number) => i % 25 === 0).map((a: any) => a.name),
]
  .filter(Boolean)
  .map((text) => {
    const m: any = SIGNLOC.match(text, M);
    return {
      text,
      explain: m.explain,
      obs: m.observations.map((o: any) => [
        o.kind,
        r2(o.strength),
        o.candidates.length,
        ...(o.candidates[0]
          ? [r2(o.candidates[0].x), r2(o.candidates[0].y), o.candidates[0].li, o.candidates[0].sigma]
          : []),
      ]),
    };
  });

const json = JSON.stringify({ walks, trains, approx, stops, rides, layouts, indoor, signs });
if (process.env.OUT) writeFileSync(process.env.OUT, json);
else
  writeFileSync(
    'apps/ios/SantiagoTests/Station3DParityData.swift',
    `// Generated by apps/ios/scripts/station3d-parity.mts from the web app's code. Do not edit.
// LOGIC_TEST
enum Station3DParityData {
    static let json = #"""
${json}
"""#
}
`,
  );
console.log(
  walks.length,
  'walks,',
  trains.length + approx.length + stops.length,
  'trains,',
  rides.length,
  'rides,',
  layouts.length,
  'layouts,',
  indoor.length,
  'indoor walks,',
  signs.length,
  'signs,',
  json.length,
  'bytes',
);
process.exit(0);
