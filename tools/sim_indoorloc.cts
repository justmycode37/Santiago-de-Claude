#!/usr/bin/env node
// Simulated station walks to test apps/web/src/indoorloc.ts and apps/web/src/signloc.ts.
// Usage: node tools/sim_indoorloc.cts [--key bern] [--seeds 8] [--only ID] [--verbose]
//        [--trace] [--traceseed 1] [--kinds] [--export FILE] [--replay FILE] [--json FILE] [--check] [--legacy-stride]
import type { IndoorEstimateTracking, IndoorLog, IndoorLogEvent, IndoorPrior } from '../apps/web/src/indoorloc.ts';
import type { StationRouteEndpoint, StationRoutePrefs, StationRouteResult } from '../apps/web/src/station-route.ts';
const path = require('path') as typeof import('path'),
  fs = require('fs') as typeof import('fs'),
  ROOT = path.join(__dirname, '..');
const I = require(path.join(ROOT, 'apps/web/src', 'indoorloc.ts'))
  .INDOORLOC as typeof import('../apps/web/src/indoorloc.ts').INDOORLOC;
const S = require(path.join(ROOT, 'apps/web/src', 'signloc.ts'))
  .SIGNLOC as typeof import('../apps/web/src/signloc.ts').SIGNLOC;
const SR = require(path.join(ROOT, 'apps/web/src', 'station-route.ts'))
  .StationRoute as typeof import('../apps/web/src/station-route.ts').StationRoute;
const args = process.argv.slice(2),
  flag = (k: string) => args.includes('--' + k);
const arg = <D extends unknown = undefined>(k: string, d?: D): string | D =>
  args.indexOf('--' + k) >= 0 ? args[args.indexOf('--' + k) + 1] : (d as D);
const KEY = arg('key', 'bern'),
  SEEDS = +arg('seeds', 8),
  ONLY = arg('only', null),
  VERBOSE = flag('verbose'),
  TRACE = flag('trace'),
  legacyStride = flag('legacy-stride'),
  filterOptions = legacyStride ? { stairsStep: null, baroSigma: 1.2 } : {};
Object.assign(globalThis, { window: globalThis });
require(path.join(ROOT, 'data/stations3d', KEY + '.js'));
const RAW = globalThis.STATION3D![KEY],
  M = new I.Model(RAW),
  LEVELS = RAW.levels.map((l) => l.id).sort((a, b) => a - b);
const floorOf = (level: number) =>
  LEVELS.reduce((b, id, i) => (Math.abs(id - level) < Math.abs(LEVELS[b] - level) ? i : b), 0);
interface IndoorRandom {
  (): number;
  gauss(): number;
}
function rng(seed: number): IndoorRandom {
  let s = seed >>> 0 || 0x9e3779b9;
  const next = () => {
    s ^= s << 13;
    s ^= s >>> 17;
    return (s = (s ^ (s << 5)) >>> 0) / 4294967296;
  };
  next.gauss = () => Math.sqrt(-2 * Math.log(next())) * Math.cos(2 * Math.PI * next());
  return next;
}

// The simulated GPS sensor needs to know when a route has gone indoors.
// The live position filter keeps its own graph entirely in Rust.
function nearIndoorEdge(x: number, y: number, li: number) {
  const { nodes, edges } = RAW.graph;
  return edges.some((e) => {
    if (e.outdoor) return false;
    const [[ax, ay, al], [bx, by, bl]] = [nodes[e.a], nodes[e.b]];
    if (floorOf(al) !== li && floorOf(bl) !== li) return false;
    const [dx, dy] = [bx - ax, by - ay],
      length2 = dx * dx + dy * dy,
      t = length2 ? Math.min(1, Math.max(0, ((x - ax) * dx + (y - ay) * dy) / length2)) : 0;
    return Math.hypot(ax + t * dx - x, ay + t * dy - y) <= 8;
  });
}
type Mode = 'walk' | 'stairs' | 'escalator' | 'lift' | 'wait';
type WalkPt = { t: number; x: number; y: number; z: number; li: number; mode: Mode };
type Scenario = {
  id: string;
  name: string;
  from: StationRouteEndpoint;
  to: StationRouteEndpoint;
  routeOpts?: StationRoutePrefs;
  prior?: 'start' | IndoorPrior;
  gps?: boolean;
  baro?: boolean;
  pocket?: boolean;
  magnetic?: boolean;
  rawCompass?: boolean;
  piston?: number[];
  drift?: boolean;
  hvac?: boolean;
  stress?: boolean;
  walkEscalator?: boolean;
  signs?: { at: number; text: string }[];
  particles?: number;
};
type SimEvent =
  | { t: number; type: 'step'; length: number; heading: number | null; headingSigma: number | null }
  | { t: number; type: 'tick' }
  | { t: number; type: 'pressure'; hPa: number }
  | { t: number; type: 'gps'; lon: number; lat: number; acc: number }
  | { t: number; type: 'sign'; text: string };
type RunStats = {
  n: number;
  floorOk: number;
  wrongConfident: number;
  err: number[];
  endErr: number;
  endFloorOk: boolean;
  ms: number;
  nAll: number;
  floorOkAll: number;
  lag: number[];
  endConfident: boolean;
  duration: number;
  legs: string;
};
function timeline(route: StationRouteResult, o: { liftWait: number; walkEscalator?: boolean; stress?: boolean }) {
  const out: WalkPt[] = [],
    pts = route.points,
    eidx = route.edges || [];
  let t = 0,
    inLift = false;
  const push = (x: number, y: number, level: number, mode: Mode, dt = 0) => {
    out.push({ t: +t.toFixed(2), x, y, z: SR.z(RAW, level), li: floorOf(level), mode });
    t += dt;
  };
  for (let i = 0; i + 1 < pts.length; i++) {
    const [ax, ay, al] = pts[i],
      [bx, by, bl] = pts[i + 1],
      kind = eidx[i] >= 0 ? RAW.graph.edges[eidx[i]].kind : 'walk',
      dz = SR.z(RAW, bl) - SR.z(RAW, al);
    if (kind === 'elevator') {
      if (!inLift) for (let k = 0; k < o.liftWait; k++) push(ax, ay, al, 'wait', 1);
      const dur = Math.max(3, Math.abs(dz) / (o.stress ? 1.4 : 1.0));
      for (let k = 0; k < dur; k++) push(ax, ay, al + (bl - al) * (k / dur), 'lift', 1);
      inLift = true;
    } else {
      inLift = false;
      const mode: Mode =
        kind === 'escalator' ? (o.walkEscalator ? 'stairs' : 'escalator') : kind === 'stairs' ? 'stairs' : 'walk';
      const v = mode === 'escalator' ? (o.stress ? 0.62 : 0.5) : mode === 'stairs' ? 0.6 : 1.3;
      const dist = Math.hypot(Math.hypot(bx - ax, by - ay), dz),
        n = Math.max(1, Math.ceil(dist / v / 0.25));
      for (let k = 0; k < n; k++)
        push(ax + (bx - ax) * (k / n), ay + (by - ay) * (k / n), al + (bl - al) * (k / n), mode, dist / v / n);
    }
  }
  push(...pts.at(-1)!, 'walk');
  return out;
}
const startOf = (route: StationRouteResult, r = 40) => ({
  level: LEVELS[floorOf(route.points[0][2])],
  x: route.points[0][0],
  y: route.points[0][1],
  r,
});
function sensors(tl: WalkPt[], sc: Scenario, R: IndoorRandom) {
  const ev: SimEvent[] = [],
    magBias = 12 * R.gauss(),
    scale = 1 + 0.08 * R.gauss();
  const p0 = 965 + 3 * R.gauss(),
    phoneBias = 0.4 * R.gauss(),
    levelErr = LEVELS.map(() => (sc.stress ? R() * 2 - 1 : 0));
  let stepAcc = 0,
    lastT = 0,
    lp = 0;
  for (let i = 1; i < tl.length; i++) {
    const a = tl[i - 1],
      b = tl[i],
      dt = b.t - a.t;
    if (b.mode === 'walk' || b.mode === 'stairs') {
      // A step counter records each tread, even when the phone still estimates a flat-ground stride.
      // The original simulator used horizontal walking strides everywhere, including stairs.
      const stair = !legacyStride && b.mode === 'stairs';
      stepAcc += Math.hypot(b.x - a.x, b.y - a.y, (b.z - a.z) * (stair ? 1 : 0.3));
      const stride = stair ? 0.34 : 0.7;
      while (stepAcc > stride * scale) {
        stepAcc -= stride * scale;
        if (sc.stress && R() < 0.05) continue;
        let heading = ((Math.atan2(b.x - a.x, b.y - a.y) * 180) / Math.PI + 360) % 360;
        const mag = sc.magnetic && Math.sin(b.t / 23) > 0.7 ? 60 * Math.sin(b.t / 3) : 0;
        lp += (mag - lp) * (sc.rawCompass ? 1 : Math.min(1, (dt / 30) * 4));
        heading +=
          magBias + lp + (sc.rawCompass ? 10 : 5) * R.gauss() + (sc.stress && Math.floor(b.t / 60) % 2 === 1 ? 25 : 0);
        const h = sc.pocket ? null : (heading + 360) % 360;
        ev.push({ t: b.t, type: 'step', length: 0.7, heading: h, headingSigma: sc.pocket ? null : 30 });
        if (sc.stress && R() < 0.05) ev.push({ t: b.t + 0.2, type: 'step', length: 0.7, heading: h, headingSigma: 30 });
      }
    }
    if (Math.floor(b.t) > Math.floor(lastT)) {
      const t = Math.floor(b.t);
      ev.push({ t, type: 'tick' });
      if (sc.baro) {
        let hPa =
          p0 +
          phoneBias -
          (b.z + levelErr[b.li]) / 8.78 +
          0.03 * R.gauss() +
          (sc.drift ? (0.5 * t) / 3600 : 0) +
          (sc.hvac && t > tl.at(-1)!.t * 0.4 ? 0.15 : 0);
        for (const t0 of sc.piston || []) if (t >= t0 && t < t0 + 25) hPa += 2.5 * Math.sin((Math.PI * (t - t0)) / 25);
        ev.push({ t, type: 'pressure', hPa });
      }
      if (sc.gps) {
        const outdoor = Math.abs(b.z) < 1 && !nearIndoorEdge(b.x, b.y, b.li);
        if (b.z >= -4 && (outdoor || R() < 0.3)) {
          let acc = outdoor ? 6 + 4 * R() : 25 + 30 * R(),
            ex = acc * 0.7 * R.gauss() + (outdoor ? 0 : 15),
            ey = acc * 0.7 * R.gauss();
          if (sc.stress && !outdoor && R() < 0.1) [acc, ex, ey] = [12, 60 * Math.cos(t), 60 * Math.sin(t)];
          const [lon, lat] = M.toLngLat(b.x + ex, b.y + ey);
          ev.push({ t, type: 'gps', lon, lat, acc });
        }
      }
      lastT = b.t;
    }
  }
  // What somebody can read there: the signs of the sectors, and the names of places.
  type Sign = { level: number; text?: string; at: XY[] };
  const near = (p: WalkPt, maxD: number, signs: Sign[]) =>
    signs
      .filter((s) => floorOf(s.level) === p.li && s.text)
      .map((s): [number, string] => [Math.min(...s.at.map(([x, y]) => Math.hypot(x - p.x, y - p.y))), s.text!])
      .filter(([d]) => d < maxD)
      .sort((u, v) => u[0] - v[0])[0]?.[1];
  const hung = (RAW.props ?? []).filter((q) => q.kind === 'sector-sign'),
    sectors: Sign[] = hung.length
      ? hung.map((q) => ({ level: q.level, text: `${q.ref}:${q.name}`, at: [q.xy] }))
      : (RAW.sectors ?? []).map((q) => ({
          level: RAW.stops.find((o) => o.ref === q.ref)?.level ?? 0,
          text: `${q.ref}:${q.name}`,
          at: [q.xy],
        })),
    names: Sign[] = [
      ...RAW.areas.filter((a) => a.kind !== 'platform').map((a) => ({ level: a.level, text: a.name, at: a.ring })),
      ...[...RAW.entrances, ...RAW.pois].map((q) => ({ level: q.level, text: q.name, at: [q.xy] })),
    ];
  for (const s of sc.signs || []) {
    const p = tl[Math.min(tl.length - 1, Math.floor(tl.length * s.at))];
    let text: string | null = s.text;
    if (text === 'sector') {
      const hit = near(p, 60, sectors);
      if (hit) {
        const [ref, letters] = hit.split(':');
        const sec =
          sc.stress && R() < 0.33
            ? String.fromCharCode((((letters[0] || 'A').charCodeAt(0) - 64) % 6) + 65)
            : letters[0] || '';
        text = `Gleis ${ref} Sektor ${sec}`;
      } else text = null;
    } else if (text === 'nearest') text = near(p, 30, names) ?? null;
    if (text != null) ev.push({ t: p.t, type: 'sign', text });
  }
  return ev.sort((a, b) => a.t - b.t);
}
function run(sc: Scenario, seed: number): RunStats | null {
  const R = rng(seed * 7919 + 13),
    route = SR.route(RAW, sc.from, sc.to, { date: '2026-11-21', ...sc.routeOpts });
  if (!route) return null;
  const tl = timeline(route, { liftWait: 15, walkEscalator: sc.walkEscalator, stress: sc.stress }),
    ev = sensors(tl, sc, R);
  const f = new I.Filter(M, { particles: sc.particles || 1500, seed, ...filterOptions });
  if (sc.prior) f.prior(sc.prior === 'start' ? startOf(route) : sc.prior);
  else if (!sc.gps) f.init({});
  const changes = tl.filter((p, i) => i && tl[i - 1].li !== p.li).map((p) => p.t);
  const err: number[] = [],
    lag: number[] = [],
    traceSeed = +arg('traceseed', 1),
    t0 = Date.now();
  let n = 0,
    floorOk = 0,
    wrongConfident = 0,
    nAll = 0,
    floorOkAll = 0,
    k = 0,
    lastTrace = -99,
    pending: { t: number; li: number } | null = null;
  for (const p of tl) {
    while (k < ev.length && ev[k].t <= p.t) {
      const e = ev[k++];
      if (e.type === 'tick') f.tick(e.t);
      else if (e.type === 'sign') {
        const mr = S.match(e.text, M);
        if (TRACE && seed === traceSeed) console.log(`    sign t=${e.t.toFixed(0)}: "${e.text}" → ${mr.explain}`);
        S.apply(f, mr, e.t);
      } else (f[e.type] as (x: typeof e) => void)(e);
    }
    if (!f.initialised) continue;
    const est = f.estimate() as IndoorEstimateTracking;
    if (TRACE && seed === traceSeed && Math.floor(p.t) % 10 === 0 && p.t - lastTrace >= 10) {
      lastTrace = p.t;
      const lp = Object.entries(est.levelProbs)
        .sort((a, b) => b[1] - a[1])
        .slice(0, 3)
        .map(([l, v]) => `${l}:${v.toFixed(2)}`)
        .join(' ');
      if (flag('kinds')) {
        const snapshot = f.snapshot()!,
          shut = SR.closures(RAW, M.day).edges,
          edges = RAW.graph.edges.filter((_, i) => !shut.includes(i));
        const kinds: Partial<Record<StationEdgeKind, number>> = {};
        let mx = 0,
          mi = 0,
          ss = 0;
        for (let q = 0; q < snapshot.w.length; q++) {
          ss += snapshot.w[q];
          if (snapshot.w[q] > mx) [mx, mi] = [snapshot.w[q], q];
          const { kind } = edges[snapshot.e[q]];
          if (q % 10 === 0) kinds[kind] = (kinds[kind] || 0) + 1;
        }
        const e = edges[snapshot.e[mi]],
          [a, b] = [RAW.graph.nodes[e.a], RAW.graph.nodes[e.b]],
          t = e.len ? Math.min(1, snapshot.s[mi] / e.len) : 0;
        const pp = { x: a[0] + t * (b[0] - a[0]), y: a[1] + t * (b[1] - a[1]) };
        console.log(
          '      wmax',
          mx.toExponential(2),
          'sum',
          ss.toFixed(3),
          'ess',
          (f.ess || 0).toFixed(0),
          'top at',
          pp.x.toFixed(0),
          pp.y.toFixed(0),
          'edge kind',
          e.kind,
          'bo',
          snapshot.bo[mi].toFixed(1),
        );
        console.log(
          '      particles on',
          JSON.stringify(kinds),
          'e0',
          snapshot.e[0],
          's',
          snapshot.s[0].toFixed(2),
          'len',
          edges[snapshot.e[0]].len.toFixed(2),
          'd',
          snapshot.d[0],
        );
      }
      const dErr = Math.hypot(est.x - p.x, est.y - p.y).toFixed(0);
      console.log(
        `    t=${p.t.toFixed(0).padStart(3)} ${p.mode.padEnd(9)} true L${LEVELS[p.li]} (${p.x.toFixed(0)},${p.y.toFixed(0)})` +
          ` est L${est.level} (${est.x.toFixed(0)},${est.y.toFixed(0)}) err ${dErr}m σ${est.sigma.toFixed(0)} [${lp}]${est.confident ? ' conf' : ''}`,
      );
    }
    [nAll, floorOkAll] = [nAll + 1, floorOkAll + (est.li === p.li ? 1 : 0)];
    if (changes.some((c) => Math.abs(c - p.t) < 0.13)) pending = { t: p.t, li: p.li };
    if (pending && est.li === pending.li) {
      lag.push(p.t - pending.t);
      pending = null;
    } else if (pending && p.li !== pending.li) pending = null;
    if (changes.some((c) => Math.abs(c - p.t) < 6)) continue;
    n++;
    if (est.li === p.li) {
      floorOk++;
      err.push(Math.hypot(est.x - p.x, est.y - p.y));
    } else if (est.confident) wrongConfident++;
  }
  if (arg('export') && seed === 1) {
    const truths: IndoorLogEvent[] = tl
      .filter((p) => Math.abs(p.t - Math.round(p.t / 5) * 5) < 0.13)
      .map((p) => [
        +p.t.toFixed(2),
        'truth',
        { x: +p.x.toFixed(2), y: +p.y.toFixed(2), level: LEVELS[p.li], mode: p.mode },
      ]);
    const events = [...ev.map(({ t, type, ...d }) => [+t.toFixed(2), type, d] as IndoorLogEvent), ...truths].sort(
      (a, b) => a[0] - b[0],
    );
    const meta = {
      v: 1 as const,
      key: KEY,
      scenario: sc.id,
      name: sc.name,
      simulated: true,
      prior: sc.prior === 'start' ? startOf(route) : sc.prior || null,
    };
    fs.writeFileSync(arg('export')!, JSON.stringify({ meta, events } satisfies IndoorLog));
  }
  const est = f.estimate() as IndoorEstimateTracking,
    end = tl.at(-1)!;
  f.close();
  const legs = route.steps
    .filter((st) => st.kind !== 'walk' && st.kind !== 'arrive')
    .map((st) => `${st.kind} ${st.level}→${st.toLevel}`)
    .join(', ');
  return {
    n,
    floorOk,
    wrongConfident,
    err,
    nAll,
    floorOkAll,
    lag,
    ms: Date.now() - t0,
    endFloorOk: est.li === end.li,
    endErr: Math.hypot(est.x - end.x, est.y - end.y),
    endConfident: est.confident,
    duration: end.t,
    legs,
  };
}
const uic = RAW.uics[0],
  P = (ref: string) => ({ stop: { uic, ref } }),
  st = { node: 17 };
const p7c = { stop: { uic, ref: '7', sector: 'C' } },
  busU = { stop: { uic: '8507785', ref: 'U' } };
const mk = (
  id: string,
  name: string,
  from: StationRouteEndpoint,
  to: StationRouteEndpoint,
  o: Partial<Scenario> = {},
): Scenario => ({ id, name, from, to, ...o });
const pair = (
  id: string,
  name: string,
  from: StationRouteEndpoint,
  to: StationRouteEndpoint,
  o: Partial<Scenario>,
  bx: Partial<Scenario> = {},
) => [
  mk(`${id}-baro`, `${name}, baro`, from, to, { ...o, baro: true, ...bx }),
  mk(`${id}-nobaro`, `${name}, no baro`, from, to, o),
];
const scenarios: Scenario[] =
  KEY === 'bern'
    ? [
        ...pair('rbs', 'Bahnhofplatz → RBS 21', st, P('21'), { gps: true }),
        mk('rbs-sign', 'Bahnhofplatz → RBS 21, no baro + sign', st, P('21'), {
          gps: true,
          signs: [{ at: 0.5, text: 'nearest' }],
        }),
        ...pair('p7', 'Bahnhofplatz → platform 7', st, P('7'), { gps: true }),
        ...pair('lift', 'Bahnhofplatz → 21 step-free', st, P('21'), { routeOpts: { stepFree: true }, gps: true }),
        ...pair(
          'change',
          'Platform 7 → 21, prior',
          P('7'),
          P('21'),
          { prior: 'start' },
          { piston: [20, 90], drift: true, hvac: true },
        ),
        ...pair('bus', 'Platform 21 → bus Welle', P('21'), busU, { prior: 'start' }),
        mk('lost-sign', 'Lost → sector + 2 signs', p7c, P('21'), {
          signs: [
            { at: 0.01, text: 'sector' },
            { at: 0.4, text: 'nearest' },
            { at: 0.7, text: 'nearest' },
          ],
        }),
        mk('pocket', 'Pocket (no heading), baro', st, P('21'), { gps: true, baro: true, pocket: true }),
        mk('magnetic', 'Magnetic disturbance (gyro), no baro', st, P('21'), { gps: true, magnetic: true }),
        mk('rawcompass', 'Magnetic disturbance (compass only)', st, P('21'), {
          gps: true,
          magnetic: true,
          rawCompass: true,
        }),
        mk('stress-baro', 'Stress: step-free, baro', st, P('21'), {
          routeOpts: { stepFree: true },
          gps: true,
          baro: true,
          stress: true,
        }),
        mk('stress-nobaro', 'Stress: no baro', st, P('21'), { gps: true, stress: true }),
        mk('stress-sign', 'Stress: lost + sector sign, baro', p7c, P('21'), {
          baro: true,
          stress: true,
          signs: [
            { at: 0.01, text: 'sector' },
            { at: 0.5, text: 'nearest' },
          ],
        }),
      ]
    : pair(
        'generic',
        `${RAW.name}: first → last`,
        { node: RAW.stops[0].node },
        { node: RAW.stops.at(-1)!.node },
        { prior: 'start' },
      );
const pct = (a: number[], q: number) =>
  a.length ? a.slice().sort((x, y) => x - y)[Math.min(a.length - 1, Math.floor(q * a.length))] : NaN;
const avg = (a: number[]) => a.reduce((s, x) => s + x, 0) / a.length,
  pct0 = (v: number, w: number) => `${(100 * v).toFixed(0)}%`.padStart(w);
async function simulate() {
  const { rulesWasm } = await import('../apps/web/scripts/rules.mts');
  const { loadRules } = await import('../apps/web/src/rules.ts');
  const wasm = fs.readFileSync(process.env.SANTIAGO_TEST_WASM ?? rulesWasm());
  Object.assign(globalThis, { __RULES__: 'data:application/wasm;base64,' + wasm.toString('base64') });
  const { stationFile } = await import('../apps/web/src/station-layout-decode.ts');
  Object.assign(RAW, stationFile(await loadRules(), JSON.stringify(RAW), KEY, 'model'));
  if (arg('replay')) {
    const log: IndoorLog = JSON.parse(fs.readFileSync(arg('replay')!, 'utf8')),
      r = I.replay(log, M, { every: true, ...filterOptions });
    console.log(`${log.events.length} events, ${r.checkpoints.length} checkpoints`);
    for (const c of r.checkpoints)
      console.log(
        `  t=${c.t.toFixed(0)}s  floor ${c.levelOk ? 'right' : 'WRONG'} (p=${c.prob.toFixed(2)})  error ${c.d == null ? '—' : c.d.toFixed(1) + ' m'}`,
      );
    process.exit(0);
  }
  console.log(
    `${RAW.name}: ${RAW.graph.nodes.length} nodes, ${RAW.graph.edges.length} edges, levels ${LEVELS.join(' ')}; ${SEEDS} seeds\n`,
  );
  console.log(
    'scenario'.padEnd(13),
    'floor ok'.padStart(8),
    'all'.padStart(5),
    'lag'.padStart(5),
    'conf.wrong'.padStart(10),
    'err50'.padStart(6),
    'err90'.padStart(6),
    'end floor'.padStart(9),
    'end err'.padStart(8),
    '  ms/run',
  );
  type Row =
    | { id: string; noRoute: true }
    | {
        id: string;
        name: string;
        floor: number;
        floorAll: number;
        lag50: number;
        wrongConfident: number;
        err50: number;
        err90: number;
        endFloor: number;
        endErr: number;
        duration: number;
        legs: string;
        ms: number;
        noRoute?: undefined;
      };
  const summary: Row[] = [];
  for (const sc of scenarios) {
    if (ONLY && !sc.id.includes(ONLY)) continue;
    const rs = Array.from({ length: SEEDS }, (_, i) => run(sc, i + 1)).filter((r): r is RunStats => Boolean(r));
    if (!rs.length) {
      console.log(sc.id.padEnd(13), 'no route');
      summary.push({ id: sc.id, noRoute: true });
      continue;
    }
    const row = {
      id: sc.id,
      name: sc.name,
      floor: avg(rs.map((r) => r.floorOk / r.n)),
      floorAll: avg(rs.map((r) => r.floorOkAll / r.nAll)),
      lag50: pct(
        rs.flatMap((r) => r.lag),
        0.5,
      ),
      wrongConfident: avg(rs.map((r) => r.wrongConfident / r.n)),
      err50: pct(
        rs.flatMap((r) => r.err),
        0.5,
      ),
      err90: pct(
        rs.flatMap((r) => r.err),
        0.9,
      ),
      endFloor: rs.filter((r) => r.endFloorOk).length / rs.length,
      endErr: pct(
        rs.map((r) => r.endErr),
        0.5,
      ),
      duration: rs[0].duration,
      legs: rs[0].legs,
      ms: avg(rs.map((r) => r.ms)),
    };
    summary.push(row);
    console.log(
      sc.id.padEnd(13),
      pct0(row.floor, 8),
      pct0(row.floorAll, 5),
      (isFinite(row.lag50) ? row.lag50.toFixed(0) + 's' : '—').padStart(5),
      `${(100 * row.wrongConfident).toFixed(1)}%`.padStart(10),
      row.err50.toFixed(1).padStart(6),
      row.err90.toFixed(1).padStart(6),
      pct0(row.endFloor, 9),
      row.endErr.toFixed(1).padStart(8),
      row.ms.toFixed(0).padStart(8),
    );
    if (VERBOSE) console.log('   ', sc.name, '|', rs[0].legs, '|', rs[0].duration.toFixed(0) + ' s');
  }
  if (arg('json')) fs.writeFileSync(arg('json')!, JSON.stringify(summary, null, 1));
  if (flag('check')) {
    if (!summary.length) throw new Error('No scenarios matched the requested check');
    const bad = summary.flatMap((r) => {
      if (r.noRoute) return [`${r.id}: no route`];
      const hard = r.id === 'pocket' || r.id === 'rawcompass' || r.id.startsWith('stress');
      return (
        [
          [!hard && r.floorAll < 0.85, `walk floor ${(100 * r.floorAll).toFixed(0)}%`],
          [!hard && !(r.err90 <= 20), `err90 ${r.err90.toFixed(1)} m`],
          [!hard && !(r.endErr <= 5), `endErr ${r.endErr.toFixed(1)} m`],
          [r.floor < (hard ? 0.65 : 0.9), `floor ${(100 * r.floor).toFixed(0)}%`],
          [r.wrongConfident > (hard ? 0.08 : 0.03), `conf.wrong ${(100 * r.wrongConfident).toFixed(1)}%`],
          [!hard && r.endFloor < 0.85, `endFloor ${(100 * r.endFloor).toFixed(0)}%`],
        ] as [boolean, string][]
      )
        .filter(([fail]) => fail)
        .map(([, msg]) => `${r.id}: ${msg}`);
    });
    console.log(bad.length ? '\nCHECK FAILED\n  ' + bad.join('\n  ') : '\ncheck passed');
    process.exit(bad.length ? 1 : 0);
  }
}
void simulate();
