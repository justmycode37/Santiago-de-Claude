// Bridges indoorloc.ts (filter + sensors) and signloc.ts (OCR signs) to Station3D.
import { isRailLayout } from './station-layout.ts';
import { Station3D, type Station3DEventMap, type Station3DUser } from './station3d.ts';
import {
  INDOORLOC, type IndoorEstimate, type IndoorFilter, type IndoorModel,
  type IndoorRecorder, type IndoorSensorState, type IndoorSensors,
} from './indoorloc.ts';
import { SIGNLOC, type SignLocMatch } from './signloc.ts';
import { sensorNeedsAsking } from './compass.ts';
import type { StationRouteResult } from './station-route.ts';

export interface IndoorNavState {
  active: boolean;
  open: boolean;
  away: boolean;
  key: string | null;
  live: boolean;
  sensors: IndoorSensorState | null;
  estimate: IndoorEstimate | null;
}
export interface IndoorNavSign extends SignLocMatch { repeated?: boolean }
interface Session {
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

const PUSH_MS = 250, RETAIN_MS = 10 * 60e3, FAR_M = 300, SIGN_REPEAT_MS = 15e3, PENDING_SIGN_MS = 120e3, GPS_FRESH_MS = 60e3;
let ses: Session | null = null, recorder: IndoorRecorder | null = null, away = false, lastPush = 0, pushTimer: number | null = null;
let lastGps: { u: Station3DUser; at: number; got: number } | null = null, pendingSigns: { text: string; at: number }[] = [];
const recentSigns = new Map<string, number>();
const nowS = () => performance.now() / 1000;
const outside = ({ raw: { bbox: b } }: IndoorModel, x: number, y: number) =>
  b ? Math.hypot(Math.max(b[0] - x, 0, x - b[2]), Math.max(b[1] - y, 0, y - b[3])) : 0;
function push(due = false) {
  if (!ses?.filter || !ses.open || !ses.live || away) return;
  const wait = PUSH_MS - (performance.now() - lastPush);
  if (!due && wait > 0) return void (pushTimer ||= setTimeout(() => push(true), wait));
  [lastPush, pushTimer] = [performance.now(), null];
  const e = ses.filter.estimate();
  if (e.state !== 'tracking') return;
  Station3D.setUser({
    xy: [e.x, e.y],
    level: e.levelProb > 0.6 ? e.level : undefined,
    levelSure: e.confident,
    accuracy: Math.max(3, e.sigma * (e.confident ? 1.5 : 2.5)),
    heading: ses.sensors?.heading ?? lastGps?.u.heading,
    levelProbs: e.levelProbs,
    levelProb: e.levelProb,
  });
}
function closeSession(destroy: boolean) {
  if (!ses) return;
  clearTimeout(pushTimer ?? undefined);
  pushTimer = null;
  clearTimeout(ses.retainTimer);
  if (destroy) {
    try { ses.sensors?.stop(); } catch {}
    [ses, away] = [null, false];
    return;
  }
  ses.open = false;
  ses.retainTimer = setTimeout(() => closeSession(true), RETAIN_MS);
  Station3D.setUser(lastGps ? lastGps.u : null);
}
function journeyPrior(route: StationRouteResult | null | undefined) {
  if (!ses?.filter || away || !route?.fromStop || !route.points?.length) return;
  const k = `${route.fromStop.uic}:${route.fromStop.ref}`;
  if (k === ses.fromKey) return;
  ses.fromKey = k;
  const est = ses.filter.estimate(), [x, y, level] = route.points[0], li = ses.model!.floorOf(level);
  if (est.state === 'tracking' && est.confident && (est.li !== li || Math.hypot(est.x - x, est.y - y) > 80)) return;
  ses.filter.prior({ x, y, r: 60, li });
}
async function opened(info: Station3DEventMap['open']) {
  if (!info?.key) return;
  if (isRailLayout(info.key)) return closeSession(true);
  if (ses?.key === info.key) {
    clearTimeout(ses.retainTimer);
    ses.open = true;
    if (!ses.filter) return void (ses.pendingRoute = info.route);
    journeyPrior(info.route);
    return push();
  }
  closeSession(true);
  const mine: Session = (ses = { key: info.key, model: null, filter: null, sensors: null, open: true, live: false });
  const model = await INDOORLOC.load(info.key, undefined, Station3D.loadData);
  if (ses !== mine || !model) return void (ses === mine && (ses = null));
  Object.assign(mine, { model, filter: new INDOORLOC.Filter(model).on(() => push()) });
  if (lastGps && performance.now() - lastGps.at < GPS_FRESH_MS) setUser(lastGps.u, true, lastGps.at);
  journeyPrior(mine.pendingRoute || info.route);
  mine.pendingRoute = null;
  for (const p of pendingSigns.splice(0)) if (Date.now() - p.at < PENDING_SIGN_MS) sign(p.text);
  if (!sensorNeedsAsking('motion') && !sensorNeedsAsking('orientation')) startSensors();
}
function startSensors() {
  if (!ses?.filter || ses.sensors) return Promise.resolve(ses?.sensors?.state ?? null);
  ses.sensors = new INDOORLOC.Sensors(ses.filter, { onRaw: (type, d) => { recorder?.add(type, d); }, noGeo: true });
  return ses.sensors.start();
}
function setUser(u: Station3DUser | null, replay?: boolean, at?: number) {
  if (at != null && !replay && lastGps && lastGps.got >= at) return;
  const got = at ?? performance.now(), taken = u?.at != null ? Math.min(got, performance.now() - Math.max(0, Date.now() - u.at)) : got;
  if (u?.ll && !replay) lastGps = { u, at: taken, got };
  if (!ses?.filter || !u?.ll) return void (!(ses?.open && ses.filter) && Station3D.setUser(u));
  const [x, y] = ses.model!.fromLngLat(u.ll[0], u.ll[1]), wasAway = away;
  away = outside(ses.model!, x, y) - (u.accuracy || 0) > FAR_M;
  if (away || !ses.open) Station3D.setUser(u);
  if (away) return;
  recorder?.add('gps', { lon: u.ll[0], lat: u.ll[1], acc: u.accuracy });
  if (performance.now() - taken < GPS_FRESH_MS) ses.live = true;
  ses.filter.gps({ t: nowS(), lon: u.ll[0], lat: u.ll[1], acc: u.accuracy || 30 });
  if (wasAway) lastPush = 0;
  push();
}
function sign(text: string | null | undefined, at?: number): IndoorNavSign | null {
  if (!text) return null;
  if (!ses?.filter) {
    pendingSigns = pendingSigns.filter((p) => Date.now() - p.at < PENDING_SIGN_MS).concat({ text, at: at || Date.now() }).slice(-5);
    return null;
  }
  const key = SIGNLOC.norm(text), t = performance.now();
  for (const [k, seenAt] of recentSigns) if (t - seenAt > SIGN_REPEAT_MS) recentSigns.delete(k);
  const r = SIGNLOC.match(text, ses.model!);
  if (recentSigns.has(key)) return Object.assign(r, { repeated: true });
  recentSigns.set(key, t);
  recorder?.add('sign', { text, explain: r.explain });
  if (r.observations.length) {
    SIGNLOC.apply(ses.filter, r, nowS());
    ses.live = true;
    push();
  }
  return r;
}
Station3D.on('open', opened);
Station3D.on('close', () => closeSession(false));
Station3D.on('opening', (o) => { if (ses?.open && o && ses.key !== o.key) closeSession(false); });
document.addEventListener('click', (e) => {
  if (!ses?.open || !ses.filter || ses.sensors) return;
  const has = (c: string) => (e.composedPath ? e.composedPath() : [e.target]).some((n) => (n as Element)?.classList?.contains(c));
  if (has('stv') && !has('stv-close')) startSensors();
}, true);
window.addEventListener('scan:text', (e) => sign(e.detail?.text, e.detail?.at));
export const INDOORNAV = {
  setUser: (u: Station3DUser | null, at?: number): void => setUser(u, false, at),
  sign: (text: string): IndoorNavSign | null => sign(text),
  startSensors, attach: opened,
  here(o: { level: number; xy?: XY }) {
    if (!ses?.filter || !o) return;
    ses.filter.prior({ level: o.level, x: o.xy?.[0], y: o.xy?.[1], r: o.xy ? 15 : 60 });
    ses.live = true;
    push();
  },
  record: (): IndoorRecorder => (recorder = new INDOORLOC.Recorder({ key: ses?.key ?? null })),
  stopRecording(): IndoorRecorder | null {
    const r = recorder;
    recorder = null;
    return r;
  },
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
