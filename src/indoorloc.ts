// Indoor particle-filter positioning on station 3D walking graphs (Model, Filter, Sensors, Recorder).
import { SIGNLOC } from './signloc.ts';
import { askSensor, compassNow, onCompass, type CompassNow, type OrientationLike } from './compass.ts';
import { stationFrame, type Frame } from './geo.ts';
import { nowMs } from './now.ts';
import { swissDate } from './swiss-time.ts';

export interface IndoorLevel { id: number; h: number; sh: number; name: string }
export type IndoorLandmarkKind = 'platform' | 'sector' | 'exit' | 'passage' | 'shop' | 'amenity' | 'prop';
export interface IndoorLandmark {
  li: number;
  x: number;
  y: number;
  kind: IndoorLandmarkKind;
  text: string;
  extra: string;
  node?: number;
  group?: string;
}
export interface IndoorEdgePlace { e: number; s: number }
export interface IndoorEdgeHit extends IndoorEdgePlace { d: number }
export interface IndoorEdgePoint { x: number; y: number; z: number; level: number; li: number; t: number }
export interface IndoorModelOptions { date?: string | null }
export interface IndoorRandom { (): number; gauss(): number }
export interface IndoorFilterOptions {
  particles?: number;
  stepLength?: number;
  stepSigma?: number;
  headingSigma?: number;
  escalatorSpeed?: number;
  liftSpeed?: number;
  liftRate?: number;
  baroSigma?: number;
  baroOutlier?: number;
  baroJump?: number;
  gpsMinSigma?: number;
  gpsOutlier?: number;
  resampleEss?: number;
  seed?: number;
}
export interface IndoorWhere { x?: number | null; y?: number; r?: number; levels?: number[] | null }
export interface IndoorStep { t: number; length?: number; heading?: number | null; headingSigma?: number | null; stairs?: boolean | null }
export interface IndoorPressure { t: number; hPa?: number; z?: number | null }
export interface IndoorGps { t: number; lon: number; lat: number; acc?: number }
export interface IndoorMotion { t: number; kind: 'lift'; dir?: 'up' | 'down' | null }
export interface IndoorCandidate { x: number; y: number; li?: number | null; sigma?: number; w?: number; label?: string }
export interface IndoorSighting { t: number; candidates?: IndoorCandidate[]; strength?: number | null }
export interface IndoorPrior { li?: number | null; level?: number | null; x?: number; y?: number; r?: number; lon?: number | null; lat?: number }
export interface IndoorEvidence {
  baro?: 'ok' | 'disturbed' | 're-anchored';
  sign?: { candidates: number; strength: number };
  recovered?: number;
  relocalised?: 'gps';
  reset?: string;
}
export interface IndoorEstimateUnknown { state: 'unknown'; confident: false; li?: undefined; levelProbs?: undefined }
export interface IndoorEstimateTracking {
  state: 'tracking';
  x: number;
  y: number;
  lon: number;
  lat: number;
  li: number;
  level: number;
  levelProb: number;
  levelProbs: Record<number, number>;
  sigma: number;
  confident: boolean;
  z: number;
  t: number | null;
  evidence: IndoorEvidence;
}
export type IndoorEstimate = IndoorEstimateUnknown | IndoorEstimateTracking;
export type IndoorParticle = [x: number, y: number, li: number, w: number];
export type IndoorSensorStatus = 'off' | 'on' | 'denied' | 'unavailable' | 'error';
export type IndoorSensorState = Record<'motion' | 'orientation' | 'gps' | 'pressure', IndoorSensorStatus>;
export interface IndoorCheckpoint {
  x?: number;
  y?: number;
  lon?: number | null;
  lat?: number;
  level?: number | null;
  li?: number;
  mode?: string;
}
export interface IndoorLogData {
  step: { length?: number; heading?: number | null; headingSigma?: number | null; sigma?: number | null; stairs?: boolean | null };
  gps: { lon: number; lat: number; acc?: number; alt?: number | null; altAcc?: number | null };
  pressure: { hPa?: number; z?: number };
  tick: {};
  hidden: {};
  visible: { dt: number };
  orient: { h: number; acc?: number | null; a: number | null; b: number | null; g: number | null };
  imu: { av: number; r: number[] | null; u: number[] };
  sign: { text: string; explain?: string };
  landmark: Omit<IndoorSighting, 't'>;
  motion: Omit<IndoorMotion, 't'>;
  prior: IndoorPrior;
  checkpoint: IndoorCheckpoint;
  truth: IndoorCheckpoint;
}
export type IndoorLogType = keyof IndoorLogData;
export type IndoorRaw<K extends IndoorLogType> = IndoorLogData[K] & { t?: number };
export type IndoorLogEvent = { [K in IndoorLogType]: [t: number, type: K, data: IndoorLogData[K]] }[IndoorLogType];
export interface IndoorLogMeta {
  v?: number;
  ua?: string;
  start?: string;
  key?: string | null;
  prior?: IndoorPrior | null;
  scenario?: string;
  name?: string;
  simulated?: boolean;
}
export interface IndoorLog { meta?: IndoorLogMeta; events: IndoorLogEvent[] }
export interface IndoorSensorsOptions { onRaw?: (<K extends IndoorLogType>(type: K, data: IndoorRaw<K>) => void) | null; noGeo?: boolean }
export interface IndoorReplayOptions extends IndoorFilterOptions { prior?: IndoorPrior | null; every?: boolean }
export interface IndoorReplayCheckpoint { t: number; d: number | null; levelOk: boolean; prob: number; est: IndoorEstimate }
export interface IndoorReplayResult { estimates: [t: number, est: IndoorEstimate][]; checkpoints: IndoorReplayCheckpoint[] }
export type IndoorCtor<A extends unknown[], T> = { new (...args: A): T; (...args: A): T };
export type IndoorModel = ModelImpl;
export type IndoorFilter = FilterImpl;
export type IndoorSensors = SensorsImpl;
export type IndoorRecorder = RecorderImpl;
export interface IndoorParts {
  Model: IndoorCtor<[m: StationModel, opts?: IndoorModelOptions], IndoorModel>;
  Filter: IndoorCtor<[model: IndoorModel, opts?: IndoorFilterOptions], IndoorFilter>;
  Sensors: IndoorCtor<[filter: IndoorFilter, opts?: IndoorSensorsOptions], IndoorSensors>;
  Recorder: IndoorCtor<[meta?: IndoorLogMeta], IndoorRecorder>;
}

const KIND: StationEdgeKind[] = ['walk', 'stairs', 'escalator', 'elevator', 'ramp'];
const KIND_ID = { walk: 0, stairs: 1, escalator: 2, elevator: 3, ramp: 4 };
const F_INDOOR = 1, F_ONEWAY = 2, F_NOT_STEPFREE = 4, F_OUTDOOR = 8, HPA_TO_M = 8.43 * 1013.25 / 960;
const DEFAULTS = {
  particles: 1500, stepLength: 0.7, stepSigma: 0.12, headingSigma: 30,
  escalatorSpeed: 0.5, liftSpeed: 1.0, liftRate: 0.08,
  baroSigma: 1.2, baroOutlier: 0.05, baroJump: 2.5,
  gpsMinSigma: 12, gpsOutlier: 0.15, resampleEss: 0.5,
};
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const angDiff = (a: number, b: number) => ((a - b + 540) % 360) - 180;
const gauss = (d: number, s: number) => Math.exp(-(d * d) / (2 * s * s));
const now = () => (typeof performance !== 'undefined' ? performance.now() : Date.now()) / 1000;
function isClosed(c: StationClosure | null | undefined, today?: string | null) {
  if (!c) return false;
  const d = today || swissDate(nowMs());
  return (!c.from || c.from <= d) && (!c.until || d < c.until);
}
function rng(seed: number): IndoorRandom {
  let s = (seed >>> 0) || 0x9e3779b9;
  const next = () => {
    s ^= s << 13;
    s >>>= 0;
    s ^= s >>> 17;
    s ^= s << 5;
    s >>>= 0;
    return s / 4294967296;
  };
  next.gauss = () => {
    let u = 0, v = 0;
    while (!u) u = next();
    while (!v) v = next();
    return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * v);
  };
  return next;
}
function ctor<A extends unknown[], T extends object>(Cls: new (...a: A) => T): IndoorCtor<A, T> {
  function C(...a: A) {
    return new Cls(...a);
  }
  C.prototype = Cls.prototype;
  return C as unknown as IndoorCtor<A, T>;
}
function landmarksOf(m: StationModel, M: ModelImpl, today: string | null): IndoorLandmark[] {
  const out: IndoorLandmark[] = [], stopLevel = new Map<string, number>();
  const add = (lv: number, [x, y]: XY, kind: IndoorLandmarkKind, text: string, extra = '', more?: Partial<IndoorLandmark>) =>
    out.push({ li: M.floorOf(lv), x, y, kind, text, extra, ...more });
  const centre = (ring: XY[]): XY => {
    let a = 0, cx = 0, cy = 0;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      const f = ring[j][0] * ring[i][1] - ring[i][0] * ring[j][1];
      [a, cx, cy] = [a + f, cx + (ring[j][0] + ring[i][0]) * f, cy + (ring[j][1] + ring[i][1]) * f];
    }
    return a ? [cx / (3 * a), cy / (3 * a)] : ring[0];
  };
  for (const s of m.stops || []) if (s.ref && !isClosed(s.closed, today)) {
    add(s.level, s.xy, 'platform', String(s.ref), s.mode || '', { node: s.node });
    stopLevel.set(String(s.ref), s.level);
  }
  const signs = (m.props || []).filter((p) => p.kind === 'sector-sign');
  for (const p of signs) add(p.level, p.xy, 'sector', `${p.ref}:${String(p.name || '').replace(/[^A-Z]/gi, '')}`, p.mount || '');
  if (!signs.length) for (const s of m.sectors || []) add(stopLevel.get(String(s.ref)) || 0, s.xy, 'sector', `${s.ref}:${s.name}`, 'centre');
  for (const e of m.entrances || []) if (e.name && !isClosed(e.closed, today)) add(e.level, e.xy, 'exit', e.name);
  (m.areas || []).forEach((a, ai) => {
    if (!a.name || a.kind === 'platform' || isClosed(a.closed, today)) return;
    const c = centre(a.ring), kind: IndoorLandmarkKind = a.kind === 'room' ? 'shop' : 'passage', group = `area:${ai}`;
    add(a.level, c, kind, a.name, a.kind, { group });
    if (kind !== 'passage') return;
    const pts: XY[] = [c];
    for (const [vx, vy] of a.ring) {
      const q: XY = [vx + (c[0] - vx) / 3, vy + (c[1] - vy) / 3];
      if (pts.every((r) => Math.hypot(r[0] - q[0], r[1] - q[1]) >= 25)) pts.push(q);
      if (pts.length >= 12) break;
    }
    for (const q of pts.slice(1)) add(a.level, q, kind, a.name, a.kind, { group });
  });
  for (const p of m.pois || []) if (p.name) add(p.level, p.xy, 'amenity', p.name, p.kind);
  for (const p of m.props || []) {
    if (p.kind === 'clock' || p.kind === 'ticket-machine' || p.kind === 'meeting-point') add(p.level, p.xy, 'prop', p.name || '', p.kind);
  }
  return out;
}
class ModelImpl {
  raw!: StationModel;
  key!: string;
  name!: string;
  uics!: string[];
  origin!: LngLat;
  frame!: Frame;
  levels: IndoorLevel[];
  levelIndex: Map<number, number>;
  n: number;
  x: Float64Array;
  y: Float64Array;
  lv: Float64Array;
  li: Int16Array;
  z: Float64Array;
  ne: number;
  ea: Int32Array;
  eb: Int32Array;
  ek: Int8Array;
  ef: Int8Array;
  elen: Float64Array;
  ebear: Float64Array;
  out: [edge: number, dir: number][][];
  cell = 10;
  grid = new Map<string, number[]>();
  landmarks: IndoorLandmark[];
  constructor(m: StationModel, opts: IndoorModelOptions = {}) {
    Object.assign(this, { raw: m, key: m.key, name: m.name, uics: m.uics || [], origin: m.origin, frame: stationFrame(m.origin) });
    this.levels = m.levels.slice().sort((a, b) => a.id - b.id).map((l) => ({ id: l.id, h: l.z, sh: l.sh ?? 0.5, name: l.name || '' }));
    this.levelIndex = new Map(this.levels.map((l, i) => [l.id, i]));
    const today = opts.date || null, nodes = m.graph.nodes, n = (this.n = nodes.length);
    [this.x, this.y, this.lv, this.z] = Array.from({ length: 4 }, () => new Float64Array(n));
    this.li = new Int16Array(n);
    nodes.forEach(([x, y, level], i) => {
      [this.x[i], this.y[i], this.lv[i], this.z[i], this.li[i]] = [x, y, level, this.zOf(level), this.floorOf(level)];
    });
    const edges = m.graph.edges.filter((e) => !isClosed(e.closed, today)), ne = (this.ne = edges.length);
    this.ea = new Int32Array(ne);
    this.eb = new Int32Array(ne);
    this.ek = new Int8Array(ne);
    this.ef = new Int8Array(ne);
    this.elen = new Float64Array(ne);
    this.ebear = new Float64Array(ne);
    this.out = Array.from({ length: n }, () => []);
    edges.forEach((E, e) => {
      const a = E.a, c = E.b, k = KIND_ID[E.kind] ?? 0, dx = this.x[c] - this.x[a], dy = this.y[c] - this.y[a];
      const f = (E.outdoor ? F_OUTDOOR : F_INDOOR)
        | (E.oneway ? F_ONEWAY : 0)
        | (k === 1 || k === 2 || E.wheelchair === false ? F_NOT_STEPFREE : 0);
      [this.ea[e], this.eb[e], this.ek[e], this.ef[e]] = [a, c, k, f];
      this.elen[e] = Math.max(0.05, k === 3 ? 0.05 : Math.hypot(E.len ?? Math.hypot(dx, dy), k === 1 || k === 4 ? this.z[c] - this.z[a] : 0));
      this.ebear[e] = (Math.atan2(dx, dy) * 180 / Math.PI + 360) % 360;
      this.out[a].push([e, 1]);
      if (!(f & F_ONEWAY)) this.out[c].push([e, -1]);
      const lis = this.li[a] === this.li[c] ? [this.li[a]] : [this.li[a], this.li[c]];
      this._cells(
        lis, Math.min(this.x[a], this.x[c]), Math.max(this.x[a], this.x[c]),
        Math.min(this.y[a], this.y[c]), Math.max(this.y[a], this.y[c]),
        (key) => { this.grid.get(key)?.push(e) ?? this.grid.set(key, [e]); },
      );
    });
    this.landmarks = landmarksOf(m, this, today);
  }
  private _cells(lis: number[], x0: number, x1: number, y0: number, y1: number, fn: (key: string) => void) {
    for (const l of lis) for (let gx = Math.floor(x0 / this.cell); gx <= Math.floor(x1 / this.cell); gx++)
      for (let gy = Math.floor(y0 / this.cell); gy <= Math.floor(y1 / this.cell); gy++) fn(`${l}:${gx}:${gy}`);
  }
  zOf(level: number) {
    const L = this.levels;
    if (level <= L[0].id) return L[0].h + (level - L[0].id) * 4.5;
    for (let i = 1; i < L.length; i++) {
      if (level <= L[i].id) return L[i - 1].h + (L[i].h - L[i - 1].h) * (level - L[i - 1].id) / (L[i].id - L[i - 1].id);
    }
    return L[L.length - 1].h + (level - L[L.length - 1].id) * 4.5;
  }
  floorOf(level: number) {
    let best = 0;
    for (let i = 1; i < this.levels.length; i++) if (Math.abs(this.levels[i].id - level) < Math.abs(this.levels[best].id - level)) best = i;
    return best;
  }
  levelId(li: number) { return this.levels[li]?.id ?? null; }
  toLngLat(x: number, y: number): LngLat { return this.frame.toLL(x, y); }
  fromLngLat(lon: number, lat: number): XY { return this.frame.toXY([lon, lat]); }
  kind(e: number) { return KIND[this.ek[e]]; }
  at(e: number, s: number): IndoorEdgePoint {
    const a = this.ea[e], c = this.eb[e], t = clamp(s / this.elen[e], 0, 1);
    return {
      x: this.x[a] + (this.x[c] - this.x[a]) * t,
      y: this.y[a] + (this.y[c] - this.y[a]) * t,
      z: this.z[a] + (this.z[c] - this.z[a]) * t,
      level: this.lv[a] + (this.lv[c] - this.lv[a]) * t,
      li: t < 0.5 ? this.li[a] : this.li[c],
      t,
    };
  }
  project(e: number, x: number, y: number) {
    const a = this.ea[e], c = this.eb[e], ax = this.x[a], ay = this.y[a], dx = this.x[c] - ax, dy = this.y[c] - ay, L2 = dx * dx + dy * dy;
    const t = L2 ? clamp(((x - ax) * dx + (y - ay) * dy) / L2, 0, 1) : 0;
    return { d: Math.hypot(ax + dx * t - x, ay + dy * t - y), s: t * this.elen[e] };
  }
  nearEdges(x: number, y: number, li: number | null | undefined, r: number) {
    const out: IndoorEdgeHit[] = [], seen = new Set<number>();
    this._cells(li == null ? this.levels.map((_, i) => i) : [li], x - r, x + r, y - r, y + r, (key) => {
      for (const e of this.grid.get(key) || []) if (!seen.has(e)) {
        seen.add(e);
        const p = this.project(e, x, y);
        if (p.d <= r) out.push({ e, d: p.d, s: p.s });
      }
    });
    return out.sort((p, q) => p.d - q.d);
  }
  nearestOnLevel(x: number, y: number, li: number | null | undefined, r = 60) {
    for (const rr of [5, 15, r]) {
      const hit = this.nearEdges(x, y, li, rr).find((c) => li == null || this.li[this.ea[c.e]] === li || this.li[this.eb[c.e]] === li);
      if (hit) return hit;
    }
    return null;
  }
}
class FilterImpl {
  M!: IndoorModel;
  N: number;
  e: Int32Array;
  s: Float64Array;
  d: Int8Array;
  k: Float64Array;
  hb: Float64Array;
  bo: Float64Array;
  ride: Float64Array;
  w: Float64Array;
  t: number | null = null;
  initialised = false;
  ess?: number;
  private o: typeof DEFAULTS & IndoorFilterOptions;
  private rand: IndoorRandom;
  private listeners: ((est: IndoorEstimate) => void)[] = [];
  private lastEvidence: IndoorEvidence = {};
  private baro = {
    z0: null as number | null,
    lastZ: null as number | null,
    lastT: null as number | null,
    hold: null as { until: number; z0: number } | null,
    hist: [] as { t: number; z: number }[],
  };
  private st = {
    still: 0,
    gpsMiss: 0,
    lastGpsT: null as number | null,
    wSlow: null as number | null,
    wFast: null as number | null,
    cum: null as Float64Array | null,
    last: undefined as IndoorEstimateTracking | undefined,
  };
  constructor(model: IndoorModel, opts: IndoorFilterOptions = {}) {
    [this.M, this.o, this.rand] = [model, { ...DEFAULTS, ...opts }, rng(opts.seed || Date.now())];
    const N = (this.N = this.o.particles);
    [this.e, this.d, this.w] = [new Int32Array(N), new Int8Array(N), new Float64Array(N).fill(1 / N)];
    [this.s, this.k, this.hb, this.bo, this.ride] = Array.from({ length: 5 }, () => new Float64Array(N));
  }
  on(fn: (est: IndoorEstimate) => void) {
    this.listeners.push(fn);
    return this;
  }
  private _emit() {
    const est = this.estimate();
    for (const f of this.listeners) f(est);
    return est;
  }
  private _finish(why: string) {
    this._normalise(why);
    return this._emit();
  }
  private _bear(e: number, d: number) { return d > 0 ? this.M.ebear[e] : (this.M.ebear[e] + 180) % 360; }
  private _takeLift(i: number, lifts: [number, number][]) {
    const [f, fd] = lifts[Math.floor(this.rand() * lifts.length)];
    [this.e[i], this.d[i], this.s[i], this.ride[i]] = [f, fd, fd > 0 ? 0 : this.M.elen[f], 1];
  }
  private _inject(n: number, pick: () => IndoorEdgePlace[] | null | undefined, weight: (i: number) => number) {
    for (let j = 0; j < n; j++) {
      const i = Math.floor(this.rand() * this.N), cand = pick();
      if (cand === undefined) continue;
      this._spawn(i, cand);
      this.w[i] = weight(i);
    }
  }
  private _spawn(i: number, cand: IndoorEdgePlace[] | null) {
    const R = this.rand, M = this.M;
    let e: number, s: number;
    if (cand?.length) {
      const c = cand[Math.floor(R() * cand.length)];
      [e, s] = [c.e, clamp(c.s + (R() - 0.5) * 4, 0, M.elen[c.e])];
    } else {
      if (!this.st.cum) {
        this.st.cum = new Float64Array(M.ne);
        for (let j = 0, a = 0; j < M.ne; j++) this.st.cum[j] = (a += M.elen[j]);
      }
      let r = R() * this.st.cum[M.ne - 1], lo = 0, hi = M.ne - 1;
      while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (this.st.cum[mid] < r) lo = mid + 1;
        else hi = mid;
      }
      [e, s] = [lo, R() * M.elen[lo]];
    }
    const dir = R() < 0.5 ? 1 : -1;
    [this.e[i], this.s[i], this.d[i]] = [e, s, M.ef[e] & F_ONEWAY ? 1 : dir];
    [this.k[i], this.hb[i], this.ride[i]] = [1 + 0.12 * R.gauss(), 8 * R.gauss(), 0];
    this.bo[i] = this.baro.z0 != null && this.baro.lastZ != null ? this.baro.lastZ - M.at(e, s).z : 0;
  }
  init(where: IndoorWhere = {}) {
    let cand: IndoorEdgePlace[] | null = null;
    if (where.x != null) {
      cand = (where.levels?.length ? where.levels : [null]).flatMap((li) => this.M.nearEdges(where.x!, where.y!, li, where.r || 20));
      if (!cand.length) cand = null;
    } else if (where.levels?.length) {
      const set = new Set(where.levels);
      cand = [];
      for (let e = 0; e < this.M.ne; e++) if (set.has(this.M.li[this.M.ea[e]]))
        for (let k = 0; k < Math.max(1, Math.ceil(this.M.elen[e] / 5)); k++) cand.push({ e, s: this.M.elen[e] * this.rand() });
    }
    this.baro = { z0: null, lastZ: null, lastT: null, hold: null, hist: [] };
    this.st = { ...this.st, still: 0, gpsMiss: 0, lastGpsT: null, wSlow: null, wFast: null };
    this.lastEvidence = {};
    for (let i = 0; i < this.N; i++) this._spawn(i, cand);
    this.w.fill(1 / this.N);
    this.bo.fill(0);
    this.initialised = true;
    return this._emit();
  }
  private _move(i: number, dist: number, heading: number | null, sigma: number, allowVertical = true) {
    const M = this.M, R = this.rand;
    let e = this.e[i], s = this.s[i], d = this.d[i], fit = 1, guard = 0;
    if (M.ek[e] === 3) [d, this.ride[i]] = [s > M.elen[e] / 2 ? 1 : -1, 0];
    else if (heading != null && Math.abs(angDiff(heading + this.hb[i], this._bear(e, d))) > 100 && !(M.ef[e] & F_ONEWAY)) d = -d;
    while (dist > 1e-6 && guard++ < 50) {
      const L = M.elen[e], left = d > 0 ? L - s : s;
      if (dist <= left) {
        s += d * dist;
        break;
      }
      dist -= left;
      const opts = M.out[d > 0 ? M.eb[e] : M.ea[e]].filter(([f]) => f !== e && (allowVertical || M.li[M.ea[f]] === M.li[M.eb[f]]));
      if (!opts.length) {
        [d, s, fit] = [-d, d < 0 ? 0 : L, fit * 0.1];
        continue;
      }
      const ref = heading != null ? heading + this.hb[i] : this._bear(e, d), sg = heading != null ? sigma : 50;
      let tot = 0;
      const ws = opts.map(([f, fd]) => {
        const w = (M.ek[f] === 3 ? 0.02 : 1) * gauss(M.ek[f] === 3 ? 0 : angDiff(ref, this._bear(f, fd)), sg) + 1e-4;
        tot += w;
        return w;
      });
      let r = R() * tot, j = 0;
      while (r > ws[j] && j < ws.length - 1) r -= ws[j++];
      if (heading != null) fit *= Math.min(1, ws[j] * 1.2);
      [e, d] = opts[j];
      s = d > 0 ? 0 : M.elen[e];
    }
    [this.e[i], this.s[i], this.d[i]] = [e, s, d];
    return fit;
  }
  private _time(dt: number) {
    if (!(dt > 0)) return;
    const M = this.M, R = this.rand, o = this.o;
    this.st.still += dt;
    for (let i = 0; i < this.N; i++) {
      const e = this.e[i], k = M.ek[e];
      if (k === 2) {
        if (M.ef[e] & F_ONEWAY) this.d[i] = 1;
        this._move(i, o.escalatorSpeed * dt, null, 50);
      } else if (k === 3) {
        if (!(this.ride[i] > 0)) {
          if (this.st.still > 4 && R() < o.liftRate * dt) [this.ride[i], this.d[i]] = [1, R() < 0.5 ? 1 : -1];
          continue;
        }
        this.s[i] += this.d[i] * M.elen[e] * (o.liftSpeed * dt / (Math.abs(M.z[M.ea[e]] - M.z[M.eb[e]]) || 4));
        if (this.s[i] <= 0 || this.s[i] >= M.elen[e]) {
          const next = M.out[this.s[i] <= 0 ? M.ea[e] : M.eb[e]].filter(([f]) => M.ek[f] === 3 && f !== e);
          if (next.length && R() < 0.5) this._takeLift(i, next);
          else [this.s[i], this.ride[i]] = [clamp(this.s[i], 0, M.elen[e]), 0];
        }
      } else if (this.st.still > 4) {
        const node = this.s[i] < 3 ? M.ea[e] : M.elen[e] - this.s[i] < 3 ? M.eb[e] : -1;
        const lifts = node >= 0 && R() < o.liftRate * dt ? M.out[node].filter(([f]) => M.ek[f] === 3) : [];
        if (lifts.length) this._takeLift(i, lifts);
      }
      this.bo[i] += 0.04 * Math.sqrt(dt) * R.gauss();
    }
  }
  private _advance(t?: number | null) {
    if (t == null) return;
    if (this.t != null && t > this.t) this._time(Math.min(t - this.t, 30));
    this.t = this.t == null || t > this.t ? t : this.t;
  }
  step(ev: IndoorStep) {
    if (!this.initialised) return this.estimate();
    this._advance(ev.t);
    this.st.still = 0;
    const o = this.o, R = this.rand, L = ev.length || o.stepLength;
    const heading = Number.isFinite(ev.heading) ? ev.heading! : null, sg = ev.headingSigma || o.headingSigma;
    let lik = 0;
    for (let i = 0; i < this.N; i++) {
      const fit = this._move(i, Math.max(0.2, L * this.k[i] + o.stepSigma * R.gauss()), heading, sg), e = this.e[i];
      const dAng = this.M.ek[e] === 3 ? 0 : angDiff(heading! + this.hb[i], this._bear(e, this.d[i]));
      let m = heading != null ? 0.1 + gauss(dAng, sg) * (0.2 + 0.8 * fit) : 0.3 + 0.7 * fit;
      if (ev.stairs != null) {
        const onStairs = (this.M.ek[e] === 1 || this.M.ek[e] === 2) && this.M.li[this.M.ea[e]] !== this.M.li[this.M.eb[e]];
        m *= onStairs === !!ev.stairs ? 1 : 0.35;
      }
      lik += this.w[i] * m;
      [this.w[i], this.hb[i], this.k[i]] = [this.w[i] * m, this.hb[i] + 1.5 * R.gauss(), clamp(this.k[i] + 0.01 * R.gauss(), 0.6, 1.5)];
    }
    this._recover(lik);
    return this._finish('step');
  }
  private _recover(lik: number) {
    const st = this.st;
    st.wSlow = st.wSlow == null ? lik : st.wSlow + 0.02 * (lik - st.wSlow);
    st.wFast = st.wFast == null ? lik : st.wFast + 0.25 * (lik - st.wFast);
    const p = Math.max(0, 1 - st.wFast / (st.wSlow * 0.9));
    if (!(p > 0.05 && st.last?.state === 'tracking')) return;
    const n = Math.floor(this.N * Math.min(0.3, p));
    const same = this.M.nearEdges(st.last.x, st.last.y, st.last.li, 35);
    const any = this.M.nearEdges(st.last.x, st.last.y, null, 35);
    this._inject(n, () => {
      const r = this.rand();
      return r < 0.6 && same.length ? same : r < 0.85 && any.length ? any : null;
    }, () => lik / this.N);
    [this.lastEvidence.recovered, st.wFast] = [n, st.wSlow];
  }
  tick(t: number) {
    if (!this.initialised) {
      this.t = t;
      return this.estimate();
    }
    this._advance(t);
    return this._emit();
  }
  pressure(ev: IndoorPressure) {
    if (!this.initialised) return this.estimate();
    this._advance(ev.t);
    const z = ev.z != null ? ev.z : -(ev.hPa! - 1013.25) * HPA_TO_M, o = this.o, M = this.M, B = this.baro;
    B.hist = [...B.hist.filter((h) => ev.t - h.t <= 4), { t: ev.t, z }];
    const old = B.hist[0], v = ev.t - old.t >= 1.5 ? Math.abs(z - old.z) / (ev.t - old.t) : 0;
    if (v > o.baroJump * 0.6 || (B.hold && ev.t < B.hold.until)) {
      B.hold = !B.hold || ev.t >= B.hold.until
        ? { until: ev.t + 20, z0: old.z }
        : { ...B.hold, until: v > o.baroJump * 0.6 ? Math.max(B.hold.until, ev.t + 10) : B.hold.until };
      this.lastEvidence.baro = 'disturbed';
      return this.estimate();
    }
    if (B.hold || B.z0 == null) {
      if (B.hold) this.lastEvidence.baro = 're-anchored';
      else B.z0 = z;
      [B.hold, B.lastZ] = [null, z];
      for (let i = 0; i < this.N; i++) this.bo[i] = z - M.at(this.e[i], this.s[i]).z;
      return this.estimate();
    }
    const dtb = B.lastT != null ? clamp(ev.t - B.lastT, 0.2, 5) : 1, temper = Math.min(1, 0.3 * dtb);
    [B.lastT, B.lastZ, this.lastEvidence.baro] = [ev.t, z, 'ok'];
    for (let i = 0; i < this.N; i++) {
      const p = M.at(this.e[i], this.s[i]), r = z - (p.z + this.bo[i]);
      this.w[i] *= Math.pow(o.baroOutlier + gauss(r, Math.hypot(o.baroSigma, Math.min(M.levels[p.li].sh, 3) * 0.5)), temper);
      this.bo[i] += 0.01 * dtb * r;
    }
    return this._finish('pressure');
  }
  private _gpsFloor(e: number, p: IndoorEdgePoint, acc: number) {
    const out = !(this.M.ef[e] & F_INDOOR), st = Math.abs(p.z) < 2.5;
    return acc < 15 ? (out ? 1 : st ? 0.45 : 0.12) : acc < 50 ? (out ? 1 : st ? 0.7 : 0.4) : 1;
  }
  gps(ev: IndoorGps) {
    const M = this.M, o = this.o, [x, y] = M.fromLngLat(ev.lon, ev.lat), acc = ev.acc || 30, sg = Math.max(o.gpsMinSigma, acc * 1.2);
    if (!this.initialised) {
      if (!M.nearEdges(x, y, null, Math.min(80, sg * 2)).length) return this.estimate();
      this.init({ x, y, r: Math.min(80, sg * 2) });
      this.st.lastGpsT = ev.t;
      for (let i = 0; i < this.N; i++) this.w[i] *= this._gpsFloor(this.e[i], M.at(this.e[i], this.s[i]), acc);
      return this._finish('gps');
    }
    this._advance(ev.t);
    const temper = this.st.lastGpsT == null ? 1 : clamp((ev.t - this.st.lastGpsT) / 8, 0.1, 1);
    const outlier = acc < 15 ? 0.01 : acc < 50 ? 0.05 : o.gpsOutlier;
    this.st.lastGpsT = ev.t;
    let best = 0;
    for (let i = 0; i < this.N; i++) {
      const p = M.at(this.e[i], this.s[i]), g = gauss(Math.hypot(p.x - x, p.y - y), sg);
      best = Math.max(best, g);
      this.w[i] *= Math.pow((outlier + g) * this._gpsFloor(this.e[i], p, acc), temper);
    }
    this.st.gpsMiss = best < 0.01 && acc < 20 ? this.st.gpsMiss + 1 : 0;
    if (this.st.gpsMiss >= 3) {
      const mass = this.w.reduce((a, b) => a + b, 0), near = M.nearEdges(x, y, null, Math.min(60, sg * 2));
      if (near.length) {
        this._inject(Math.ceil(this.N * 0.3), () => near, (i) => (mass / this.N) * this._gpsFloor(this.e[i], M.at(this.e[i], this.s[i]), acc));
      }
      [this.lastEvidence.relocalised, this.st.gpsMiss] = ['gps', 0];
    }
    return this._finish('gps');
  }
  motion(ev: IndoorMotion) {
    if (!this.initialised) this.init();
    this._advance(ev.t);
    if (ev.kind !== 'lift') return this._emit();
    const M = this.M;
    for (let i = 0; i < this.N; i++) {
      const e = this.e[i];
      if (M.ek[e] === 3) {
        this.ride[i] = 1;
        continue;
      }
      const node = this.s[i] < 4 ? M.ea[e] : M.elen[e] - this.s[i] < 4 ? M.eb[e] : -1;
      const lifts = node >= 0
        ? M.out[node].filter(([f, fd]) => M.ek[f] === 3 && (ev.dir == null || (ev.dir === 'up') === (M.z[fd > 0 ? M.eb[f] : M.ea[f]] > M.z[node])))
        : [];
      if (lifts.length) this._takeLift(i, lifts);
      else this.w[i] *= 0.05;
    }
    return this._finish('motion');
  }
  landmark(ev: IndoorSighting) {
    if (!this.initialised) this.init();
    this._advance(ev.t);
    const M = this.M, k = ev.strength ?? 0.8, cands = ev.candidates || [];
    if (!cands.length) return this.estimate();
    let best = 0;
    for (let i = 0; i < this.N; i++) {
      const p = M.at(this.e[i], this.s[i]);
      let lik = 0;
      for (const c of cands) {
        const floor = c.li == null || c.li === p.li ? 1 : 0.02;
        lik = Math.max(lik, (c.w || 1) * floor * gauss(Math.hypot(p.x - c.x, p.y - c.y), c.sigma || 10));
      }
      best = Math.max(best, lik);
      this.w[i] *= (1 - k) * (1 - k) + k * lik;
    }
    if (k >= 0.5 && (k >= 0.7 || best < 0.05)) {
      const mix = best < 0.05 ? 0.5 : 0.2, frac = best < 0.05 ? 0.3 : 0.15, w = mix / (frac * this.N) * ((1 - k) * (1 - k) + k);
      this._inject(Math.floor(this.N * frac), () => {
        const c = cands[Math.floor(this.rand() * cands.length)];
        const near = M.nearEdges(c.x, c.y, c.li, (c.sigma || 10) * 1.5);
        return near.length ? near : undefined;
      }, () => w);
    }
    this.lastEvidence.sign = { candidates: cands.length, strength: +k.toFixed(2) };
    return this._finish('landmark');
  }
  prior(ev: IndoorPrior) {
    const li = ev.li != null ? ev.li : ev.level != null ? this.M.levelIndex.get(ev.level) : null;
    if (ev.lon != null) [ev.x, ev.y] = this.M.fromLngLat(ev.lon, ev.lat!);
    return this.init({ x: ev.x, y: ev.y, r: ev.r || 40, levels: li == null ? null : [li] });
  }
  gap(t: number, dt: number) {
    if (!this.initialised) return this.estimate();
    for (let i = 0; i < this.N; i++) this._move(i, this.rand() * Math.min(dt, 120) * 1.2, null, 60);
    this.t = t;
    return this._emit();
  }
  private _normalise(why: string) {
    let sum = 0, ess = 0;
    for (let i = 0; i < this.N; i++) sum += this.w[i] = this.w[i] >= 0 ? this.w[i] : 0;
    if (!(sum > 1e-300)) {
      this.lastEvidence.reset = why;
      this.init(this.st.last ? { x: this.st.last.x, y: this.st.last.y, r: 60 } : {});
      return;
    }
    for (let i = 0; i < this.N; i++) ess += (this.w[i] /= sum) ** 2;
    this.ess = 1 / ess;
    if (this.ess < this.N * this.o.resampleEss) this._resample();
  }
  private _resample() {
    const N = this.N, R = this.rand, idx = new Int32Array(N), u0 = R() / N;
    for (let i = 0, j = 0, c = this.w[0]; i < N; i++) {
      while (u0 + i / N > c && j < N - 1) c += this.w[++j];
      idx[i] = j;
    }
    for (const a of [this.e, this.s, this.d, this.k, this.hb, this.bo, this.ride]) {
      const b = a.slice();
      for (let i = 0; i < N; i++) a[i] = b[idx[i]];
    }
    this.w.fill(1 / N);
    for (let i = 0; i < N; i++) this.s[i] = clamp(this.s[i] + (R() - 0.5) * 0.6, 0, this.M.elen[this.e[i]]);
  }
  estimate(): IndoorEstimate {
    const M = this.M;
    if (!this.initialised) return { state: 'unknown', confident: false };
    const pl = new Float64Array(M.levels.length), pts = new Array<IndoorEdgePoint>(this.N);
    for (let i = 0; i < this.N; i++) pl[(pts[i] = M.at(this.e[i], this.s[i])).li] += this.w[i];
    let li = 0, sx = 0, sy = 0, sw = 0, v = 0;
    for (let j = 1; j < pl.length; j++) if (pl[j] > pl[li]) li = j;
    for (let i = 0; i < this.N; i++) if (pts[i].li === li) [sx, sy, sw] = [sx + pts[i].x * this.w[i], sy + pts[i].y * this.w[i], sw + this.w[i]];
    const x = sx / sw, y = sy / sw;
    for (let i = 0; i < this.N; i++) if (pts[i].li === li) v += this.w[i] * ((pts[i].x - x) ** 2 + (pts[i].y - y) ** 2);
    const sigma = Math.sqrt(v / sw), snap = M.nearestOnLevel(x, y, li, 40), sp = snap ? M.at(snap.e, snap.s) : { x, y };
    const levelProbs: Record<number, number> = {}, [lon, lat] = M.toLngLat(sp.x, sp.y);
    M.levels.forEach((l, j) => { if (pl[j] > 0.005) levelProbs[l.id] = +pl[j].toFixed(3); });
    return (this.st.last = {
      state: 'tracking',
      x: sp.x,
      y: sp.y,
      lon,
      lat,
      li,
      level: M.levels[li].id,
      levelProb: pl[li],
      levelProbs,
      sigma,
      confident: pl[li] > 0.8 && sigma < 15,
      z: M.levels[li].h,
      t: this.t,
      evidence: { ...this.lastEvidence },
    });
  }
  cloud(max = 400): IndoorParticle[] {
    const out: IndoorParticle[] = [];
    for (let i = 0, step = Math.max(1, Math.floor(this.N / max)); i < this.N; i += step) {
      const p = this.M.at(this.e[i], this.s[i]);
      out.push([p.x, p.y, p.li, this.w[i] * this.N]);
    }
    return out;
  }
}

interface BaroPlugin {
  addListener?(name: 'measurement', fn: (d: { pressure?: number | null; hPa?: number }) => void): Promise<{ remove?(): unknown }> | { remove?(): unknown };
  startMeasurementUpdates?(): Promise<unknown> | void;
  stopMeasurementUpdates?(): unknown;
}
type SensorsWindow = Window & typeof globalThis & { Capacitor?: { Plugins?: { Barometer?: BaroPlugin; CapacitorBarometer?: BaroPlugin } } };
class SensorsImpl {
  state: IndoorSensorState = { motion: 'off', orientation: 'off', gps: 'off', pressure: 'off' };
  heading: number | null = null;
  headingSigma = 90;
  private f: IndoorFilter;
  private opts: IndoorSensorsOptions;
  private off: (() => void)[] = [];
  private g = { compass: null as number | null, sign: 0, votes: 0, since: 0, at: 0, grav: [0, 0, 9.81], gravInit: false, rawN: 0 };
  private st = {
    acc: [] as number[],
    lastStep: 0,
    peak: { max: -1e9, min: 1e9, rising: false },
    handHeld: true,
    hiddenAt: null as number | null,
    stopped: false,
    pb: [] as number[],
  };
  constructor(filter: IndoorFilter, opts: IndoorSensorsOptions = {}) {
    [this.f, this.opts] = [filter, opts];
  }
  async start() {
    const W: SensorsWindow | null = typeof window !== 'undefined' ? window : null;
    if (!W) return this.state;
    const listen = <T extends Event>(t: EventTarget, type: string, fn: (e: T) => void) => {
      t.addEventListener(type, fn as EventListener);
      this.off.push(() => t.removeEventListener(type, fn as EventListener));
    };
    const [m, o] = await Promise.all((['motion', 'orientation'] as const).map((k) => askSensor(k).then((s) => s === 'granted', () => false)));
    if (this.st.stopped) return this.state;
    if (m) listen<DeviceMotionEvent>(W, 'devicemotion', (e) => this._motion(e));
    if (o) this.off.push(onCompass((e, read) => {
      if (e?.beta != null) this.st.handHeld = Math.abs(e.beta) < 80;
      const c = compassNow();
      if (e && read && c) this._orient(c, e);
    }));
    [this.state.motion, this.state.orientation] = [m ? 'on' : 'denied', o ? 'on' : 'denied'];
    if (!this.opts.noGeo && W.navigator?.geolocation) {
      const geo = W.navigator.geolocation.watchPosition(
        (p) => this._gps(p),
        () => { this.state.gps = 'denied'; },
        { enableHighAccuracy: true, maximumAge: 2000, timeout: 20000 },
      );
      this.off.push(() => navigator.geolocation.clearWatch(geo));
      this.state.gps = 'on';
    }
    listen<CustomEvent<IndoorPressureDetail>>(W, 'indoorloc:pressure', (e) => this._pressure(e.detail.hPa, e.detail.t));
    const cap = W.Capacitor?.Plugins, baro = cap?.Barometer || cap?.CapacitorBarometer;
    if (baro?.addListener) {
      try {
        await baro.startMeasurementUpdates?.();
        if (this.st.stopped) {
          baro.stopMeasurementUpdates?.();
          return this.state;
        }
        const handle = await baro.addListener('measurement', (d) => this._pressure(d.pressure ?? d.hPa!));
        this.off.push(() => {
          handle?.remove?.();
          baro.stopMeasurementUpdates?.();
        });
        if (this.st.stopped) {
          this.stop();
          return this.state;
        }
        this.state.pressure = 'on';
      } catch {
        this.state.pressure = 'error';
      }
    } else this.state.pressure = 'unavailable';
    if (this.st.stopped) return this.state;
    if (W.document) listen(W.document, 'visibilitychange', () => this._visibility());
    const tick = setInterval(() => {
      this._raw('tick', {});
      this.f.tick(now());
    }, 1000);
    this.off.push(() => clearInterval(tick));
    return this.state;
  }
  stop() {
    this.st.stopped = true;
    for (const fn of this.off.splice(0)) try { fn(); } catch {}
  }
  private _raw<K extends IndoorLogType>(type: K, data: IndoorLogData[K]) { this.opts.onRaw?.(type, { t: now(), ...data }); }
  private _visibility() {
    if (document.hidden) {
      this.st.hiddenAt = now();
      this._raw('hidden', {});
      return;
    }
    if (this.st.hiddenAt == null) return;
    const dt = now() - this.st.hiddenAt;
    this.st.hiddenAt = null;
    this._raw('visible', { dt });
    if (dt > 3) this.f.gap(now(), dt);
  }
  private _orient(c: CompassNow, e: OrientationLike) {
    const h = c.deg, acc = typeof e.webkitCompassAccuracy === 'number' ? e.webkitCompassAccuracy : null, G = this.g;
    this._raw('orient', { h, acc, a: e.alpha, b: e.beta, g: e.gamma });
    if (G.compass != null && Math.abs(angDiff(h, G.compass)) > 8 && Math.abs(G.since) > 8) {
      G.sign = Math.sign((G.votes += Math.sign(angDiff(h, G.compass)) * Math.sign(G.since))) || 0;
    }
    if (G.compass == null || Math.abs(angDiff(h, G.compass)) > 8) [G.compass, G.since] = [h, 0];
    if (this.heading == null || !G.sign) return void ([this.heading, this.headingSigma] = [h, acc! > 0 ? Math.max(20, acc!) : 30]);
    const tn = now(), dt = G.at ? clamp(tn - G.at, 0, 1) : 0.02, kk = dt / 5;
    G.at = tn;
    this.heading = (this.heading + (dt / 20) * angDiff(h, this.heading) + 360) % 360;
    this.headingSigma = clamp(this.headingSigma * (1 - kk) + kk * Math.abs(angDiff(h, this.heading)), 15, 45);
  }
  private _motion(e: DeviceMotionEvent) {
    const g = e.accelerationIncludingGravity, rr = e.rotationRate, dt = (e.interval > 1 ? e.interval / 1000 : e.interval) || 0.016, G = this.g;
    if (!g || g.x == null) return;
    if (!G.gravInit) [G.grav, G.gravInit] = [[g.x, g.y!, g.z!], true];
    const a = dt / (1 + dt);
    G.grav = [G.grav[0] + a * (g.x - G.grav[0]), G.grav[1] + a * (g.y! - G.grav[1]), G.grav[2] + a * (g.z! - G.grav[2])];
    const gn = Math.hypot(...G.grav) || 9.81, u = G.grav.map((v) => v / gn), av = g.x * u[0] + g.y! * u[1] + g.z! * u[2] - gn;
    if (this.opts.onRaw && ++G.rawN % 2 === 0) {
      const r = rr ? [+(rr.alpha || 0).toFixed(2), +(rr.beta || 0).toFixed(2), +(rr.gamma || 0).toFixed(2)] : null;
      this._raw('imu', { av: +av.toFixed(3), r, u: u.map((v) => +v.toFixed(3)) });
    }
    if (rr?.alpha != null) {
      const yaw = -(rr.beta! * u[0] + rr.gamma! * u[1] + rr.alpha * u[2]);
      G.since += yaw * dt;
      if (this.heading != null && G.sign) this.heading = (this.heading + G.sign * yaw * dt + 360) % 360;
    }
    this._detectStep(av, now());
  }
  private _detectStep(av: number, t: number) {
    const S = this.st, P = S.peak;
    S.acc.push(av);
    if (S.acc.length > 5) S.acc.shift();
    const sm = S.acc.reduce((s, v) => s + v, 0) / S.acc.length;
    [P.max, P.min] = [Math.max(P.max, sm), Math.min(P.min, sm)];
    if (sm > 1.2 && !P.rising) P.rising = true;
    if (!(P.rising && sm < 0 && t - S.lastStep > 0.3)) return;
    const length = clamp(0.48 * Math.pow(Math.max(P.max - P.min, 0.5), 0.25), 0.45, 0.95), gap = t - S.lastStep;
    [S.lastStep, S.peak] = [t, { max: -1e9, min: 1e9, rising: false }];
    if (gap > 2.5) return;
    const heading = S.handHeld && this.heading != null ? this.heading : null, sigma = heading == null ? null : Math.max(20, this.headingSigma);
    this._raw('step', { length, heading, sigma });
    this.f.step({ t, length, heading, headingSigma: sigma });
  }
  private _gps(p: GeolocationPosition) {
    const { longitude: lon, latitude: lat, accuracy: acc, altitude: alt, altitudeAccuracy: altAcc } = p.coords;
    this._raw('gps', { lon, lat, acc, alt, altAcc });
    this.f.gps({ t: now(), lon, lat, acc });
  }
  private _pressure(hPa: number, t?: number) {
    if (!(hPa > 500)) return;
    this.state.pressure = 'on';
    this._raw('pressure', { hPa });
    this.st.pb = [...this.st.pb, hPa].slice(-5);
    this.f.pressure({ t: t || now(), hPa: this.st.pb.slice().sort((a, b) => a - b)[Math.floor(this.st.pb.length / 2)] });
  }
}
class RecorderImpl {
  meta: IndoorLogMeta;
  events: IndoorLogEvent[] = [];
  private t0: number | null = null;
  constructor(meta: IndoorLogMeta = {}) {
    this.meta = {
      v: 1,
      ua: typeof navigator !== 'undefined' ? navigator.userAgent : 'node',
      start: new Date().toISOString(),
      ...meta,
    };
  }
  add<K extends IndoorLogType>(type: K, data: IndoorRaw<K>) {
    const t = data.t ?? now(), d = { ...data };
    if (this.t0 == null) this.t0 = t;
    delete d.t;
    this.events.push([+(t - this.t0).toFixed(3), type, d] as IndoorLogEvent);
  }
  checkpoint(where: IndoorRaw<'checkpoint'>) { this.add('checkpoint', where); }
  toJSON(): IndoorLog { return { meta: this.meta, events: this.events }; }
}
function replay(log: IndoorLog, model: IndoorModel, opts: IndoorReplayOptions = {}): IndoorReplayResult {
  const f = new FilterImpl(model, { seed: 1, ...opts }), out: IndoorReplayResult = { estimates: [], checkpoints: [] };
  if (opts.prior || log.meta?.prior) f.prior((opts.prior || log.meta?.prior)!);
  for (const [t, type, d] of log.events) {
    let est: IndoorEstimate | null = null;
    if (type === 'step') est = f.step({ t, length: d.length, heading: d.heading, headingSigma: d.headingSigma || d.sigma, stairs: d.stairs });
    else if (type === 'gps') est = f.gps({ t, lon: d.lon, lat: d.lat, acc: d.acc });
    else if (type === 'pressure') est = f.pressure({ t, hPa: d.hPa, z: d.z });
    else if (type === 'tick') est = f.tick(t);
    else if (type === 'landmark') est = f.landmark({ t, ...d });
    else if (type === 'sign') est = SIGNLOC.apply(f, SIGNLOC.match(d.text, model), t);
    else if (type === 'motion') est = f.motion({ t, ...d });
    else if (type === 'prior') est = f.prior(d);
    else if (type === 'visible' && d.dt > 3) est = f.gap(t, d.dt);
    else if (type === 'checkpoint' || type === 'truth') {
      const e = f.estimate(), li = d.level != null ? model.levelIndex.get(d.level) : d.li;
      const [x, y] = d.lon != null ? model.fromLngLat(d.lon, d.lat!) : [d.x!, d.y!];
      out.checkpoints.push({
        t,
        d: e.state === 'tracking' ? Math.hypot(e.x - x, e.y - y) : null,
        levelOk: e.li === li,
        prob: e.levelProbs ? e.levelProbs[model.levelId(li!)!] || 0 : 0,
        est: e,
      });
    }
    if (est && opts.every) out.estimates.push([t, est]);
  }
  return out;
}
function load(key: string, base = 'stations3d/', loadData?: (key: string) => Promise<StationModel | null>): Promise<IndoorModel | null> {
  const W = globalThis, make = (m: StationModel | null | undefined) => (m ? new ModelImpl(m) : null);
  if (W.STATION3D?.[key]) return Promise.resolve(make(W.STATION3D[key]));
  if (loadData) return loadData(key).then(make);
  return new Promise((resolve) => {
    const s = Object.assign(document.createElement('script'), {
      src: `${base}${key}.js`,
      onload: () => resolve(make(W.STATION3D?.[key])),
      onerror: () => resolve(null),
    });
    document.head.appendChild(s);
  });
}
export const INDOORLOC = {
  Model: ctor(ModelImpl) as IndoorParts['Model'],
  Filter: ctor(FilterImpl) as IndoorParts['Filter'],
  Sensors: ctor(SensorsImpl) as IndoorParts['Sensors'],
  Recorder: ctor(RecorderImpl) as IndoorParts['Recorder'],
  replay, load, isClosed, rng, KIND, flags: { F_INDOOR, F_ONEWAY, F_NOT_STEPFREE, F_OUTDOOR },
  pushPressure: (hPa: number): boolean =>
    typeof window !== 'undefined' && window.dispatchEvent(new CustomEvent('indoorloc:pressure', { detail: { hPa } })),
};
