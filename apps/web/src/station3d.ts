import { uicOf } from './station-identity.ts';
import { reloadAction, showToast } from './toast.ts';
import { load, reloadNote } from './lazy.ts';
import { sensorNeedsAsking } from './compass.ts';
import { STARTUP } from './startup-policy.ts';
import { nowMs } from './now.ts';
import { swissDate } from './swiss-time.ts';
import { isRailLayout } from './station-layout.ts';
import { loadRules, rulesNow } from './rules.ts';
import { pendingReadings, repeatSign, type SignFix } from './sight.ts';
import type { StationJourneyWalk, StationRoute, StationRouteEndpoint, StationRoutePrefs } from './station-route.ts';
import type { StationRouteResult, StationRouteStep, StationRouteWhy } from './station-route.ts';
import type {
  INDOORLOC,
  IndoorEstimate,
  IndoorFilter,
  IndoorModel,
  IndoorRecorder,
  IndoorSensorState,
  IndoorSensors,
} from './indoorloc.ts';
import type { SIGNLOC, SignLocMatch } from './signloc.ts';
import type { StationView } from './station-view.ts';
import type { Station3DTrain } from './train-formation.ts';
export type Station3DEndpoint = StationRouteEndpoint & { label?: string };
export interface Station3DOpenOptions {
  journeyWalk?: () => Promise<StationJourneyWalk>;
  key: string;
  from?: Station3DEndpoint | null;
  to?: Station3DEndpoint | null;
  prefs?: StationRoutePrefs | null;
  title?: string;
  board?: Station3DTrain | null;
  alight?: Station3DTrain | null;
  returnFocus?: HTMLElement | null;
  explore?: boolean;
  firstPerson?: boolean;
}
export interface Station3DUser {
  ll?: LngLat;
  xy?: XY;
  level?: number | null;
  accuracy?: number;
  heading?: number | null;
  levelProbs?: Record<string, number>;
  levelProb?: number;
  levelSure?: boolean;
  at?: number;
}
export type Station3DErrorCode = 'nowebgl' | 'model' | 'three' | 'none' | 'updated';
export interface Station3DEventMap {
  open: {
    key: string;
    route: StationRouteResult | null;
    focus: { which: 'from' | 'to'; why: StationRouteWhy | 'no-router' | null } | null;
  };
  close: undefined;
  opening: { key: string; replaces: string | null };
  done: { route: StationRouteResult | null };
  step: { index: number; step: StationRouteStep | null };
  error: { code: Station3DErrorCode; message: string };
}
export interface IndoorNavState {
  active: boolean;
  open: boolean;
  away: boolean;
  key: string | null;
  live: boolean;
  sensors: IndoorSensorState | null;
  estimate: IndoorEstimate | null;
}
export interface IndoorNavSign extends SignLocMatch {
  repeated?: boolean;
}
type Heard = [name: keyof Station3DEventMap, fn: (detail: never) => void];
interface NavSession {
  key: string;
  model: IndoorModel | null;
  filter: IndoorFilter | null;
  sensors: IndoorSensors | null;
  open: boolean;
  day: string;
  retained?: { at: number; wall: number; timer: number };
  live: boolean;
  fromKey?: string;
  pendingRoute?: StationRouteResult | null;
  seenSigns?: Record<string, number>;
  waiting?: { text: string; at: number }[];
  signFix?: SignFix;
  far?: number | null;
}
const scripts = new Map<string, Promise<void>>(),
  listeners: Heard[] = [];
const fail = (msg: string): never => {
  throw new Error(msg);
};
const retryable = <T>(p: Promise<T>, clear: () => void) => p.catch((e) => Promise.reject((clear(), e)));
export function loadScript(src: string, low?: boolean): Promise<void> {
  if (!scripts.has(src))
    scripts.set(
      src,
      new Promise<void>((resolve, reject) => {
        const s = Object.assign(document.createElement('script'), {
          src,
          async: true,
          onload: () => resolve(),
          ...(low ? { fetchPriority: 'low' } : {}),
        });
        s.onerror = () => (scripts.delete(src), s.remove(), reject(new Error('Could not load ' + src)));
        document.head.appendChild(s);
      }),
    );
  return scripts.get(src)!;
}
let indexP: Promise<void> | null = null,
  view: typeof StationView | null = null,
  router: typeof StationRoute | null = null;
let indoorP: Promise<void> | null = null,
  svLoading: Promise<typeof StationView> | null = null,
  rendererP: Promise<unknown> | null = null;
let user: Station3DUser | null | undefined,
  userAt = 0,
  wanted: Station3DOpenOptions | null = null,
  lastOpen: Station3DEventMap['open'] | null = null;
let ses: NavSession | null = null,
  recorder: IndoorRecorder | null = null,
  away = false,
  lastPush = 0,
  pushTimer: number | null = null;
let lastGps: { u: Station3DUser; at: number; wall: number; got: number } | null = null,
  pendingSigns: { text: string; at: number }[] = [];
export const readySolid = (): Promise<void> =>
  (indexP ||= retryable(
    window.STATION3D_SOLID_INDEX ? Promise.resolve() : loadScript('stations3d/solid-index.js'),
    () => {
      indexP = null;
    },
  ));
export const hasSolid = (key: string) => !!window.STATION3D_SOLID_INDEX?.[key];
export async function loadSolid(key: string): Promise<StationSolid> {
  if (!window.STATION3D_SOLID?.[key]) {
    await readySolid();
    await loadScript((window.STATION3D_SOLID_INDEX?.[key] || fail('No solid model for ' + key)).file);
  }
  return window.STATION3D_SOLID?.[key] || fail('Missing solid model for ' + key);
}
export const indoor: { loc: typeof INDOORLOC | null; sign: typeof SIGNLOC | null; nav: typeof INDOORNAV | null } = {
  loc: null,
  sign: null,
  nav: null,
};
export const stationRouter = () => router;
const fetchRouter = () =>
  Promise.all([load(import.meta.url, () => import('./station-route.ts')), loadRules()]).then(([router]) => router);
const loadRouter = () =>
  fetchRouter().then((m) => {
    router = m.StationRoute;
  });
const recent = (u: Station3DUser | null) => !u || u.at == null || Date.now() - u.at < 60e3,
  svOpen = () => !!view?.isOpen(),
  nowS = () => performance.now() / 1000;
const PUSH_MS = 250,
  FAR_M = 300,
  GPS_FRESH_MS = 60e3;
const outside = ({ raw: { bbox: b } }: IndoorModel, x: number, y: number) =>
  b ? Math.hypot(Math.max(b[0] - x, 0, x - b[2]), Math.max(b[1] - y, 0, y - b[3])) : 0;
function navPush(due = false, makeLive = false) {
  if (makeLive && ses) ses.live = true;
  if (!ses?.filter || !ses.open || !ses.live || away) return;
  const wait = PUSH_MS - (performance.now() - lastPush);
  if (!due && wait > 0) return void (pushTimer ||= setTimeout(() => navPush(true), wait));
  [lastPush, pushTimer] = [performance.now(), null];
  ((e) =>
    e.state === 'tracking' &&
    Station3D.setUser({
      xy: [e.x, e.y],
      level: e.levelProb > 0.6 ? e.level : undefined,
      levelSure: e.confident,
      levelProbs: e.levelProbs,
      levelProb: e.levelProb,
      accuracy: Math.max(3, e.sigma * (e.confident ? 1.5 : 2.5)),
      heading: ses!.sensors?.heading ?? lastGps?.u.heading,
    }))(ses.filter.estimate());
}
function closeSession(destroy: boolean) {
  if (!ses || (!destroy && !ses.open)) return;
  clearTimeout(pushTimer ?? undefined);
  pushTimer = null;
  clearTimeout(ses.retained?.timer);
  ses.sensors?.stop();
  ses.sensors = null;
  if (!destroy) Station3D.setUser(lastGps?.u ?? null);
  if (!destroy && ses.filter && !away) {
    const parked = ses;
    parked.open = false;
    parked.signFix = undefined;
    const timer = setTimeout(() => {
      if (ses === parked && parked.retained?.timer === timer) closeSession(true);
    }, STARTUP.indoorRetentionMs);
    parked.retained = { at: performance.now(), wall: Date.now(), timer };
    return;
  }
  ses.filter?.close();
  [ses, away] = [null, false];
}
// A sleeping browser may deliver the timer late. Consult Rust before using any parked state.
function expireSession(key = ses?.key) {
  if (!ses?.retained) return;
  // Some browsers pause performance.now during system sleep. A reset of the monotonic clock is invalid.
  const elapsed = performance.now() - ses.retained.at,
    elapsedMs = elapsed < 0 ? elapsed : Math.max(elapsed, Date.now() - ses.retained.wall),
    sameStation = key === ses.key && ses.day === swissDate(nowMs());
  if (rulesNow()?.<boolean>('indoor', { retain: { elapsedMs, sameStation } }) !== true) closeSession(true);
}
function journeyPrior(route: StationRouteResult | null | undefined) {
  if (!ses?.filter || away || !route?.fromStop || !route.points?.length) return;
  const k = `${route.fromStop.uic}:${route.fromStop.ref}`;
  if (k === ses.fromKey) return;
  const est = ses.filter.estimate(),
    [x, y, level] = route.points[0],
    li = ses.model!.floorOf(level);
  ses.fromKey = k;
  if (!(est.state === 'tracking' && est.confident && (est.li !== li || Math.hypot(est.x - x, est.y - y) > 80)))
    ses.filter.prior({ x, y, r: 60, li });
}
const startSensors = () =>
  !ses?.open || !ses.filter || ses.sensors || !indoor.loc
    ? Promise.resolve(ses?.sensors?.state ?? null)
    : (ses.sensors = new indoor.loc.Sensors(ses.filter, {
        onRaw: (type, d) => {
          recorder?.add(type, d);
        },
        noGeo: true,
      })).start();
async function navOpened(info: Station3DEventMap['open']) {
  if (!info?.key || isRailLayout(info.key)) return void (info?.key && closeSession(true));
  expireSession(info.key);
  const day = swissDate(nowMs());
  if (ses?.key === info.key && ses.day === day) {
    const pause = ses.retained;
    clearTimeout(pause?.timer);
    ses.retained = undefined;
    ses.open = true;
    if (!ses.filter) return void (ses.pendingRoute = info.route);
    if (pause) {
      const t = nowS(),
        dt = Math.max(t - pause.at / 1000, (Date.now() - pause.wall) / 1000);
      if (dt > 3) ses.filter.gap(t, dt);
      replayGps();
      if (!sensorNeedsAsking('motion') && !sensorNeedsAsking('orientation')) startSensors();
    }
    handOverSigns();
    journeyPrior(info.route);
    navPush();
    return;
  }
  closeSession(true);
  if (!indoor.loc) return;
  const mine: NavSession = (ses = {
    key: info.key,
    day,
    model: null,
    filter: null,
    sensors: null,
    open: true,
    live: false,
  });
  const [model] = await Promise.all([
    indoor.loc.load(info.key, undefined, Station3D.loadData),
    loadRules().catch(() => undefined),
  ]);
  if (ses !== mine || !model) return void (ses === mine && (ses = null));
  const pending = mine.pendingRoute;
  Object.assign(mine, { model, filter: new indoor.loc.Filter(model).on(() => navPush()), pendingRoute: null });
  journeyPrior(pending || info.route);
  handOverSigns();
  replayGps();
  if (!sensorNeedsAsking('motion') && !sensorNeedsAsking('orientation')) startSensors();
}
function replayGps() {
  if (!lastGps) return;
  const elapsed = performance.now() - lastGps.at,
    age = Math.max(elapsed, Date.now() - lastGps.wall);
  if (elapsed < 0 || age >= GPS_FRESH_MS) lastGps = null;
  else navSetUser(lastGps.u, performance.now() - age, true);
}
function navSetUser(u: Station3DUser | null, at?: number, replay?: boolean) {
  if (at != null && !replay && lastGps && lastGps.got >= at) return;
  const got = at ?? performance.now(),
    taken = u?.at != null ? Math.min(got, performance.now() - Math.max(0, Date.now() - u.at)) : got;
  if (u?.at != null && u.at > Date.now()) return;
  if (u?.ll && !replay) lastGps = { u, at: taken, wall: Date.now() - (performance.now() - taken), got };
  if (!ses?.open || !ses.filter || !u?.ll) return void (!(ses?.open && ses.filter) && Station3D.setUser(u));
  const [lon, lat] = u.ll,
    [x, y] = ses.model!.fromLngLat(lon, lat),
    wasAway = away,
    distance = outside(ses.model!, x, y);
  if (ses.signFix && taken / 1000 < ses.signFix.at) return;
  ses.signFix = { at: taken / 1000, accuracy: u.accuracy, outside: ses.model!.raw.bbox ? distance : undefined };
  if ((away = distance - (u.accuracy || 0) > FAR_M)) {
    admitSigns();
    return Station3D.setUser(u);
  }
  recorder?.add('gps', { lon, lat, acc: u.accuracy });
  ses.filter.gps({ t: nowS(), lon, lat, acc: u.accuracy || 30 });
  if (wasAway) lastPush = 0;
  navPush(false, performance.now() - taken < GPS_FRESH_MS);
  admitSigns();
}
function handOverSigns() {
  if (!ses?.filter || !pendingSigns.length) return;
  ses.waiting = [...(ses.waiting ?? []), ...pendingSigns.splice(0)];
  admitSigns();
}
function admitSigns() {
  const ask = rulesNow();
  if (!ask || !ses?.filter) return;
  const decision = pendingReadings(ask, ses.waiting ?? [], performance.now(), ses.signFix, ses.far);
  ses.waiting = decision.keep;
  ses.far = decision.far;
  for (const p of decision.take) applySign(p.text, p.at, decision.weight);
}
function navSign(text: string | null | undefined, at?: number): IndoorNavSign | null {
  const ask = rulesNow();
  if (!text || !ask) return null;
  const now = performance.now(),
    when = now - (at == null ? 0 : Date.now() - at);
  if (!ses?.open || !ses.filter || !indoor.sign) {
    pendingSigns = pendingReadings(ask, [...pendingSigns, { text, at: when }], now).keep;
    return null;
  }
  return applySign(text, when);
}
function applySign(text: string, at: number, weight?: number): IndoorNavSign | null {
  const ask = rulesNow();
  if (!ask || !ses?.filter || !indoor.sign) return null;
  const t = nowS(),
    answer = repeatSign(ask, ses.seenSigns ?? {}, indoor.sign.norm(text), t, at / 1000),
    r = indoor.sign.match(text, ses.model!);
  ses.seenSigns = answer.seen;
  if (answer.repeated) return Object.assign(r, { repeated: true });
  if (weight == null) recorder?.add('sign', { text, explain: r.explain });
  if (r.observations.length) {
    const match =
      weight == null ? r : { ...r, observations: r.observations.map((o) => ({ ...o, strength: o.strength * weight })) };
    indoor.sign.apply(ses.filter, match, t);
    navPush(false, weight == null);
  }
  return r;
}
export const INDOORNAV = {
  setUser: navSetUser,
  sign: navSign,
  startSensors,
  attach: navOpened,
  detach: () => closeSession(false),
  here: (o: { level: number; xy?: XY }) =>
    ses?.open &&
    ses.filter &&
    o &&
    (ses.filter.prior({ level: o.level, x: o.xy?.[0], y: o.xy?.[1], r: o.xy ? 15 : 60 }), navPush(false, true)),
  record: (): IndoorRecorder => (recorder = new indoor.loc!.Recorder({ key: ses?.key ?? null })),
  stopRecording: (): IndoorRecorder | null => ((r) => ((recorder = null), r))(recorder),
  exportLog: (r?: IndoorRecorder | null): Blob =>
    new Blob([JSON.stringify((r || recorder)!.toJSON())], { type: 'application/json' }),
  state: (): IndoorNavState => {
    expireSession();
    return {
      active: !!ses?.filter,
      open: !!ses?.open,
      live: !!ses?.live,
      away,
      key: ses?.key ?? null,
      sensors: ses?.sensors?.state ?? null,
      estimate: ses?.filter?.estimate() ?? null,
    };
  },
  _filter: (): IndoorFilter | null => {
    expireSession();
    return ses?.filter ?? null;
  },
};
window.addEventListener('scan:text', ((e: CustomEvent<ScanTextDetail>) => {
  if (e.detail?.text) navSign(e.detail.text, e.detail.at);
}) as EventListener);
const loadIndoor = () =>
  (indoorP ||= Promise.all([
    indoor.loc
      ? null
      : load(import.meta.url, () => import('./indoorloc.ts')).then((m) => {
          indoor.loc = m.INDOORLOC;
        }),
    indoor.sign
      ? null
      : load(import.meta.url, () => import('./signloc.ts')).then((m) => {
          indoor.sign = m.SIGNLOC;
        }),
  ])
    .then(() => {
      if (!indoor.nav) {
        indoor.nav = INDOORNAV;
        Station3D.on('open', navOpened);
        Station3D.on('close', INDOORNAV.detach);
        Station3D.on('opening', (o) => {
          if (ses?.open && o && ses.key !== o.key) closeSession(false);
        });
        document.addEventListener(
          'click',
          (e) => {
            const path = e.composedPath ? e.composedPath() : [e.target],
              has = (c: string) => path.some((n) => (n as Element)?.classList?.contains(c));
            if (ses?.open && ses.filter && !ses.sensors && has('stv') && !has('stv-close')) startSensors();
          },
          true,
        );
      }
      if (user !== undefined && recent(user)) INDOORNAV.setUser(user, userAt);
      if (lastOpen && svOpen()) INDOORNAV.attach(lastOpen);
    })
    .catch((e) => ((indoorP = null), console.warn(e.message))));
const loadView = (): Promise<typeof StationView> =>
  (svLoading ||= retryable(
    Promise.all([load(import.meta.url, () => import('./station-view.ts')), loadRules().catch(() => undefined)]).then(
      ([m]) => {
        const sv = (view = m.StationView);
        listeners.forEach(([name, fn]) => sv.on(name, fn as (detail: unknown) => void));
        sv.on('open', (info) => (lastOpen = isRailLayout(info.key) ? null : info) && !indoor.nav && loadIndoor());
        (['close', 'opening'] as const).forEach((ev) =>
          sv.on(ev, () => {
            lastOpen = null;
          }),
        );
        if (user !== undefined && recent(user)) sv.setUser(user);
        return sv;
      },
    ),
    () => {
      svLoading = null;
    },
  ));
function loadRenderer() {
  if (rendererP) return;
  if (navigator.onLine)
    try {
      const im = JSON.parse(document.querySelector('script[type="importmap"]')?.textContent || '{}').imports as
        | Record<string, string>
        | undefined;
      if (im?.three)
        [
          im.three,
          ...(im['three/addons/']
            ? [im['three/addons/'] + 'controls/OrbitControls.js', im['three/addons/'] + 'utils/BufferGeometryUtils.js']
            : []),
        ].forEach((href) => fetch(href, { mode: 'cors', credentials: 'same-origin' }).catch(() => {}));
    } catch {}
  rendererP = load(import.meta.url, () => import('./station3d-solid.ts')).catch(() => {
    rendererP = null;
  });
}
function failed(
  opts: Station3DOpenOptions,
  err: Station3DEventMap['error'] = { code: 'three', message: 'Check your connection, then try again.' },
) {
  if (wanted !== opts) return;
  wanted = null;
  if (err.code === 'updated') showToast(err.message, 8000, reloadAction());
  else showToast(err.code === 'none' ? 'There is no 3D view of this station.' : 'The 3D view could not be loaded.');
  for (const [name, fn] of listeners.slice())
    if (name === 'error')
      try {
        fn(err as never);
      } catch (e) {
        console.error(e);
      }
}
export const Station3D = {
  /** Has the router's file ready for the first route. stationRouter() stays null until a model is loaded: the trams on the map go by it. */
  fetchRouter: (): void => void fetchRouter().catch(() => {}),
  has(id: string | number): string | null {
    const index = window.STATION3D_INDEX;
    if (!index) return null;
    return index[String(id)] ?? index[uicOf(String(id)) ?? ''] ?? null;
  },
  open(opts: Station3DOpenOptions): void {
    wanted = opts;
    loadRenderer();
    loadView()
      .then((sv) => sv.ready().then(() => sv))
      .then(
        (sv) => {
          if (wanted !== opts) return;
          if (!svOpen() && opts.returnFocus?.closest('[inert]')) return void (wanted = null);
          if (!sv.has(opts.key)) return failed(opts, { code: 'none', message: 'There is no 3D view of this station.' });
          wanted = null;
          sv.open(opts);
          if (!isRailLayout(opts.key)) loadIndoor();
        },
        (e) =>
          failed(
            opts,
            ((note) => (note ? { code: 'updated' as const, message: note } : undefined))(
              reloadNote(e, 'to open the 3D view'),
            ),
          ),
      );
  },
  setUser: (u: Station3DUser | null | undefined): void => {
    [user, userAt] = [u || null, performance.now()];
    view?.setUser(u);
  },
  close: (): void => {
    if (((wanted = null), svOpen())) view!.close();
  },
  isOpen: (): boolean => wanted !== null || svOpen(),
  on: <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void): (() => void) => (
    listeners.push([name, fn as (detail: never) => void]),
    view && svLoading && view.on(name, fn),
    () => Station3D.off(name, fn)
  ),
  off: <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void): void =>
    ((i) => (i >= 0 && listeners.splice(i, 1), void view?.off(name, fn)))(
      listeners.findIndex(([n, f]) => n === name && f === fn),
    ),
  preload: (key?: string | null, withIndoor = true): Promise<boolean> => (
    withIndoor && loadIndoor(),
    loadRenderer(),
    loadView()
      .then((sv) => sv.ready().then(() => (key && sv.has(key) ? sv.preload(key) : false)))
      .catch(() => false)
  ),
  loadSolid,
  loadData: (key: string, low?: boolean): Promise<StationModel | null> =>
    !/^[a-z0-9-]+$/.test(String(key))
      ? Promise.resolve(null)
      : ((have) =>
          Promise.all([have() ? null : loadScript(`stations3d/${key}.js`, low), router ? null : loadRouter()]).then(
            () => (have() && router ? have()! : null),
            () => null,
          ))(() => window.STATION3D?.[key]),
};
