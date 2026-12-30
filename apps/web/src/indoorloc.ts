// Indoor particle-filter positioning on station 3D walking graphs (Model, Filter, Sensors, Recorder).
import { rulesNow } from './rules.ts';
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
export interface IndoorModelOptions {
  date?: string | null;
}
export interface IndoorFilterOptions {
  particles?: number;
  stepLength?: number;
  stairsStep?: number | null;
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
  F_OUTDOOR = 8;
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v)),
  now = () => (typeof performance !== 'undefined' ? performance.now() : Date.now()) / 1000;
const angDiff = (a: number, b: number) => ((a - b + 540) % 360) - 180;
const isClosed = (c: StationClosure | null | undefined, today?: string | null) =>
  !!c && (!c.from || c.from <= (today || swissDate(nowMs()))) && (!c.until || (today || swissDate(nowMs())) < c.until);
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
  li: Int16Array;
  z: Float64Array;
  ne: number;
  ea: Int32Array;
  eb: Int32Array;
  ek: Int8Array;
  ef: Int8Array;
  elen: Float64Array;
  ebear: Float64Array;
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
      x: new Float64Array(n),
      y: new Float64Array(n),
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
        ([this.x[i], this.y[i], this.z[i], this.li[i]] = [x, y, this.zOf(level), this.floorOf(level)]),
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
    });
    this.landmarks = landmarksOf(m, this, today);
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
}
type FilterReply = (IndoorEstimateUnknown | Omit<IndoorEstimateTracking, 'lon' | 'lat'>) & {
  initialised: boolean;
  ess: number;
};
type Snapshot = Record<'e' | 's' | 'd' | 'k' | 'hb' | 'bo' | 'ride' | 'w', number[]>;

// One native filter per open station. Sensor handles and the local map projection stay here.
class FilterImpl {
  private id?: number;
  private closed = false;
  private listeners = new Set<(e: IndoorEstimate) => void>();
  private last: IndoorEstimate = { state: 'unknown', confident: false };
  private options: IndoorFilterOptions;
  readonly M: IndoorModel;
  initialised = false;
  ess?: number;

  constructor(model: IndoorModel, opts: IndoorFilterOptions = {}) {
    this.M = model;
    this.options = { ...opts, seed: opts.seed ?? (Math.random() * 4294967296) >>> 0 };
  }

  on(fn: (est: IndoorEstimate) => void) {
    this.listeners.add(fn);
    return this;
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    this.listeners.clear();
    this.last = { state: 'unknown', confident: false };
    this.initialised = false;
    if (this.id !== undefined) rulesNow()?.('indoor', { close: this.id });
    this.id = undefined;
  }

  private event(kind: string, reading: object) {
    const ask = rulesNow();
    if (!ask || this.closed) return this.last;
    if (this.id === undefined) {
      const m = this.M;
      const model = {
        levels: m.levels.map((l) => [l.id, l.h, l.sh]),
        nodes: Array.from({ length: m.n }, (_, n) => [m.x[n], m.y[n], m.z[n], m.li[n]]),
        edges: Array.from({ length: m.ne }, (_, e) => [
          m.ea[e],
          m.eb[e],
          m.ek[e],
          !!(m.ef[e] & F_ONEWAY),
          !!(m.ef[e] & F_INDOOR),
          m.elen[e],
          m.ebear[e],
        ]),
      };
      const id = ask<number | null>('indoor', { open: { model, options: this.options } });
      if (id == null) return this.last;
      this.id = id;
    }
    const value = ask<FilterReply | null>('indoor', { event: { ...reading, kind, id: this.id } });
    if (!value) this.id = undefined;
    this.initialised = value?.initialised ?? false;
    this.ess = value?.ess;
    if (value?.state === 'tracking') {
      const [lon, lat] = this.M.toLngLat(value.x, value.y);
      this.last = { ...value, lon, lat };
    } else this.last = value ?? { state: 'unknown', confident: false };
    for (const notify of this.listeners) notify(this.last);
    return this.last;
  }

  init(where: IndoorWhere = {}) {
    return this.event('start', where);
  }
  step(ev: IndoorStep) {
    return this.event('step', ev);
  }
  pressure(ev: IndoorPressure) {
    return this.event('pressure', ev);
  }
  tick(t: number) {
    return this.event('tick', { t });
  }
  motion({ t, dir }: IndoorMotion) {
    return this.event('motion', { t, dir });
  }
  gap(t: number, dt: number) {
    return this.event('gap', { t, dt });
  }
  landmark(ev: IndoorSighting) {
    return this.event('landmark', ev);
  }
  gps({ t, lon, lat, acc }: IndoorGps) {
    const [x, y] = this.M.fromLngLat(lon, lat);
    return this.event('gps', { t, x, y, acc });
  }
  prior(ev: IndoorPrior) {
    const li = ev.li ?? (ev.level != null ? this.M.levelIndex.get(ev.level) : undefined);
    const [x, y] = ev.lon != null && ev.lat != null ? this.M.fromLngLat(ev.lon, ev.lat) : [ev.x, ev.y];
    return this.event('prior', { li, x, y, r: ev.r });
  }
  estimate() {
    return this.last;
  }
  cloud(max = 400): IndoorParticle[] {
    return this.id === undefined
      ? []
      : (rulesNow()?.<IndoorParticle[]>('indoor', { cloud: { id: this.id, max } }) ?? []);
  }
  snapshot() {
    return this.id === undefined ? undefined : rulesNow()?.<Snapshot>('indoor', { snapshot: this.id });
  }
}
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
    const W = typeof window !== 'undefined' ? window : null,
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
    this.state.pressure = 'unavailable';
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
  try {
    if (opts.prior || log.meta?.prior) f.prior((opts.prior || log.meta?.prior)!);
    for (const [t, type, d] of log.events) {
      const est =
        type === 'step'
          ? f.step({
              t,
              length: d.length,
              heading: d.heading,
              headingSigma: d.headingSigma || d.sigma,
              stairs: d.stairs,
            })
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
  } finally {
    f.close();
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
  KIND,
  flags: { F_INDOOR, F_ONEWAY, F_NOT_STEPFREE, F_OUTDOOR },
  pushPressure: (hPa: number): boolean =>
    typeof window !== 'undefined' && window.dispatchEvent(new CustomEvent('indoorloc:pressure', { detail: { hPa } })),
};
