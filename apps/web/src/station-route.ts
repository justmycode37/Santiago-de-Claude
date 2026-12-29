// Indoor router, rail layout loader, journey walk clipper, and place-word splitter for 3D stations (DOM-free at load).
import { fmtDist } from './util.ts';
import { nowMs } from './now.ts';
import { swissDate } from './swiss-time.ts';
import { clamp, stationFrame, type Frame } from './geo.ts';
import { cumLength, inRing, lineDist, segAt, segT } from './geom2d.ts';
import { isRailLayout } from './station-layout.ts';
export type StationRouteXY = XY | XYL;
export type StationRouteDate = string | Date;
export interface StationRouteStopRef {
  uic?: string | number | null;
  ref?: string | number | null;
  sector?: string | null;
  at?: XY | null;
}
/** `spot`: `ll` is where the train or bus stands at the platform: the way starts or ends right there, not anywhere along the platform. */
export type StationRouteEndpoint =
  | {
      stop: StationRouteStopRef;
      xy?: StationRouteXY;
      ll?: LngLat;
      spot?: boolean;
      level?: number | null;
      node?: undefined;
      entrance?: undefined;
    }
  | { node: number; stop?: undefined; entrance?: undefined; xy?: undefined; ll?: undefined; level?: undefined }
  | { entrance: string; stop?: undefined; node?: undefined; xy?: undefined; ll?: undefined; level?: undefined }
  | {
      xy: StationRouteXY;
      level?: number | null;
      stop?: undefined;
      node?: undefined;
      entrance?: undefined;
      ll?: undefined;
    }
  | { ll: LngLat; level?: number | null; stop?: undefined; node?: undefined; entrance?: undefined; xy?: undefined };
export interface StationRoutePrefs {
  stepFree?: boolean;
  fewerStairs?: boolean;
  noEscalators?: boolean;
  wheelchair?: boolean;
  walkKmh?: number;
  date?: StationRouteDate | null;
}
export type StationRouteStepKind = StationEdgeKind | 'arrive';
export type StationRouteTurn = 'left' | 'right' | 'bear-left' | 'bear-right' | 'straight' | 'around';
export type StationRouteConnectorKind = Exclude<StationEdgeKind, 'walk'>;
export interface StationRouteStep {
  kind: StationRouteStepKind;
  from: number;
  to: number;
  level: number;
  toLevel: number;
  dir: 'up' | 'down' | null;
  len: number;
  seconds: number;
  text: string;
  turn?: StationRouteTurn;
  place?: string;
  warn?: true;
  sector?: string;
}
export type StationRouteRelaxed = 'wheelchair' | 'stepFree' | 'noEscalators';
export interface StationRouteClosure {
  what: 'stop' | 'entrance' | 'edge' | 'connector' | 'area';
  kind?: StationEdgeKind | StationArea['kind'];
  name?: string;
  ref?: string;
  uic?: string;
  mode?: StationMode;
  note?: string;
  from?: string;
  until?: string;
}
export interface StationRouteAssumed {
  sector?: string;
  xy: XY;
  text: string;
}
export interface StationRoutePath {
  points: XYL[];
  dists?: number[];
  steps?: StationRouteStep[];
}
export interface StationRouteResult {
  points: XYL[];
  nodes: number[];
  length: number;
  seconds: number;
  steps: StationRouteStep[];
  dists: number[];
  edges: number[];
  fromDist: number;
  toDist: number;
  same?: true;
  relaxed?: StationRouteRelaxed[];
  closed?: StationRouteClosure[];
  incomplete?: true;
  throughClosed?: true;
  fromAssumed?: StationRouteAssumed;
  toAssumed?: StationRouteAssumed;
  notice?: string;
  fromStop?: StationStop;
  toStop?: StationStop;
  fromSectors?: string[];
  toSectors?: string[];
  fromAt?: boolean;
  toAt?: boolean;
}
export interface StationRouteSnap {
  index: number;
  t: number;
  point: XYL;
  dist: number;
  along: number;
  remaining: number;
  step: number;
  progress?: number;
}
export interface StationRouteSnapHint {
  along?: number;
  index?: number;
  t?: number;
  progress?: number;
  level?: number;
}
export interface StationRouteSectorTime {
  name: string;
  seconds: number;
  length: number;
  via: StationRouteConnectorKind | null;
  warn?: true;
}
export interface StationRouteSectorTimes {
  best: string;
  sectors: StationRouteSectorTime[];
  spreadSeconds: number;
}
export type StationRouteWhy =
  'unknown-stop' | 'unknown-entrance' | 'unknown-node' | 'unknown-position' | 'not-connected' | 'closed';
export type StationRouteGraphPlace =
  { node: number; edge?: undefined; s?: undefined } | { edge: number; s: number; node?: undefined };
export interface StationRouteCandidateInfo {
  point: XYL;
  dist: number;
  stop?: StationStop;
  closedStop?: boolean;
  onPlatform?: boolean;
  entrance?: StationEntrance;
  closedEntrance?: boolean;
  sectors?: string[];
  at?: boolean;
}
export type StationRouteCandidate = StationRouteGraphPlace & StationRouteCandidateInfo;
export type StationRouteClosedValue = StationClosure | boolean | null;
export interface StationRouteTime {
  walkKmh: number;
  stairsUpVert: number;
  stairsDownVert: number;
  stairsRun: number;
  escalatorSpeed: number;
  escalatorBoard: number;
  escalatorSlope: number;
  liftWait: number;
  liftPerEdge: number;
  liftSpeed: number;
  levelChange: number;
  stairsUpEffort: number;
  stairsDownEffort: number;
  climbEffort: number;
  turnFrom: number;
  turnMax: number;
  outdoorSwitch: number;
  fewerStairsFactor: number;
  fewerStairsEntry: number;
  steepIncline: number;
  violation: { stairs: number; escalator: number; wheelchair: number; steep: number };
  snapNear: number;
}
type WalkDir = { coords: LngLat[]; text: string; connector?: string };
export interface StationJourneyWalk {
  walks: {
    coords: LngLat[];
    levels?: (number | null)[];
    dirs?: WalkDir[];
    approx?: boolean;
    approxFrom?: number | null;
    approxTo?: number | null;
  }[];
  boarding: boolean;
}
const DEG = 180 / Math.PI,
  AT_MAX_M = 9,
  WALK = 0,
  STAIRS = 1,
  ESC = 2,
  RAMP = 3,
  LIFT = 4,
  NONE = 5;
const V_STAIRS = 1,
  V_ESC = 2,
  V_WCF = 4,
  V_STEEP = 8,
  KIND_NAMES = ['walk', 'stairs', 'escalator', 'ramp', 'elevator', 'none'] as const;
const KIND_CODES: Record<string, number> = {
  walk: WALK,
  footway: WALK,
  corridor: WALK,
  path: WALK,
  stairs: STAIRS,
  steps: STAIRS,
  escalator: ESC,
  ramp: RAMP,
  elevator: LIFT,
  lift: LIFT,
};
const TIME: StationRouteTime = {
  walkKmh: 4.7,
  stairsUpVert: 0.34,
  stairsDownVert: 0.45,
  stairsRun: 1.7,
  escalatorSpeed: 0.6,
  escalatorBoard: 2,
  escalatorSlope: 1.73,
  liftWait: 30,
  liftPerEdge: 2,
  liftSpeed: 1,
  levelChange: 5,
  stairsUpEffort: 2,
  stairsDownEffort: 0.8,
  climbEffort: 0.5,
  turnFrom: 40,
  turnMax: 3,
  outdoorSwitch: 2,
  fewerStairsFactor: 3,
  fewerStairsEntry: 90,
  steepIncline: 0.08,
  violation: { stairs: 10000, escalator: 8000, wheelchair: 5000, steep: 3000 },
  snapNear: 25,
};
const CONN_NOUN = { stairs: 'the stairs', escalator: 'the escalator', ramp: 'the ramp', elevator: 'the lift' };
const TURN_WORDS = {
  left: 'Turn left',
  right: 'Turn right',
  'bear-left': 'Bear left',
  'bear-right': 'Bear right',
  around: 'Turn around',
  straight: 'Keep straight on',
};
const MONTHS = 'Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(' ');
const PK_PREFIX = /^(GLEIS|GL\.|GL|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON|PLATFORM|TRACK|BAY|PIER)\s*(?=\S)/;
const SQUARE = /(platz|place|square|plaza|piazza|hof)$/i;
const GENERIC =
  /^(the )?(underpass|subway|overpass|platforms?|platform level|terrace level|concourse level|mezzanine level|gallery level|shopping level|upper deck|lower deck|concourse|hall|station hall|main hall|ticket hall|passage|passageway|tunnel|footbridge|bridge|mezzanine|gallery|basement|lower level|upper level|lower floor|upper floor|ground floor|first floor|shopping level|shops|mall|shopping centre|car park|parking|bus station|tram stop|forecourt|square|station square|terrace|deck|roof|east wing|west wing|main underpass|east underpass|west underpass|north underpass|south underpass)$/;
const GENERIC_TAIL =
  /^[A-ZÄÖÜ][\w-]*\s+(deck|terrace|hall|underpass|overpass|passage|concourse|gallery|footbridge|mezzanine)$/;
type ClosureSrc = { kind?: StationRouteClosure['kind']; name?: string; ref?: string } & (
  | { what: 'stop'; obj: StationStop }
  | { what: 'edge' | 'connector' | 'area' | 'entrance'; obj: { closed?: StationRouteClosedValue } }
);
type EdgeClosure = ClosureSrc & { edges: number[] };
type PrepArea = { a: StationArea; level: number; box: [number, number, number, number]; prio: number };
type End = StationRouteGraphPlace & Omit<StationRouteCandidateInfo, 'dist'> & { dist?: number };
type Place = {
  key: string;
  kind: '' | 'platform' | 'plaza' | 'floor' | 'edge' | 'level';
  text: string;
  prep: string;
  refs?: string[];
};
type RouteEnd = StationRouteEndpoint | null | undefined;
interface Prepared {
  model: StationModel;
  nodes: XYL[];
  edges: StationEdge[];
  N: number;
  E: number;
  EA: Int32Array;
  EB: Int32Array;
  kind: Uint8Array;
  run: Uint8Array;
  L: Float64Array;
  dz: Float64Array;
  hd: Float64Array;
  vmask: Uint8Array;
  tmask: Uint8Array;
  incl: Float64Array;
  outs: number[][];
  ins: number[][];
  comp: Int32Array;
  main: number;
  areas: PrepArea[];
  zf: (level: number) => number;
  platKeys: (string[] | null)[];
  closeSrc: EdgeClosure[];
  closedCache: Map<string, { day: string; mask: Uint8Array; by: Map<number, EdgeClosure[]>; any: boolean }>;
  stopNodeCache?: Map<StationStop, number[]>;
  stationNames?: Set<string>;
  platNodes?: Map<string, string[]>;
  costs?: Map<string, { cost: Float64Array; time: Float64Array }>;
}
const pushMap = <K, V>(m: Map<K, V[]>, k: K, v: V) => (m.get(k) || m.set(k, []).get(k)!).push(v);
const bestOf = <T>(xs: T[], sc: (x: T) => number): T | null =>
  xs.reduce<T | null>((b, x) => (!b || sc(x) < sc(b) ? x : b), null);
const h2 = (a: readonly number[], b: readonly number[]) => Math.hypot(a[0] - b[0], a[1] - b[1]);
const pt3 = (p: readonly number[]): XYL => [p[0], p[1], p[2] || 0];
const lerp3 = (a: readonly number[], b: readonly number[], t: number): XYL => [
  a[0] + t * (b[0] - a[0]),
  a[1] + t * (b[1] - a[1]),
  (a[2] || 0) + t * ((b[2] || 0) - (a[2] || 0)),
];
const nodeOk = (N: number, n: number | undefined): n is number => Number.isInteger(n) && n! >= 0 && n! < N;
const rd = (v: number) => Math.round(v * 100) / 100,
  cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
const lvTag = (l: number) => (l < 0 ? '−' + -l : String(l)),
  normName = (s: string) =>
    String(s)
      .toLowerCase()
      .replace(/[^0-9a-zà-ÿ]+/g, ' ')
      .trim();
const validDay = (s: unknown): s is string => typeof s === 'string' && /^\d{4}-\d{2}-\d{2}/.test(s);
const dateKey = (d?: StationRouteDate | null): string =>
  d instanceof Date && !isNaN(d.getTime()) ? swissDate(d.getTime()) : validDay(d) ? d.slice(0, 10) : swissDate(nowMs());
const angleDiff = (a: number, b: number) =>
  ((d) => (d > Math.PI ? d - 2 * Math.PI : d <= -Math.PI ? d + 2 * Math.PI : d))((b - a) % (2 * Math.PI));
const frames = new WeakMap<StationModel, Frame>(),
  zCache = new WeakMap<StationModel, (level: number) => number>();
const frameOf = (m: StationModel) =>
  ((f) =>
    f && f.origin[0] === m.origin[0] && f.origin[1] === m.origin[1]
      ? f
      : frames.set(m, stationFrame(m.origin)).get(m)!)(frames.get(m));
const toLocal = (model: StationModel, ll: LngLat): XY => frameOf(model).toXY(ll);
const zFn = (model: StationModel) =>
  zCache.get(model) ||
  (() => {
    const lv = (model.levels || []).filter((l) => isFinite(l.id) && isFinite(l.z)).sort((a, b) => a.id - b.id),
      ids = lv.map((l) => l.id);
    return zCache
      .set(model, (level) => {
        const v = +level || 0;
        if (lv.length <= 1) return lv.length ? lv[0].z + (v - lv[0].id) * 4.5 : v * 4.5;
        const i = segAt(ids, v) - 1,
          a = lv[i],
          b = lv[i + 1];
        return a.z + ((v - a.id) * (b.z - a.z)) / (b.id - a.id);
      })
      .get(model)!;
  })();
const z = (model: StationModel, level: number) => zFn(model)(level);
const stripPrefix = (p: string | number | null | undefined) =>
  ((s) => ((r) => (r !== s && /[0-9A-Z]/.test(r) ? r.trim() : s))(s.replace(PK_PREFIX, '')))(
    String(p ?? '')
      .toUpperCase()
      .trim(),
  );
const platformKey = (p: string | number | null | undefined) =>
  ((s) => /^\d+/.exec(s)?.[0] || s.replace(/[^0-9A-Z]/g, ''))(stripPrefix(p));
const refSectors = (ref: string | number | null | undefined): { range?: [string, string]; list?: string[] } | null => {
  const m =
    /^(\d+)\s*(?:SEKTOREN|SEKTOR|SECTORS|SECTOR|SECT\.?)?\s*([A-Z](?:\s*[-–—]\s*[A-Z])?|[A-Z](?:\s*[,/]?\s*[A-Z])*)$/.exec(
      stripPrefix(ref),
    );
  if (!m) return null;
  const t = m[2].replace(/\s+/g, ''),
    r = /^([A-Z])[-–—]([A-Z])$/.exec(t);
  return r ? { range: [r[1], r[2]] } : { list: t.replace(/[,/]/g, '').split('') };
};
const activeOn = (c: StationRouteClosedValue | undefined, day: string) =>
  c === true ||
  (!!c &&
    typeof c === 'object' &&
    (!validDay(c.from) || c.from.slice(0, 10) <= day) &&
    (!validDay(c.until) || day < c.until.slice(0, 10)));
const isClosed = (
  thing: { closed?: StationRouteClosedValue } | StationRouteClosedValue | undefined,
  date?: StationRouteDate | null,
) =>
  thing === true ||
  (!!thing &&
    typeof thing === 'object' &&
    ('closed' in thing
      ? activeOn(thing.closed, dateKey(date))
      : ('from' in thing || 'until' in thing) && activeOn(thing, dateKey(date))));
const notices = (model: StationModel | null | undefined, date?: StationRouteDate | null): StationNotice[] =>
  ((model?.notices || []) as (StationNotice | string)[]).flatMap((n) =>
    typeof n === 'string'
      ? n.trim()
        ? [{ text: n }]
        : []
      : !n?.text ||
          ((validDay(n.from) || validDay(n.until)) && !activeOn({ from: n.from, until: n.until }, dateKey(date)))
        ? []
        : [{ text: n.text, ...(n.from ? { from: n.from } : {}), ...(n.until ? { until: n.until } : {}) }],
  );
// ---------- Prepared model & closures ----------
const inRingHoles = (a: StationArea, x: number, y: number) =>
  inRing(x, y, a.ring) && !(a.holes || []).some((h) => h?.length >= 3 && inRing(x, y, h));
const inArea = (A: PrepArea, x: number, y: number) =>
  x >= A.box[0] && x <= A.box[2] && y >= A.box[1] && y <= A.box[3] && inRingHoles(A.a, x, y);
const areasAt = (P: Prepared, x: number, y: number, level: number) =>
  Math.abs(level - Math.round(level)) > 0.3
    ? []
    : P.areas
        .filter((A) => A.level === Math.round(level) && inArea(A, x, y))
        .sort((p, q) => p.prio - q.prio)
        .map((A) => A.a);
const platformRefs = (area: StationArea) =>
  [...new Set((area.refs || []).map(platformKey).filter(Boolean))].sort(
    (a, b) => (+a || 0) - (+b || 0) || (a < b ? -1 : 1),
  );
const nounFor = (stop: { mode?: StationMode } | null | undefined) =>
  /^(train|cable|cableway|rack|funicular)$/.test(stop?.mode || '')
    ? 'Platform'
    : /^(boat|ship)$/.test(stop?.mode || '')
      ? 'Pier'
      : 'Bay';
const prepCache = new WeakMap<StationModel, Prepared>();
function prepare(model: StationModel): Prepared {
  if (prepCache.has(model)) return prepCache.get(model)!;
  const g = model.graph || { nodes: [], edges: [] },
    nodes = g.nodes || [],
    edges = g.edges || [],
    N = nodes.length,
    E = edges.length,
    zf = zFn(model);
  const nz = Float64Array.from(nodes, (n) => zf(n[2] || 0)),
    EA = new Int32Array(E),
    EB = new Int32Array(E),
    kind = new Uint8Array(E),
    L = new Float64Array(E);
  const dz = new Float64Array(E),
    hd = new Float64Array(E),
    vmask = new Uint8Array(E),
    incl = new Float64Array(E),
    nodeMask = new Uint8Array(N);
  const outs = Array.from({ length: N }, (): number[] => []),
    ins = Array.from({ length: N }, (): number[] => []),
    parent = Int32Array.from({ length: N }, (_, i) => i);
  const find = (i: number): number => (parent[i] === i ? i : (parent[i] = find(parent[i])));
  for (let e = 0; e < E; e++) {
    const ed = edges[e],
      a = ed.a,
      b = ed.b;
    if (!(a >= 0 && a < N && b >= 0 && b < N) || a === b) continue;
    const k = KIND_CODES[ed.kind] ?? WALK,
      geo = h2(nodes[a], nodes[b]),
      rise = nz[b] - nz[a],
      hasInc = isFinite(ed.incline!) && ed.incline !== 0;
    const len = k === LIFT ? 0 : isFinite(ed.len) && ed.len >= 0 ? ed.len : geo;
    const s =
      Math.abs(rise) > 0.05 && (k === RAMP || k === WALK)
        ? Math.sign(rise) * (hasInc ? Math.abs(ed.incline!) : len > 0.5 ? Math.abs(rise) / len : 1)
        : hasInc
          ? +ed.incline!
          : NaN;
    const vm =
      (k === STAIRS ? V_STAIRS : 0) |
      (k === ESC ? V_ESC : 0) |
      (ed.wheelchair === false ? V_WCF : 0) |
      ((k === RAMP || k === WALK) && isFinite(s) && Math.abs(s) > TIME.steepIncline + 1e-9 ? V_STEEP : 0);
    // (one by one: destructuring is slow until the loop is compiled, and a page prepares only a station or two)
    EA[e] = a;
    EB[e] = b;
    kind[e] = k;
    L[e] = len;
    dz[e] = rise;
    incl[e] = s;
    vmask[e] = vm;
    hd[e] = geo > 0.3 ? Math.atan2(nodes[b][1] - nodes[a][1], nodes[b][0] - nodes[a][0]) : NaN;
    outs[a].push(2 * e) && ins[b].push(2 * e);
    if (!ed.oneway) outs[b].push(2 * e + 1) && ins[a].push(2 * e + 1);
    if (k === STAIRS || k === ESC) nodeMask[a] |= nodeMask[b] |= vm;
    parent[find(a)] = find(b);
  }
  const tmask = new Uint8Array(vmask),
    run = new Uint8Array(E),
    comp = Int32Array.from({ length: N }, (_, i) => find(i)),
    size = new Map<number, number>();
  for (let e = 0; e < E; e++) {
    if (EA[e] !== EB[e] && kind[e] === WALK && L[e] < 8)
      tmask[e] |= nodeMask[EA[e]] & nodeMask[EB[e]] & (V_STAIRS | V_ESC);
    run[e] = kind[e] === WALK && tmask[e] & V_STAIRS ? STAIRS : kind[e];
  }
  for (const c of comp) size.set(c, (size.get(c) || 0) + 1);
  const st0 = (model.stops || []).find((s) => nodeOk(N, s.node)),
    main = st0 ? comp[st0.node] : [...size].reduce((b, x) => (x[1] > b[1] ? x : b), [-1, -1])[0];
  const prioOf: Record<string, number> = { platform: 0, floor: 1, plaza: 2 };
  const areas = (model.areas || [])
    .filter((a) => a.ring?.length >= 3 && a.kind !== 'room')
    .map(
      (a): PrepArea => ({
        a,
        level: +a.level || 0,
        prio: prioOf[a.kind] ?? 3,
        box: [
          Math.min(...a.ring.map((p) => p[0])),
          Math.min(...a.ring.map((p) => p[1])),
          Math.max(...a.ring.map((p) => p[0])),
          Math.max(...a.ring.map((p) => p[1])),
        ],
      }),
    );
  const platforms = areas.filter((A) => A.a.kind === 'platform'),
    edgesOf = (test: (e: number) => boolean) => edges.flatMap((_, e) => (EA[e] !== EB[e] && test(e) ? [e] : []));
  const areaRefs = new Map(platforms.map((A) => [A.a, platformRefs(A.a)]));
  const platKeys = edges.map((_, e) => {
    if (EA[e] === EB[e]) return null;
    const pa = nodes[EA[e]],
      pb = nodes[EB[e]],
      lv = ((pa[2] || 0) + (pb[2] || 0)) / 2,
      lr = Math.round(lv);
    const A =
      Math.abs(lv - lr) <= 0.3
        ? platforms.find((X) => X.level === lr && inArea(X, (pa[0] + pb[0]) / 2, (pa[1] + pb[1]) / 2))?.a
        : undefined;
    return A ? areaRefs.get(A)! : null;
  });
  const connEdges = (c: { kind: StationRouteConnectorKind; xy?: XY; levels?: number[]; line?: XYL[] }) => {
    if (c.kind === 'elevator' && c.xy) {
      const at = (n: number) =>
        h2(nodes[n], c.xy!) < 2.5 &&
        (!Array.isArray(c.levels) || c.levels.some((l) => Math.abs(l - nodes[n][2]) < 0.3));
      return edgesOf((e) => kind[e] === LIFT && at(EA[e]) && at(EB[e]));
    }
    if (!Array.isArray(c.line) || c.line.length < 2) return [];
    const k = KIND_CODES[c.kind] ?? -1,
      lvs = c.line.map((p) => (p.length > 2 ? +p[2] : 0)),
      lo = Math.min(...lvs) - 0.15,
      hi = Math.max(...lvs) + 0.15;
    return edgesOf(
      (e) =>
        kind[e] === k &&
        [EA[e], EB[e]].every(
          (n) => nodes[n][2] >= lo && nodes[n][2] <= hi && lineDist(nodes[n][0], nodes[n][1], c.line!) < 1.5,
        ),
    );
  };
  const closeSrc: EdgeClosure[] = [
    ...edges.flatMap((ed, e) =>
      ed?.closed
        ? [
            {
              what: 'edge' as const,
              obj: ed,
              kind: KIND_NAMES[kind[e]] as StationEdgeKind,
              name: ed.name || '',
              edges: [e],
            },
          ]
        : [],
    ),
    ...(
      (model.connectors || []) as {
        kind: StationRouteConnectorKind;
        xy?: XY;
        levels?: number[];
        line?: XYL[];
        name?: string;
        closed?: StationRouteClosedValue;
      }[]
    )
      .filter((c) => c?.closed)
      .map((c) => ({ what: 'connector' as const, obj: c, kind: c.kind, name: c.name || '', edges: connEdges(c) })),
    ...(model.areas || [])
      .filter((a) => a?.closed && a.ring?.length >= 3)
      .map((a) => ({
        what: 'area' as const,
        obj: a,
        kind: a.kind,
        name: a.name || '',
        ref: (a.refs || []).join('/'),
        edges: edgesOf((e) =>
          [EA[e], EB[e]].some(
            (n) => Math.abs(nodes[n][2] - (+a.level || 0)) <= 0.3 && inRingHoles(a, nodes[n][0], nodes[n][1]),
          ),
        ),
      })),
    ...(model.entrances || [])
      .filter((en) => en?.closed && nodeOk(N, en.node))
      .map((en) => ({
        what: 'entrance' as const,
        obj: en,
        name: en.name || '',
        edges: edgesOf((e) => (EA[e] === en.node || EB[e] === en.node) && !edges[e].outdoor),
      })),
  ];
  const P: Prepared = {
    model,
    nodes,
    edges,
    N,
    E,
    EA,
    EB,
    kind,
    run,
    L,
    dz,
    hd,
    vmask,
    tmask,
    incl,
    outs,
    ins,
    comp,
    main,
    areas,
    zf,
    platKeys,
    closeSrc,
    closedCache: new Map(),
  };
  return prepCache.set(model, P).get(model)!;
}
function closedFor(P: Prepared, date: StationRouteDate | null | undefined) {
  const day = dateKey(date),
    hit = P.closedCache.get(day);
  if (hit) return hit;
  const mask = new Uint8Array(P.E),
    by = new Map<number, EdgeClosure[]>();
  let any = false;
  for (const s of P.closeSrc)
    if (activeOn(s.obj.closed, day))
      for (const e of s.edges) {
        mask[e] = 1;
        any = true;
        pushMap(by, e, s);
      }
  if (P.closedCache.size > 16) P.closedCache.clear();
  return P.closedCache.set(day, { day, mask, by, any }).get(day)!;
}
function closureSentence(o: StationRouteClosure) {
  if (o.note) return /[.!?]$/.test(o.note.trim()) ? o.note.trim() : o.note.trim() + '.';
  const thing = CONN_NOUN[o.kind as StationRouteConnectorKind],
    until = validDay(o.until) ? `, reopens on ${+o.until.slice(8, 10)} ${MONTHS[+o.until.slice(5, 7) - 1]}` : '';
  const what =
    o.what === 'stop'
      ? o.ref
        ? `${nounFor({ mode: o.mode })} ${o.ref}`
        : 'This stop'
      : o.what === 'entrance'
        ? o.name
          ? `The entrance ${o.name}`
          : 'This entrance'
        : o.what === 'area'
          ? o.name || (o.ref ? `Platform ${o.ref}` : 'Part of the station')
          : thing
            ? cap(thing) + (o.name ? ` ${o.name}` : '') + (o.what === 'edge' ? ' on the way' : '')
            : o.name || 'A passage on the way';
  return `${what} ${o.kind === 'stairs' && (o.what === 'connector' || o.what === 'edge') ? 'are' : 'is'} closed${until}.`;
}
// ---------- Endpoints ----------
function snapToGraph(
  P: Prepared,
  x: number,
  y: number,
  level: number | null | undefined,
  opt: { closed?: Uint8Array | null; filter?: (e: number) => unknown } = {},
) {
  const hasLevel = level != null && isFinite(level),
    { closed, filter } = opt;
  type Hit = { edge: number; s: number; point: XYL; dist: number; score: number };
  const slots: (Hit | null)[] = [null, null, null, null];
  for (let e = 0; e < P.E; e++) {
    if (P.EA[e] === P.EB[e] || P.kind[e] === LIFT || (closed && closed[e]) || (filter && !filter(e))) continue;
    const pa = P.nodes[P.EA[e]],
      pb = P.nodes[P.EB[e]],
      t = segT(x, y, pa[0], pa[1], pb[0], pb[1]),
      point = lerp3(pa, pb, t),
      lv = point[2];
    const dist = Math.hypot(x - point[0], y - point[1]),
      out = !!P.edges[e].outdoor,
      isW = P.kind[e] === WALK,
      isSt = isW && out && Math.abs(lv) <= 0.6 && !P.platKeys[e];
    const score =
      dist +
      (P.comp[P.EA[e]] !== P.main ? 50 : 0) +
      (hasLevel
        ? (Math.abs(lv - level) > 0.26 ? 30 * Math.abs(lv - level) : 0) + (isW ? 0 : 3)
        : (isSt
            ? 0
            : out && isW
              ? P.platKeys[e]
                ? 6
                : 15 + 10 * Math.abs(lv)
              : Math.abs(lv) < 0.26 && isW
                ? P.platKeys[e]
                  ? 6
                  : 3
                : 25 + 10 * Math.abs(lv)) + (isW ? 0 : 8));
    const c: Hit = { edge: e, s: t, point, dist, score };
    if (!slots[0] || score < slots[0].score) slots[0] = c;
    for (const [k, ok] of [
      [1, isSt],
      [2, out && isW],
      [3, isW],
    ] as const)
      if (ok && (!slots[k] || dist < slots[k]!.dist)) slots[k] = c;
  }
  return !slots[0] || filter || slots[0].dist <= TIME.snapNear
    ? slots[0]
    : slots[1] || slots[2] || slots[3] || slots[0];
}
const sectorsOf = (model: StationModel, key: string) =>
  (model.sectors || [])
    .filter((s) => s && platformKey(s.ref) === key && (s.xy || Number.isInteger(s.node)))
    .sort((a, b) => (String(a.name) < String(b.name) ? -1 : String(a.name) > String(b.name) ? 1 : 0));
function sectorAim(
  P: Prepared,
  key: string,
  spec: { range?: [string, string]; list?: string[] } | null,
  level: number | null | undefined,
  closed: Uint8Array | null,
): End | null {
  const all = sectorsOf(P.model, key);
  if (!all.length || !spec) return null;
  const [a, b] = spec.range ? (spec.range[0] <= spec.range[1] ? spec.range : [spec.range[1], spec.range[0]]) : ['', ''];
  const chosen = all.filter((s) =>
    ((u) => (spec.range ? u >= a && u <= b : spec.list!.includes(u)))(String(s.name).toUpperCase()),
  );
  if (!chosen.length) return null;
  const names = chosen.map((s) => String(s.name)),
    first = chosen[0],
    last = chosen.at(-1)!;
  if (chosen.length === 1 && nodeOk(P.N, first.node))
    return { node: first.node, point: pt3(P.nodes[first.node]), sectors: names };
  const p0 = first.xy || P.nodes[first.node!],
    p1 = last.xy || P.nodes[last.node!],
    lv = level ?? 0;
  for (const ok of [(e: number) => !!P.platKeys[e]?.includes(key), (e: number) => P.kind[e] === WALK]) {
    const c = snapToGraph(P, (p0[0] + p1[0]) / 2, (p0[1] + p1[1]) / 2, lv, {
      closed,
      filter: (e) => ok(e) && Math.abs(P.nodes[P.EA[e]][2] - lv) < 0.3,
    });
    if (c && c.dist <= 25) return { edge: c.edge, s: c.s, point: c.point, sectors: names };
  }
  return null;
}
function stopNodes(P: Prepared, s: StationStop): number[] {
  const cache = (P.stopNodeCache ||= new Map()),
    ok = (n: number) => nodeOk(P.N, n);
  if (cache.has(s)) return cache.get(s)!;
  if (Array.isArray(s.nodes) && s.nodes.some(ok)) return cache.set(s, [...new Set(s.nodes.filter(ok))]).get(s)!;
  const key = platformKey(s.ref),
    lvl = s.level != null && isFinite(s.level) ? +s.level : ok(s.node) ? P.nodes[s.node][2] : null;
  const plats =
    key && lvl != null
      ? P.areas.filter(
          (A) => A.a.kind === 'platform' && Math.abs(A.level - lvl) < 0.3 && platformRefs(A.a).includes(key),
        )
      : [];
  const ns = plats.length
    ? P.nodes.flatMap((p, n) =>
        Math.abs(p[2] - lvl!) <= 0.3 &&
        P.comp[n] === P.comp[ok(s.node) ? s.node : n] &&
        plats.some((A) => inArea(A, p[0], p[1]))
          ? [n]
          : [],
      )
    : [];
  if (ok(s.node) && !ns.includes(s.node)) ns.unshift(s.node);
  return cache.set(s, ns).get(s)!;
}
function resolve(model: StationModel, ep: RouteEnd, date?: StationRouteDate | null): StationRouteCandidate[] {
  if (!ep) return [];
  const P = prepare(model),
    closed = closedFor(P, date).mask,
    stops = model.stops || [],
    day = dateKey(date);
  type Extra = Pick<StationRouteCandidateInfo, 'stop' | 'closedStop' | 'onPlatform' | 'entrance' | 'closedEntrance'>;
  const fromNode = (n: number, extra: Extra): StationRouteCandidate => ({
    node: n,
    point: pt3(P.nodes[n]),
    dist: 0,
    ...extra,
  });
  const fromXY = (xy: StationRouteXY, level: number | null, extra: Extra, d = true): StationRouteCandidate[] =>
    ((s) => (s ? [{ edge: s.edge, s: s.s, point: s.point, dist: d ? s.dist : 0, ...extra }] : []))(
      snapToGraph(P, xy[0], xy[1], level, { closed }),
    );
  const openFirst = (list: StationRouteCandidate[], test: (c: StationRouteCandidate) => unknown) =>
    ((o) => (o.length ? o : list))(list.filter((c) => !test(c)));
  const stopCands = (s: StationStop, seen?: Set<number>) => {
    const extra: Extra = { stop: s, closedStop: activeOn(s.closed, day) },
      ns = stopNodes(P, s);
    return ns.length
      ? ns
          .filter((n) => !seen || (!seen.has(n) && !!seen.add(n)))
          .map((n) => fromNode(n, { ...extra, onPlatform: ns.length > 1 }))
      : s.xy
        ? fromXY(s.xy, s.level, extra, false)
        : [];
  };
  if (ep.stop) {
    const uic = ep.stop.uic != null ? String(ep.stop.uic) : null,
      key = platformKey(ep.stop.ref);
    const byUic = uic ? stops.filter((s) => String(s.uic) === uic) : stops,
      pool = uic && !byUic.length && key ? stops : byUic;
    let c = pool.filter((s) => !key || platformKey(s.ref) === key);
    if (!c.length && key && !/^\d+$/.test(key))
      c = pool.filter((s) =>
        ((k) => !!k && !/^\d+$/.test(k) && (k.startsWith(key) || key.startsWith(k)))(platformKey(s.ref)),
      );
    const seen = new Set<number>();
    let out = openFirst(
      c.flatMap((s) => stopCands(s, seen)),
      (x) => x.closedStop,
    );
    const at = ep.stop.at ?? (ep.spot && ep.ll ? toLocal(model, ep.ll) : null),
      lv = out[0]?.stop?.level ?? out[0]?.point[2];
    const secSpec = ep.stop.sector ? refSectors(`${key || '0'} ${ep.stop.sector}`) : refSectors(ep.stop.ref);
    const aim = out.length && secSpec && /^\d+$/.test(key) ? sectorAim(P, key, secSpec, lv, closed) : null;
    if (out.length && at && key) {
      const hit = snapToGraph(P, at[0], at[1], lv, {
        closed,
        filter: (e) => !!P.platKeys[e]?.includes(key) && Math.abs(P.nodes[P.EA[e]][2] - lv!) < 0.3,
      });
      if (hit && hit.dist <= AT_MAX_M)
        return [
          {
            edge: hit.edge,
            s: hit.s,
            point: hit.point,
            stop: out[0].stop,
            closedStop: out[0].closedStop,
            dist: 0,
            at: true,
            ...(ep.stop.sector
              ? { sectors: [String(ep.stop.sector).toUpperCase()] }
              : aim?.sectors
                ? { sectors: aim.sectors }
                : {}),
          },
        ];
    }
    if (aim) out = [{ ...aim, stop: out[0].stop, closedStop: out[0].closedStop, dist: 0 }];
    if (out.length || !(ep.xy || ep.ll)) return out;
  }
  if (ep.node != null) return nodeOk(P.N, ep.node) ? [fromNode(ep.node, {})] : [];
  if (ep.entrance != null) {
    const ents = model.entrances || [],
      want = String(ep.entrance).trim().toLowerCase();
    const exact = ents.filter(
      (e) =>
        String(e.name || '')
          .trim()
          .toLowerCase() === want,
    );
    const c =
      exact.length || !want
        ? exact
        : ents.filter((e) =>
            String(e.name || '')
              .toLowerCase()
              .includes(want),
          );
    return openFirst(
      c.flatMap((en) => {
        const extra: Extra = { entrance: en, closedEntrance: activeOn(en.closed, day) };
        return nodeOk(P.N, en.node) ? [fromNode(en.node, extra)] : en.xy ? fromXY(en.xy, en.level, extra, false) : [];
      }),
      (x) => x.closedEntrance,
    );
  }
  if (ep.xy || ep.ll) {
    const xy = ep.xy || toLocal(model, ep.ll!),
      at = bestOf(
        stops.filter((s) => !s.ref && s.at && h2(s.at, xy) <= 3),
        (s) => h2(s.at!, xy),
      );
    return at ? stopCands(at) : fromXY(xy, ep.level != null && isFinite(ep.level) ? +ep.level : null, {});
  }
  return [];
}
// ---------- Edge-based Dijkstra ----------
function settings(prefs: StationRoutePrefs | null | undefined) {
  const p = prefs || {},
    wheel = !!p.wheelchair,
    stepFree = wheel || !!p.stepFree,
    fewer = stepFree || !!p.fewerStairs,
    noEsc = stepFree || !!p.noEscalators;
  const kmh = isFinite(p.walkKmh!) && p.walkKmh! > 0 ? +p.walkKmh! : TIME.walkKmh;
  return {
    wheel,
    stepFree,
    fewer,
    noEsc,
    v: kmh / 3.6,
    scale: kmh / TIME.walkKmh,
    date: dateKey(p.date),
    active: (stepFree ? V_STAIRS : 0) | (noEsc ? V_ESC : 0) | (wheel ? V_WCF | V_STEEP : 0),
  };
}
type SearchSettings = ReturnType<typeof settings>;
function arcCosts(P: Prepared, S: SearchSettings) {
  const key = `${S.v}|${S.scale}|${S.fewer}`,
    costs = (P.costs ||= new Map());
  if (costs.has(key)) return costs.get(key)!;
  const B = 2 * P.E,
    cost = new Float64Array(B),
    time = new Float64Array(B);
  for (let e = 0; e < P.E; e++)
    if (P.EA[e] !== P.EB[e]) {
      const k = P.kind[e],
        L = P.L[e],
        h = Math.abs(P.dz[e]);
      for (const d of [0, 1]) {
        const dz = d ? -P.dz[e] : P.dz[e],
          g = isFinite(P.incl[e]) ? (d ? -P.incl[e] : P.incl[e]) : 0;
        const t =
          k === WALK || k === RAMP
            ? L / (S.v * clamp(Math.exp(-3.5 * Math.abs(g + 0.05)) / Math.exp(-3.5 * 0.05), 0.3, 1.15))
            : k === STAIRS
              ? h < 0.05
                ? L / S.v
                : h / ((dz >= 0 ? TIME.stairsUpVert : TIME.stairsDownVert) * S.scale) +
                  Math.max(0, L - h * TIME.stairsRun) / S.v
              : k === ESC
                ? Math.hypot(Math.max(L, h * TIME.escalatorSlope), h) / TIME.escalatorSpeed
                : k === LIFT
                  ? TIME.liftPerEdge + h / TIME.liftSpeed
                  : 0;
        const ex =
          (k === WALK || k === RAMP) && g > 0.02
            ? TIME.climbEffort * g * L
            : k === STAIRS
              ? h * (dz >= 0 ? TIME.stairsUpEffort : TIME.stairsDownEffort) +
                (S.fewer ? (TIME.fewerStairsFactor - 1) * t : 0)
              : 0;
        [time[2 * e + d], cost[2 * e + d]] = [t, t + ex];
      }
    }
  if (costs.size > 8) costs.clear();
  return costs.set(key, { cost, time }).get(key)!;
}
type Arcs = number[] & { cost?: number };
function makeQuery(P: Prepared, S: SearchSettings, closed: Uint8Array | null, src: End[], dst: End[]) {
  const B = 2 * P.E,
    SN = P.N,
    TN = P.N + 1,
    { cost: bCost, time: bTime } = arcCosts(P, S);
  const vArcs: {
    f: number;
    t: number;
    e: number;
    s0: number;
    s1: number;
    cs: number;
    cd: number;
    fwd: boolean;
    cost: number;
    time: number;
    head: number;
  }[] = [];
  const extraOut = new Map<number, number[]>(),
    extraIn = new Map<number, number[]>(),
    sOut: number[] = [],
    tIn: number[] = [];
  const addV = (f: number, t: number, e: number, s0: number, s1: number, cs: number, cd: number) => {
    if (e >= 0 && closed && closed[e]) return;
    const fwd = s1 >= s0,
      fr = Math.abs(s1 - s0);
    const id =
      B +
      vArcs.push({
        f,
        t,
        e,
        s0,
        s1,
        cs,
        cd,
        fwd,
        cost: e < 0 ? 0 : fr * bCost[2 * e + (fwd ? 0 : 1)],
        time: e < 0 ? 0 : fr * bTime[2 * e + (fwd ? 0 : 1)],
        head: e < 0 || P.L[e] * fr < 0.3 ? NaN : fwd ? P.hd[e] : P.hd[e] + Math.PI,
      }) -
      1;
    if (f === SN) sOut.push(id);
    else pushMap(extraOut, f, id);
    if (t === TN) tIn.push(id);
    else pushMap(extraIn, t, id);
  };
  const addEnd = (c: End, ci: number, isSrc: boolean) => {
    const [cs, cd] = isSrc ? [ci, -1] : [-1, ci];
    if (c.node != null) return addV(isSrc ? SN : c.node, isSrc ? c.node : TN, -1, 0, 0, cs, cd);
    addV(isSrc ? SN : P.EA[c.edge], isSrc ? P.EB[c.edge] : TN, c.edge, isSrc ? c.s : 0, isSrc ? 1 : c.s, cs, cd);
    if (!P.edges[c.edge].oneway)
      addV(isSrc ? SN : P.EB[c.edge], isSrc ? P.EA[c.edge] : TN, c.edge, isSrc ? c.s : 1, isSrc ? 0 : c.s, cs, cd);
  };
  src.forEach((c, i) => addEnd(c, i, true));
  dst.forEach((c, i) => addEnd(c, i, false));
  src.forEach((a, ai) =>
    dst.forEach((b, bi) => {
      if (a.edge != null && a.edge === b.edge && (b.s >= a.s || !P.edges[a.edge].oneway))
        addV(SN, TN, a.edge, a.s, b.s, ai, bi);
    }),
  );
  const W = TIME.violation,
    eOf = (a: number) => (a < 0 ? -1 : a < B ? a >> 1 : vArcs[a - B].e),
    fwdOf = (a: number) => (a < B ? (a & 1) === 0 : vArcs[a - B].fwd);
  const nodeOf = (a: number, to: boolean) =>
    a < B ? ((a & 1) === (to ? 1 : 0) ? P.EA[a >> 1] : P.EB[a >> 1]) : to ? vArcs[a - B].t : vArcs[a - B].f;
  const costOf = (a: number) => (a < B ? bCost[a] : vArcs[a - B].cost);
  const hOf = (a: number, e: number) =>
    a < B ? (P.L[e] < 0.3 ? NaN : (a & 1) === 0 ? P.hd[e] : P.hd[e] + Math.PI) : vArcs[a - B].head;
  const trans = (i: number, o: number, real?: boolean) => {
    const ei = eOf(i),
      eo = eOf(o);
    if (eo < 0) return 0;
    const ki = ei < 0 ? NONE : P.kind[ei],
      ko = P.kind[eo],
      ri = ei < 0 ? NONE : P.run[ei],
      ro = P.run[eo],
      entered = ro !== ri && ro !== WALK;
    const t = entered ? (ro === ESC ? TIME.escalatorBoard : ro === LIFT ? TIME.liftWait : 0) : 0;
    if (real) return t;
    let c =
      t +
      (entered
        ? (Math.abs(P.dz[eo]) > 0.5 || ko === LIFT || ro !== ko ? TIME.levelChange : 0) +
          (ro === STAIRS && S.fewer ? TIME.fewerStairsEntry : 0)
        : 0);
    const nm = P.tmask[eo] & ~(ei < 0 ? 0 : P.tmask[ei]) & S.active;
    if (nm)
      c +=
        (nm & V_STAIRS ? W.stairs : 0) +
        (nm & V_ESC ? W.escalator : 0) +
        (nm & V_WCF ? W.wheelchair : 0) +
        (nm & V_STEEP ? W.steep : 0);
    if (ei >= 0 && ki !== LIFT && ko !== LIFT) {
      const h1 = hOf(i, ei),
        h2 = hOf(o, eo),
        a = h1 === h1 && h2 === h2 ? Math.abs(angleDiff(h1, h2)) * DEG : 0;
      if (a > TIME.turnFrom) c += (TIME.turnMax * (a - TIME.turnFrom)) / (180 - TIME.turnFrom);
      if (ki === WALK && ko === WALK && !!P.edges[ei].outdoor !== !!P.edges[eo].outdoor) c += TIME.outdoorSwitch;
    }
    return c;
  };
  return {
    P,
    S,
    closed,
    src,
    dst,
    B,
    SN,
    TN,
    nA: B + vArcs.length,
    vArcs,
    sOut,
    tIn,
    bCost,
    bTime,
    extraOut,
    extraIn,
    eOf,
    fwdOf,
    nodeOf,
    costOf,
    trans,
    through: false as boolean,
    wantedPoint: undefined as XYL | undefined,
    wanted: undefined as End | undefined,
  };
}
type Query = ReturnType<typeof makeQuery>;
function dijkstra(Q: Query, rev: boolean) {
  const { P, closed, extraOut, extraIn, eOf, fwdOf, nodeOf, costOf } = Q;
  const dist = new Float64Array(Q.nA).fill(Infinity),
    link = new Int32Array(Q.nA).fill(-1),
    hk: number[] = [],
    hv: number[] = [];
  const push = (key: number, val: number) => {
    let i = hk.push(key) - 1;
    hv.push(val);
    for (let p = (i - 1) >> 1; i > 0 && hk[p] > key; i = p, p = (i - 1) >> 1) {
      hk[i] = hk[p];
      hv[i] = hv[p];
    }
    hk[i] = key;
    hv[i] = val;
  };
  for (const a of rev ? Q.tIn : Q.sOut) {
    const d = (rev ? 0 : Q.trans(-1, a)) + costOf(a);
    if (d < dist[a]) push((dist[a] = d), a);
  }
  while (hk.length) {
    const a = hv[0],
      d = hk[0],
      lk = hk.pop()!,
      lv = hv.pop()!,
      n = hk.length;
    if (n) {
      let i = 0;
      for (let c = 1; c < n; i = c, c = 2 * i + 1) {
        if (c + 1 < n && hk[c + 1] < hk[c]) c++;
        if (hk[c] >= lk) break;
        hk[i] = hk[c];
        hv[i] = hv[c];
      }
      hk[i] = lk;
      hv[i] = lv;
    }
    if (d > dist[a]) continue;
    const v = nodeOf(a, !rev);
    if (v === (rev ? Q.SN : Q.TN)) {
      if (rev) continue;
      return { dist, link, goal: a };
    }
    const ea = eOf(a),
      fa = fwdOf(a);
    for (const list of [v < P.N ? (rev ? P.ins[v] : P.outs[v]) : null, (rev ? extraIn : extraOut).get(v)])
      if (list)
        for (const b of list) {
          const eb = eOf(b);
          if ((closed && eb >= 0 && closed[eb]) || (eb >= 0 && eb === ea && fwdOf(b) !== fa)) continue;
          const nd = d + (rev ? Q.trans(b, a) : Q.trans(a, b)) + costOf(b);
          if (nd < dist[b]) {
            link[b] = a;
            push((dist[b] = nd), b);
          }
        }
  }
  return { dist, link, goal: -1 };
}
function traceArcs(link: Int32Array, start: number, cost: number, reverse = false): Arcs {
  const arcs: Arcs = [];
  for (let a = start; a >= 0; a = link[a]) arcs.push(a);
  if (reverse) arcs.reverse();
  arcs.cost = cost;
  return arcs;
}
const forward = (Q: Query): Arcs | null =>
  (({ dist, link, goal }) => (goal < 0 ? null : traceArcs(link, goal, dist[goal], true)))(dijkstra(Q, false));
function reconstruct(Q: Query, arcs: Arcs) {
  const { P, S, B, SN, TN, vArcs, bTime, src, dst, nodeOf, eOf } = Q;
  const endPt = (id: number, to: boolean): XYL => {
    if (id < B) return pt3(P.nodes[nodeOf(id, to)]);
    const v = vArcs[id - B],
      n = to ? v.t : v.f;
    return v.e < 0
      ? pt3(n === TN ? dst[v.cd].point : n === SN ? src[v.cs].point : P.nodes[n])
      : lerp3(P.nodes[P.EA[v.e]], P.nodes[P.EB[v.e]], to ? v.s1 : v.s0);
  };
  type Seg = {
    kind: StationEdgeKind;
    edge: number;
    len: number;
    hlen: number;
    time: number;
    dz: number;
    l0: number;
    l1: number;
    outdoor: boolean;
    warn: boolean;
  };
  const pts: XYL[] = [],
    segs: Seg[] = [],
    nodesOut: number[] = [];
  let used = 0,
    pendingTime = 0;
  arcs.forEach((a, i) => {
    const p0 = endPt(a, false),
      p1 = endPt(a, true),
      to = nodeOf(a, true),
      fromN = nodeOf(a, false);
    if (!pts.length) pts.push(p0);
    if (!nodesOut.length && fromN < P.N) nodesOut.push(fromN);
    if (to < P.N && nodesOut.at(-1) !== to) nodesOut.push(to);
    const e = eOf(a),
      k = e < 0 ? NONE : P.kind[e],
      m = e < 0 ? 0 : P.vmask[e] & S.active;
    const t = Q.trans(i ? arcs[i - 1] : -1, a, true) + (a < B ? bTime[a] : vArcs[a - B].time);
    used |= m;
    const prev = pts.at(-1)!;
    if (Math.abs(prev[0] - p1[0]) < 1e-6 && Math.abs(prev[1] - p1[1]) < 1e-6 && Math.abs(prev[2] - p1[2]) < 1e-6)
      return void (pendingTime += t);
    const hl = h2(p0, p1),
      dzs = P.zf(p1[2]) - P.zf(p0[2]),
      flat = e >= 0 ? P.L[e] * (a < B ? 1 : Math.abs(vArcs[a - B].s1 - vArcs[a - B].s0)) : hl;
    segs.push({
      kind: KIND_NAMES[k === NONE ? WALK : k] as StationEdgeKind,
      edge: e,
      hlen: hl,
      time: t + pendingTime,
      dz: dzs,
      l0: p0[2],
      l1: p1[2],
      len: k === LIFT ? 0 : k === WALK && Math.abs(dzs) < 0.05 ? flat : Math.hypot(flat, dzs),
      outdoor: e >= 0 && !!P.edges[e].outdoor,
      warn: !!m,
    });
    pendingTime = 0;
    pts.push(p1);
  });
  if (pendingTime && segs.length) segs.at(-1)!.time += pendingTime;
  const first = arcs[0],
    last = arcs.at(-1)!;
  return {
    pts,
    segs,
    nodes: nodesOut,
    used,
    cost: arcs.cost,
    srcCand: first >= B ? src[vArcs[first - B].cs] : src[0],
    dstCand: last >= B ? dst[vArcs[last - B].cd] : dst[0],
  };
}
// ---------- Words, places & steps ----------
function articled(name: string) {
  const one = (raw: string, first: boolean) => {
    const n = String(raw).trim(),
      low = n.toLowerCase(),
      lv = /^level\s*(-?\d+)$/.exec(low);
    if (lv) return `level ${lvTag(+lv[1])}`;
    if (/^(street|ground|track|platform) level$/.test(low)) return low;
    return GENERIC.test(low)
      ? (first ? 'the ' : '') + low.replace(/^the /, '')
      : first && !n.includes(',') && GENERIC_TAIL.test(n)
        ? 'the ' + n
        : n;
  };
  const parts = String(name)
      .trim()
      .split(/\s+and\s+/),
    firstG = GENERIC.test(parts[0].trim().toLowerCase());
  return parts.length === 1
    ? one(parts[0], true)
    : parts.map((p, i) => one(p, i === 0 || (GENERIC.test(p.trim().toLowerCase()) && !firstG))).join(' and ');
}
const levelObj = (model: StationModel, level: number) =>
  ((b) => (b && Math.abs(b.id - level) < 0.5 ? b : null))(bestOf(model.levels || [], (l) => Math.abs(l.id - level)));
const levelName = (model: StationModel, level: number) =>
  ((l) => (l?.name ? articled(l.name) : `level ${lvTag(Math.round(level))}`))(levelObj(model, level));
const usefulName = (P: Prepared, name: string | undefined) => {
  if (!name || !String(name).trim()) return false;
  P.stationNames ||= new Set([P.model.name, ...(P.model.stops || []).map((s) => s.name)].filter(Boolean).map(normName));
  const n = normName(name),
    base = normName(P.model.name || '');
  return (
    !P.stationNames.has(n) &&
    !(base && new RegExp(`^${base} (bahnhof|hauptbahnhof|hbf|bhf|station|gare|stazione)$`).test(n))
  );
};
const placeObj = (
  kind: Place['kind'],
  text: string,
  prep: string,
  refs?: string[],
  key = text ? 'T' + text.toLowerCase() : '',
): Place => ({ key, kind, text, prep, refs });
const platPlace = (refs: string[], keys: string[]): Place =>
  placeObj(
    'platform',
    `platform ${keys.find((x) => x && refs.includes(x)) || refs.join('/')}`,
    'along',
    refs,
    'P' + refs.join('/'),
  );
const platFromList = (list: StationArea[], keys: string[]) =>
  list
    .map((A) => {
      const refs = A.kind === 'platform' ? platformRefs(A) : [];
      return refs.length && refs.every((r) => /^\d+$/.test(platformKey(r))) ? platPlace(refs, keys) : null;
    })
    .find(Boolean) || null;
const areaPlace = (P: Prepared, A: StationArea) =>
  !A || !usefulName(P, A.name)
    ? null
    : placeObj(
        A.kind === 'plaza' ? 'plaza' : A.kind === 'platform' ? 'platform' : 'floor',
        articled(A.name!),
        A.kind === 'plaza' || SQUARE.test(A.name!) ? 'across' : A.kind === 'platform' ? 'along' : 'through',
        A.kind === 'platform' ? platformRefs(A) : undefined,
      );
const edgePlace = (P: Prepared, ed: StationEdge | null) =>
  ed && usefulName(P, ed.name)
    ? placeObj('edge', articled(ed.name!), SQUARE.test(ed.name!) ? 'across' : 'along')
    : null;
function placeOf(P: Prepared, p: XYL, q: XYL, edge: number, keys: string[]) {
  const lv = (p[2] + q[2]) / 2,
    list = areasAt(P, (p[0] + q[0]) / 2, (p[1] + q[1]) / 2, lv),
    pp = platFromList(list, keys);
  if (pp) return pp;
  const ed = edge >= 0 ? P.edges[edge] : null,
    named = list.map((A) => areaPlace(P, A)).find(Boolean) || null,
    ep = edgePlace(P, ed);
  const lr = Math.round(lv),
    l = lr !== 0 && Math.abs(lv - lr) <= 0.15 ? levelObj(P.model, lr) : null;
  const lp =
    l?.name && !/^(level\s*-?\d+|(street|ground|track|platform) level)$/i.test(l.name.trim())
      ? placeObj('level', articled(l.name), /(deck|terrace|square|platz|plaza)$/i.test(l.name) ? 'across' : 'through')
      : null;
  return (ed?.outdoor ? ep || named : named || ep) || lp || placeObj('', '', '');
}
function platformAtNode(P: Prepared, pt: XYL) {
  if (!P.platNodes) {
    P.platNodes = new Map();
    for (const s of P.model.stops || []) {
      const k = platformKey(s.ref);
      if (/^\d+$/.test(k))
        for (const n of stopNodes(P, s)) {
          const p = P.nodes[n],
            key = `${rd(p[0])},${rd(p[1])},${rd(p[2])}`;
          if (!P.platNodes.get(key)?.includes(k)) pushMap(P.platNodes, key, k);
        }
    }
  }
  const ks = P.platNodes.get(`${rd(pt[0])},${rd(pt[1])},${rd(pt[2])}`);
  return ks ? ks.slice().sort((a, b) => +a - +b) : null;
}
const sectorShort = (n: string[]) => (n.length === 1 ? n[0] : `${n[0]}–${n.at(-1)}`);
const sectorText = (n: string[]) => `${n.length === 1 ? 'sector' : 'sectors'} ${sectorShort(n)}`;
function buildSteps(
  P: Prepared,
  pts: XYL[],
  segs: ReturnType<typeof reconstruct>['segs'],
  ctx: {
    toStop?: StationStop | null;
    fromStop?: StationStop | null;
    label?: string;
    toSectors?: string[] | false | null;
  },
) {
  const S = [0];
  for (const s of segs) S.push(S.at(-1)! + s.len);
  type Run = { kind: StationEdgeKind; dir: 'up' | 'down' | null; a: number; b: number };
  const runs: Run[] = [];
  segs.forEach((s, i) => {
    const dir =
      s.kind === 'walk'
        ? null
        : Math.abs(s.l1 - s.l0) > 1e-6
          ? s.l1 > s.l0
            ? 'up'
            : 'down'
          : Math.abs(s.dz) > 0.2
            ? s.dz > 0
              ? 'up'
              : 'down'
            : null;
    const r = runs.at(-1);
    if (r && r.kind === s.kind && r.dir === dir) r.b = i + 1;
    else runs.push({ kind: s.kind, dir, a: i, b: i + 1 });
  });
  for (let i = 0; i < runs.length; i++) {
    const r = runs[i],
      p = runs[i - 1],
      n = runs[i + 1];
    if (r.kind !== 'walk' || S[r.b] - S[r.a] >= 10 || runs.length === 1 || (!p && !n)) continue;
    if (p && n && p.kind === n.kind && p.dir === n.dir)
      runs.splice(i - 1, 3, { kind: p.kind, dir: p.dir, a: p.a, b: n.b });
    else {
      if (p) p.b = r.b;
      else n.a = r.a;
      runs.splice(i, 1);
    }
    i = -1;
  }
  const targetKey = ctx.toStop ? platformKey(ctx.toStop.ref) : '',
    fromKey = ctx.fromStop ? platformKey(ctx.fromStop.ref) : '',
    half = S[segs.length] / 2;
  const place = segs.map((s, i) =>
    s.kind === 'walk'
      ? placeOf(P, pts[i], pts[i + 1], s.edge, S[i] < half ? [fromKey, targetKey] : [targetKey, fromKey])
      : null,
  );
  const heading = (i: number, back: boolean, [a, b]: [number, number], win = 10) => {
    let d = 0,
      j = i,
      [px, py] = pts[i];
    for (let k = back ? j - 1 : j; k >= a && k < b && segs[k].kind !== 'elevator'; k = back ? j - 1 : j) {
      [px, py] = pts[(j += back ? -1 : 1)];
      if ((d += segs[k].hlen) >= win) break;
    }
    return d < Math.min(2, win)
      ? NaN
      : back
        ? Math.atan2(pts[i][1] - py, pts[i][0] - px)
        : Math.atan2(py - pts[i][1], px - pts[i][0]);
  };
  const out: Run[] = [];
  for (const r of runs) {
    if (r.kind !== 'walk') {
      out.push(r);
      continue;
    }
    const parts: { key: string; a: number; b: number }[] = [];
    for (let i = r.a; i < r.b; i++) {
      const k = place[i]!.key,
        last = parts.at(-1);
      if (last?.key === k) last.b = i + 1;
      else parts.push({ key: k, a: i, b: i + 1 });
    }
    while (parts.length > 1) {
      const mi = parts.reduce(
        (b, p, i) => (S[p.b] - S[p.a] < 15 && (b < 0 || S[p.b] - S[p.a] < S[parts[b].b] - S[parts[b].a]) ? i : b),
        -1,
      );
      if (mi < 0) break;
      const p = parts[mi],
        prev = parts[mi - 1],
        next = parts[mi + 1];
      const into = !prev ? next : !next ? prev : S[prev.b] - S[prev.a] >= S[next.b] - S[next.a] ? prev : next;
      [into.a, into.b] = [Math.min(into.a, p.a), Math.max(into.b, p.b)];
      parts.splice(mi, 1);
      for (let i = 1; i < parts.length; i++)
        if (parts[i].key === parts[i - 1].key) parts[i - 1].b = parts.splice(i--, 1)[0].b;
    }
    for (const p of parts) {
      let lastCut = p.a;
      const cut: number[] = [],
        lim: [number, number] = [p.a, p.b];
      for (let i = p.a + 1; i < p.b; i++) {
        if (S[i] - S[lastCut] < 20 || S[p.b] - S[i] < 20) continue;
        let bi = i,
          ba = Math.abs(angleDiff(heading(i, true, lim), heading(i, false, lim))) * DEG;
        if (!(ba >= 45)) continue;
        for (let j = i + 1; j < p.b && S[j] - S[i] <= 10 && S[p.b] - S[j] >= 20; j++) {
          const aj = Math.abs(angleDiff(heading(j, true, lim), heading(j, false, lim))) * DEG;
          if (aj > ba) [ba, bi] = [aj, j];
        }
        cut.push((lastCut = i = bi));
      }
      [...cut, p.b].forEach((b, idx) => out.push({ kind: 'walk', dir: null, a: idx ? cut[idx - 1] : p.a, b }));
    }
  }
  const endPt = pts.at(-1)!,
    lastWalk = out.at(-1)?.kind === 'walk' ? out.length - 1 : -1;
  const arriveSector = ctx.toSectors && ctx.toSectors.length ? ctx.toSectors : null;
  let lastPlaceText: string | null = null;
  const steps: StationRouteStep[] = out.map((r, ri) => {
    const from = r.a,
      to = r.b,
      level = pts[from][2],
      toLevel = pts[to][2],
      rLen = S[to] - S[from],
      slice = segs.slice(from, to);
    const pr = ri > 0 && r.kind !== 'elevator' && out[ri - 1].kind !== 'elevator' ? out[ri - 1] : null;
    const deg = pr
      ? angleDiff(
          heading(from, true, [pr.a, pr.b]),
          heading(from, false, r.kind === 'walk' ? [r.a, r.b] : [r.a, r.a + 1], r.kind === 'walk' ? 10 : 0.3),
        ) * DEG
      : NaN;
    const a = Math.abs(deg);
    const turn: StationRouteTurn | null = !isFinite(deg)
      ? null
      : a < 30
        ? 'straight'
        : a > 150
          ? 'around'
          : a < 60
            ? deg > 0
              ? 'bear-left'
              : 'bear-right'
            : deg > 0
              ? 'left'
              : 'right';
    const st: StationRouteStep = {
      kind: r.kind,
      from,
      to,
      level,
      toLevel,
      dir: r.dir,
      len: Math.round(rLen),
      seconds: Math.round(slice.reduce((t, s) => t + s.time, 0)),
      text: '',
      ...(slice.some((s) => s.warn) ? { warn: true as const } : {}),
      ...(turn ? { turn } : {}),
    };
    if (r.kind === 'walk') {
      const m = new Map<string, number>();
      for (let i = r.a; i < r.b; i++) if (place[i]) m.set(place[i]!.key, (m.get(place[i]!.key) || 0) + segs[i].len);
      const bk = [...m].reduce((b, x) => (x[1] > b[1] ? x : b), ['', -1] as [string, number])[0];
      const pl = place.slice(r.a, r.b).find((p) => p?.key === bk) || null,
        prevWalk = ri > 0 && out[ri - 1].kind === 'walk';
      let tail = pl?.text
        ? ((st.place = pl.text),
          prevWalk && lastPlaceText === pl.text ? '' : ` ${pl.prep ? pl.prep + ' ' : ''}${pl.text}`)
        : '';
      if (ri === lastWalk && arriveSector && pl?.kind === 'platform' && h2(endPt, pts[from]) > 12)
        tail += ` to ${sectorText(arriveSector)}`;
      const d = fmtDist(rLen);
      st.text =
        turn === 'straight' && prevWalk
          ? `Keep straight on for ${d}${tail}`
          : turn && turn !== 'straight'
            ? `${TURN_WORDS[turn]} and walk ${d}${tail}`
            : `Walk ${d}${tail}`;
      lastPlaceText = pl?.text || null;
    } else {
      const fromL = Math.round(level),
        toL = Math.round(toLevel),
        nw = out[ri + 1];
      let firstPlatform: Place | null = null,
        edgeName: Place | null = null,
        firstArea: Place | null = null;
      if (fromL !== toL && nw?.kind === 'walk')
        for (let i = nw.a, d = 0; i < segs.length && segs[i].kind === 'walk' && d < 60; d += segs[i++].len) {
          if (d < 10 && !firstPlatform && place[i]?.kind === 'platform' && place[i]!.text) firstPlatform = place[i];
          if (i === nw.a && (place[i]?.kind === 'floor' || place[i]?.kind === 'plaza') && place[i]!.text)
            firstArea = place[i];
          if (!edgeName && segs[i].edge >= 0) edgeName = edgePlace(P, P.edges[segs[i].edge]);
        }
      const list = fromL !== toL ? areasAt(P, pts[to][0], pts[to][1], pts[to][2]) : [],
        pk = fromL !== toL ? platformAtNode(P, pts[to]) : null;
      const ap =
        fromL === toL
          ? null
          : platFromList(list, [targetKey]) ||
            (pk && platPlace(pk, [targetKey])) ||
            firstPlatform ||
            list.map((A) => areaPlace(P, A)).find(Boolean) ||
            (!list.length && firstArea) ||
            edgeName ||
            placeObj('level', levelName(P.model, pts[to][2]), 'through');
      if (ap) st.place = ap.text;
      const verb = r.kind === 'stairs' && fromL === toL && rLen < 6 ? 'take the steps' : `take ${CONN_NOUN[r.kind]}`;
      st.text = cap(
        `${turn === 'left' || turn === 'right' || turn === 'around' ? `${TURN_WORDS[turn]} and ` : ''}${verb}${r.dir ? ` ${r.dir}` : ''}${ap ? ` to ${ap.text}` : ''}`,
      );
      lastPlaceText = null;
    }
    return st;
  });
  const last = pts.length - 1;
  steps.push({
    kind: 'arrive',
    from: last,
    to: last,
    level: pts[last][2],
    toLevel: pts[last][2],
    dir: null,
    len: 0,
    seconds: 0,
    text: (ctx.label || 'Arrive') + (arriveSector ? `, ${sectorText(arriveSector)}` : ''),
    ...(arriveSector ? { sector: sectorShort(arriveSector) } : {}),
  });
  return steps;
}
const stopOf = (model: StationModel, c: End | null | undefined) =>
  c && (c.stop || (c.node != null ? (model.stops || []).find((x) => x.node === c.node) : null));
const sectorDists = (P: Prepared, key: string, pt: XYL, only?: string) => ({
  bestSpan: bestOf(
    (P.model.sectorSpans || [])
      .filter((sp) => sp?.a && sp.b && platformKey(sp.ref) === key && (!only || String(sp.name) === only))
      .map((sp) => ({ name: String(sp.name), d: lineDist(pt[0], pt[1], [sp.a, sp.b]) })),
    (x) => x.d,
  ),
  bestMark: bestOf(
    sectorsOf(P.model, key)
      .filter((s) => !only || String(s.name) === only)
      .map((s) => ({ name: String(s.name), d: h2(s.xy || P.nodes[s.node!], pt) })),
    (x) => x.d,
  ),
});
function assumed(
  P: Prepared,
  stop: StationStop,
  pt: XYL,
  segs: ReturnType<typeof reconstruct>['segs'],
  atStart: boolean,
): StationRouteAssumed {
  const { bestSpan, bestMark } = sectorDists(P, platformKey(stop.ref), pt),
    sector = (bestSpan && bestSpan.d <= 30 ? bestSpan : bestMark)?.name;
  let conn: StationRouteConnectorKind | null = null,
    d = 0;
  for (const s of atStart ? segs : segs.slice().reverse()) {
    if (s.kind !== 'walk') {
      conn = s.kind;
      break;
    }
    if ((d += s.len) > 15) break;
  }
  const where = conn ? CONN_NOUN[conn] : null,
    pre = atStart ? 'from' : 'to',
    noun = nounFor(stop) === 'Platform' ? 'platform' : 'stop';
  const text = where
    ? `${pre} ${where}${sector ? ` at sector ${sector}` : ''}`
    : sector
      ? `${pre} sector ${sector}`
      : atStart
        ? `from the end of the ${noun} nearest your way`
        : `to the end of the ${noun} you reach first`;
  return { xy: [rd(pt[0]), rd(pt[1])], ...(sector ? { sector } : {}), text };
}
// ---------- Route, warm, why & sectorTimes ----------
function plan(model: StationModel, from: RouteEnd, to: RouteEnd, prefs: StationRoutePrefs | null | undefined) {
  if (!model?.graph) return { fail: 'unknown-position' as StationRouteWhy };
  const P = prepare(model),
    S = settings(prefs),
    C = closedFor(P, S.date),
    src = resolve(model, from, S.date),
    dst = resolve(model, to, S.date);
  const unknown = (ep: RouteEnd): StationRouteWhy =>
    ep?.stop
      ? 'unknown-stop'
      : ep?.entrance != null
        ? 'unknown-entrance'
        : ep?.node != null
          ? 'unknown-node'
          : 'unknown-position';
  if (!src.length) return { fail: unknown(from) };
  if (!dst.length) return { fail: unknown(to) };
  const closures: StationRouteClosure[] = [],
    seenObj = new Set(),
    seenKey = new Set();
  const addClosure = (s: ClosureSrc) => {
    if (seenObj.has(s.obj) || !seenObj.add(s.obj)) return;
    const c = s.obj.closed,
      st = s.what === 'stop' ? s.obj : null,
      obj = c && typeof c === 'object' ? c : null;
    const o: StationRouteClosure = {
      what: s.what,
      ...(s.kind ? { kind: s.kind } : {}),
      ...(s.name ? { name: s.name } : {}),
      ...(s.ref ? { ref: s.ref } : {}),
      ...(st
        ? { ref: st.ref || '', ...(st.uic ? { uic: String(st.uic) } : {}), ...(st.mode ? { mode: st.mode } : {}) }
        : {}),
      ...(obj?.note ? { note: obj.note } : {}),
      ...(obj?.from ? { from: obj.from } : {}),
      ...(obj?.until ? { until: obj.until } : {}),
    };
    const key = o.note
      ? `${o.what === 'stop' || o.what === 'entrance' ? o.what + o.ref + o.name : 'way'}|${o.note}`
      : `${o.what}|${o.kind}|${o.name}|${o.ref}|${o.until}`;
    if (!seenKey.has(key) && seenKey.add(key)) closures.push(o);
  };
  for (const c of [src[0], dst[0]]) {
    if (c.closedStop) addClosure({ what: 'stop', obj: c.stop!, name: c.stop!.name || '' });
    if (c.closedEntrance) addClosure({ what: 'entrance', obj: c.entrance!, name: c.entrance!.name || '' });
  }
  let Q = makeQuery(P, S, C.any ? C.mask : null, src, dst),
    arcs = forward(Q),
    incomplete = false;
  if (C.any) {
    const Q0 = makeQuery(P, S, null, src, dst),
      arcs0 = forward(Q0);
    if (!arcs0) return { fail: 'not-connected' as StationRouteWhy };
    const blocking = arcs0.flatMap((a) => ((e) => (e >= 0 && C.mask[e] ? C.by.get(e) || [] : []))(Q0.eOf(a)));
    if (!arcs) {
      incomplete = true;
      const seen = new Uint8Array(P.N + 2),
        stack: number[] = [],
        target = dst[0].point;
      const visit = (v: number) => {
        if (v < P.N && !seen[v] && (seen[v] = 1)) stack.push(v);
      };
      for (const a of Q.sOut) visit(Q.nodeOf(a, true));
      while (stack.length)
        for (const b of P.outs[stack.pop()!]) if (!C.mask[b >> 1]) visit(b & 1 ? P.EA[b >> 1] : P.EB[b >> 1]);
      let best = -1,
        bd = Infinity;
      for (let v = 0; v < P.N; v++)
        if (seen[v]) {
          const d = h2(P.nodes[v], target) + 15 * Math.abs(P.nodes[v][2] - target[2]);
          if (d < bd) [bd, best] = [d, v];
        }
      if (best < 0 || src.some((c) => c.node === best)) [Q, arcs, incomplete, Q0.through] = [Q0, arcs0, false, true];
      else {
        Q = makeQuery(P, S, C.mask, src, [{ node: best, point: pt3(P.nodes[best]), dist: 0 }]);
        arcs = forward(Q);
        if (!arcs) return { fail: 'closed' as StationRouteWhy };
        [Q.wantedPoint, Q.wanted] = [target, dst[0]];
      }
    }
    blocking.forEach(addClosure);
  } else if (!arcs) return { fail: 'not-connected' as StationRouteWhy };
  return { fail: undefined, P, S, Q, r: reconstruct(Q, arcs), closures, incomplete, through: Q.through };
}
function route(
  model: StationModel,
  from: RouteEnd,
  to: RouteEnd,
  prefs?: StationRoutePrefs | null,
): StationRouteResult | null {
  const pl = plan(model, from, to, prefs);
  if (pl.fail) return null;
  const { P, S, Q, r, closures, incomplete } = pl,
    dc = incomplete ? Q.wanted! : r.dstCand,
    sc = r.srcCand;
  const toStop = stopOf(model, dc),
    fromStop = stopOf(model, sc),
    still = r.segs.length === 0,
    same = !incomplete && still;
  const pts = still ? [r.pts[0], r.pts[0].slice() as XYL] : r.pts,
    segs = r.segs;
  const en =
    !toStop && dc
      ? dc.entrance || (dc.node != null ? (model.entrances || []).find((x) => x.node === dc.node) : null)
      : null;
  let label =
    (incomplete
      ? 'As close as the route can get'
      : toStop
        ? toStop.ref
          ? `${nounFor(toStop)} ${toStop.ref}`
          : toStop.name || null
        : en
          ? en.name || 'Exit'
          : null) || 'Arrive';
  if (same) {
    const k1 = fromStop ? platformKey(fromStop.ref) : '',
      k2 = toStop ? platformKey(toStop.ref) : '',
      n = nounFor(toStop);
    label =
      toStop && (!fromStop || k1 === k2)
        ? toStop.ref
          ? `Stay ${n === 'Platform' ? 'on' : 'at'} ${n.toLowerCase()} ${toStop.ref}`
          : `You are at ${toStop.name || 'the stop'}`
        : toStop
          ? n === 'Platform'
            ? `${label} is across the same platform`
            : `${label} is at the same stop`
          : `You are at ${label === 'Arrive' ? 'the destination' : label}`;
  }
  const steps: StationRouteStep[] = still
    ? [
        {
          kind: 'arrive',
          from: 0,
          to: 1,
          level: pts[0][2],
          toLevel: pts[1][2],
          dir: null,
          len: 0,
          seconds: 0,
          text: label,
        },
      ]
    : buildSteps(P, pts, segs, {
        toStop: incomplete ? null : toStop,
        fromStop,
        label,
        toSectors: !incomplete && dc?.sectors,
      });
  let length = 0,
    seconds = 0;
  const dists = [0, ...segs.map((s) => ((seconds += s.time), rd((length += s.len)))), ...(still ? [0] : [])];
  const out: StationRouteResult = {
    points: pts.map((p) => [rd(p[0]), rd(p[1]), rd(p[2])]),
    nodes: r.nodes,
    length: Math.round(length),
    seconds: Math.round(seconds),
    steps,
    dists,
    edges: still ? [-1] : segs.map((s) => s.edge),
    fromDist: rd(sc?.dist || 0),
    toDist: rd(incomplete ? h2(pts.at(-1)!, Q.wantedPoint!) : dc?.dist || 0),
    ...(same ? { same: true as const } : {}),
    ...(fromStop && sc.stop ? { fromStop } : {}),
    ...(toStop && dc.stop ? { toStop } : {}),
    ...(sc?.sectors ? { fromSectors: sc.sectors } : {}),
    ...(dc?.sectors && !incomplete ? { toSectors: dc.sectors } : {}),
    ...(sc?.at ? { fromAt: true } : {}),
    ...(dc?.at && !incomplete ? { toAt: true } : {}),
    ...(incomplete ? { incomplete: true as const } : {}),
    ...(pl.through ? { throughClosed: true as const } : {}),
  };
  if (!same && sc?.onPlatform) {
    const fa = (out.fromAssumed = assumed(P, sc.stop!, pts[0], segs, true));
    if (fa.sector && from?.stop) {
      const k = platformKey(sc.stop!.ref),
        st = sectorTimes(model, { stop: { uic: from.stop.uic, ref: k } }, to, prefs);
      const sd = st && st.best !== fa.sector ? sectorDists(P, k, pts[0], st.best) : null;
      if (sd && Math.min(sd.bestSpan?.d ?? Infinity, sd.bestMark?.d ?? Infinity) <= 25)
        [fa.text, fa.sector] = [fa.text.replace(`sector ${fa.sector}`, `sector ${st!.best}`), st!.best];
    }
  }
  if (!same && !incomplete && dc?.onPlatform) out.toAssumed = assumed(P, dc.stop!, pts.at(-1)!, segs, false);
  const sentences: string[] = [];
  const relaxed: StationRouteRelaxed[] = [
    ...(r.used & (V_WCF | V_STEEP) || (S.wheel && r.used & (V_STAIRS | V_ESC)) ? ['wheelchair' as const] : []),
    ...(S.stepFree && r.used & (V_STAIRS | V_ESC) ? ['stepFree' as const] : []),
    ...(S.noEsc && r.used & V_ESC ? ['noEscalators' as const] : []),
  ];
  if (relaxed.length) {
    out.relaxed = relaxed;
    const what = [
      ...(r.used & V_STAIRS ? ['stairs'] : []),
      ...(r.used & V_ESC ? ['an escalator'] : []),
      ...(r.used & V_WCF ? ['a part marked not suitable for wheelchairs'] : []),
      ...(r.used & V_STEEP ? ['a steep slope'] : []),
    ];
    const lead = S.wheel
      ? 'No wheelchair-accessible way here'
      : S.stepFree
        ? 'No step-free way here'
        : 'No way here without escalators';
    sentences.push(`${lead}: this route has ${what.join(' and ')}.`);
  }
  if (closures.length) {
    out.closed = closures;
    const said = closures.filter(
      (c) =>
        !(
          c.what === 'stop' &&
          !c.note &&
          closures.some((a) => a.what === 'area' && a.ref?.split('/').includes(platformKey(c.ref)))
        ),
    );
    sentences.push(...[...new Set(said.map(closureSentence))].slice(0, 2));
    if (incomplete) sentences.push('This route goes as close as it can.');
    if (pl.through) sentences.push('The way out goes through the closed part.');
  }
  if (sentences.length) out.notice = sentences.join(' ');
  return out;
}
function sectorTimes(
  model: StationModel,
  from: RouteEnd,
  to: RouteEnd,
  prefs?: StationRoutePrefs | null,
): StationRouteSectorTimes | null {
  if (!model?.graph || !from?.stop) return null;
  const P = prepare(model),
    S = settings(prefs),
    C = closedFor(P, S.date),
    key = platformKey(from.stop.ref);
  const plat = resolve(model, { stop: { uic: from.stop.uic, ref: key } }, S.date),
    secs = sectorsOf(model, key);
  if (!plat.length || !secs.length) return null;
  const level = plat[0].stop!.level ?? plat[0].point[2],
    mask = C.any ? C.mask : null;
  const aimed = secs.flatMap((s) =>
    ((aim) => (aim ? [{ aim, name: String(s.name) }] : []))(
      sectorAim(P, key, { list: [String(s.name).toUpperCase()] }, level, mask),
    ),
  );
  const dst = aimed.length ? resolve(model, to, S.date) : [];
  if (!dst.length) return null;
  const Q = makeQuery(
      P,
      S,
      mask,
      aimed.map((x) => x.aim),
      dst,
    ),
    { dist: g, link: nxt } = dijkstra(Q, true);
  const out: (StationRouteSectorTime & { _cost?: number })[] = [];
  aimed.forEach(({ name }, ci) => {
    let best = -1,
      bv = Infinity;
    for (const a of Q.sOut)
      if (Q.vArcs[a - Q.B].cs === ci && g[a] < Infinity) {
        const v = Q.trans(-1, a) + g[a];
        if (v < bv) [bv, best] = [v, a];
      }
    if (best < 0) return;
    const r = reconstruct(Q, traceArcs(nxt, best, bv)),
      conn = r.segs.find((s) => s.kind !== 'walk');
    out.push({
      name,
      seconds: Math.round(r.segs.reduce((t, s) => t + s.time, 0)),
      length: Math.round(r.segs.reduce((t, s) => t + s.len, 0)),
      via: conn ? (conn.kind as StationRouteConnectorKind) : null,
      ...(r.used ? { warn: true as const } : {}),
      _cost: bv,
    });
  });
  if (!out.length) return null;
  const best = out.reduce((b, e) =>
      e._cost! < b._cost! - 1e-6 || (Math.abs(e._cost! - b._cost!) <= 1e-6 && e.seconds < b.seconds) ? e : b,
    ),
    secsList = out.map((e) => e.seconds);
  out.forEach((e) => {
    delete e._cost;
  });
  return { best: best.name, sectors: out, spreadSeconds: Math.max(...secsList) - Math.min(...secsList) };
}
// ---------- Snap & pointAt ----------
const dists = (r: StationRoutePath) => (r.dists?.length === r.points.length ? r.dists : cumLength(r.points));
const climbCache = new WeakMap<StationRoutePath, number[]>();
const stepAt = (r: StationRoutePath, index: number) =>
  ((st) =>
    ((i) => (i >= 0 ? i : Math.max(0, st.length - 1)))(
      st.findIndex((s) => s.kind !== 'arrive' && index >= s.from && index < s.to),
    ))(r.steps || []);
function snap(
  model: StationModel,
  r: StationRoutePath | null | undefined,
  xy: StationRouteXY | { ll: LngLat },
  hint?: number | StationRouteSnapHint | null,
): StationRouteSnap | null {
  if (!r?.points?.length) return null;
  if (xy && !Array.isArray(xy) && xy.ll) xy = toLocal(model, xy.ll);
  const pts = r.points,
    D = dists(r),
    total = D.at(-1)!,
    [x, y] = xy as StationRouteXY;
  if (pts.length === 1)
    return {
      index: 0,
      t: 0,
      point: pt3(pts[0]),
      dist: Math.hypot(x - pts[0][0], y - pts[0][1]),
      along: 0,
      remaining: 0,
      step: stepAt(r, 0),
    };
  const hObj = hint && typeof hint === 'object' ? hint : null;
  const hl = typeof hint === 'number' && isFinite(hint) ? hint : hObj && isFinite(hObj.level!) ? +hObj.level! : null;
  let prev = hObj && isFinite(hObj.along!) ? (hObj as StationRouteSnapHint & { along: number }) : null,
    CL = climbCache.get(r);
  if (!CL || CL.length !== pts.length) {
    let acc = 0;
    climbCache.set(
      r,
      (CL = [0, ...pts.slice(1).map((q, i) => (acc += h2(q, pts[i]) < 0.05 ? 0 : Math.abs(q[2] - pts[i][2])))]),
    );
  }
  const climbAt = (i: number, t: number) => CL![i] + t * (CL![i + 1] - CL![i]);
  const LA = pts
    .slice(0, -1)
    .flatMap((p, i) => (h2(pts[i + 1], p) < 0.05 && Math.abs(pts[i + 1][2] - p[2]) > 0.3 ? [i] : []));
  let prevClimb = 0;
  if (prev) {
    const validIdx = nodeOk(pts.length - 1, prev.index),
      pi = validIdx ? prev.index! : segAt(D, prev.along) - 1;
    const pt = validIdx
      ? isFinite(prev.t!)
        ? prev.t!
        : 0
      : D[pi + 1] > D[pi]
        ? clamp((prev.along - D[pi]) / (D[pi + 1] - D[pi]), 0, 1)
        : 0;
    prevClimb = climbAt(pi, pt);
    if (!Number.isInteger(prev.index)) prev = { ...prev, index: pi };
  }
  let best: { score: number; index: number; t: number; point: XYL; dist: number; along: number } | null = null;
  for (let i = 0; i < pts.length - 1; i++) {
    const p = pts[i],
      q = pts[i + 1],
      dx = q[0] - p[0],
      dy = q[1] - p[1],
      l2 = dx * dx + dy * dy;
    const rawT =
      l2 > 1e-6
        ? ((x - p[0]) * dx + (y - p[1]) * dy) / l2
        : hl != null && q[2] !== p[2]
          ? (hl - p[2]) / (q[2] - p[2])
          : prev
            ? prev.index! >= i
              ? 1
              : 0
            : 0;
    const t = clamp(rawT, 0, 1),
      point = lerp3(p, q, t),
      d = Math.hypot(x - point[0], y - point[1]),
      along = D[i] + t * (D[i + 1] - D[i]);
    let score = d + (hl != null ? 10 * Math.max(0, Math.abs(point[2] - hl) - 0.3) : 0);
    if (prev) {
      const jump = along - prev.along,
        back = Math.max(-jump, (isFinite(prev.progress!) ? prev.progress! : prev.along) - along),
        dc = Math.abs(climbAt(i, t) - prevClimb);
      score += (back > 3 ? 0.5 * (back - 3) : jump > 30 ? 0.2 * (jump - 30) : 0) + (dc > 0.3 ? 15 * (dc - 0.3) : 0);
      for (const li of LA)
        score +=
          prev.index! < li && i > li
            ? Math.max(0, D[li] - prev.along - 5)
            : prev.index! > li && i < li
              ? Math.max(0, prev.along - D[li] - 5)
              : 0;
    }
    if (!best || score < best.score - 1e-9) best = { score, index: i, t, point, dist: d, along };
  }
  const progress = Math.max(best!.along, prev ? (isFinite(prev.progress!) ? prev.progress! : prev.along) : 0);
  return {
    index: best!.index,
    t: best!.t,
    point: best!.point,
    dist: best!.dist,
    along: best!.along,
    remaining: Math.max(0, total - best!.along),
    step: stepAt(r, best!.index),
    progress,
  };
}
function pointAt(r: StationRoutePath, m: number): XYL | null {
  const pts = r.points,
    D = dists(r);
  if (!pts.length) return null;
  if (!(m > 0)) return pt3(pts[0]);
  if (m >= D.at(-1)!) return pt3(pts.at(-1)!);
  let lo = 0,
    hi = D.length - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (D[mid] <= m) lo = mid;
    else hi = mid;
  }
  return lerp3(pts[lo], pts[hi], D[hi] > D[lo] ? (m - D[lo]) / (D[hi] - D[lo]) : 0);
}
export const StationRoute = {
  toLocal,
  toLngLat: (model: StationModel, xy: StationRouteXY): LngLat => frameOf(model).toLL(xy[0], xy[1]),
  z,
  route,
  snap,
  pointAt,
  sectorTimes,
  isClosed,
  notices,
  resolve,
  platformKey,
  levelName,
  TIME,
  warm(model: StationModel, prefs?: StationRoutePrefs | null) {
    if (!model?.graph) return;
    const P = prepare(model),
      S = settings(prefs);
    arcCosts(P, S);
    closedFor(P, S.date);
  },
  why: (model: StationModel, from: RouteEnd, to: RouteEnd, prefs?: StationRoutePrefs | null): StationRouteWhy | null =>
    ((pl) => pl.fail || (pl.incomplete || pl.through ? 'closed' : null))(plan(model, from, to, prefs)),
};
// ---------- Rail layout loader ----------
type LayoutPack = {
  built: string;
  stations: Record<
    string,
    {
      name: string;
      origin: LngLat;
      bbox: StationModel['bbox'];
      levels: number[];
      slabs: [number, XY[][]][];
      tracks: [number, XY[], string][];
      rooms: [number, XY[][], string, 'room' | 'roof' | 'building', number][];
      walls: [number, XY[], StationSolidWall['kind']][];
      stairs: [number, number, XY[], 'stairs' | 'escalator'][];
      lifts: [XY, number[]][];
      labels: [number, number, number, string, 'place'?][];
      evidence: string[];
      officialSlabs?: number[];
      outlineSources?: string[];
    }
  >;
};
declare const __STATION_LAYOUTS__: string | undefined;
const LAYOUTS = typeof __STATION_LAYOUTS__ === 'string' ? __STATION_LAYOUTS__ : 'stations3d/layouts',
  layoutPacks = new Map<string, Promise<LayoutPack>>();
const EVIDENCE_NOTES: [string, string][] = [
  ['outline', 'Mapped platform outlines'],
  ['kerb', 'Platform edges shown at schematic width'],
  ['axis', 'Mapped platform lines shown at schematic width'],
  ['length', 'ATLAS platform length · Position and width schematic'],
  ['paving', 'Trackside paving traced from aerial imagery · Platform boundary unknown'],
];
type StationStore = { STATION3D?: Record<string, StationModel>; STATION3D_SOLID?: Record<string, StationSolid> };
const stationWin = () => ((g) => g.window || g)(globalThis as unknown as StationStore & { window?: StationStore });
export async function loadRailLayout(key: string) {
  if (!isRailLayout(key)) throw new Error('Invalid station layout key');
  const win = stationWin(),
    uic = key.slice(5);
  if (win.STATION3D?.[key] && win.STATION3D_SOLID?.[key]) return;
  const req =
    layoutPacks.get(uic) ||
    layoutPacks
      .set(
        uic,
        fetch(`${LAYOUTS}/${uic}.json`)
          .then((r) => {
            if (!r.ok) throw new Error('Could not load the station layout');
            return r.json() as Promise<LayoutPack>;
          })
          .catch((e) => {
            layoutPacks.delete(uic);
            throw e;
          }),
      )
      .get(uic)!;
  const pack = await req,
    data = pack.stations[uic];
  if (!data) throw new Error('No layout for ' + uic);
  const zAt = (level: number) => level * 4.5,
    hasEv = (tag: string) => data.evidence.includes(tag);
  const common = {
    key,
    name: data.name,
    origin: data.origin,
    built: pack.built,
    levels: data.levels.map((id) => ({ id, z: zAt(id), name: '' })),
    attribution: [
      '© OpenStreetMap contributors (ODbL)',
      'ATLAS · opentransportdata.swiss',
      ...(hasEv('paving') ? ['SWISSIMAGE · © swisstopo'] : []),
      ...(hasEv('survey') ? ['SBB Open Data · BehiG platform edges'] : []),
      ...(data.outlineSources ?? []),
    ],
  };
  const solid: StationSolid = {
    ...common,
    rooms: [],
    pins: [],
    shell: [],
    slabs: data.slabs.map(([level, rings]) => ({ level, z: zAt(level), rings })),
    walls: data.walls.map(([level, line, kind]) => ({ level, z: zAt(level), line, kind })),
    labels: data.labels.map(
      ([level, x, y, text, kind]): StationSolidLabel => ({ x, y, z: zAt(level), text, kind: kind ?? 'platform' }),
    ),
    tracks: data.tracks.map(([level, line, railway]) => ({
      line,
      z: zAt(level) - (railway === 'tram' ? 0 : 1.1),
      kind: railway === 'narrow_gauge' || railway === 'tram' || railway === 'light_rail' ? railway : undefined,
    })),
    connectors: [
      ...data.lifts.map(([xy, stops]) => ({ kind: 'elevator' as const, xy, zs: stops.map(zAt) })),
      ...data.stairs.flatMap(([from, to, line, kind]) => {
        const dArr = cumLength(line),
          len = dArr.at(-1)!;
        return len
          ? [
              {
                kind,
                levels: [Math.min(from, to), Math.max(from, to)] as [number, number],
                width: 2,
                steps: kind === 'stairs' ? Math.max(2, Math.round(Math.abs(zAt(to) - zAt(from)) / 0.17)) : undefined,
                pts: line.map(([x, y], i): [number, number, number] => [
                  x,
                  y,
                  zAt(from + ((to - from) * dArr[i]) / len),
                ]),
              },
            ]
          : [];
      }),
    ],
  };
  for (const [level, [ring, ...holes], name, kind, height] of data.rooms)
    if (kind === 'room') solid.rooms.push({ level, ring, name, height, z: zAt(level), kind });
    else
      solid.shell.push({
        kind,
        ring,
        holes,
        name,
        base: kind === 'roof' ? zAt(level) + height - 0.35 : zAt(level),
        top: zAt(level) + height,
      });
  (win.STATION3D ||= {})[key] = {
    ...common,
    bbox: data.bbox,
    uics: [uic],
    areas: [],
    tracks: [],
    connectors: [],
    stops: [],
    entrances: [],
    pois: [],
    graph: { nodes: [], edges: [] },
    layoutNote: [
      EVIDENCE_NOTES.find(([tag]) => hasEv(tag))?.[1] ?? 'Platform outlines unavailable · Boarding locations shown',
      ...(data.outlineSources?.some((s) => s.includes('swissTLM3D')) ? ['Includes swissTLM3D'] : []),
      'Heights are schematic',
      ...(hasEv('construction') ? ['Includes track mapped under construction'] : []),
    ].join(' · '),
  };
  (win.STATION3D_SOLID ||= {})[key] = solid;
}
// ---------- Journey walk clipper ----------
export function stationJourneyRoute(
  model: StationModel,
  walk: StationJourneyWalk,
  fallbackLevel = 0,
): StationRouteResult | null {
  const [west, south, east, north] = model.bbox,
    ek = (a: LngLat, b: LngLat) => `${a.join(',')}/${b.join(',')}`;
  const clip = (a: XYL, b: XYL) => {
    let lo = 0,
      hi = 1;
    for (const [s, d, min, max] of [
      [a[0], b[0] - a[0], west - 12, east + 12],
      [a[1], b[1] - a[1], south - 12, north + 12],
    ]) {
      if (!d) {
        if (s < min || s > max) return null;
        continue;
      }
      const t = (min - s) / d,
        u = (max - s) / d;
      [lo, hi] = [Math.max(lo, Math.min(t, u)), Math.min(hi, Math.max(t, u))];
    }
    return hi <= lo
      ? null
      : { start: lo === 0 ? a : lerp3(a, b, lo), end: hi === 1 ? b : lerp3(a, b, hi), exits: hi < 1 };
  };
  const runs: { start: XYL; end: XYL; direction?: WalkDir }[][] = [];
  let run: { start: XYL; end: XYL; direction?: WalkDir }[] = [];
  const endRun = () => {
    if (run.length) runs.push(run);
    run = [];
  };
  for (const part of walk.walks) {
    const first = part.approxTo ?? 0,
      last = part.approxFrom ?? part.coords.length - 1;
    if (part.approx || last <= first) {
      endRun();
      continue;
    }
    if (first > 0) endRun();
    const dirs = new Map<LngLat, WalkDir>(),
      byEdge = new Map<string, WalkDir>();
    for (const dir of part.dirs ?? [])
      for (let i = 0; i + 1 < dir.coords.length; i++) {
        dirs.set(dir.coords[i], dir);
        byEdge.set(ek(dir.coords[i], dir.coords[i + 1]), dir);
      }
    let level = part.levels?.slice(first, last + 1).find((l) => l != null) ?? run.at(-1)?.end[2] ?? fallbackLevel;
    const pt = (i: number): XYL => [...toLocal(model, part.coords[i]), (level = part.levels?.[i] ?? level)];
    for (let i = first, a = pt(first); i < last; i++) {
      const b = pt(i + 1),
        seg = clip(a, b);
      a = b;
      if (!seg) {
        endRun();
        continue;
      }
      const prev = run.at(-1)?.end;
      if (prev && (h2(prev, seg.start) > 0.05 || Math.abs(prev[2] - seg.start[2]) > 0.001)) endRun();
      if (h2(seg.start, seg.end) > 0.01 || seg.start[2] !== seg.end[2])
        run.push({
          start: seg.start,
          end: seg.end,
          direction: dirs.get(part.coords[i]) ?? byEdge.get(ek(part.coords[i], part.coords[i + 1])),
        });
      if (seg.exits) endRun();
    }
    if (last < part.coords.length - 1) endRun();
  }
  endRun();
  const path = walk.boarding ? runs.at(-1) : runs[0];
  if (!path?.length) return null;
  const points = [path[0].start, ...path.map((s) => s.end)],
    dArr = [0],
    steps: StationRouteStep[] = [];
  for (let i = 0; i < path.length; ) {
    const from = i,
      direction = path[i].direction,
      conn = direction?.connector;
    const kind: StationRouteStepKind =
      conn === 'lift' ? 'elevator' : conn === 'stairs' || conn === 'ramp' || conn === 'escalator' ? conn : 'walk';
    do {
      const { start, end } = path[i++];
      dArr.push(
        dArr.at(-1)! +
          (kind === 'elevator'
            ? 0
            : Math.hypot(end[0] - start[0], end[1] - start[1], z(model, end[2]) - z(model, start[2]))),
      );
    } while (i < path.length && path[i].direction === direction);
    const level = points[from][2],
      toLevel = points[i][2],
      len = dArr[i] - dArr[from];
    steps.push({
      from,
      to: i,
      level,
      toLevel,
      dir: toLevel === level ? null : toLevel > level ? 'up' : 'down',
      len,
      seconds: kind === 'elevator' ? 15 : len / 1.3,
      kind,
      text: direction?.text || 'Follow the walking route',
    });
  }
  const end = points.length - 1,
    level = points[end][2];
  steps.push({
    from: end,
    to: end,
    kind: 'arrive',
    text: 'Arrive at the end of the station walk',
    level,
    toLevel: level,
    dir: null,
    len: 0,
    seconds: 0,
  });
  return {
    points,
    steps,
    dists: dArr,
    nodes: [],
    edges: path.map(() => -1),
    length: dArr[end],
    seconds: steps.reduce((sum, s) => sum + s.seconds, 0),
    fromDist: 0,
    toDist: 0,
  };
}
// ---------- Place-word splitter for translation protection ----------
const OUR_WORDS = new Set(
  (
    'underpass overpass footbridge bridge tunnel passage gallery concourse hall forecourt promenade plaza terrace deck island portal ramp stairs steps lift lifts escalator exit' +
    ' entrance doors door path footpath sidewalk crossing access building station stop stops terminal bus tram ferry pier bay bays platform platforms tracks railway parking car' +
    ' cycle foot main central middle lower upper sunken underground provisional harbour lake village town centre tower top end side hillside north south east west north-east' +
    ' north-west south-east south-west northbound southbound to and the from of under along towards across road former eastbound westbound east-bound west-bound zebra wing' +
    ' unnumbered southeast south-bound north-bound skybridge public passages mouth lakeside hub historic gondola elevator edges edge cycleway canopy boats atrium arcade viaduct' +
    ' park breezeway riverbank canopies street streets underpasses'
  ).split(' '),
);
const NAMES_TOO = new Set(['Passage', 'Promenade', 'Plaza', 'Tunnel', 'Terminal', 'Gallery', 'Park']);
const NEUTRAL = /^(?:[A-Z]|[\d/.]+|[A-Z\d]{1,2}[–-][A-Z\d]{1,2})$/;
const isGlue = (t: string) => /^[\s,&/()]+$/.test(t) || NEUTRAL.test(t);
const isOurs = (w: string) => OUR_WORDS.has(w.toLowerCase()) && !NAMES_TOO.has(w);
export function placeWords(text: string): (string | { name: string })[] {
  const out: (string | { name: string })[] = [];
  for (const seg of (text.match(/\([^()]*\)?|[^()]+|\)/g) || []).flatMap((s) =>
    s.startsWith('(') ? [s] : s.split(/(?<= \/ )/),
  )) {
    const toks = seg.split(/([\s,&/()]+)/).filter(Boolean),
      words = toks.filter((t) => !isGlue(t));
    let from = toks.length;
    if (!seg.startsWith('(') && !words.every(isOurs))
      for (let k = toks.length - 1; k >= 0; k--) {
        if (isGlue(toks[k])) continue;
        if (isOurs(toks[k]) && toks[k] === toks[k].toLowerCase()) from = k;
        else break;
      }
    const name =
      seg.startsWith('(') || words.every(isOurs) ? toks.map((t) => !isOurs(t)) : toks.map((_, k) => k < from);
    let prev: boolean | null = null;
    toks.forEach((t, k) => {
      const glue = isGlue(t),
        isN = glue ? (prev ?? name.slice(k).find((_, j) => !isGlue(toks[k + j])) ?? false) : name[k],
        last = out.at(-1);
      if (last != null && (typeof last !== 'string') === isN) {
        if (typeof last === 'string') out[out.length - 1] = last + t;
        else last.name += t;
      } else out.push(isN ? { name: t } : t);
      if (!glue) prev = name[k];
    });
  }
  return out;
}
