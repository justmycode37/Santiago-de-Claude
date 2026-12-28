// Indoor particle-filter positioning on station 3D walking graphs (Model, Filter, Sensors, Recorder).
import { SIGNLOC } from './signloc.ts';
import { askSensor, compassNow, onCompass, type OrientationLike } from './compass.ts';
import { stationFrame, type Frame } from './geo.ts';
import { nowMs } from './now.ts';
import { swissDate } from './swiss-time.ts';
export interface IndoorLevel {
  id: number;
  h: number;
  sh: number;
  name: string;
}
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
export interface IndoorEdgePlace {
  e: number;
  s: number;
}
export interface IndoorEdgeHit extends IndoorEdgePlace {
  d: number;
}
export interface IndoorEdgePoint {
  x: number;
  y: number;
  z: number;
  level: number;
  li: number;
  t: number;
}
export interface IndoorModelOptions {
  date?: string | null;
}
export interface IndoorRandom {
  (): number;
  gauss(): number;
}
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
export interface IndoorWhere {
  x?: number | null;
  y?: number;
  r?: number;
  levels?: number[] | null;
}
export interface IndoorStep {
  t: number;
  length?: number;
  heading?: number | null;
  headingSigma?: number | null;
  stairs?: boolean | null;
}
export interface IndoorPressure {
  t: number;
  hPa?: number;
  z?: number | null;
}
export interface IndoorGps {
  t: number;
  lon: number;
  lat: number;
  acc?: number;
}
export interface IndoorMotion {
  t: number;
  kind: 'lift';
  dir?: 'up' | 'down' | null;
}
export interface IndoorCandidate {
  x: number;
  y: number;
  li?: number | null;
  sigma?: number;
  w?: number;
  label?: string;
}
export interface IndoorSighting {
  t: number;
  candidates?: IndoorCandidate[];
  strength?: number | null;
}
export interface IndoorPrior {
  li?: number | null;
  level?: number | null;
  x?: number;
  y?: number;
  r?: number;
  lon?: number | null;
  lat?: number;
}
export interface IndoorEvidence {
  baro?: 'ok' | 'disturbed' | 're-anchored';
  sign?: { candidates: number; strength: number };
  recovered?: number;
  relocalised?: 'gps';
  reset?: string;
}
export interface IndoorEstimateUnknown {
  state: 'unknown';
  confident: false;
  li?: undefined;
  levelProbs?: undefined;
}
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
  step: {
    length?: number;
    heading?: number | null;
    headingSigma?: number | null;
    sigma?: number | null;
    stairs?: boolean | null;
  };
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
export interface IndoorLog {
  meta?: IndoorLogMeta;
  events: IndoorLogEvent[];
}
export interface IndoorSensorsOptions {
  onRaw?: (<K extends IndoorLogType>(type: K, data: IndoorRaw<K>) => void) | null;
  noGeo?: boolean;
}
export interface IndoorReplayOptions extends IndoorFilterOptions {
  prior?: IndoorPrior | null;
  every?: boolean;
}
export interface IndoorReplayCheckpoint {
  t: number;
  d: number | null;
  levelOk: boolean;
  prob: number;
  est: IndoorEstimate;
}
export interface IndoorReplayResult {
  estimates: [t: number, est: IndoorEstimate][];
  checkpoints: IndoorReplayCheckpoint[];
}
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
const KIND: StationEdgeKind[] = ['walk', 'stairs', 'escalator', 'elevator', 'ramp'],
  KIND_ID = { walk: 0, stairs: 1, escalator: 2, elevator: 3, ramp: 4 };
const F_INDOOR = 1,
  F_ONEWAY = 2,
  F_NOT_STEPFREE = 4,
  F_OUTDOOR = 8,
  HPA_TO_M = (8.43 * 1013.25) / 960;
const DEFAULTS = {
  particles: 1500,
  stepLength: 0.7,
  stepSigma: 0.12,
  headingSigma: 30,
  escalatorSpeed: 0.5,
  liftSpeed: 1.0,
  liftRate: 0.08,
  baroSigma: 1.2,
  baroOutlier: 0.05,
  baroJump: 2.5,
  gpsMinSigma: 12,
  gpsOutlier: 0.15,
  resampleEss: 0.5,
};
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v)),
  now = () => (typeof performance !== 'undefined' ? performance.now() : Date.now()) / 1000;
const angDiff = (a: number, b: number) => ((a - b + 540) % 360) - 180,
  gauss = (d: number, s: number) => Math.exp(-(d * d) / (2 * s * s));
const isClosed = (c: StationClosure | null | undefined, today?: string | null) =>
  !!c && (!c.from || c.from <= (today || swissDate(nowMs()))) && (!c.until || (today || swissDate(nowMs())) < c.until);
const freshBaro = () => ({
  z0: null as number | null,
  lastZ: null as number | null,
  lastT: null as number | null,
  hold: null as { until: number; z0: number } | null,
  hist: [] as { t: number; z: number }[],
});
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
const ctor = <A extends unknown[], T extends object>(Cls: new (...a: A) => T) =>
  Object.assign(
    function (...a: A) {
      return new Cls(...a);
    },
    { prototype: Cls.prototype },
  ) as unknown as IndoorCtor<A, T>;
function landmarksOf(m: StationModel, M: ModelImpl, today: string | null): IndoorLandmark[] {
  const out: IndoorLandmark[] = [],
    add = (
      lv: number,
      [x, y]: XY,
      kind: IndoorLandmarkKind,
      text: string,
      extra = '',
      more?: Partial<IndoorLandmark>,
    ) => out.push({ li: M.floorOf(lv), x, y, kind, text, extra, ...more });
  const centre = (r: XY[]): XY => {
    const [a, cx, cy] = r.reduce(
      ([a, cx, cy], [x, y], i) => {
        const [px, py] = r[(i || r.length) - 1],
          f = px * y - x * py;
        return [a + f, cx + (px + x) * f, cy + (py + y) * f];
      },
      [0, 0, 0],
    );
    return a ? [cx / (3 * a), cy / (3 * a)] : r[0];
  };
  const openStops = (m.stops || []).filter((s) => s.ref && !isClosed(s.closed, today)),
    signs = (m.props || []).filter((p) => p.kind === 'sector-sign');
  openStops.forEach((s) => add(s.level, s.xy, 'platform', String(s.ref), s.mode || '', { node: s.node }));
  signs.forEach((p) =>
    add(p.level, p.xy, 'sector', `${p.ref}:${String(p.name || '').replace(/[^A-Z]/gi, '')}`, p.mount || ''),
  );
  if (!signs.length)
    (m.sectors || []).forEach((s) =>
      add(
        openStops.find((o) => String(o.ref) === String(s.ref))?.level || 0,
        s.xy,
        'sector',
        `${s.ref}:${s.name}`,
        'centre',
      ),
    );
  (m.entrances || []).forEach((e) => e.name && !isClosed(e.closed, today) && add(e.level, e.xy, 'exit', e.name));
  (m.areas || []).forEach((a, ai) => {
    if (!a.name || a.kind === 'platform' || isClosed(a.closed, today)) return;
    const c = centre(a.ring),
      kind: IndoorLandmarkKind = a.kind === 'room' ? 'shop' : 'passage',
      pts: XY[] = [c];
    if (kind === 'passage')
      for (const [vx, vy] of a.ring) {
        const q: XY = [vx + (c[0] - vx) / 3, vy + (c[1] - vy) / 3];
        if (pts.length < 12 && pts.every((r) => Math.hypot(r[0] - q[0], r[1] - q[1]) >= 25)) pts.push(q);
      }
    pts.forEach((q) => add(a.level, q, kind, a.name!, a.kind, { group: `area:${ai}` }));
  });
  (m.pois || []).forEach((p) => p.name && add(p.level, p.xy, 'amenity', p.name, p.kind));
  (m.props || []).forEach(
    (p) =>
      ['clock', 'ticket-machine', 'meeting-point'].includes(p.kind) && add(p.level, p.xy, 'prop', p.name || '', p.kind),
  );
  return out;
}
interface ModelImpl {
  raw: StationModel;
  key: string;
  name: string;
  uics: string[];
  origin: LngLat;
  frame: Frame;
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
  cell: number;
  grid: Map<string, number[]>;
  landmarks: IndoorLandmark[];
}
class ModelImpl {
  constructor(m: StationModel, opts: IndoorModelOptions = {}) {
    const levels = m.levels
      .slice()
      .sort((a, b) => a.id - b.id)
      .map((l) => ({ id: l.id, h: l.z, sh: l.sh ?? 0.5, name: l.name || '' }));
    const today = opts.date || null,
      nodes = m.graph.nodes,
      n = nodes.length,
      edges = m.graph.edges.filter((e) => !isClosed(e.closed, today)),
      ne = edges.length;
    Object.assign(this, {
      raw: m,
      key: m.key,
      name: m.name,
      uics: m.uics || [],
      origin: m.origin,
      frame: stationFrame(m.origin),
      levels,
      levelIndex: new Map(levels.map((l, i) => [l.id, i])),
      n,
      ne,
      cell: 10,
      grid: new Map<string, number[]>(),
      out: Array.from({ length: n }, () => []),
      x: new Float64Array(n),
      y: new Float64Array(n),
      lv: new Float64Array(n),
      z: new Float64Array(n),
      li: new Int16Array(n),
      ea: new Int32Array(ne),
      eb: new Int32Array(ne),
      ek: new Int8Array(ne),
      ef: new Int8Array(ne),
      elen: new Float64Array(ne),
      ebear: new Float64Array(ne),
    });
    nodes.forEach(
      ([x, y, level], i) =>
        ([this.x[i], this.y[i], this.lv[i], this.z[i], this.li[i]] = [
          x,
          y,
          level,
          this.zOf(level),
          this.floorOf(level),
        ]),
    );
    edges.forEach((E, e) => {
      const a = E.a,
        c = E.b,
        k = KIND_ID[E.kind] ?? 0,
        dx = this.x[c] - this.x[a],
        dy = this.y[c] - this.y[a];
      const f =
        (E.outdoor ? F_OUTDOOR : F_INDOOR) |
        (E.oneway ? F_ONEWAY : 0) |
        (k === 1 || k === 2 || E.wheelchair === false ? F_NOT_STEPFREE : 0);
      [this.ea[e], this.eb[e], this.ek[e], this.ef[e], this.elen[e], this.ebear[e]] = [
        a,
        c,
        k,
        f,
        Math.max(
          0.05,
          k === 3 ? 0.05 : Math.hypot(E.len ?? Math.hypot(dx, dy), k === 1 || k === 4 ? this.z[c] - this.z[a] : 0),
        ),
        ((Math.atan2(dx, dy) * 180) / Math.PI + 360) % 360,
      ];
      this.out[a].push([e, 1]);
      if (!(f & F_ONEWAY)) this.out[c].push([e, -1]);
      this._cells(
        this.li[a] === this.li[c] ? [this.li[a]] : [this.li[a], this.li[c]],
        Math.min(this.x[a], this.x[c]),
        Math.max(this.x[a], this.x[c]),
        Math.min(this.y[a], this.y[c]),
        Math.max(this.y[a], this.y[c]),
        (key) => {
          this.grid.get(key)?.push(e) ?? this.grid.set(key, [e]);
        },
      );
    });
    this.landmarks = landmarksOf(m, this, today);
  }
  private _cells(lis: number[], x0: number, x1: number, y0: number, y1: number, fn: (key: string) => void) {
    for (const l of lis)
      for (let gx = Math.floor(x0 / this.cell); gx <= Math.floor(x1 / this.cell); gx++)
        for (let gy = Math.floor(y0 / this.cell); gy <= Math.floor(y1 / this.cell); gy++) fn(`${l}:${gx}:${gy}`);
  }
  zOf(level: number) {
    const L = this.levels,
      i = L.findIndex((l) => level <= l.id),
      end = i === 0 ? L[0] : L[L.length - 1];
    return i <= 0
      ? end.h + (level - end.id) * 4.5
      : L[i - 1].h + ((L[i].h - L[i - 1].h) * (level - L[i - 1].id)) / (L[i].id - L[i - 1].id);
  }
  floorOf(level: number) {
    return this.levels.reduce((b, l, i) => (Math.abs(l.id - level) < Math.abs(this.levels[b].id - level) ? i : b), 0);
  }
  levelId(li: number) {
    return this.levels[li]?.id ?? null;
  }
  toLngLat(x: number, y: number): LngLat {
    return this.frame.toLL(x, y);
  }
  fromLngLat(lon: number, lat: number): XY {
    return this.frame.toXY([lon, lat]);
  }
  kind(e: number) {
    return KIND[this.ek[e]];
  }
  at(e: number, s: number): IndoorEdgePoint {
    const a = this.ea[e],
      c = this.eb[e],
      t = clamp(s / this.elen[e], 0, 1);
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
    const a = this.ea[e],
      c = this.eb[e],
      ax = this.x[a],
      ay = this.y[a],
      dx = this.x[c] - ax,
      dy = this.y[c] - ay,
      L2 = dx * dx + dy * dy;
    const t = L2 ? clamp(((x - ax) * dx + (y - ay) * dy) / L2, 0, 1) : 0;
    return { d: Math.hypot(ax + dx * t - x, ay + dy * t - y), s: t * this.elen[e] };
  }
  nearEdges(x: number, y: number, li: number | null | undefined, r: number) {
    const out: IndoorEdgeHit[] = [],
      seen = new Set<number>();
    this._cells(li == null ? this.levels.map((_, i) => i) : [li], x - r, x + r, y - r, y + r, (key) => {
      for (const e of this.grid.get(key) || [])
        if (!seen.has(e) && seen.add(e)) {
          const p = this.project(e, x, y);
          if (p.d <= r) out.push({ e, ...p });
        }
    });
    return out.sort((p, q) => p.d - q.d);
  }
  nearestOnLevel(x: number, y: number, li: number | null | undefined, r = 60): IndoorEdgeHit | null {
    return [5, 15, r].reduce<IndoorEdgeHit | null>(
      (hit, rr) =>
        hit ||
        this.nearEdges(x, y, li, rr).find(
          (c) => li == null || this.li[this.ea[c.e]] === li || this.li[this.eb[c.e]] === li,
        ) ||
        null,
      null,
    );
  }
}
interface FilterImpl {
  M: IndoorModel;
  N: number;
  e: Int32Array;
  s: Float64Array;
  d: Int8Array;
  k: Float64Array;
  hb: Float64Array;
  bo: Float64Array;
  ride: Float64Array;
  w: Float64Array;
  t: number | null;
  initialised: boolean;
  ess?: number;
}
class FilterImpl {
  private p = {
    o: DEFAULTS as typeof DEFAULTS & IndoorFilterOptions,
    rand: rng(1),
    listeners: [] as ((est: IndoorEstimate) => void)[],
    ev: {} as IndoorEvidence,
    baro: freshBaro(),
    st: {
      still: 0,
      gpsMiss: 0,
      lastGpsT: null as number | null,
      wSlow: null as number | null,
      wFast: null as number | null,
      cum: null as Float64Array | null,
      last: undefined as IndoorEstimateTracking | undefined,
    },
  };
  constructor(model: IndoorModel, opts: IndoorFilterOptions = {}) {
    const o = { ...DEFAULTS, ...opts },
      N = o.particles;
    [this.p.o, this.p.rand] = [o, rng(opts.seed || Date.now())];
    Object.assign(this, {
      M: model,
      N,
      t: null,
      initialised: false,
      e: new Int32Array(N),
      d: new Int8Array(N),
      w: new Float64Array(N).fill(1 / N),
      s: new Float64Array(N),
      k: new Float64Array(N),
      hb: new Float64Array(N),
      bo: new Float64Array(N),
      ride: new Float64Array(N),
    });
  }
  on(fn: (est: IndoorEstimate) => void) {
    return (this.p.listeners.push(fn), this);
  }
  private _at(i: number) {
    return this.M.at(this.e[i], this.s[i]);
  }
  private _pick<T>(a: readonly T[]) {
    return a[Math.floor(this.p.rand() * a.length)];
  }
  private _emit(normWhy?: string) {
    if (normWhy) this._normalise(normWhy);
    const est = this.estimate();
    this.p.listeners.forEach((f) => f(est));
    return est;
  }
  private _bear(e: number, d: number) {
    return d > 0 ? this.M.ebear[e] : (this.M.ebear[e] + 180) % 360;
  }
  private _nearNode(i: number, tol: number) {
    return this.s[i] < tol
      ? this.M.ea[this.e[i]]
      : this.M.elen[this.e[i]] - this.s[i] < tol
        ? this.M.eb[this.e[i]]
        : -1;
  }
  private _takeLift(i: number, lifts: [number, number][]) {
    const [f, fd] = this._pick(lifts);
    [this.e[i], this.d[i], this.s[i], this.ride[i]] = [f, fd, fd > 0 ? 0 : this.M.elen[f], 1];
  }
  private _inject(n: number, pick: () => IndoorEdgePlace[] | null | undefined, weight: (i: number) => number) {
    for (let j = 0; j < n; j++) {
      const i = Math.floor(this.p.rand() * this.N),
        cand = pick();
      if (cand !== undefined) this.w[i] = weight(this._spawn(i, cand));
    }
  }
  private _spawn(i: number, cand: IndoorEdgePlace[] | null) {
    const R = this.p.rand,
      M = this.M,
      B = this.p.baro;
    let e = 0,
      s = 0;
    if (cand?.length) {
      const c = this._pick(cand);
      [e, s] = [c.e, clamp(c.s + (R() - 0.5) * 4, 0, M.elen[c.e])];
    } else {
      const cum = (this.p.st.cum ||= Float64Array.from(
        M.elen,
        (
          (a) => (v: number) =>
            (a += v)
        )(0),
      ));
      for (let r = R() * cum[M.ne - 1], hi = M.ne - 1, mid = 0; e < hi; cum[mid] < r ? (e = mid + 1) : (hi = mid))
        mid = (e + hi) >> 1;
      s = R() * M.elen[e];
    }
    const dir = R() < 0.5 ? 1 : -1;
    [this.e[i], this.s[i], this.d[i], this.k[i], this.hb[i], this.ride[i]] = [
      e,
      s,
      M.ef[e] & F_ONEWAY ? 1 : dir,
      1 + 0.12 * R.gauss(),
      8 * R.gauss(),
      0,
    ];
    this.bo[i] = B.z0 != null && B.lastZ != null ? B.lastZ - M.at(e, s).z : 0;
    return i;
  }
  init(where: IndoorWhere = {}) {
    const set = where.levels?.length ? new Set(where.levels) : null;
    let cand: IndoorEdgePlace[] | null =
      where.x != null
        ? (where.levels?.length ? where.levels : [null]).flatMap((li) =>
            this.M.nearEdges(where.x!, where.y!, li, where.r || 20),
          )
        : set
          ? Array.from({ length: this.M.ne }, (_, e) => e)
              .filter((e) => set.has(this.M.li[this.M.ea[e]]))
              .flatMap((e) =>
                Array.from({ length: Math.max(1, Math.ceil(this.M.elen[e] / 5)) }, () => ({
                  e,
                  s: this.M.elen[e] * this.p.rand(),
                })),
              )
          : null;
    if (!cand?.length) cand = null;
    Object.assign(this.p, {
      baro: freshBaro(),
      st: { ...this.p.st, still: 0, gpsMiss: 0, lastGpsT: null, wSlow: null, wFast: null },
      ev: {},
    });
    this.initialised = true;
    for (let i = 0; i < this.N; i++) this._spawn(i, cand);
    [this.w, this.bo].forEach((a, k) => a.fill(k ? 0 : 1 / this.N));
    return this._emit();
  }
  private _move(i: number, dist: number, heading: number | null, sigma: number) {
    const M = this.M,
      R = this.p.rand;
    let e = this.e[i],
      s = this.s[i],
      d = this.d[i],
      fit = 1,
      guard = 0;
    if (M.ek[e] === 3) [d, this.ride[i]] = [s > M.elen[e] / 2 ? 1 : -1, 0];
    else if (
      heading != null &&
      Math.abs(angDiff(heading + this.hb[i], this._bear(e, d))) > 100 &&
      !(M.ef[e] & F_ONEWAY)
    )
      d = -d;
    while (dist > 1e-6 && guard++ < 50) {
      const L = M.elen[e],
        left = d > 0 ? L - s : s,
        opts = dist <= left ? null : M.out[d > 0 ? M.eb[e] : M.ea[e]].filter(([f]) => f !== e);
      if (!opts) [s, dist] = [s + d * dist, 0];
      else if (!opts.length) [dist, d, s, fit] = [dist - left, -d, d < 0 ? 0 : L, fit * 0.1];
      else {
        const ref = heading != null ? heading + this.hb[i] : this._bear(e, d),
          sg = heading != null ? sigma : 50;
        const ws = opts.map(
          ([f, fd]) =>
            (M.ek[f] === 3 ? 0.02 : 1) * gauss(M.ek[f] === 3 ? 0 : angDiff(ref, this._bear(f, fd)), sg) + 1e-4,
        );
        let r = R() * ws.reduce((a, b) => a + b, 0),
          j = 0;
        while (r > ws[j] && j < ws.length - 1) r -= ws[j++];
        if (heading != null) fit *= Math.min(1, ws[j] * 1.2);
        [dist, e, d, s] = [dist - left, opts[j][0], opts[j][1], opts[j][1] > 0 ? 0 : M.elen[opts[j][0]]];
      }
    }
    [this.e[i], this.s[i], this.d[i]] = [e, s, d];
    return fit;
  }
  private _time(dt: number) {
    if (!(dt > 0)) return;
    const M = this.M,
      { rand: R, o, st } = this.p;
    st.still += dt;
    for (let i = 0; i < this.N; i++) {
      const e = this.e[i],
        k = M.ek[e];
      if (k === 2 && M.ef[e] & F_ONEWAY) this.d[i] = 1;
      if (k === 2) this._move(i, o.escalatorSpeed * dt, null, 50);
      else if (k === 3) {
        if (!(this.ride[i] > 0)) {
          if (st.still > 4 && R() < o.liftRate * dt) [this.ride[i], this.d[i]] = [1, R() < 0.5 ? 1 : -1];
          continue;
        }
        this.s[i] += this.d[i] * M.elen[e] * ((o.liftSpeed * dt) / (Math.abs(M.z[M.ea[e]] - M.z[M.eb[e]]) || 4));
        if (this.s[i] <= 0 || this.s[i] >= M.elen[e]) {
          const next = M.out[this.s[i] <= 0 ? M.ea[e] : M.eb[e]].filter(([f]) => M.ek[f] === 3 && f !== e);
          next.length && R() < 0.5
            ? this._takeLift(i, next)
            : ([this.s[i], this.ride[i]] = [clamp(this.s[i], 0, M.elen[e]), 0]);
        }
      } else if (st.still > 4) {
        const node = this._nearNode(i, 3),
          lifts = node >= 0 && R() < o.liftRate * dt ? M.out[node].filter(([f]) => M.ek[f] === 3) : [];
        if (lifts.length) this._takeLift(i, lifts);
      }
      this.bo[i] += 0.04 * Math.sqrt(dt) * R.gauss();
    }
  }
  private _prep(t: number | null | undefined, autoInit = false) {
    if (!this.initialised) {
      if (!autoInit) return false;
      this.init();
    }
    if (t != null && this.t != null && t > this.t) this._time(Math.min(t - this.t, 30));
    if (t != null && (this.t == null || t > this.t)) this.t = t;
    return true;
  }
  step(ev: IndoorStep) {
    if (!this._prep(ev.t)) return this.estimate();
    this.p.st.still = 0;
    const { o, rand: R } = this.p,
      L = ev.length || o.stepLength,
      heading = Number.isFinite(ev.heading) ? ev.heading! : null,
      sg = ev.headingSigma || o.headingSigma;
    let lik = 0;
    for (let i = 0; i < this.N; i++) {
      const fit = this._move(i, Math.max(0.2, L * this.k[i] + o.stepSigma * R.gauss()), heading, sg),
        e = this.e[i];
      const dAng = this.M.ek[e] === 3 ? 0 : angDiff(heading! + this.hb[i], this._bear(e, this.d[i]));
      const stairOk =
        ev.stairs == null ||
        ((this.M.ek[e] === 1 || this.M.ek[e] === 2) && this.M.li[this.M.ea[e]] !== this.M.li[this.M.eb[e]]) ===
          !!ev.stairs;
      const m = (heading != null ? 0.1 + gauss(dAng, sg) * (0.2 + 0.8 * fit) : 0.3 + 0.7 * fit) * (stairOk ? 1 : 0.35);
      lik += this.w[i] * m;
      [this.w[i], this.hb[i], this.k[i]] = [
        this.w[i] * m,
        this.hb[i] + 1.5 * R.gauss(),
        clamp(this.k[i] + 0.01 * R.gauss(), 0.6, 1.5),
      ];
    }
    this._recover(lik);
    return this._emit('step');
  }
  private _recover(lik: number) {
    const st = this.p.st;
    [st.wSlow, st.wFast] = [
      st.wSlow == null ? lik : st.wSlow + 0.02 * (lik - st.wSlow),
      st.wFast == null ? lik : st.wFast + 0.25 * (lik - st.wFast),
    ];
    const p = Math.max(0, 1 - st.wFast / (st.wSlow * 0.9));
    if (!(p > 0.05 && st.last?.state === 'tracking')) return;
    const n = Math.floor(this.N * Math.min(0.3, p)),
      same = this.M.nearEdges(st.last.x, st.last.y, st.last.li, 35),
      any = this.M.nearEdges(st.last.x, st.last.y, null, 35);
    this._inject(
      n,
      () => ((r) => (r < 0.6 && same.length ? same : r < 0.85 && any.length ? any : null))(this.p.rand()),
      () => lik / this.N,
    );
    [this.p.ev.recovered, st.wFast] = [n, st.wSlow];
  }
  tick(t: number) {
    return this._prep(t) ? this._emit() : ((this.t = t), this.estimate());
  }
  pressure(ev: IndoorPressure) {
    if (!this._prep(ev.t)) return this.estimate();
    const z = ev.z != null ? ev.z : -(ev.hPa! - 1013.25) * HPA_TO_M,
      M = this.M,
      { o, baro: B } = this.p;
    B.hist = [...B.hist.filter((h) => ev.t - h.t <= 4), { t: ev.t, z }];
    const old = B.hist[0],
      disturbed = ev.t - old.t >= 1.5 && Math.abs(z - old.z) / (ev.t - old.t) > o.baroJump * 0.6;
    if (disturbed || (B.hold && ev.t < B.hold.until)) {
      B.hold =
        !B.hold || ev.t >= B.hold.until
          ? { until: ev.t + 20, z0: old.z }
          : { ...B.hold, until: disturbed ? Math.max(B.hold.until, ev.t + 10) : B.hold.until };
      this.p.ev.baro = 'disturbed';
      return this.estimate();
    }
    if (B.hold || B.z0 == null) {
      B.hold ? (this.p.ev.baro = 're-anchored') : (B.z0 = z);
      [B.hold, B.lastZ] = [null, z];
      for (let i = 0; i < this.N; i++) this.bo[i] = z - this._at(i).z;
      return this.estimate();
    }
    const dtb = B.lastT != null ? clamp(ev.t - B.lastT, 0.2, 5) : 1,
      temper = Math.min(1, 0.3 * dtb);
    [B.lastT, B.lastZ, this.p.ev.baro] = [ev.t, z, 'ok'];
    for (let i = 0; i < this.N; i++) {
      const p = this._at(i),
        r = z - (p.z + this.bo[i]);
      this.w[i] *= Math.pow(
        o.baroOutlier + gauss(r, Math.hypot(o.baroSigma, Math.min(M.levels[p.li].sh, 3) * 0.5)),
        temper,
      );
      this.bo[i] += 0.01 * dtb * r;
    }
    return this._emit('pressure');
  }
  private _gpsFloor(e: number, p: IndoorEdgePoint, acc: number) {
    return acc >= 50 || !(this.M.ef[e] & F_INDOOR)
      ? 1
      : Math.abs(p.z) < 2.5
        ? acc < 15
          ? 0.45
          : 0.7
        : acc < 15
          ? 0.12
          : 0.4;
  }
  gps(ev: IndoorGps) {
    const M = this.M,
      { o, st } = this.p,
      [x, y] = M.fromLngLat(ev.lon, ev.lat),
      acc = ev.acc || 30,
      sg = Math.max(o.gpsMinSigma, acc * 1.2),
      r0 = Math.min(80, sg * 2);
    if (!this._prep(ev.t)) {
      if (!M.nearEdges(x, y, null, r0).length) return this.estimate();
      this.init({ x, y, r: r0 });
      this.p.st.lastGpsT = ev.t;
      for (let i = 0; i < this.N; i++) this.w[i] *= this._gpsFloor(this.e[i], this._at(i), acc);
      return this._emit('gps');
    }
    const temper = st.lastGpsT == null ? 1 : clamp((ev.t - st.lastGpsT) / 8, 0.1, 1),
      outlier = acc < 15 ? 0.01 : acc < 50 ? 0.05 : o.gpsOutlier;
    st.lastGpsT = ev.t;
    let best = 0;
    for (let i = 0; i < this.N; i++) {
      const p = this._at(i),
        g = gauss(Math.hypot(p.x - x, p.y - y), sg);
      [best, this.w[i]] = [
        Math.max(best, g),
        this.w[i] * Math.pow((outlier + g) * this._gpsFloor(this.e[i], p, acc), temper),
      ];
    }
    st.gpsMiss = best < 0.01 && acc < 20 ? st.gpsMiss + 1 : 0;
    if (st.gpsMiss >= 3) {
      const mass = this.w.reduce((a, b) => a + b, 0),
        near = M.nearEdges(x, y, null, Math.min(60, sg * 2));
      if (near.length)
        this._inject(
          Math.ceil(this.N * 0.3),
          () => near,
          (i) => (mass / this.N) * this._gpsFloor(this.e[i], this._at(i), acc),
        );
      [this.p.ev.relocalised, st.gpsMiss] = ['gps', 0];
    }
    return this._emit('gps');
  }
  motion(ev: IndoorMotion) {
    this._prep(ev.t, true);
    if (ev.kind !== 'lift') return this._emit();
    const M = this.M;
    for (let i = 0; i < this.N; i++)
      if (M.ek[this.e[i]] === 3) this.ride[i] = 1;
      else {
        const node = this._nearNode(i, 4);
        const lifts =
          node >= 0
            ? M.out[node].filter(
                ([f, fd]) =>
                  M.ek[f] === 3 &&
                  (ev.dir == null || (ev.dir === 'up') === M.z[fd > 0 ? M.eb[f] : M.ea[f]] > M.z[node]),
              )
            : [];
        lifts.length ? this._takeLift(i, lifts) : (this.w[i] *= 0.05);
      }
    return this._emit('motion');
  }
  landmark(ev: IndoorSighting) {
    this._prep(ev.t, true);
    const M = this.M,
      k = ev.strength ?? 0.8,
      cands = ev.candidates || [];
    if (!cands.length) return this.estimate();
    let best = 0;
    for (let i = 0; i < this.N; i++) {
      const p = this._at(i);
      const lik = Math.max(
        0,
        ...cands.map(
          (c) =>
            (c.w || 1) *
            (c.li == null || c.li === p.li ? 1 : 0.02) *
            gauss(Math.hypot(p.x - c.x, p.y - c.y), c.sigma || 10),
        ),
      );
      [best, this.w[i]] = [Math.max(best, lik), this.w[i] * ((1 - k) * (1 - k) + k * lik)];
    }
    if (k >= 0.5 && (k >= 0.7 || best < 0.05)) {
      const frac = best < 0.05 ? 0.3 : 0.15,
        w = ((best < 0.05 ? 0.5 : 0.2) / (frac * this.N)) * ((1 - k) * (1 - k) + k);
      this._inject(
        Math.floor(this.N * frac),
        () =>
          ((c) => ((n) => (n.length ? n : undefined))(M.nearEdges(c.x, c.y, c.li, (c.sigma || 10) * 1.5)))(
            this._pick(cands),
          ),
        () => w,
      );
    }
    this.p.ev.sign = { candidates: cands.length, strength: +k.toFixed(2) };
    return this._emit('landmark');
  }
  prior(ev: IndoorPrior) {
    const li = ev.li != null ? ev.li : ev.level != null ? this.M.levelIndex.get(ev.level) : null;
    if (ev.lon != null) [ev.x, ev.y] = this.M.fromLngLat(ev.lon, ev.lat!);
    return this.init({ x: ev.x, y: ev.y, r: ev.r || 40, levels: li == null ? null : [li] });
  }
  gap(t: number, dt: number) {
    if (!this.initialised) return this.estimate();
    for (let i = 0; i < this.N; i++) this._move(i, this.p.rand() * Math.min(dt, 120) * 1.2, null, 60);
    this.t = t;
    return this._emit();
  }
  private _normalise(why: string) {
    let sum = 0,
      ess = 0;
    for (let i = 0; i < this.N; i++) sum += this.w[i] = this.w[i] >= 0 ? this.w[i] : 0;
    if (!(sum > 1e-300)) {
      this.p.ev.reset = why;
      return void this.init(this.p.st.last ? { x: this.p.st.last.x, y: this.p.st.last.y, r: 60 } : {});
    }
    for (let i = 0; i < this.N; i++) ess += (this.w[i] /= sum) ** 2;
    if ((this.ess = 1 / ess) < this.N * this.p.o.resampleEss) this._resample();
  }
  private _resample() {
    const N = this.N,
      R = this.p.rand,
      idx = new Int32Array(N),
      u0 = R() / N;
    for (let i = 0, j = 0, c = this.w[0]; i < N; idx[i++] = j) while (u0 + i / N > c && j < N - 1) c += this.w[++j];
    for (const a of [this.e, this.s, this.d, this.k, this.hb, this.bo, this.ride]) a.set(a.map((_, i) => a[idx[i]]));
    this.w.fill(1 / N);
    for (let i = 0; i < N; i++) this.s[i] = clamp(this.s[i] + (R() - 0.5) * 0.6, 0, this.M.elen[this.e[i]]);
  }
  estimate(): IndoorEstimate {
    const M = this.M;
    if (!this.initialised) return { state: 'unknown', confident: false };
    const pl = new Float64Array(M.levels.length),
      pts = Array.from({ length: this.N }, (_, i) => this._at(i));
    for (let i = 0; i < this.N; i++) pl[pts[i].li] += this.w[i];
    const li = pl.indexOf(Math.max(...pl));
    let sx = 0,
      sy = 0,
      sw = 0,
      sxx = 0;
    for (let i = 0; i < this.N; i++)
      if (pts[i].li === li)
        [sx, sy, sw, sxx] = [
          sx + pts[i].x * this.w[i],
          sy + pts[i].y * this.w[i],
          sw + this.w[i],
          sxx + this.w[i] * (pts[i].x ** 2 + pts[i].y ** 2),
        ];
    const x = sx / sw,
      y = sy / sw,
      sigma = Math.sqrt(Math.max(0, sxx / sw - x * x - y * y));
    const snap = M.nearestOnLevel(x, y, li, 40),
      sp = snap ? M.at(snap.e, snap.s) : { x, y },
      [lon, lat] = M.toLngLat(sp.x, sp.y);
    const levelProbs: Record<number, number> = Object.fromEntries(
      M.levels.flatMap((l, j) => (pl[j] > 0.005 ? [[l.id, +pl[j].toFixed(3)]] : [])),
    );
    return (this.p.st.last = {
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
      evidence: { ...this.p.ev },
    });
  }
  cloud(max = 400): IndoorParticle[] {
    const step = Math.max(1, Math.floor(this.N / max));
    return Array.from({ length: Math.ceil(this.N / step) }, (_, j) =>
      ((p) => [p.x, p.y, p.li, this.w[j * step] * this.N] as IndoorParticle)(this._at(j * step)),
    );
  }
}
type BaroPlugin = {
  addListener?(
    name: 'measurement',
    fn: (d: { pressure?: number | null; hPa?: number }) => void,
  ): Promise<{ remove?(): unknown }> | { remove?(): unknown };
  startMeasurementUpdates?(): Promise<unknown> | void;
  stopMeasurementUpdates?(): unknown;
};
type SensorsWindow = Window &
  typeof globalThis & { Capacitor?: { Plugins?: { Barometer?: BaroPlugin; CapacitorBarometer?: BaroPlugin } } };
interface SensorsImpl {
  state: IndoorSensorState;
  heading: number | null;
  headingSigma: number;
}
class SensorsImpl {
  private s = {
    f: null as unknown as IndoorFilter,
    opts: {} as IndoorSensorsOptions,
    off: [] as (() => void)[],
    compass: null as number | null,
    sign: 0,
    votes: 0,
    since: 0,
    at: 0,
    grav: null as number[] | null,
    rawN: 0,
    acc: [] as number[],
    lastStep: 0,
    peak: { max: -1e9, min: 1e9, rising: false },
    handHeld: true,
    hiddenAt: null as number | null,
    stopped: false,
    pb: [] as number[],
  };
  constructor(filter: IndoorFilter, opts: IndoorSensorsOptions = {}) {
    Object.assign(this, {
      state: { motion: 'off', orientation: 'off', gps: 'off', pressure: 'off' },
      heading: null,
      headingSigma: 90,
    });
    [this.s.f, this.s.opts] = [filter, opts];
  }
  async start() {
    const W: SensorsWindow | null = typeof window !== 'undefined' ? window : null,
      S = this.s;
    if (!W) return this.state;
    const listen = <T extends Event>(t: EventTarget, type: string, fn: (e: T) => void) => {
      t.addEventListener(type, fn as EventListener);
      S.off.push(() => t.removeEventListener(type, fn as EventListener));
    };
    const [m, o] = await Promise.all(
      (['motion', 'orientation'] as const).map((k) =>
        askSensor(k).then(
          (r) => r === 'granted',
          () => false,
        ),
      ),
    );
    if (S.stopped) return this.state;
    if (m) listen<DeviceMotionEvent>(W, 'devicemotion', (e) => this._motion(e));
    if (o) S.off.push(onCompass((e, read) => this._orient(e, read)));
    [this.state.motion, this.state.orientation] = [m ? 'on' : 'denied', o ? 'on' : 'denied'];
    if (!S.opts.noGeo && W.navigator?.geolocation) {
      const geo = W.navigator.geolocation.watchPosition(
        ({ coords: { longitude: lon, latitude: lat, accuracy: acc, altitude: alt, altitudeAccuracy: altAcc } }) => {
          this._raw('gps', { lon, lat, acc, alt, altAcc });
          S.f.gps({ t: now(), lon, lat, acc });
        },
        () => {
          this.state.gps = 'denied';
        },
        { enableHighAccuracy: true, maximumAge: 2000, timeout: 20000 },
      );
      S.off.push(() => navigator.geolocation.clearWatch(geo));
      this.state.gps = 'on';
    }
    listen<CustomEvent<IndoorPressureDetail>>(W, 'indoorloc:pressure', (e) => this._pressure(e.detail.hPa, e.detail.t));
    const baro = W.Capacitor?.Plugins?.Barometer || W.Capacitor?.Plugins?.CapacitorBarometer;
    if (!baro?.addListener) this.state.pressure = 'unavailable';
    else
      try {
        await baro.startMeasurementUpdates?.();
        S.off.push(() => baro.stopMeasurementUpdates?.());
        const handle = S.stopped
          ? null
          : await baro.addListener('measurement', (d) => this._pressure(d.pressure ?? d.hPa!));
        if (handle?.remove) S.off.push(() => handle.remove!());
        S.stopped ? this.stop() : (this.state.pressure = 'on');
      } catch {
        this.state.pressure = 'error';
      }
    if (S.stopped) return this.state;
    if (W.document) listen(W.document, 'visibilitychange', () => this._visibility());
    S.off.push(
      (
        (id) => () =>
          clearInterval(id)
      )(setInterval(() => (this._raw('tick', {}), S.f.tick(now())), 1000)),
    );
    return this.state;
  }
  stop() {
    this.s.stopped = true;
    for (const fn of this.s.off.splice(0))
      try {
        fn();
      } catch {}
  }
  private _raw<K extends IndoorLogType>(type: K, data: IndoorLogData[K]) {
    this.s.opts.onRaw?.(type, { t: now(), ...data });
  }
  private _visibility() {
    const t = now(),
      dt = !document.hidden && this.s.hiddenAt != null ? t - this.s.hiddenAt : null;
    this.s.hiddenAt = document.hidden ? t : null;
    if (document.hidden) return this._raw('hidden', {});
    if (dt != null) this._raw('visible', { dt });
    if (dt != null && dt > 3) this.s.f.gap(t, dt);
  }
  private _orient(e: OrientationLike | null, read: boolean) {
    const S = this.s,
      c = e && read ? compassNow() : null;
    if (e?.beta != null) S.handHeld = Math.abs(e.beta) < 80;
    if (!c || !e) return;
    const h = c.deg,
      acc = typeof e.webkitCompassAccuracy === 'number' ? e.webkitCompassAccuracy : null;
    this._raw('orient', { h, acc, a: e.alpha, b: e.beta, g: e.gamma });
    if (S.compass != null && Math.abs(angDiff(h, S.compass)) > 8 && Math.abs(S.since) > 8)
      S.sign = Math.sign((S.votes += Math.sign(angDiff(h, S.compass)) * Math.sign(S.since))) || 0;
    if (S.compass == null || Math.abs(angDiff(h, S.compass)) > 8) [S.compass, S.since] = [h, 0];
    if (this.heading == null || !S.sign)
      return void ([this.heading, this.headingSigma] = [h, acc! > 0 ? Math.max(20, acc!) : 30]);
    const tn = now(),
      dt = S.at ? clamp(tn - S.at, 0, 1) : 0.02,
      kk = dt / 5;
    [S.at, this.heading] = [tn, (this.heading + (dt / 20) * angDiff(h, this.heading) + 360) % 360];
    this.headingSigma = clamp(this.headingSigma * (1 - kk) + kk * Math.abs(angDiff(h, this.heading)), 15, 45);
  }
  private _motion(e: DeviceMotionEvent) {
    const g = e.accelerationIncludingGravity,
      rr = e.rotationRate,
      dt = (e.interval > 1 ? e.interval / 1000 : e.interval) || 0.016,
      S = this.s,
      P = S.peak;
    if (!g || g.x == null) return;
    const gv = [g.x, g.y!, g.z!],
      a = dt / (1 + dt);
    S.grav = S.grav ? S.grav.map((v, k) => v + a * (gv[k] - v)) : gv;
    const gn = Math.hypot(...S.grav) || 9.81,
      u = S.grav.map((v) => v / gn),
      av = gv[0] * u[0] + gv[1] * u[1] + gv[2] * u[2] - gn;
    if (S.opts.onRaw && ++S.rawN % 2 === 0)
      this._raw('imu', {
        av: +av.toFixed(3),
        r: rr ? [rr.alpha, rr.beta, rr.gamma].map((v) => +(v || 0).toFixed(2)) : null,
        u: u.map((v) => +v.toFixed(3)),
      });
    if (rr?.alpha != null) {
      const yaw = -(rr.beta! * u[0] + rr.gamma! * u[1] + rr.alpha * u[2]);
      S.since += yaw * dt;
      if (this.heading != null && S.sign) this.heading = (this.heading + S.sign * yaw * dt + 360) % 360;
    }
    const t = now();
    S.acc = [...S.acc.slice(-4), av];
    const sm = S.acc.reduce((s, v) => s + v, 0) / S.acc.length;
    [P.max, P.min, P.rising] = [Math.max(P.max, sm), Math.min(P.min, sm), P.rising || sm > 1.2];
    if (!(P.rising && sm < 0 && t - S.lastStep > 0.3)) return;
    const length = clamp(0.48 * Math.pow(Math.max(P.max - P.min, 0.5), 0.25), 0.45, 0.95),
      gap = t - S.lastStep;
    [S.lastStep, S.peak] = [t, { max: -1e9, min: 1e9, rising: false }];
    if (gap > 2.5) return;
    const heading = S.handHeld && this.heading != null ? this.heading : null,
      sigma = heading == null ? null : Math.max(20, this.headingSigma);
    this._raw('step', { length, heading, sigma });
    S.f.step({ t, length, heading, headingSigma: sigma });
  }
  private _pressure(hPa: number, t?: number) {
    if (!(hPa > 500)) return;
    [this.state.pressure, this.s.pb] = ['on', [...this.s.pb, hPa].slice(-5)];
    this._raw('pressure', { hPa });
    this.s.f.pressure({
      t: t || now(),
      hPa: this.s.pb.slice().sort((a, b) => a - b)[Math.floor(this.s.pb.length / 2)],
    });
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
    const t = data.t ?? now(),
      { t: _, ...d } = data;
    this.events.push([+(t - (this.t0 ??= t)).toFixed(3), type, d] as IndoorLogEvent);
  }
  checkpoint(where: IndoorRaw<'checkpoint'>) {
    this.add('checkpoint', where);
  }
  toJSON(): IndoorLog {
    return { meta: this.meta, events: this.events };
  }
}
function replay(log: IndoorLog, model: IndoorModel, opts: IndoorReplayOptions = {}): IndoorReplayResult {
  const f = new FilterImpl(model, { seed: 1, ...opts }),
    out: IndoorReplayResult = { estimates: [], checkpoints: [] };
  if (opts.prior || log.meta?.prior) f.prior((opts.prior || log.meta?.prior)!);
  for (const [t, type, d] of log.events) {
    const est =
      type === 'step'
        ? f.step({ t, length: d.length, heading: d.heading, headingSigma: d.headingSigma || d.sigma, stairs: d.stairs })
        : type === 'gps'
          ? f.gps({ t, lon: d.lon, lat: d.lat, acc: d.acc })
          : type === 'pressure'
            ? f.pressure({ t, hPa: d.hPa, z: d.z })
            : type === 'tick'
              ? f.tick(t)
              : type === 'landmark'
                ? f.landmark({ t, ...d })
                : type === 'motion'
                  ? f.motion({ t, ...d })
                  : type === 'sign'
                    ? SIGNLOC.apply(f, SIGNLOC.match(d.text, model), t)
                    : type === 'prior'
                      ? f.prior(d)
                      : type === 'visible' && d.dt > 3
                        ? f.gap(t, d.dt)
                        : null;
    if (type === 'checkpoint' || type === 'truth') {
      const e = f.estimate(),
        li = d.level != null ? model.levelIndex.get(d.level) : d.li,
        [x, y] = d.lon != null ? model.fromLngLat(d.lon, d.lat!) : [d.x!, d.y!];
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
function load(
  key: string,
  base = 'stations3d/',
  loadData?: (key: string) => Promise<StationModel | null>,
): Promise<IndoorModel | null> {
  const W = globalThis,
    make = (m: StationModel | null | undefined) => (m ? new ModelImpl(m) : null);
  if (W.STATION3D?.[key] || loadData)
    return (W.STATION3D?.[key] ? Promise.resolve(W.STATION3D[key]) : loadData!(key)).then(make);
  return new Promise((resolve) =>
    document.head.appendChild(
      Object.assign(document.createElement('script'), {
        src: `${base}${key}.js`,
        onload: () => resolve(make(W.STATION3D?.[key])),
        onerror: () => resolve(null),
      }),
    ),
  );
}
export const INDOORLOC = {
  Model: ctor(ModelImpl) as IndoorParts['Model'],
  Filter: ctor(FilterImpl) as IndoorParts['Filter'],
  Sensors: ctor(SensorsImpl) as IndoorParts['Sensors'],
  Recorder: ctor(RecorderImpl) as IndoorParts['Recorder'],
  replay,
  load,
  isClosed,
  rng,
  KIND,
  flags: { F_INDOOR, F_ONEWAY, F_NOT_STEPFREE, F_OUTDOOR },
  pushPressure: (hPa: number): boolean =>
    typeof window !== 'undefined' && window.dispatchEvent(new CustomEvent('indoorloc:pressure', { detail: { hPa } })),
};
