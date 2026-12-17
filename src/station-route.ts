// Indoor router for 3D station models: quickest walk over directed edges, closures by date, snapping and step text.
import { fmtDist } from './util.ts';
import { nowMs } from './now.ts';
import { swissDate } from './swiss-time.ts';
import { stationFrame, type Frame } from './geo.ts';
import { cumLength, inRing, lineDist, segAt, segT } from './geom2d.ts';

export type StationRouteXY = XY | XYL;
export type StationRouteDate = string | Date;
export interface StationRouteStopRef { uic?: string | number | null; ref?: string | number | null; sector?: string | null; at?: XY | null }
export type StationRouteEndpoint =
  | { stop: StationRouteStopRef; xy?: StationRouteXY; ll?: LngLat; level?: number | null; node?: undefined; entrance?: undefined }
  | { node: number; stop?: undefined; entrance?: undefined; xy?: undefined; ll?: undefined; level?: undefined }
  | { entrance: string; stop?: undefined; node?: undefined; xy?: undefined; ll?: undefined; level?: undefined }
  | { xy: StationRouteXY; level?: number | null; stop?: undefined; node?: undefined; entrance?: undefined; ll?: undefined }
  | { ll: LngLat; level?: number | null; stop?: undefined; node?: undefined; entrance?: undefined; xy?: undefined };
export interface StationRoutePrefs { stepFree?: boolean; fewerStairs?: boolean; noEscalators?: boolean; wheelchair?: boolean; walkKmh?: number; date?: StationRouteDate | null }
export type StationRouteStepKind = StationEdgeKind | 'arrive';
export type StationRouteTurn = 'left' | 'right' | 'bear-left' | 'bear-right' | 'straight' | 'around';
export type StationRouteConnectorKind = Exclude<StationEdgeKind, 'walk'>;
export interface StationRouteStep {
  kind: StationRouteStepKind; from: number; to: number; level: number; toLevel: number; dir: 'up' | 'down' | null;
  len: number; seconds: number; text: string; turn?: StationRouteTurn; place?: string; warn?: true; sector?: string;
}
export type StationRouteRelaxed = 'wheelchair' | 'stepFree' | 'noEscalators';
export interface StationRouteClosure {
  what: 'stop' | 'entrance' | 'edge' | 'connector' | 'area'; kind?: StationEdgeKind | StationArea['kind'];
  name?: string; ref?: string; uic?: string; mode?: StationMode; note?: string; from?: string; until?: string;
}
export interface StationRouteAssumed { sector?: string; xy: XY; text: string }
export interface StationRoutePath { points: XYL[]; dists?: number[]; steps?: StationRouteStep[] }
export interface StationRouteResult {
  points: XYL[]; nodes: number[]; length: number; seconds: number; steps: StationRouteStep[]; dists: number[]; edges: number[];
  fromDist: number; toDist: number; same?: true; relaxed?: StationRouteRelaxed[]; closed?: StationRouteClosure[];
  incomplete?: true; throughClosed?: true; fromAssumed?: StationRouteAssumed; toAssumed?: StationRouteAssumed; notice?: string;
  fromStop?: StationStop; toStop?: StationStop; fromSectors?: string[]; toSectors?: string[]; fromAt?: boolean; toAt?: boolean;
}
export interface StationRouteSnap { index: number; t: number; point: XYL; dist: number; along: number; remaining: number; step: number; progress?: number }
export interface StationRouteSnapHint { along?: number; index?: number; t?: number; progress?: number; level?: number }
export interface StationRouteSectorTime { name: string; seconds: number; length: number; via: StationRouteConnectorKind | null; warn?: true }
export interface StationRouteSectorTimes { best: string; sectors: StationRouteSectorTime[]; spreadSeconds: number }
export type StationRouteWhy = 'unknown-stop' | 'unknown-entrance' | 'unknown-node' | 'unknown-position' | 'not-connected' | 'closed';
export type StationRouteGraphPlace = { node: number; edge?: undefined; s?: undefined } | { edge: number; s: number; node?: undefined };
export interface StationRouteCandidateInfo {
  point: XYL; dist: number; stop?: StationStop; closedStop?: boolean; onPlatform?: boolean;
  entrance?: StationEntrance; closedEntrance?: boolean; sectors?: string[]; at?: boolean;
}
export type StationRouteCandidate = StationRouteGraphPlace & StationRouteCandidateInfo;
export type StationRouteClosedValue = StationClosure | boolean | null;
export interface StationRouteTime {
  walkKmh: number; stairsUpVert: number; stairsDownVert: number; stairsRun: number;
  escalatorSpeed: number; escalatorBoard: number; escalatorSlope: number; liftWait: number; liftPerEdge: number; liftSpeed: number;
  levelChange: number; stairsUpEffort: number; stairsDownEffort: number; climbEffort: number; turnFrom: number; turnMax: number;
  outdoorSwitch: number; fewerStairsFactor: number; fewerStairsEntry: number; steepIncline: number;
  violation: { stairs: number; escalator: number; wheelchair: number; steep: number }; snapNear: number;
}

const DEG = 180 / Math.PI, AT_MAX_M = 9, WALK = 0, STAIRS = 1, ESC = 2, RAMP = 3, LIFT = 4, NONE = 5;
const V_STAIRS = 1, V_ESC = 2, V_WCF = 4, V_STEEP = 8;
const KIND_NAMES = ['walk', 'stairs', 'escalator', 'ramp', 'elevator', 'none'];
const KIND_CODES: Record<string, number> = {
  walk: WALK, footway: WALK, corridor: WALK, path: WALK,
  stairs: STAIRS, steps: STAIRS, escalator: ESC, ramp: RAMP, elevator: LIFT, lift: LIFT,
};
const TIME: StationRouteTime = {
  walkKmh: 4.7, stairsUpVert: 0.34, stairsDownVert: 0.45, stairsRun: 1.7,
  escalatorSpeed: 0.6, escalatorBoard: 2, escalatorSlope: 1.73, liftWait: 30, liftPerEdge: 2, liftSpeed: 1,
  levelChange: 5, stairsUpEffort: 2, stairsDownEffort: 0.8, climbEffort: 0.5, turnFrom: 40, turnMax: 3,
  outdoorSwitch: 2, fewerStairsFactor: 3, fewerStairsEntry: 90, steepIncline: 0.08,
  violation: { stairs: 10000, escalator: 8000, wheelchair: 5000, steep: 3000 }, snapNear: 25,
};
type Day = StationRouteDate | null | undefined;
type Endpoint = StationRouteEndpoint | null | undefined;
type Prefs = StationRoutePrefs | null | undefined;
type ClosedValue = StationRouteClosedValue | undefined;
type SectorSpec = { range: [string, string]; list?: undefined } | { list: string[]; range?: undefined };
interface AnyConnector { kind: StationRouteConnectorKind; xy?: XY; levels?: number[]; line?: XYL[]; name?: string; closed?: ClosedValue }
type ClosureSource = { kind?: StationRouteClosure['kind']; name?: string; ref?: string } & (
  | { what: 'stop'; obj: StationStop }
  | { what: 'edge' | 'connector' | 'area' | 'entrance'; obj: { closed?: ClosedValue } });
type EdgeClosure = ClosureSource & { edges: number[] };
interface ClosedOn { day: string; mask: Uint8Array; by: Map<number, EdgeClosure[]>; any: boolean }
interface PreparedArea { a: StationArea; level: number; box: [number, number, number, number]; prio: number }
interface Prepared {
  model: StationModel; nodes: XYL[]; edges: StationEdge[]; N: number; E: number;
  EA: Int32Array; EB: Int32Array; kind: Uint8Array; run: Uint8Array; L: Float64Array; dz: Float64Array; hd: Float64Array;
  vmask: Uint8Array; tmask: Uint8Array; incl: Float64Array; outs: number[][]; ins: number[][]; comp: Int32Array; main: number;
  areas: PreparedArea[]; zf: (level: number) => number; platKeys: (string[] | null)[]; closeSrc: EdgeClosure[]; closedCache: Map<string, ClosedOn>;
  stopNodeCache?: Map<StationStop, number[]>; stationNames?: Set<string>; platNodes?: Map<string, string[]>;
  costs?: Map<string, { cost: Float64Array; time: Float64Array }>;
}

function pushMap<K, V>(m: Map<K, V[]>, k: K, v: V) {
  const a = m.get(k);
  if (a) a.push(v);
  else m.set(k, [v]);
}
const frames = new WeakMap<StationModel, Frame>(), zCache = new WeakMap<StationModel, (level: number) => number>();
function frameOf(model: StationModel): Frame {
  let f = frames.get(model);
  if (!f || f.origin[0] !== model.origin[0] || f.origin[1] !== model.origin[1]) frames.set(model, f = stationFrame(model.origin));
  return f;
}
const toLocal = (model: StationModel, ll: LngLat): XY => frameOf(model).toXY(ll);
const toLngLat = (model: StationModel, xy: StationRouteXY): LngLat => frameOf(model).toLL(xy[0], xy[1]);
function zFn(model: StationModel) {
  let f = zCache.get(model);
  if (f) return f;
  const lv = (model.levels || []).filter((l) => isFinite(l.id) && isFinite(l.z)).sort((a, b) => a.id - b.id), ids = lv.map((l) => l.id);
  zCache.set(model, f = (level) => {
    const v = +level || 0;
    if (lv.length <= 1) return lv.length ? lv[0].z + (v - lv[0].id) * 4.5 : v * 4.5;
    const i = segAt(ids, v) - 1, a = lv[i], b = lv[i + 1];
    return a.z + (v - a.id) * (b.z - a.z) / (b.id - a.id);
  });
  return f;
}
const z = (model: StationModel, level: number) => zFn(model)(level);

const PK_PREFIX = /^(GLEIS|GL\.|GL|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON|PLATFORM|TRACK|BAY|PIER)\s*(?=\S)/;
function stripPrefix(p: string | number | null | undefined) {
  const s = String(p ?? '').toUpperCase().trim(), rest = s.replace(PK_PREFIX, '');
  return rest !== s && /[0-9A-Z]/.test(rest) ? rest.trim() : s;
}
const platformKey = (p: string | number | null | undefined) => ((s) => /^\d+/.exec(s)?.[0] || s.replace(/[^0-9A-Z]/g, ''))(stripPrefix(p));
function refSectors(ref: string | number | null | undefined): SectorSpec | null {
  const m = /^(\d+)\s*(?:SEKTOREN|SEKTOR|SECTORS|SECTOR|SECT\.?)?\s*([A-Z](?:\s*[-–—]\s*[A-Z])?|[A-Z](?:\s*[,/]?\s*[A-Z])*)$/.exec(stripPrefix(ref));
  if (!m) return null;
  const t = m[2].replace(/\s+/g, ''), range = /^([A-Z])[-–—]([A-Z])$/.exec(t);
  return range ? { range: [range[1], range[2]] } : { list: t.replace(/[,/]/g, '').split('') };
}
const validDay = (s: unknown): s is string => typeof s === 'string' && /^\d{4}-\d{2}-\d{2}/.test(s);
const dateKey = (d?: Day): string => (d instanceof Date && !isNaN(d.getTime()) ? swissDate(d.getTime()) : validDay(d) ? d.slice(0, 10) : swissDate(nowMs()));
function activeOn(c: ClosedValue, day: string) {
  if (!c || (c !== true && typeof c !== 'object')) return false;
  if (c === true) return true;
  const from = validDay(c.from) ? c.from.slice(0, 10) : null, until = validDay(c.until) ? c.until.slice(0, 10) : null;
  return (!from || from <= day) && (!until || day < until);
}
const isClosed = (thing: { closed?: ClosedValue } | ClosedValue, date?: Day) => {
  const day = dateKey(date);
  return thing === true || (!!thing && typeof thing === 'object' && ('closed' in thing ? activeOn(thing.closed, day) : ('from' in thing || 'until' in thing) && activeOn(thing, day)));
};
function notices(model: StationModel | null | undefined, date?: Day): StationNotice[] {
  const day = dateKey(date);
  return ((model?.notices || []) as (StationNotice | string)[]).flatMap((n) => {
    if (typeof n === 'string') return n.trim() ? [{ text: n }] : [];
    if (!n?.text || ((validDay(n.from) || validDay(n.until)) && !activeOn({ from: n.from, until: n.until }, day))) return [];
    return [{ text: n.text, ...(n.from ? { from: n.from } : {}), ...(n.until ? { until: n.until } : {}) }];
  });
}
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const fmtDay = (s: string | undefined) => (validDay(s) ? `${+s.slice(8, 10)} ${MONTHS[+s.slice(5, 7) - 1]}` : '');

// ---------- Prepared model & closures ----------
const inRingHoles = (a: StationArea, x: number, y: number) => inRing(x, y, a.ring) && !(a.holes || []).some((h) => h?.length >= 3 && inRing(x, y, h));
const inArea = (A: PreparedArea, x: number, y: number) => x >= A.box[0] && x <= A.box[2] && y >= A.box[1] && y <= A.box[3] && inRingHoles(A.a, x, y);
const angleDiff = (a: number, b: number) => {
  let d = b - a;
  while (d > Math.PI) d -= 2 * Math.PI;
  while (d <= -Math.PI) d += 2 * Math.PI;
  return d;
};
const areasAt = (P: Prepared, x: number, y: number, level: number) => {
  const lr = Math.round(level);
  return Math.abs(level - lr) > 0.3 ? [] : P.areas.filter((A) => A.level === lr && inArea(A, x, y)).sort((p, q) => p.prio - q.prio).map((A) => A.a);
};

const prepCache = new WeakMap<StationModel, Prepared>();
function prepare(model: StationModel): Prepared {
  let P = prepCache.get(model);
  if (P) return P;
  const g = model.graph || { nodes: [], edges: [] }, nodes = g.nodes || [], edges = g.edges || [], N = nodes.length, E = edges.length, zf = zFn(model);
  const nz = Float64Array.from(nodes, (n) => zf(n[2] || 0));
  const EA = new Int32Array(E), EB = new Int32Array(E), kind = new Uint8Array(E), L = new Float64Array(E);
  const dz = new Float64Array(E), hd = new Float64Array(E), vmask = new Uint8Array(E), incl = new Float64Array(E);
  const outs = Array.from({ length: N }, (): number[] => []), ins = Array.from({ length: N }, (): number[] => []);
  const parent = Int32Array.from({ length: N }, (_, i) => i);
  const find = (i: number): number => (parent[i] === i ? i : parent[i] = find(parent[i]));
  for (let e = 0; e < E; e++) {
    const ed = edges[e], a = ed.a, b = ed.b;
    if (!(a >= 0 && a < N && b >= 0 && b < N) || a === b) continue;
    const k = KIND_CODES[ed.kind] ?? WALK, geo = Math.hypot(nodes[b][0] - nodes[a][0], nodes[b][1] - nodes[a][1]);
    EA[e] = a;
    EB[e] = b;
    kind[e] = k;
    L[e] = k === LIFT ? 0 : (isFinite(ed.len) && ed.len >= 0 ? ed.len : geo);
    dz[e] = nz[b] - nz[a];
    hd[e] = geo > 0.3 ? Math.atan2(nodes[b][1] - nodes[a][1], nodes[b][0] - nodes[a][0]) : NaN;
    const hasInc = isFinite(ed.incline!) && ed.incline !== 0;
    const s = Math.abs(dz[e]) > 0.05 && (k === RAMP || k === WALK)
      ? Math.sign(dz[e]) * (hasInc ? Math.abs(ed.incline!) : L[e] > 0.5 ? Math.abs(dz[e]) / L[e] : 1)
      : hasInc ? +ed.incline! : NaN;
    incl[e] = s;
    vmask[e] = (k === STAIRS ? V_STAIRS : 0) | (k === ESC ? V_ESC : 0) | (ed.wheelchair === false ? V_WCF : 0)
      | ((k === RAMP || k === WALK) && isFinite(s) && Math.abs(s) > TIME.steepIncline + 1e-9 ? V_STEEP : 0);
    outs[a].push(2 * e);
    ins[b].push(2 * e);
    if (!ed.oneway) {
      outs[b].push(2 * e + 1);
      ins[a].push(2 * e + 1);
    }
    parent[find(a)] = find(b);
  }
  // Landings (<8 m walk between flights) inherit stairs/escalator bits so split staircases count once.
  const tmask = new Uint8Array(vmask), run = new Uint8Array(E), nodeMask = new Uint8Array(N);
  for (let e = 0; e < E; e++) if (EA[e] !== EB[e] && (kind[e] === STAIRS || kind[e] === ESC)) {
    nodeMask[EA[e]] |= vmask[e];
    nodeMask[EB[e]] |= vmask[e];
  }
  for (let e = 0; e < E; e++) {
    if (EA[e] !== EB[e] && kind[e] === WALK && L[e] < 8) tmask[e] |= nodeMask[EA[e]] & nodeMask[EB[e]] & (V_STAIRS | V_ESC);
    run[e] = kind[e] === WALK && (tmask[e] & V_STAIRS) ? STAIRS : kind[e];
  }
  const comp = Int32Array.from({ length: N }, (_, i) => find(i)), size = new Map<number, number>();
  for (const c of comp) size.set(c, (size.get(c) || 0) + 1);
  const st0 = (model.stops || []).find((s) => s.node >= 0 && s.node < N);
  const main = st0 ? comp[st0.node] : [...size].reduce((b, x) => (x[1] > b[1] ? x : b), [-1, -1] as [number, number])[0];
  const areas = (model.areas || []).filter((a) => a.ring?.length >= 3 && a.kind !== 'room').map((a): PreparedArea => {
    const xs = a.ring.map((p) => p[0]), ys = a.ring.map((p) => p[1]);
    return {
      a, level: +a.level || 0, box: [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)],
      prio: a.kind === 'platform' ? 0 : a.kind === 'floor' ? 1 : a.kind === 'plaza' ? 2 : 3,
    };
  });
  const platforms = areas.filter((A) => A.a.kind === 'platform');
  const platKeys = edges.map((_, e) => {
    if (EA[e] === EB[e]) return null;
    const pa = nodes[EA[e]], pb = nodes[EB[e]], lv = ((pa[2] || 0) + (pb[2] || 0)) / 2, lr = Math.round(lv);
    const A = Math.abs(lv - lr) <= 0.3 ? platforms.find((X) => X.level === lr && inArea(X, (pa[0] + pb[0]) / 2, (pa[1] + pb[1]) / 2))?.a : undefined;
    return A ? platformRefs(A) : null;
  });
  P = { model, nodes, edges, N, E, EA, EB, kind, run, L, dz, hd, vmask, tmask, incl, outs, ins, comp, main, areas, zf, platKeys, closeSrc: [], closedCache: new Map() };
  P.closeSrc = closureSources(P, model);
  prepCache.set(model, P);
  return P;
}
function closureSources(P: Prepared, model: StationModel): EdgeClosure[] {
  const { nodes, edges, EA, EB, kind } = P;
  const edgesOf = (test: (e: number) => boolean) => edges.flatMap((_, e) => (EA[e] !== EB[e] && test(e) ? [e] : []));
  return [
    ...edges.flatMap((ed, e) => (ed?.closed ? [{ what: 'edge' as const, obj: ed, kind: KIND_NAMES[kind[e]] as StationEdgeKind, name: ed.name || '', edges: [e] }] : [])),
    ...(model.connectors || []).flatMap((c: AnyConnector) => {
      if (!c?.closed) return [];
      let es: number[] = [];
      if (c.kind === 'elevator' && c.xy) {
        const lv = Array.isArray(c.levels) ? c.levels : null;
        const at = (n: number) => Math.hypot(nodes[n][0] - c.xy![0], nodes[n][1] - c.xy![1]) < 2.5 && (!lv || lv.some((l) => Math.abs(l - nodes[n][2]) < 0.3));
        es = edgesOf((e) => kind[e] === LIFT && at(EA[e]) && at(EB[e]));
      } else if (Array.isArray(c.line) && c.line.length >= 2) {
        const k = KIND_CODES[c.kind] ?? -1, lvs = c.line.map((p) => (p.length > 2 ? +p[2] : 0)), lo = Math.min(...lvs) - 0.15, hi = Math.max(...lvs) + 0.15;
        const near = (n: number) => nodes[n][2] >= lo && nodes[n][2] <= hi && lineDist(nodes[n][0], nodes[n][1], c.line!) < 1.5;
        es = edgesOf((e) => kind[e] === k && near(EA[e]) && near(EB[e]));
      }
      return [{ what: 'connector' as const, obj: c, kind: c.kind, name: c.name || '', edges: es }];
    }),
    ...(model.areas || []).flatMap((a) => {
      if (!a?.closed || !a.ring || a.ring.length < 3) return [];
      const lv = +a.level || 0, inside = (p: XYL) => Math.abs(p[2] - lv) <= 0.3 && inRingHoles(a, p[0], p[1]);
      return [{ what: 'area' as const, obj: a, kind: a.kind, name: a.name || '', ref: (a.refs || []).join('/'), edges: edgesOf((e) => inside(nodes[EA[e]]) || inside(nodes[EB[e]])) }];
    }),
    ...(model.entrances || []).flatMap((en) => (en?.closed && en.node >= 0 && en.node < P.N
      ? [{ what: 'entrance' as const, obj: en, name: en.name || '', edges: edgesOf((e) => (EA[e] === en.node || EB[e] === en.node) && !edges[e].outdoor) }] : [])),
  ];
}
function closedFor(P: Prepared, date: Day): ClosedOn {
  const day = dateKey(date), hit = P.closedCache.get(day);
  if (hit) return hit;
  const mask = new Uint8Array(P.E), by = new Map<number, EdgeClosure[]>();
  let any = false;
  for (const s of P.closeSrc) if (activeOn(s.obj.closed, day)) for (const e of s.edges) {
    mask[e] = 1;
    any = true;
    pushMap(by, e, s);
  }
  if (P.closedCache.size > 16) P.closedCache.clear();
  const c = { day, mask, by, any };
  P.closedCache.set(day, c);
  return c;
}
function closureEntry(s: ClosureSource): StationRouteClosure {
  const c = s.obj.closed, st = s.what === 'stop' ? s.obj : null, obj = c && typeof c === 'object' ? c : null;
  return {
    what: s.what, ...(s.kind ? { kind: s.kind } : {}), ...(s.name ? { name: s.name } : {}), ...(s.ref ? { ref: s.ref } : {}),
    ...(st ? { ref: st.ref || '', ...(st.uic ? { uic: String(st.uic) } : {}), ...(st.mode ? { mode: st.mode } : {}) } : {}),
    ...(obj?.note ? { note: obj.note } : {}), ...(obj?.from ? { from: obj.from } : {}), ...(obj?.until ? { until: obj.until } : {}),
  };
}
const CONN_NOUN = { stairs: 'the stairs', escalator: 'the escalator', ramp: 'the ramp', elevator: 'the lift' };
function closureSentence(o: StationRouteClosure) {
  if (o.note) return /[.!?]$/.test(o.note.trim()) ? o.note.trim() : o.note.trim() + '.';
  const thing = CONN_NOUN[o.kind as StationRouteConnectorKind];
  const what = o.what === 'stop' ? (o.ref ? `${nounFor({ mode: o.mode })} ${o.ref}` : 'This stop')
    : o.what === 'entrance' ? (o.name ? `The entrance ${o.name}` : 'This entrance')
      : o.what === 'area' ? (o.name || (o.ref ? `Platform ${o.ref}` : 'Part of the station'))
        : thing ? cap(thing) + (o.name ? ` ${o.name}` : '') + (o.what === 'edge' ? ' on the way' : '') : o.name || 'A passage on the way';
  return `${what} ${o.kind === 'stairs' && (o.what === 'connector' || o.what === 'edge') ? 'are' : 'is'} closed${o.until ? `, reopens on ${fmtDay(o.until)}` : ''}.`;
}

// ---------- Endpoints ----------
type End = StationRouteGraphPlace & Omit<StationRouteCandidateInfo, 'dist'> & { dist?: number };
type EndExtra = Pick<StationRouteCandidateInfo, 'stop' | 'closedStop' | 'onPlatform' | 'entrance' | 'closedEntrance'>;
interface EdgePoint { edge: number; s: number; point: XYL; dist: number; score?: number }
function snapToGraph(P: Prepared, x: number, y: number, level: number | null | undefined, opt: { closed?: Uint8Array | null; filter?: (e: number) => unknown } = {}): EdgePoint | null {
  const hasLevel = level != null && isFinite(level), { closed, filter } = opt;
  const street = (e: number, c: EdgePoint) => P.kind[e] === WALK && !!P.edges[e].outdoor && Math.abs(c.point[2]) <= 0.6 && !P.platKeys[e];
  let best: EdgePoint | null = null, bestStreet: EdgePoint | null = null, bestOut: EdgePoint | null = null, bestWalk: EdgePoint | null = null;
  for (let e = 0; e < P.E; e++) {
    if (P.EA[e] === P.EB[e] || P.kind[e] === LIFT || (closed && closed[e]) || (filter && !filter(e))) continue;
    const pa = P.nodes[P.EA[e]], pb = P.nodes[P.EB[e]], t = segT(x, y, pa[0], pa[1], pb[0], pb[1]);
    const px = pa[0] + t * (pb[0] - pa[0]), py = pa[1] + t * (pb[1] - pa[1]), lv = (pa[2] || 0) + t * ((pb[2] || 0) - (pa[2] || 0));
    const c: EdgePoint = { edge: e, s: t, point: [px, py, lv], dist: Math.hypot(x - px, y - py) }, out = !!P.edges[e].outdoor, isW = P.kind[e] === WALK;
    const score = c.dist + (P.comp[P.EA[e]] !== P.main ? 50 : 0) + (hasLevel
      ? (Math.abs(lv - level) > 0.26 ? 30 * Math.abs(lv - level) : 0) + (isW ? 0 : 3)
      : (street(e, c) ? 0 : out && isW ? (P.platKeys[e] ? 6 : 15 + 10 * Math.abs(lv)) : Math.abs(lv) < 0.26 && isW ? (P.platKeys[e] ? 6 : 3) : 25 + 10 * Math.abs(lv)) + (isW ? 0 : 8));
    c.score = score;
    if (!best || score < best.score!) best = c;
    if (street(e, c) && (!bestStreet || c.dist < bestStreet.dist)) bestStreet = c;
    if (out && isW && (!bestOut || c.dist < bestOut.dist)) bestOut = c;
    if (isW && (!bestWalk || c.dist < bestWalk.dist)) bestWalk = c;
  }
  return !best || filter || best.dist <= TIME.snapNear ? best : bestStreet || bestOut || bestWalk || best;
}
const sectorsOf = (model: StationModel, key: string) => (model.sectors || [])
  .filter((s) => s && platformKey(s.ref) === key && (s.xy || Number.isInteger(s.node)))
  .sort((a, b) => (String(a.name) < String(b.name) ? -1 : String(a.name) > String(b.name) ? 1 : 0));
function sectorAim(P: Prepared, model: StationModel, key: string, spec: SectorSpec | null, level: number | null | undefined, closed: Uint8Array | null): End | null {
  const all = sectorsOf(model, key);
  if (!all.length || !spec) return null;
  const [a, b] = spec.range ? (spec.range[0] <= spec.range[1] ? spec.range : [spec.range[1], spec.range[0]]) : ['', ''];
  const chosen = spec.range
    ? all.filter((s) => String(s.name).toUpperCase() >= a && String(s.name).toUpperCase() <= b)
    : all.filter((s) => spec.list.includes(String(s.name).toUpperCase()));
  if (!chosen.length) return null;
  const names = chosen.map((s) => String(s.name)), first = chosen[0], last = chosen[chosen.length - 1];
  if (chosen.length === 1 && Number.isInteger(first.node) && first.node! >= 0 && first.node! < P.N) {
    return { node: first.node!, point: P.nodes[first.node!].slice(0, 3) as XYL, sectors: names };
  }
  const p0 = first.xy || P.nodes[first.node!], p1 = last.xy || P.nodes[last.node!], mx = (p0[0] + p1[0]) / 2, my = (p0[1] + p1[1]) / 2, lv = level ?? 0;
  const c = snapToGraph(P, mx, my, lv, { closed, filter: (e) => P.platKeys[e]?.includes(key) && Math.abs(P.nodes[P.EA[e]][2] - lv) < 0.3 });
  const c2 = c && c.dist <= 25 ? c : snapToGraph(P, mx, my, lv, { closed, filter: (e) => P.kind[e] === WALK && Math.abs(P.nodes[P.EA[e]][2] - lv) < 0.3 });
  return c2 && c2.dist <= 25 ? { edge: c2.edge, s: c2.s, point: c2.point, sectors: names } : null;
}
function stopNodes(P: Prepared, s: StationStop): number[] {
  const cache = P.stopNodeCache ||= new Map(), hit = cache.get(s);
  if (hit) return hit;
  const ok = (n: number) => Number.isInteger(n) && n >= 0 && n < P.N;
  let ns: number[];
  if (Array.isArray(s.nodes) && s.nodes.some(ok)) ns = [...new Set(s.nodes.filter(ok))];
  else {
    const key = platformKey(s.ref), lvl = s.level != null && isFinite(s.level) ? +s.level : ok(s.node) ? P.nodes[s.node][2] : null;
    const plats = key && lvl != null ? P.areas.filter((A) => A.a.kind === 'platform' && Math.abs(A.level - lvl) < 0.3 && platformRefs(A.a).includes(key)) : [];
    ns = plats.length ? P.nodes.flatMap((p, n) => (
      Math.abs(p[2] - lvl!) <= 0.3 && P.comp[n] === P.comp[ok(s.node) ? s.node : n] && plats.some((A) => inArea(A, p[0], p[1])) ? [n] : []
    )) : [];
    if (ok(s.node) && !ns.includes(s.node)) ns.unshift(s.node);
  }
  cache.set(s, ns);
  return ns;
}
function resolve(model: StationModel, ep: Endpoint, date?: Day): StationRouteCandidate[] {
  const P = prepare(model);
  if (!ep) return [];
  const closed = closedFor(P, date).mask, stops = model.stops || [], day = dateKey(date);
  const nodeOk = (n: number) => Number.isInteger(n) && n >= 0 && n < P.N;
  const fromNode = (n: number, extra: EndExtra): StationRouteCandidate => ({ node: n, point: P.nodes[n].slice(0, 3) as XYL, dist: 0, ...extra });
  const fromXY = (xy: StationRouteXY, level: number | null, extra: EndExtra, d = true): StationRouteCandidate[] => {
    const s = snapToGraph(P, xy[0], xy[1], level, { closed });
    return s ? [{ edge: s.edge, s: s.s, point: s.point, dist: d ? s.dist : 0, ...extra }] : [];
  };
  const openFirst = (list: StationRouteCandidate[], test: (c: StationRouteCandidate) => unknown) => ((o) => (o.length ? o : list))(list.filter((c) => !test(c)));
  const stopCands = (s: StationStop, seen?: Set<number>) => {
    const extra: EndExtra = { stop: s, closedStop: activeOn(s.closed, day) }, ns = stopNodes(P, s);
    if (!ns.length) return s.xy ? fromXY(s.xy, s.level, extra, false) : [];
    return ns.filter((n) => !seen || (!seen.has(n) && !!seen.add(n))).map((n) => fromNode(n, { ...extra, onPlatform: ns.length > 1 }));
  };
  if (ep.stop) {
    const uic = ep.stop.uic != null ? String(ep.stop.uic) : null, key = platformKey(ep.stop.ref);
    let pool = uic ? stops.filter((s) => String(s.uic) === uic) : stops;
    if (uic && !pool.length && key) pool = stops;
    let c = pool.filter((s) => !key || platformKey(s.ref) === key);
    if (!c.length && key && !/^\d+$/.test(key)) c = pool.filter((s) => ((k) => !!k && !/^\d+$/.test(k) && (k.startsWith(key) || key.startsWith(k)))(platformKey(s.ref)));
    const seen = new Set<number>();
    let out = openFirst(c.flatMap((s) => stopCands(s, seen)), (x) => x.closedStop);
    const at = ep.stop.at, lv = out[0]?.stop?.level ?? out[0]?.point[2];
    if (out.length && at && key) {
      const hit = snapToGraph(P, at[0], at[1], lv, { closed, filter: (e) => !!P.platKeys[e]?.includes(key) && Math.abs(P.nodes[P.EA[e]][2] - lv!) < 0.3 });
      if (hit && hit.dist <= AT_MAX_M) return [{
        edge: hit.edge, s: hit.s, point: hit.point, stop: out[0].stop, closedStop: out[0].closedStop, dist: 0, at: true,
        ...(ep.stop.sector ? { sectors: [String(ep.stop.sector).toUpperCase()] } : {}),
      }];
    }
    const secSpec = ep.stop.sector ? refSectors(`${key || '0'} ${ep.stop.sector}`) : refSectors(ep.stop.ref);
    if (out.length && secSpec && /^\d+$/.test(key)) {
      const aim = sectorAim(P, model, key, secSpec, lv, closed);
      if (aim) out = [{ ...aim, stop: out[0].stop, closedStop: out[0].closedStop, dist: 0 }];
    }
    if (out.length || !(ep.xy || ep.ll)) return out;
  }
  if (ep.node != null) return nodeOk(ep.node) ? [fromNode(ep.node, {})] : [];
  if (ep.entrance != null) {
    const ents = model.entrances || [], want = String(ep.entrance).trim().toLowerCase();
    const exact = ents.filter((e) => String(e.name || '').trim().toLowerCase() === want);
    const c = exact.length || !want ? exact : ents.filter((e) => String(e.name || '').toLowerCase().includes(want));
    return openFirst(c.flatMap((en) => {
      const extra: EndExtra = { entrance: en, closedEntrance: activeOn(en.closed, day) };
      return nodeOk(en.node) ? [fromNode(en.node, extra)] : en.xy ? fromXY(en.xy, en.level, extra, false) : [];
    }), (x) => x.closedEntrance);
  }
  if (ep.xy || ep.ll) {
    const xy = ep.xy || toLocal(model, ep.ll!);
    const at = stops.filter((s) => !s.ref && s.at).map((s) => ({ s, d: Math.hypot(s.at![0] - xy[0], s.at![1] - xy[1]) })).filter((x) => x.d <= 3).sort((a, b) => a.d - b.d)[0]?.s;
    return at ? stopCands(at) : fromXY(xy, ep.level != null && isFinite(ep.level) ? +ep.level : null, {});
  }
  return [];
}

// ---------- Binary min-heap & edge-based Dijkstra ----------
class Heap {
  k: number[] = [];
  v: number[] = [];
  lastKey = 0;
  push(key: number, val: number) {
    const { k, v } = this;
    let i = k.push(key) - 1;
    v.push(val);
    for (let p = (i - 1) >> 1; i > 0 && k[p] > key; i = p, p = (i - 1) >> 1) {
      k[i] = k[p];
      v[i] = v[p];
    }
    k[i] = key;
    v[i] = val;
  }
  pop() {
    const { k, v } = this, top = v[0], topK = k[0], lk = k.pop()!, lv = v.pop()!, n = k.length;
    this.lastKey = topK;
    if (n) {
      let i = 0;
      for (let c = 1; c < n; i = c, c = 2 * i + 1) {
        if (c + 1 < n && k[c + 1] < k[c]) c++;
        if (k[c] >= lk) break;
        k[i] = k[c];
        v[i] = v[c];
      }
      k[i] = lk;
      v[i] = lv;
    }
    return top;
  }
}

function settings(prefs: Prefs) {
  const p = prefs || {}, wheel = !!p.wheelchair, stepFree = wheel || !!p.stepFree, fewer = stepFree || !!p.fewerStairs, noEsc = stepFree || !!p.noEscalators;
  const kmh = isFinite(p.walkKmh!) && p.walkKmh! > 0 ? +p.walkKmh! : TIME.walkKmh;
  const active = (stepFree ? V_STAIRS : 0) | (noEsc ? V_ESC : 0) | (wheel ? V_WCF | V_STEEP : 0);
  return { wheel, stepFree, fewer, noEsc, v: kmh / 3.6, scale: kmh / TIME.walkKmh, active, date: dateKey(p.date) };
}
type SearchSettings = ReturnType<typeof settings>;
function edgeCost(P: Prepared, e: number, fwd: boolean, S: SearchSettings) {
  const k = P.kind[e], L = P.L[e], dz = fwd ? P.dz[e] : -P.dz[e], h = Math.abs(dz);
  let time = 0, extra = 0;
  if (k === WALK || k === RAMP) {
    // Tobler's hiking function normalized to 1 on flat ground.
    const g = isFinite(P.incl[e]) ? (fwd ? P.incl[e] : -P.incl[e]) : 0;
    const f = Math.min(1.15, Math.max(0.3, Math.exp(-3.5 * Math.abs(g + 0.05)) / Math.exp(-3.5 * 0.05)));
    time = L / (S.v * f);
    if (g > 0.02) extra += TIME.climbEffort * g * L;
  } else if (k === STAIRS) {
    const vert = (dz >= 0 ? TIME.stairsUpVert : TIME.stairsDownVert) * S.scale;
    time = h < 0.05 ? L / S.v : h / vert + Math.max(0, L - h * TIME.stairsRun) / S.v;
    extra += h * (dz >= 0 ? TIME.stairsUpEffort : TIME.stairsDownEffort) + (S.fewer ? (TIME.fewerStairsFactor - 1) * time : 0);
  } else if (k === ESC) time = Math.hypot(Math.max(L, h * TIME.escalatorSlope), h) / TIME.escalatorSpeed;
  else if (k === LIFT) time = TIME.liftPerEdge + h / TIME.liftSpeed;
  return [time, extra];
}
function arcCosts(P: Prepared, S: SearchSettings) {
  const key = `${S.v}|${S.scale}|${S.fewer}`, costs = P.costs ||= new Map(), hit = costs.get(key);
  if (hit) return hit;
  const B = 2 * P.E, cost = new Float64Array(B), time = new Float64Array(B);
  for (let e = 0; e < P.E; e++) if (P.EA[e] !== P.EB[e]) {
    const f = edgeCost(P, e, true, S), r = edgeCost(P, e, false, S);
    time[2 * e] = f[0];
    cost[2 * e] = f[0] + f[1];
    time[2 * e + 1] = r[0];
    cost[2 * e + 1] = r[0] + r[1];
  }
  if (costs.size > 8) costs.clear();
  const c = { cost, time };
  costs.set(key, c);
  return c;
}

type Arcs = number[] & { cost?: number };
interface VirtualArc {
  f: number; t: number; e: number; s0: number; s1: number; cs: number; cd: number;
  fwd: boolean; k: number; run: number; tm: number; cost: number; time: number; head: number;
}
function makeQuery(P: Prepared, S: SearchSettings, closed: Uint8Array | null, src: End[], dst: End[]) {
  const B = 2 * P.E, SN = P.N, TN = P.N + 1, { cost: bCost, time: bTime } = arcCosts(P, S);
  const vArcs: VirtualArc[] = [], extraOut = new Map<number, number[]>(), extraIn = new Map<number, number[]>(), sOut: number[] = [], tIn: number[] = [];
  const addV = (f: number, t: number, e: number, s0: number, s1: number, cs: number, cd: number) => {
    if (e >= 0 && closed && closed[e]) return;
    const fwd = s1 >= s0, fr = Math.abs(s1 - s0), k = e < 0 ? NONE : P.kind[e], tm = e < 0 ? 0 : P.tmask[e];
    const id = B + vArcs.push({
      f, t, e, s0, s1, cs, cd, fwd, k, tm, run: e < 0 ? NONE : P.run[e],
      cost: e < 0 ? 0 : fr * bCost[2 * e + (fwd ? 0 : 1)], time: e < 0 ? 0 : fr * bTime[2 * e + (fwd ? 0 : 1)],
      head: e < 0 || P.L[e] * fr < 0.3 ? NaN : fwd ? P.hd[e] : P.hd[e] + Math.PI,
    }) - 1;
    if (f === SN) sOut.push(id);
    else pushMap(extraOut, f, id);
    if (t === TN) tIn.push(id);
    else pushMap(extraIn, t, id);
  };
  const addEnd = (c: End, ci: number, isSrc: boolean) => {
    const cs = isSrc ? ci : -1, cd = isSrc ? -1 : ci;
    if (c.node != null) return addV(isSrc ? SN : c.node, isSrc ? c.node : TN, -1, 0, 0, cs, cd);
    addV(isSrc ? SN : P.EA[c.edge], isSrc ? P.EB[c.edge] : TN, c.edge, isSrc ? c.s : 0, isSrc ? 1 : c.s, cs, cd);
    if (!P.edges[c.edge].oneway) addV(isSrc ? SN : P.EB[c.edge], isSrc ? P.EA[c.edge] : TN, c.edge, isSrc ? c.s : 1, isSrc ? 0 : c.s, cs, cd);
  };
  src.forEach((c, i) => addEnd(c, i, true));
  dst.forEach((c, i) => addEnd(c, i, false));
  src.forEach((a, ai) => dst.forEach((b, bi) => {
    if (a.edge != null && a.edge === b.edge && (b.s >= a.s || !P.edges[a.edge].oneway)) addV(SN, TN, a.edge, a.s, b.s, ai, bi);
  }));
  const W = TIME.violation;
  const trans = (i: number, o: number, real?: boolean) => {
    const ei = i < 0 ? -1 : i < B ? i >> 1 : vArcs[i - B].e, eo = o < B ? o >> 1 : vArcs[o - B].e;
    const ko = o < B ? P.kind[eo] : vArcs[o - B].k;
    if (ko === NONE) return 0;
    const ki = i < 0 ? NONE : i < B ? P.kind[ei] : vArcs[i - B].k;
    const ro = o < B ? P.run[eo] : vArcs[o - B].run, ri = i < 0 ? NONE : i < B ? P.run[ei] : vArcs[i - B].run;
    const entered = ro !== ri && ro !== WALK;
    const t = entered ? (ro === ESC ? TIME.escalatorBoard : ro === LIFT ? TIME.liftWait : 0) : 0;
    if (real) return t;
    let c = t + (entered ? (Math.abs(P.dz[eo]) > 0.5 || P.kind[eo] === LIFT || ro !== ko ? TIME.levelChange : 0) + (ro === STAIRS && S.fewer ? TIME.fewerStairsEntry : 0) : 0);
    const nm = (o < B ? P.tmask[eo] : vArcs[o - B].tm) & ~(i < 0 ? 0 : i < B ? P.tmask[ei] : vArcs[i - B].tm) & S.active;
    if (nm) c += (nm & V_STAIRS ? W.stairs : 0) + (nm & V_ESC ? W.escalator : 0) + (nm & V_WCF ? W.wheelchair : 0) + (nm & V_STEEP ? W.steep : 0);
    if (i >= 0 && ki !== LIFT && ko !== LIFT) {
      const h1 = i < B ? (P.L[ei] < 0.3 ? NaN : (i & 1) === 0 ? P.hd[ei] : P.hd[ei] + Math.PI) : vArcs[i - B].head;
      const h2 = o < B ? (P.L[eo] < 0.3 ? NaN : (o & 1) === 0 ? P.hd[eo] : P.hd[eo] + Math.PI) : vArcs[o - B].head;
      if (h1 === h1 && h2 === h2) {
        const a = Math.abs(angleDiff(h1, h2)) * DEG;
        if (a > TIME.turnFrom) c += TIME.turnMax * (a - TIME.turnFrom) / (180 - TIME.turnFrom);
      }
      if (ki === WALK && ko === WALK && !!P.edges[ei].outdoor !== !!P.edges[eo].outdoor) c += TIME.outdoorSwitch;
    }
    return c;
  };
  return {
    P, S, closed, src, dst, B, SN, TN, nA: B + vArcs.length, vArcs, sOut, tIn, bCost, bTime, extraOut, extraIn, trans,
    through: false as boolean, wantedPoint: undefined as XYL | undefined, wanted: undefined as End | undefined,
  };
}
type Query = ReturnType<typeof makeQuery>;

function dijkstra(Q: Query, rev: boolean) {
  const { P, B, vArcs, bCost, closed, extraOut, extraIn } = Q, { EA, EB, outs, ins } = P;
  const dist = new Float64Array(Q.nA).fill(Infinity), link = new Int32Array(Q.nA).fill(-1), heap = new Heap();
  for (const a of rev ? Q.tIn : Q.sOut) {
    const d = (rev ? 0 : Q.trans(-1, a)) + (a < B ? bCost[a] : vArcs[a - B].cost);
    if (d < dist[a]) heap.push(dist[a] = d, a);
  }
  while (heap.k.length) {
    const a = heap.pop(), d = heap.lastKey;
    if (d > dist[a]) continue;
    const v = rev ? (a < B ? (a & 1 ? EB[a >> 1] : EA[a >> 1]) : vArcs[a - B].f) : (a < B ? (a & 1 ? EA[a >> 1] : EB[a >> 1]) : vArcs[a - B].t);
    if (v === (rev ? Q.SN : Q.TN)) {
      if (rev) continue;
      return { dist, link, goal: a };
    }
    const ea = a < B ? a >> 1 : vArcs[a - B].e, fa = a < B ? (a & 1) === 0 : vArcs[a - B].fwd;
    for (const list of [v < P.N ? (rev ? ins[v] : outs[v]) : null, (rev ? extraIn : extraOut).get(v)]) if (list) for (const b of list) {
      const eb = b < B ? b >> 1 : vArcs[b - B].e;
      if ((closed && eb >= 0 && closed[eb]) || (eb >= 0 && eb === ea && (b < B ? (b & 1) === 0 : vArcs[b - B].fwd) !== fa)) continue;
      const nd = d + (rev ? Q.trans(b, a) : Q.trans(a, b)) + (b < B ? bCost[b] : vArcs[b - B].cost);
      if (nd < dist[b]) {
        dist[b] = nd;
        link[b] = a;
        heap.push(nd, b);
      }
    }
  }
  return { dist, link, goal: -1 };
}
function forward(Q: Query): Arcs | null {
  const { dist, link, goal } = dijkstra(Q, false);
  if (goal < 0) return null;
  const arcs: Arcs = [];
  for (let a = goal; a >= 0; a = link[a]) arcs.push(a);
  return Object.assign(arcs.reverse(), { cost: dist[goal] });
}
function reachable(Q: Query) {
  const { P, B, vArcs, closed } = Q, seen = new Uint8Array(P.N + 2), stack: number[] = [];
  const visit = (v: number) => {
    if (v < P.N && !seen[v]) {
      seen[v] = 1;
      stack.push(v);
    }
  };
  for (const a of Q.sOut) visit(a < B ? (a & 1 ? P.EA[a >> 1] : P.EB[a >> 1]) : vArcs[a - B].t);
  while (stack.length) for (const b of P.outs[stack.pop()!]) if (!closed || !closed[b >> 1]) visit(b & 1 ? P.EA[b >> 1] : P.EB[b >> 1]);
  return seen;
}

interface Seg { kind: StationEdgeKind; edge: number; len: number; hlen: number; time: number; dz: number; l0: number; l1: number; outdoor: boolean; warn: boolean }
function reconstruct(Q: Query, arcs: Arcs) {
  const { P, S, B, SN, TN, vArcs, bTime, src, dst } = Q;
  const nodeOf = (id: number, to: boolean) => (id < B ? ((id & 1) === (to ? 1 : 0) ? P.EA[id >> 1] : P.EB[id >> 1]) : to ? vArcs[id - B].t : vArcs[id - B].f);
  const endPt = (id: number, to: boolean): XYL => {
    if (id < B) return P.nodes[nodeOf(id, to)].slice(0, 3) as XYL;
    const v = vArcs[id - B], n = to ? v.t : v.f, s = to ? v.s1 : v.s0;
    if (v.e >= 0) {
      const pa = P.nodes[P.EA[v.e]], pb = P.nodes[P.EB[v.e]];
      return [pa[0] + s * (pb[0] - pa[0]), pa[1] + s * (pb[1] - pa[1]), (pa[2] || 0) + s * ((pb[2] || 0) - (pa[2] || 0))];
    }
    return (n === TN ? dst[v.cd].point : n === SN ? src[v.cs].point : P.nodes[n]).slice(0, 3) as XYL;
  };
  const pts: XYL[] = [], segs: Seg[] = [], nodesOut: number[] = [];
  let used = 0, pendingTime = 0;
  const same = (p: XYL, q: XYL) => Math.abs(p[0] - q[0]) < 1e-6 && Math.abs(p[1] - q[1]) < 1e-6 && Math.abs(p[2] - q[2]) < 1e-6;
  arcs.forEach((a, i) => {
    const p0 = endPt(a, false), p1 = endPt(a, true), to = nodeOf(a, true), fromN = nodeOf(a, false);
    if (!pts.length) pts.push(p0);
    if (!nodesOut.length && fromN < P.N) nodesOut.push(fromN);
    if (to < P.N && nodesOut[nodesOut.length - 1] !== to) nodesOut.push(to);
    const e = a < B ? a >> 1 : vArcs[a - B].e, k = a < B ? P.kind[e] : vArcs[a - B].k;
    const t = Q.trans(i ? arcs[i - 1] : -1, a, true) + (a < B ? bTime[a] : vArcs[a - B].time), m = e < 0 ? 0 : P.vmask[e] & S.active;
    used |= m;
    if (same(pts[pts.length - 1], p1)) {
      pendingTime += t;
      return;
    }
    const hl = Math.hypot(p1[0] - p0[0], p1[1] - p0[1]), dzs = P.zf(p1[2]) - P.zf(p0[2]);
    const flat = e >= 0 ? P.L[e] * (a < B ? 1 : Math.abs(vArcs[a - B].s1 - vArcs[a - B].s0)) : hl;
    const len = k === LIFT ? 0 : (k === WALK && Math.abs(dzs) < 0.05) ? flat : Math.hypot(flat, dzs);
    segs.push({
      kind: KIND_NAMES[k === NONE ? WALK : k] as StationEdgeKind, edge: e, len, hlen: hl, time: t + pendingTime,
      dz: dzs, l0: p0[2], l1: p1[2], outdoor: e >= 0 && !!P.edges[e].outdoor, warn: !!m,
    });
    pendingTime = 0;
    pts.push(p1);
  });
  if (pendingTime && segs.length) segs[segs.length - 1].time += pendingTime;
  const first = arcs[0], last = arcs[arcs.length - 1];
  return { pts, segs, nodes: nodesOut, used, cost: arcs.cost, srcCand: first >= B ? src[vArcs[first - B].cs] : src[0], dstCand: last >= B ? dst[vArcs[last - B].cd] : dst[0] };
}

// ---------- Words & places ----------
const levelShort = (l: number) => (l < 0 ? '−' + -l : String(l));
const GENERIC = /^(the )?(underpass|subway|overpass|platforms?|platform level|terrace level|concourse level|mezzanine level|gallery level|shopping level|upper deck|lower deck|concourse|hall|station hall|main hall|ticket hall|passage|passageway|tunnel|footbridge|bridge|mezzanine|gallery|basement|lower level|upper level|lower floor|upper floor|ground floor|first floor|shopping level|shops|mall|shopping centre|car park|parking|bus station|tram stop|forecourt|square|station square|terrace|deck|roof|east wing|west wing|main underpass|east underpass|west underpass|north underpass|south underpass)$/;
const GENERIC_TAIL = /^[A-ZÄÖÜ][\w-]*\s+(deck|terrace|hall|underpass|overpass|passage|concourse|gallery|footbridge|mezzanine)$/;
function articledOne(name: string, first: boolean) {
  const n = String(name).trim(), low = n.toLowerCase(), lv = /^level\s*(-?\d+)$/.exec(low);
  if (lv) return `level ${levelShort(+lv[1])}`;
  if (/^(street|ground|track|platform) level$/.test(low)) return low;
  return GENERIC.test(low) ? (first ? 'the ' : '') + low.replace(/^the /, '') : first && !n.includes(',') && GENERIC_TAIL.test(n) ? 'the ' + n : n;
}
function articled(name: string) {
  const parts = String(name).trim().split(/\s+and\s+/), firstG = GENERIC.test(parts[0].trim().toLowerCase());
  return parts.length === 1 ? articledOne(parts[0], true) : parts.map((p, i) => articledOne(p, i === 0 || (GENERIC.test(p.trim().toLowerCase()) && !firstG))).join(' and ');
}
function levelObj(model: StationModel, level: number) {
  const b = (model.levels || []).reduce<StationLevel | null>((x, l) => (!x || Math.abs(l.id - level) < Math.abs(x.id - level) ? l : x), null);
  return b && Math.abs(b.id - level) < 0.5 ? b : null;
}
const levelName = (model: StationModel, level: number) => ((l) => (l?.name ? articled(l.name) : `level ${levelShort(Math.round(level))}`))(levelObj(model, level));
const platformRefs = (area: StationArea) => [...new Set((area.refs || []).map(platformKey).filter(Boolean))].sort((a, b) => (+a || 0) - (+b || 0) || (a < b ? -1 : 1));
const nounFor = (stop: { mode?: StationMode } | null | undefined) => {
  const m = stop?.mode || '';
  return /^(train|cable|cableway|rack|funicular)$/.test(m) ? 'Platform' : /^(boat|ship)$/.test(m) ? 'Pier' : 'Bay';
};
const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
const normName = (s: string) => String(s).toLowerCase().replace(/[^0-9a-zà-ÿ]+/g, ' ').trim();
function isStationName(P: Prepared, name: string) {
  P.stationNames ||= new Set([P.model.name, ...(P.model.stops || []).map((s) => s.name)].filter(Boolean).map(normName));
  const n = normName(name), base = normName(P.model.name || '');
  return P.stationNames.has(n) || (!!base && new RegExp(`^${base} (bahnhof|hauptbahnhof|hbf|bhf|station|gare|stazione)$`).test(n));
}
const SQUARE = /(platz|place|square|plaza|piazza|hof)$/i, rd = (v: number) => Math.round(v * 100) / 100;
interface Place { key: string; kind: '' | 'platform' | 'plaza' | 'floor' | 'edge' | 'level'; text: string; prep: string; refs?: string[] }
const usefulName = (P: Prepared, n: string | undefined) => !!n && !!String(n).trim() && !isStationName(P, n);
const placeObj = (kind: Place['kind'], text: string, prep: string, refs?: string[]): Place => ({ key: text ? 'T' + text.toLowerCase() : '', kind, text, prep, refs });
const makePlatPlace = (refs: string[], keys: string[]): Place => ({
  ...placeObj('platform', `platform ${keys.find((x) => x && refs.includes(x)) || refs.join('/')}`, 'along', refs),
  key: 'P' + refs.join('/'),
});
const platFromList = (list: StationArea[], keys: string[]) => list.map((A) => {
  const refs = A.kind === 'platform' ? platformRefs(A) : [];
  return refs.length && refs.every((r) => /^\d+$/.test(platformKey(r))) ? makePlatPlace(refs, keys) : null;
}).find(Boolean) || null;
const areaPlace = (P: Prepared, A: StationArea) => (!A || !usefulName(P, A.name) ? null : placeObj(
  A.kind === 'plaza' ? 'plaza' : A.kind === 'platform' ? 'platform' : 'floor',
  articled(A.name!), A.kind === 'plaza' || SQUARE.test(A.name!) ? 'across' : A.kind === 'platform' ? 'along' : 'through', A.kind === 'platform' ? platformRefs(A) : undefined));
const edgePlace = (P: Prepared, ed: StationEdge | null) => (ed && usefulName(P, ed.name) ? placeObj('edge', articled(ed.name!), SQUARE.test(ed.name!) ? 'across' : 'along') : null);
function levelPlace(model: StationModel, lv: number) {
  const lr = Math.round(lv), l = lr !== 0 && Math.abs(lv - lr) <= 0.15 ? levelObj(model, lr) : null;
  if (!l?.name || /^(level\s*-?\d+|(street|ground|track|platform) level)$/i.test(l.name.trim())) return null;
  return placeObj('level', articled(l.name), /(deck|terrace|square|platz|plaza)$/i.test(l.name) ? 'across' : 'through');
}
function placeOf(P: Prepared, model: StationModel, p: XYL, q: XYL, edge: number, keys: string[]) {
  const lv = (p[2] + q[2]) / 2, list = areasAt(P, (p[0] + q[0]) / 2, (p[1] + q[1]) / 2, lv), pp = platFromList(list, keys);
  if (pp) return pp;
  const ed = edge >= 0 ? P.edges[edge] : null, named = list.map((A) => areaPlace(P, A)).find(Boolean) || null, ep = edgePlace(P, ed);
  return (ed?.outdoor ? ep || named : named || ep) || levelPlace(model, lv) || placeObj('', '', '');
}
function platformAtNode(P: Prepared, model: StationModel, pt: XYL) {
  if (!P.platNodes) {
    P.platNodes = new Map();
    for (const s of model.stops || []) {
      const k = platformKey(s.ref);
      if (/^\d+$/.test(k)) for (const n of stopNodes(P, s)) {
        const p = P.nodes[n], key = `${rd(p[0])},${rd(p[1])},${rd(p[2])}`;
        if (!P.platNodes.get(key)?.includes(k)) pushMap(P.platNodes, key, k);
      }
    }
  }
  const ks = P.platNodes.get(`${rd(pt[0])},${rd(pt[1])},${rd(pt[2])}`);
  return ks ? ks.slice().sort((a, b) => +a - +b) : null;
}
interface WalkStart { firstPlatform: Place | null; edgeName: Place | null; firstArea: Place | null }
function arrivalPlace(P: Prepared, model: StationModel, pt: XYL, nextWalk: WalkStart | null, keys: string[]) {
  const list = areasAt(P, pt[0], pt[1], pt[2]), pp = platFromList(list, keys) || ((pk) => (pk ? makePlatPlace(pk, keys) : null))(platformAtNode(P, model, pt));
  return pp || nextWalk?.firstPlatform || list.map((A) => areaPlace(P, A)).find(Boolean)
    || (!list.length && nextWalk?.firstArea) || nextWalk?.edgeName || placeObj('level', levelName(model, pt[2]), 'through');
}
function turnOf(deg: number): StationRouteTurn {
  const a = Math.abs(deg);
  return a < 30 ? 'straight' : a > 150 ? 'around' : a < 60 ? (deg > 0 ? 'bear-left' : 'bear-right') : deg > 0 ? 'left' : 'right';
}
const TURN_WORDS = { left: 'Turn left', right: 'Turn right', 'bear-left': 'Bear left', 'bear-right': 'Bear right', around: 'Turn around', straight: 'Keep straight on' };
const sectorShort = (n: string[]) => (n.length === 1 ? n[0] : `${n[0]}–${n[n.length - 1]}`);
const sectorText = (n: string[]) => `${n.length === 1 ? 'sector' : 'sectors'} ${sectorShort(n)}`;

// ---------- Steps ----------
interface Run { kind: StationEdgeKind; dir: 'up' | 'down' | null; a: number; b: number }
interface StepContext { toStop?: StationStop | null; fromStop?: StationStop | null; label?: string; toSectors?: string[] | false | null }
function buildSteps(P: Prepared, model: StationModel, pts: XYL[], segs: Seg[], ctx: StepContext) {
  const MIN_FRAG = 10, MIN_PLACE = 15, MIN_TURN = 20, S = [0];
  for (const s of segs) S.push(S[S.length - 1] + s.len);
  const lenOf = (a: number, b: number) => segs.slice(a, b).reduce((l, s) => l + s.len, 0);
  const segDir = (s: Seg): 'up' | 'down' | null => (
    s.kind === 'walk' ? null : Math.abs(s.l1 - s.l0) > 1e-6 ? (s.l1 > s.l0 ? 'up' : 'down') : Math.abs(s.dz) > 0.2 ? (s.dz > 0 ? 'up' : 'down') : null);
  let runs: Run[] = [];
  segs.forEach((s, i) => {
    const d = segDir(s), r = runs[runs.length - 1];
    if (r && r.kind === s.kind && r.dir === d) r.b = i + 1;
    else runs.push({ kind: s.kind, dir: d, a: i, b: i + 1 });
  });
  for (let i = 0; i < runs.length; i++) {
    const r = runs[i], p = runs[i - 1], n = runs[i + 1];
    if (r.kind !== 'walk' || lenOf(r.a, r.b) >= MIN_FRAG || runs.length === 1) continue;
    if (p && n && p.kind === n.kind && p.dir === n.dir) runs.splice(i - 1, 3, { kind: p.kind, dir: p.dir, a: p.a, b: n.b });
    else if (p) {
      p.b = r.b;
      runs.splice(i, 1);
    } else if (n) {
      n.a = r.a;
      runs.splice(i, 1);
    } else continue;
    i = -1;
  }
  const targetKey = ctx.toStop ? platformKey(ctx.toStop.ref) : '', fromKey = ctx.fromStop ? platformKey(ctx.fromStop.ref) : '', half = S[segs.length] / 2;
  const place = segs.map((s, i) => (s.kind === 'walk' ? placeOf(P, model, pts[i], pts[i + 1], s.edge, S[i] < half ? [fromKey, targetKey] : [targetKey, fromKey]) : null));
  const heading = (i: number, back: boolean, [a, b]: [number, number], win = 10) => {
    let d = 0, j = i, [px, py] = pts[i];
    for (let k = back ? j - 1 : j; k >= a && k < b && segs[k].kind !== 'elevator'; k = back ? j - 1 : j) {
      [px, py] = pts[j += back ? -1 : 1];
      if ((d += segs[k].hlen) >= win) break;
    }
    return d < Math.min(2, win) ? NaN : back ? Math.atan2(pts[i][1] - py, pts[i][0] - px) : Math.atan2(py - pts[i][1], px - pts[i][0]);
  };
  const out: Run[] = [];
  for (const r of runs) {
    if (r.kind !== 'walk') {
      out.push(r);
      continue;
    }
    const parts: { key: string; a: number; b: number }[] = [];
    for (let i = r.a; i < r.b; i++) {
      const k = place[i]!.key, last = parts[parts.length - 1];
      if (last?.key === k) last.b = i + 1;
      else parts.push({ key: k, a: i, b: i + 1 });
    }
    while (parts.length > 1) {
      const mi = parts.reduce((b, p, i) => (S[p.b] - S[p.a] < MIN_PLACE && (b < 0 || S[p.b] - S[p.a] < S[parts[b].b] - S[parts[b].a]) ? i : b), -1);
      if (mi < 0) break;
      const p = parts[mi], prev = parts[mi - 1], next = parts[mi + 1];
      const into = !prev ? next : !next ? prev : S[prev.b] - S[prev.a] >= S[next.b] - S[next.a] ? prev : next;
      into.a = Math.min(into.a, p.a);
      into.b = Math.max(into.b, p.b);
      parts.splice(mi, 1);
      for (let i = 1; i < parts.length; i++) if (parts[i].key === parts[i - 1].key) parts[i - 1].b = parts.splice(i--, 1)[0].b;
    }
    for (const p of parts) {
      let lastCut = p.a;
      const cut: number[] = [], lim: [number, number] = [p.a, p.b];
      for (let i = p.a + 1; i < p.b; i++) {
        if (S[i] - S[lastCut] < MIN_TURN || S[p.b] - S[i] < MIN_TURN) continue;
        let bi = i, ba = Math.abs(angleDiff(heading(i, true, lim), heading(i, false, lim))) * DEG;
        if (!(ba >= 45)) continue;
        for (let j = i + 1; j < p.b && S[j] - S[i] <= 10 && S[p.b] - S[j] >= MIN_TURN; j++) {
          const aj = Math.abs(angleDiff(heading(j, true, lim), heading(j, false, lim))) * DEG;
          if (aj > ba) {
            ba = aj;
            bi = j;
          }
        }
        cut.push(lastCut = i = bi);
      }
      [...cut, p.b].forEach((b, idx) => out.push({ kind: 'walk', dir: null, a: idx ? cut[idx - 1] : p.a, b }));
    }
  }
  runs = out;
  const endPt = pts[pts.length - 1], lastWalk = runs.length && runs[runs.length - 1].kind === 'walk' ? runs.length - 1 : -1;
  const arriveSector = ctx.toSectors && ctx.toSectors.length ? ctx.toSectors : null;
  const bestPlace = (r: Run) => {
    const m = new Map<string, number>();
    for (let i = r.a; i < r.b; i++) if (place[i]) m.set(place[i]!.key, (m.get(place[i]!.key) || 0) + segs[i].len);
    const bk = [...m].reduce((b, x) => (x[1] > b[1] ? x : b), ['', -1] as [string, number])[0];
    return place.slice(r.a, r.b).find((p) => p?.key === bk) || null;
  };
  const walkStart = (r: Run | undefined): WalkStart | null => {
    if (!r || r.kind !== 'walk') return null;
    let d = 0, firstPlatform: Place | null = null, edgeName: Place | null = null, firstArea: Place | null = null;
    for (let i = r.a; i < segs.length && segs[i].kind === 'walk' && d < 60; i++) {
      if (d < 10 && !firstPlatform && place[i]?.kind === 'platform' && place[i]!.text) firstPlatform = place[i];
      if (i === r.a && (place[i]?.kind === 'floor' || place[i]?.kind === 'plaza') && place[i]!.text) firstArea = place[i];
      if (!edgeName && segs[i].edge >= 0) edgeName = edgePlace(P, P.edges[segs[i].edge]);
      d += segs[i].len;
    }
    return { firstPlatform, edgeName, firstArea };
  };
  let lastPlaceText: string | null = null;
  const steps: StationRouteStep[] = runs.map((r, ri) => {
    const from = r.a, to = r.b, level = pts[from][2], toLevel = pts[to][2], rLen = lenOf(from, to), slice = segs.slice(from, to);
    const pr = ri > 0 && r.kind !== 'elevator' && runs[ri - 1].kind !== 'elevator' ? runs[ri - 1] : null;
    const deg = pr ? angleDiff(heading(from, true, [pr.a, pr.b]), heading(from, false, r.kind === 'walk' ? [r.a, r.b] : [r.a, r.a + 1], r.kind === 'walk' ? 10 : 0.3)) * DEG : NaN;
    const turn = isFinite(deg) ? turnOf(deg) : null;
    const st: StationRouteStep = {
      kind: r.kind, from, to, level, toLevel, dir: r.dir, len: Math.round(rLen),
      seconds: Math.round(slice.reduce((t, s) => t + s.time, 0)), text: '',
      ...(slice.some((s) => s.warn) ? { warn: true as const } : {}), ...(turn ? { turn } : {}),
    };
    if (r.kind === 'walk') {
      const pl = bestPlace(r), prevWalk = ri > 0 && runs[ri - 1].kind === 'walk';
      let tail = pl?.text ? (st.place = pl.text, prevWalk && lastPlaceText === pl.text ? '' : ` ${pl.prep ? pl.prep + ' ' : ''}${pl.text}`) : '';
      if (ri === lastWalk && arriveSector && pl?.kind === 'platform' && Math.hypot(endPt[0] - pts[from][0], endPt[1] - pts[from][1]) > 12) tail += ` to ${sectorText(arriveSector)}`;
      const d = fmtDist(rLen);
      st.text = turn === 'straight' && prevWalk ? `Keep straight on for ${d}${tail}` : turn && turn !== 'straight' ? `${TURN_WORDS[turn]} and walk ${d}${tail}` : `Walk ${d}${tail}`;
      lastPlaceText = pl?.text || null;
    } else {
      const fromL = Math.round(level), toL = Math.round(toLevel), ap = fromL !== toL ? arrivalPlace(P, model, pts[to], walkStart(runs[ri + 1]), [targetKey]) : null;
      if (ap) st.place = ap.text;
      const verb = r.kind === 'stairs' && fromL === toL && rLen < 6 ? 'take the steps' : `take ${CONN_NOUN[r.kind]}`;
      st.text = cap(`${turn === 'left' || turn === 'right' || turn === 'around' ? `${TURN_WORDS[turn]} and ` : ''}${verb}${r.dir ? ` ${r.dir}` : ''}${ap ? ` to ${ap.text}` : ''}`);
      lastPlaceText = null;
    }
    return st;
  });
  const last = pts.length - 1;
  steps.push({
    kind: 'arrive', from: last, to: last, level: pts[last][2], toLevel: pts[last][2], dir: null, len: 0, seconds: 0,
    text: (ctx.label || 'Arrive') + (arriveSector ? `, ${sectorText(arriveSector)}` : ''),
    ...(arriveSector ? { sector: sectorShort(arriveSector) } : {}),
  });
  return steps;
}

const stopOf = (model: StationModel, c: End | null | undefined) => c && (c.stop || (c.node != null ? (model.stops || []).find((x) => x.node === c.node) : null));
function endLabel(model: StationModel, cand: End | null | undefined) {
  if (!cand) return null;
  const s = stopOf(model, cand), en = !s ? cand.entrance || (cand.node != null ? (model.entrances || []).find((x) => x.node === cand.node) : null) : null;
  return s ? (s.ref ? `${nounFor(s)} ${s.ref}` : s.name || null) : en ? en.name || 'Exit' : null;
}
function sectorDist(P: Prepared, model: StationModel, key: string, name: string, pt: XYL) {
  let d = Infinity;
  for (const sp of model.sectorSpans || []) if (sp?.a && sp.b && platformKey(sp.ref) === key && String(sp.name) === name) d = Math.min(d, lineDist(pt[0], pt[1], [sp.a, sp.b]));
  for (const s of sectorsOf(model, key)) if (String(s.name) === name) d = Math.min(d, Math.hypot((s.xy || P.nodes[s.node!])[0] - pt[0], (s.xy || P.nodes[s.node!])[1] - pt[1]));
  return d;
}
function assumed(P: Prepared, model: StationModel, stop: StationStop, pt: XYL, segs: Seg[], atStart: boolean): StationRouteAssumed {
  const key = platformKey(stop.ref), pickMin = (xs: { name: string; d: number }[]) => xs.reduce<{ name: string; d: number } | null>((b, x) => (!b || x.d < b.d ? x : b), null);
  const bestSpan = pickMin((model.sectorSpans || []).filter((sp) => sp?.a && sp.b && platformKey(sp.ref) === key)
    .map((sp) => ({ name: String(sp.name), d: lineDist(pt[0], pt[1], [sp.a, sp.b]) })));
  const bestMark = pickMin(sectorsOf(model, key).map((s) => ({
    name: String(s.name), d: Math.hypot((s.xy || P.nodes[s.node!])[0] - pt[0], (s.xy || P.nodes[s.node!])[1] - pt[1]),
  })));
  const sector = (bestSpan && bestSpan.d <= 30 ? bestSpan : bestMark)?.name;
  let conn: StationRouteConnectorKind | null = null, d = 0;
  for (const s of atStart ? segs : segs.slice().reverse()) {
    if (s.kind !== 'walk') {
      conn = s.kind;
      break;
    }
    if ((d += s.len) > 15) break;
  }
  const where = conn ? CONN_NOUN[conn] : null, pre = atStart ? 'from' : 'to', noun = nounFor(stop) === 'Platform' ? 'platform' : 'stop';
  const text = where ? `${pre} ${where}${sector ? ` at sector ${sector}` : ''}`
    : sector ? `${pre} sector ${sector}`
      : atStart ? `from the end of the ${noun} nearest your way` : `to the end of the ${noun} you reach first`;
  return { xy: [rd(pt[0]), rd(pt[1])], ...(sector ? { sector } : {}), text };
}

// ---------- Route, warm, why & sectorTimes ----------
type Walked = ReturnType<typeof reconstruct>;
type Plan = { fail: StationRouteWhy }
  | { fail?: undefined; P: Prepared; S: SearchSettings; Q: Query; r: Walked; closures: StationRouteClosure[]; incomplete: boolean; through: boolean };
function plan(model: StationModel, from: Endpoint, to: Endpoint, prefs: Prefs): Plan {
  if (!model?.graph) return { fail: 'unknown-position' };
  const P = prepare(model), S = settings(prefs), C = closedFor(P, S.date), src = resolve(model, from, S.date), dst = resolve(model, to, S.date);
  const unknown = (ep: Endpoint): StationRouteWhy => (ep?.stop ? 'unknown-stop' : ep?.entrance != null ? 'unknown-entrance' : ep?.node != null ? 'unknown-node' : 'unknown-position');
  if (!src.length) return { fail: unknown(from) };
  if (!dst.length) return { fail: unknown(to) };
  const closures: StationRouteClosure[] = [], seenObj = new Set(), seenKey = new Set();
  const addClosure = (s: ClosureSource) => {
    if (seenObj.has(s.obj)) return;
    seenObj.add(s.obj);
    const o = closureEntry(s);
    const key = o.note ? `${o.what === 'stop' || o.what === 'entrance' ? o.what + o.ref + o.name : 'way'}|${o.note}`
      : `${o.what}|${o.kind}|${o.name}|${o.ref}|${o.until}`;
    if (!seenKey.has(key)) {
      seenKey.add(key);
      closures.push(o);
    }
  };
  for (const c of [src[0], dst[0]]) {
    if (c.closedStop) addClosure({ what: 'stop', obj: c.stop!, name: c.stop!.name || '' });
    if (c.closedEntrance) addClosure({ what: 'entrance', obj: c.entrance!, name: c.entrance!.name || '' });
  }
  let Q = makeQuery(P, S, C.any ? C.mask : null, src, dst), arcs = forward(Q), incomplete = false;
  if (C.any) {
    const Q0 = makeQuery(P, S, null, src, dst), arcs0 = forward(Q0);
    if (!arcs0) return { fail: 'not-connected' };
    const blocking: EdgeClosure[] = [];
    for (const a of arcs0) {
      const e = a < Q0.B ? a >> 1 : Q0.vArcs[a - Q0.B].e;
      if (e >= 0 && C.mask[e]) blocking.push(...(C.by.get(e) || []));
    }
    if (!arcs) {
      incomplete = true;
      const seen = reachable(Q), target = dst[0].point;
      let best = -1, bd = Infinity;
      for (let v = 0; v < P.N; v++) if (seen[v]) {
        const d = Math.hypot(P.nodes[v][0] - target[0], P.nodes[v][1] - target[1]) + 15 * Math.abs(P.nodes[v][2] - target[2]);
        if (d < bd) {
          bd = d;
          best = v;
        }
      }
      if (best < 0 || src.some((c) => c.node === best)) {
        Q = Q0;
        arcs = arcs0;
        incomplete = false;
        Q.through = true;
      } else {
        Q = makeQuery(P, S, C.mask, src, [{ node: best, point: P.nodes[best].slice(0, 3) as XYL, dist: 0 }]);
        arcs = forward(Q);
        if (!arcs) return { fail: 'closed' };
        Q.wantedPoint = target;
        Q.wanted = dst[0];
      }
    }
    blocking.forEach(addClosure);
  } else if (!arcs) return { fail: 'not-connected' };
  return { P, S, Q, r: reconstruct(Q, arcs), closures, incomplete, through: Q.through };
}

function route(model: StationModel, from: Endpoint, to: Endpoint, prefs?: Prefs): StationRouteResult | null {
  const pl = plan(model, from, to, prefs);
  if (pl.fail) return null;
  const { P, S, Q, r, closures, incomplete } = pl, dc = incomplete ? Q.wanted! : r.dstCand, sc = r.srcCand;
  const toStop = stopOf(model, dc), fromStop = stopOf(model, sc), still = r.segs.length === 0, same = !incomplete && still;
  const pts = still ? [r.pts[0], r.pts[0].slice() as XYL] : r.pts, segs = r.segs;
  let label = incomplete ? 'As close as the route can get' : endLabel(model, dc) || 'Arrive';
  if (same) {
    const k1 = fromStop ? platformKey(fromStop.ref) : '', k2 = toStop ? platformKey(toStop.ref) : '', n = nounFor(toStop);
    label = toStop && (!fromStop || k1 === k2) ? (toStop.ref ? `Stay ${n === 'Platform' ? 'on' : 'at'} ${n.toLowerCase()} ${toStop.ref}` : `You are at ${toStop.name || 'the stop'}`)
      : toStop ? (n === 'Platform' ? `${label} is across the same platform` : `${label} is at the same stop`) : `You are at ${label === 'Arrive' ? 'the destination' : label}`;
  }
  const steps: StationRouteStep[] = still
    ? [{ kind: 'arrive', from: 0, to: 1, level: pts[0][2], toLevel: pts[1][2], dir: null, len: 0, seconds: 0, text: label }]
    : buildSteps(P, model, pts, segs, { toStop: incomplete ? null : toStop, fromStop, label, toSectors: !incomplete && dc?.sectors });
  let length = 0, seconds = 0;
  const dists = [0, ...segs.map((s) => (seconds += s.time, rd(length += s.len))), ...(still ? [0] : [])];
  const out: StationRouteResult = {
    points: pts.map((p) => [rd(p[0]), rd(p[1]), rd(p[2])]), nodes: r.nodes, length: Math.round(length), seconds: Math.round(seconds),
    steps, dists, edges: still ? [-1] : segs.map((s) => s.edge), fromDist: rd(sc?.dist || 0),
    toDist: rd(incomplete ? Math.hypot(pts[pts.length - 1][0] - Q.wantedPoint![0], pts[pts.length - 1][1] - Q.wantedPoint![1]) : dc?.dist || 0),
    ...(same ? { same: true as const } : {}), ...(fromStop && sc.stop ? { fromStop } : {}), ...(toStop && dc.stop ? { toStop } : {}),
    ...(sc?.sectors ? { fromSectors: sc.sectors } : {}), ...(dc?.sectors && !incomplete ? { toSectors: dc.sectors } : {}),
    ...(sc?.at ? { fromAt: true } : {}), ...(dc?.at && !incomplete ? { toAt: true } : {}),
    ...(incomplete ? { incomplete: true as const } : {}), ...(pl.through ? { throughClosed: true as const } : {}),
  };
  if (!same && sc?.onPlatform) {
    const fa = out.fromAssumed = assumed(P, model, sc.stop!, pts[0], segs, true);
    if (fa.sector && from?.stop) {
      const st = sectorTimes(model, { stop: { uic: from.stop.uic, ref: platformKey(sc.stop!.ref) } }, to, prefs);
      if (st && st.best !== fa.sector && sectorDist(P, model, platformKey(sc.stop!.ref), st.best, pts[0]) <= 25) {
        fa.text = fa.text.replace(`sector ${fa.sector}`, `sector ${st.best}`);
        fa.sector = st.best;
      }
    }
  }
  if (!same && !incomplete && dc?.onPlatform) out.toAssumed = assumed(P, model, dc.stop!, pts[pts.length - 1], segs, false);
  const sentences: string[] = [];
  const relaxed: StationRouteRelaxed[] = [
    ...(r.used & (V_WCF | V_STEEP) || (S.wheel && r.used & (V_STAIRS | V_ESC)) ? ['wheelchair' as const] : []),
    ...(S.stepFree && r.used & (V_STAIRS | V_ESC) ? ['stepFree' as const] : []),
    ...(S.noEsc && r.used & V_ESC ? ['noEscalators' as const] : []),
  ];
  if (relaxed.length) {
    out.relaxed = relaxed;
    const what = [
      ...(r.used & V_STAIRS ? ['stairs'] : []), ...(r.used & V_ESC ? ['an escalator'] : []),
      ...(r.used & V_WCF ? ['a part marked not suitable for wheelchairs'] : []), ...(r.used & V_STEEP ? ['a steep slope'] : []),
    ];
    sentences.push(`${S.wheel ? 'No wheelchair-accessible way here' : S.stepFree ? 'No step-free way here' : 'No way here without escalators'}: this route has ${what.join(' and ')}.`);
  }
  if (closures.length) {
    out.closed = closures;
    const said = closures.filter((c) => !(c.what === 'stop' && !c.note && closures.some((a) => a.what === 'area' && a.ref?.split('/').includes(platformKey(c.ref)))));
    sentences.push(...[...new Set(said.map(closureSentence))].slice(0, 2));
    if (incomplete) sentences.push('This route goes as close as it can.');
    if (pl.through) sentences.push('The way out goes through the closed part.');
  }
  if (sentences.length) out.notice = sentences.join(' ');
  return out;
}
function warm(model: StationModel, prefs?: Prefs) {
  if (!model?.graph) return;
  const P = prepare(model), S = settings(prefs);
  arcCosts(P, S);
  closedFor(P, S.date);
}
function why(model: StationModel, from: Endpoint, to: Endpoint, prefs?: Prefs): StationRouteWhy | null {
  const pl = plan(model, from, to, prefs);
  return pl.fail || (pl.incomplete || pl.through ? 'closed' : null);
}
function sectorTimes(model: StationModel, from: Endpoint, to: Endpoint, prefs?: Prefs): StationRouteSectorTimes | null {
  if (!model?.graph || !from?.stop) return null;
  const P = prepare(model), S = settings(prefs), C = closedFor(P, S.date), key = platformKey(from.stop.ref);
  const plat = resolve(model, { stop: { uic: from.stop.uic, ref: key } }, S.date), secs = sectorsOf(model, key);
  if (!plat.length || !secs.length) return null;
  const level = plat[0].stop!.level ?? plat[0].point[2];
  const aimed = secs.flatMap((s) => {
    const aim = sectorAim(P, model, key, { list: [String(s.name).toUpperCase()] }, level, C.any ? C.mask : null);
    return aim ? [{ aim, name: String(s.name) }] : [];
  });
  const dst = aimed.length ? resolve(model, to, S.date) : [];
  if (!dst.length) return null;
  const Q = makeQuery(P, S, C.any ? C.mask : null, aimed.map((x) => x.aim), dst), { dist: g, link: nxt } = dijkstra(Q, true);
  const out: (StationRouteSectorTime & { _cost?: number })[] = [];
  aimed.forEach(({ name }, ci) => {
    let best = -1, bv = Infinity;
    for (const a of Q.sOut) if (Q.vArcs[a - Q.B].cs === ci && g[a] < Infinity) {
      const v = Q.trans(-1, a) + g[a];
      if (v < bv) {
        bv = v;
        best = a;
      }
    }
    if (best < 0) return;
    const arcs: Arcs = [];
    for (let a = best; a >= 0; a = nxt[a]) arcs.push(a);
    arcs.cost = bv;
    const r = reconstruct(Q, arcs), conn = r.segs.find((s) => s.kind !== 'walk');
    out.push({
      name, seconds: Math.round(r.segs.reduce((t, s) => t + s.time, 0)), length: Math.round(r.segs.reduce((t, s) => t + s.len, 0)),
      via: conn ? conn.kind as StationRouteConnectorKind : null, ...(r.used ? { warn: true as const } : {}), _cost: bv,
    });
  });
  if (!out.length) return null;
  const best = out.reduce((b, e) => (e._cost! < b._cost! - 1e-6 || (Math.abs(e._cost! - b._cost!) <= 1e-6 && e.seconds < b.seconds) ? e : b)), secsList = out.map((e) => e.seconds);
  out.forEach((e) => { delete e._cost; });
  return { best: best.name, sectors: out, spreadSeconds: Math.max(...secsList) - Math.min(...secsList) };
}

// ---------- Snap & pointAt ----------
const dists = (r: StationRoutePath) => (r.dists?.length === r.points.length ? r.dists : cumLength(r.points));
const climbCache = new WeakMap<StationRoutePath, number[]>();
function climbs(r: StationRoutePath) {
  let c = climbCache.get(r);
  if (!c || c.length !== r.points.length) {
    let acc = 0;
    climbCache.set(r, c = [0, ...r.points.slice(1).map((q, i) => acc += Math.hypot(q[0] - r.points[i][0], q[1] - r.points[i][1]) < 0.05 ? 0 : Math.abs(q[2] - r.points[i][2]))]);
  }
  return c;
}
function stepAt(r: StationRoutePath, index: number) {
  const st = r.steps || [], i = st.findIndex((s) => s.kind !== 'arrive' && index >= s.from && index < s.to);
  return i >= 0 ? i : Math.max(0, st.length - 1);
}
function snap(
  model: StationModel, route: StationRoutePath | null | undefined,
  xy: StationRouteXY | { ll: LngLat }, hint?: number | StationRouteSnapHint | null,
): StationRouteSnap | null {
  if (!route?.points?.length) return null;
  if (xy && !Array.isArray(xy) && xy.ll) xy = toLocal(model, xy.ll);
  const pts = route.points, D = dists(route), total = D[D.length - 1], [x, y] = xy as StationRouteXY;
  if (pts.length === 1) return { index: 0, t: 0, point: pts[0].slice() as XYL, dist: Math.hypot(x - pts[0][0], y - pts[0][1]), along: 0, remaining: 0, step: stepAt(route, 0) };
  const hObj = hint && typeof hint === 'object' ? hint : null;
  const hl = typeof hint === 'number' && isFinite(hint) ? hint : hObj && isFinite(hObj.level!) ? +hObj.level! : null;
  let prev = hObj && isFinite(hObj.along!) ? (hObj as StationRouteSnapHint & { along: number }) : null;
  const CL = climbs(route), climbAt = (i: number, t: number) => CL[i] + t * (CL[i + 1] - CL[i]);
  const LA = pts.slice(0, -1).flatMap((p, i) => (Math.hypot(pts[i + 1][0] - p[0], pts[i + 1][1] - p[1]) < 0.05 && Math.abs(pts[i + 1][2] - p[2]) > 0.3 ? [i] : []));
  let prevClimb = 0;
  if (prev) {
    const validIdx = Number.isInteger(prev.index) && prev.index! >= 0 && prev.index! < pts.length - 1, pi = validIdx ? prev.index! : segAt(D, prev.along) - 1;
    const pt = validIdx ? (isFinite(prev.t!) ? prev.t! : 0) : (D[pi + 1] > D[pi] ? Math.min(1, Math.max(0, (prev.along - D[pi]) / (D[pi + 1] - D[pi]))) : 0);
    prevClimb = climbAt(pi, pt);
    if (!Number.isInteger(prev.index)) prev = { ...prev, index: pi };
  }
  let best: { score: number; index: number; t: number; point: XYL; dist: number; along: number } | null = null;
  for (let i = 0; i < pts.length - 1; i++) {
    const p = pts[i], q = pts[i + 1], dx = q[0] - p[0], dy = q[1] - p[1], l2 = dx * dx + dy * dy;
    const rawT = l2 > 1e-6 ? ((x - p[0]) * dx + (y - p[1]) * dy) / l2 : hl != null && q[2] !== p[2] ? (hl - p[2]) / (q[2] - p[2]) : prev ? (prev.index! >= i ? 1 : 0) : 0;
    const t = Math.max(0, Math.min(1, rawT)), px = p[0] + t * dx, py = p[1] + t * dy, lv = p[2] + t * (q[2] - p[2]);
    const d = Math.hypot(x - px, y - py), along = D[i] + t * (D[i + 1] - D[i]);
    let score = d + (hl != null ? 10 * Math.max(0, Math.abs(lv - hl) - 0.3) : 0);
    if (prev) {
      const jump = along - prev.along, back = Math.max(-jump, (isFinite(prev.progress!) ? prev.progress! : prev.along) - along);
      score += (back > 3 ? 0.5 * (back - 3) : jump > 30 ? 0.2 * (jump - 30) : 0) + (Math.abs(climbAt(i, t) - prevClimb) > 0.3 ? 15 * (Math.abs(climbAt(i, t) - prevClimb) - 0.3) : 0);
      for (const li of LA) score += prev.index! < li && i > li ? Math.max(0, D[li] - prev.along - 5) : prev.index! > li && i < li ? Math.max(0, prev.along - D[li] - 5) : 0;
    }
    if (!best || score < best.score - 1e-9) best = { score, index: i, t, point: [px, py, lv], dist: d, along };
  }
  const progress = Math.max(best!.along, prev ? (isFinite(prev.progress!) ? prev.progress! : prev.along) : 0);
  return {
    index: best!.index, t: best!.t, point: best!.point, dist: best!.dist, along: best!.along,
    remaining: Math.max(0, total - best!.along), step: stepAt(route, best!.index), progress,
  };
}
function pointAt(route: StationRoutePath, m: number): XYL | null {
  const pts = route.points, D = dists(route);
  if (!pts.length) return null;
  if (!(m > 0)) return pts[0].slice() as XYL;
  if (m >= D[D.length - 1]) return pts[pts.length - 1].slice() as XYL;
  let lo = 0, hi = D.length - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (D[mid] <= m) lo = mid;
    else hi = mid;
  }
  const seg = D[hi] - D[lo], t = seg > 0 ? (m - D[lo]) / seg : 0, p = pts[lo], q = pts[hi];
  return [p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1]), p[2] + t * (q[2] - p[2])];
}

export const StationRoute = { toLocal, toLngLat, z, route, warm, snap, pointAt, sectorTimes, why, isClosed, notices, resolve, platformKey, levelName, TIME };
