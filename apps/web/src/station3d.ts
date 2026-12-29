import { reloadAction, showToast } from './toast.ts';
import { load, reloadNote } from './lazy.ts';
import { sensorNeedsAsking } from './compass.ts';
import { isRailLayout } from './station-layout.ts';
import { loadRules } from './rules.ts';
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
  retainTimer?: number;
  live: boolean;
  fromKey?: string;
  pendingRoute?: StationRouteResult | null;
}
const scripts = new Map<string, Promise<void>>(),
  listeners: Heard[] = [],
  scans: ScanTextDetail[] = [],
  recentSigns = new Map<string, number>();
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
let lastGps: { u: Station3DUser; at: number; got: number } | null = null,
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
  RETAIN_MS = 10 * 60e3,
  FAR_M = 300,
  SIGN_REPEAT_MS = 15e3,
  PENDING_SIGN_MS = 120e3,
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
  if (!ses) return;
  [pushTimer, ses.retainTimer].forEach((t) => clearTimeout(t ?? undefined));
  if (!destroy)
    return (
      ([pushTimer, ses.open, ses.retainTimer] = [null, false, setTimeout(() => closeSession(true), RETAIN_MS)]),
      Station3D.setUser(lastGps?.u ?? null)
    );
  try {
    ses.sensors?.stop();
  } catch {}
  [pushTimer, ses, away] = [null, null, false];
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
  !ses?.filter || ses.sensors || !indoor.loc
    ? Promise.resolve(ses?.sensors?.state ?? null)
    : (ses.sensors = new indoor.loc.Sensors(ses.filter, {
        onRaw: (type, d) => {
          recorder?.add(type, d);
        },
        noGeo: true,
      })).start();
async function navOpened(info: Station3DEventMap['open']) {
  if (!info?.key || isRailLayout(info.key)) return void (info?.key && closeSession(true));
  if (ses?.key === info.key)
    return (
      clearTimeout(ses.retainTimer),
      (ses.open = true),
      !ses.filter ? void (ses.pendingRoute = info.route) : (journeyPrior(info.route), navPush())
    );
  closeSession(true);
  if (!indoor.loc) return;
  const mine: NavSession = (ses = { key: info.key, model: null, filter: null, sensors: null, open: true, live: false });
  const model = await indoor.loc.load(info.key, undefined, Station3D.loadData);
  if (ses !== mine || !model) return void (ses === mine && (ses = null));
  const pending = mine.pendingRoute;
  Object.assign(mine, { model, filter: new indoor.loc.Filter(model).on(() => navPush()), pendingRoute: null });
  if (lastGps && performance.now() - lastGps.at < GPS_FRESH_MS) navSetUser(lastGps.u, lastGps.at, true);
  journeyPrior(pending || info.route);
  for (const p of pendingSigns.splice(0)) if (Date.now() - p.at < PENDING_SIGN_MS) navSign(p.text);
  if (!sensorNeedsAsking('motion') && !sensorNeedsAsking('orientation')) startSensors();
}
function navSetUser(u: Station3DUser | null, at?: number, replay?: boolean) {
  if (at != null && !replay && lastGps && lastGps.got >= at) return;
  const got = at ?? performance.now(),
    taken = u?.at != null ? Math.min(got, performance.now() - Math.max(0, Date.now() - u.at)) : got;
  if (u?.ll && !replay) lastGps = { u, at: taken, got };
  if (!ses?.filter || !u?.ll) return void (!(ses?.open && ses.filter) && Station3D.setUser(u));
  const [lon, lat] = u.ll,
    [x, y] = ses.model!.fromLngLat(lon, lat),
    wasAway = away;
  if ((away = outside(ses.model!, x, y) - (u.accuracy || 0) > FAR_M)) return Station3D.setUser(u);
  if (!ses.open) Station3D.setUser(u);
  recorder?.add('gps', { lon, lat, acc: u.accuracy });
  ses.filter.gps({ t: nowS(), lon, lat, acc: u.accuracy || 30 });
  if (wasAway) lastPush = 0;
  navPush(false, performance.now() - taken < GPS_FRESH_MS);
}
function navSign(text: string | null | undefined, at?: number): IndoorNavSign | null {
  if (!text) return null;
  if (!ses?.filter || !indoor.sign)
    return (
      (pendingSigns = pendingSigns
        .filter((p) => Date.now() - p.at < PENDING_SIGN_MS)
        .concat({ text, at: at || Date.now() })
        .slice(-5)),
      null
    );
  const key = indoor.sign.norm(text),
    t = performance.now(),
    r = indoor.sign.match(text, ses.model!);
  for (const [k, seenAt] of recentSigns) if (t - seenAt > SIGN_REPEAT_MS) recentSigns.delete(k);
  if (recentSigns.has(key)) return Object.assign(r, { repeated: true });
  recentSigns.set(key, t);
  recorder?.add('sign', { text, explain: r.explain });
  if (r.observations.length) indoor.sign.apply(ses.filter, r, nowS()), navPush(false, true);
  return r;
}
export const INDOORNAV = {
  setUser: navSetUser,
  sign: navSign,
  startSensors,
  attach: navOpened,
  here: (o: { level: number; xy?: XY }) =>
    ses?.filter &&
    o &&
    (ses.filter.prior({ level: o.level, x: o.xy?.[0], y: o.xy?.[1], r: o.xy ? 15 : 60 }), navPush(false, true)),
  record: (): IndoorRecorder => (recorder = new indoor.loc!.Recorder({ key: ses?.key ?? null })),
  stopRecording: (): IndoorRecorder | null => ((r) => ((recorder = null), r))(recorder),
  exportLog: (r?: IndoorRecorder | null): Blob =>
    new Blob([JSON.stringify((r || recorder)!.toJSON())], { type: 'application/json' }),
  state: (): IndoorNavState => ({
    active: !!ses?.filter,
    open: !!ses?.open,
    live: !!ses?.live,
    away,
    key: ses?.key ?? null,
    sensors: ses?.sensors?.state ?? null,
    estimate: ses?.filter?.estimate() ?? null,
  }),
  _filter: (): IndoorFilter | null => ses?.filter ?? null,
};
window.addEventListener('scan:text', ((e: CustomEvent<ScanTextDetail>) => {
  if (e.detail?.text)
    indoor.nav
      ? navSign(e.detail.text, e.detail.at)
      : scans.push({ text: e.detail.text, at: e.detail.at || Date.now() });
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
        Station3D.on('close', () => closeSession(false));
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
      scans.splice(0).forEach((s) => navSign(s.text, s.at));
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
  has: (uic: string | number): string | null => window.STATION3D_INDEX?.[String(uic)] || null,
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
