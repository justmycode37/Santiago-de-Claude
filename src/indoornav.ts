// Indoor position for the 3D station view: ties indoorloc.ts (the filter and the phone's sensors) and signloc.ts
// (signs read by Scan) to the station view (station-view.ts). Loaded by index.html; does nothing until a station is opened in 3D.
//
//   - When Station3D opens a station, the station's model is loaded and an indoor Filter starts. If the route starts
//     on a platform (you just got off a train there) and GPS does not say you are elsewhere, it starts there too.
//   - GPS fixes go through INDOORNAV.setUser(...) instead of Station3D.setUser(...): near the station they are evidence
//     for the filter (weak indoors), and the filter's estimate is what the viewer shows, with its floor. Fixes far
//     from the station go to the viewer unchanged (it then says you are not there).
//   - The phone's motion sensors (steps, heading) and, in a native wrapper, the barometer start with the view on
//     Android; on iOS with the first tap in the view (the user gesture iOS needs to ask for motion access).
//   - The station session outlives the 3D view by 10 minutes: close it, read a sign with Scan, open it again, and
//     the sign has counted and the steps in between too. Text that Scan reads ('scan:text' events from
//     stopvision.ts) is matched against the station: a platform sign with its sector letter, an exit, a named
//     underpass or hall, a shop.
//   - INDOORNAV.record() / stopRecording() keep a raw sensor log for tuning (export with .exportLog()).
//
// INDOORNAV.state() → { active, open, away, key, sensors, estimate } for a debug panel.
import { isRailLayout } from './station-layout.ts';
import { Station3D } from './station3d.ts';
import { INDOORLOC } from './indoorloc.ts';
import { SIGNLOC } from './signloc.ts';
import type { IndoorEstimate, IndoorFilter, IndoorModel, IndoorRecorder, IndoorSensorState, IndoorSensors } from './indoorloc.ts';
import type { SignLocMatch } from './signloc.ts';
import type { StationRouteResult } from './station-route.ts';
import type { Station3DEventMap, Station3DUser } from './station3d.ts';

/** `INDOORNAV.state()`. */
export interface IndoorNavState {
  active: boolean; open: boolean; away: boolean; key: string | null;
  /** Something says the traveller is really there (a recent GPS fix near the station, a sign, "I am here"): only then is a position shown. */
  live: boolean;
  sensors: IndoorSensorState | null;
  estimate: IndoorEstimate | null;
}
/** `INDOORNAV.sign()`: what the sign matched. `repeated`: the same text within 15 s, not counted again. */
export interface IndoorNavSign extends SignLocMatch { repeated?: boolean }

const PUSH_MS = 250;          // at most 4 updates a second to the viewer
const RETAIN_MS = 10 * 60e3;  // a closed station's session stays this long (Scan, a quick look at the map)
const FAR_M = 300;            // a fix this far outside the model: not at this station
const SIGN_REPEAT_MS = 15e3;  // the same text read again within this time is the same sign

/** A station's session. model and filter are set together, once the model has loaded. */
interface Session {
  key: string;
  model: IndoorModel | null;
  filter: IndoorFilter | null;
  sensors: IndoorSensors | null;
  open: boolean;
  closedAt: number | null;
  retainTimer?: number;
  live: boolean;
  /** The start of the journey that was last taken as a prior ("uic:ref"). */
  fromKey?: string;
  /** The route of an opening that came while the model was loading. */
  pendingRoute?: StationRouteResult | null;
}
/** The last GPS fix of the page. at: when it was taken, got: when it came (performance.now()). */
interface LastGps { u: Station3DUser; at: number; got: number; heading: number | null | undefined }
let ses: Session | null = null;               // { key, model, filter, sensors, open, closedAt, retainTimer, live }
let recorder: IndoorRecorder | null = null, lastGps: LastGps | null = null, away = false;
let lastPush = 0, pushTimer: number | null = null;
const recentSigns = new Map<string, number>();
const PENDING_SIGN_MS = 120e3; // a sign read before a station is open still counts when it opens within this time
let pendingSigns: { text: string; at: number }[] = [];          // [{ text, at }] (at: Date.now() of the reading)

/** The motion and orientation events' constructors: on iOS, access must be asked for. */
type AskPermission = (typeof DeviceMotionEvent | typeof DeviceOrientationEvent) & { requestPermission?: () => Promise<string> };
/** hook(), which remembers that it has run. */
type Hook = { (): void; done?: boolean };

const S3 = () => Station3D;
const nowS = () => performance.now() / 1000;

// metres a local point lies outside the model's bounding box (0 inside)
function outside(model: IndoorModel, x: number, y: number) {
  const b = model.raw.bbox;
  if (!b) return 0;
  return Math.hypot(Math.max(b[0] - x, 0, x - b[2]), Math.max(b[1] - y, 0, y - b[3]));
}

// the estimate → the viewer (only while it shows this station and GPS does not say we are elsewhere), and only
// once something says the traveller is really here: a recent GPS fix near the station, a sign that matched, or
// their own "I am here". The journey's start alone (a trip that may be tomorrow) seeds the filter but shows no dot.
const GPS_FRESH_MS = 60e3;
function push() {
  if (!ses || !ses.filter || !ses.open || !ses.live || away || !S3()) return;
  const go = () => {
    lastPush = performance.now(); pushTimer = null;
    if (!ses || !ses.filter || !ses.open || !ses.live || away) return;
    const e = ses.filter.estimate();
    if (!e || e.state !== 'tracking') return;
    // a hesitant estimate shows as a wide circle: the floor is said only when one floor clearly wins
    const acc = Math.max(3, e.sigma * (e.confident ? 1.5 : 2.5));
    const heading = ses.sensors && ses.sensors.heading != null ? ses.sensors.heading : lastGps && lastGps.heading;
    // with what the filter thinks of every floor: the station view shows it
    S3().setUser({ xy: [e.x, e.y], level: e.levelProb > 0.6 ? e.level : undefined, levelSure: e.confident, accuracy: acc, heading,
      levelProbs: e.levelProbs, levelProb: e.levelProb });
  };
  const wait = PUSH_MS - (performance.now() - lastPush);
  if (wait <= 0) go();
  else if (!pushTimer) pushTimer = setTimeout(go, wait);
}

function end() {
  if (!ses) return;
  if (ses.sensors) { try { ses.sensors.stop(); } catch (e) {} }
  clearTimeout(ses.retainTimer);
  ses = null;
  away = false;
  clearTimeout(pushTimer); pushTimer = null;
}

// the journey: a route that starts on a platform means you are standing on it (unless GPS says otherwise)
function journeyPrior(route: StationRouteResult | null | undefined) {
  if (!ses || !ses.filter || away || !route || !route.fromStop || !route.points || !route.points.length) return;
  const k = route.fromStop.uic + ':' + route.fromStop.ref;
  if (k === ses.fromKey) return;       // the same start as before: we have moved on from it since
  ses.fromKey = k;
  const est = ses.filter.estimate();
  const [x, y, level] = route.points[0];
  const li = ses.model!.floorOf(level);
  // a sure estimate elsewhere wins over a new route's start (the traveller may plan ahead); otherwise start there
  if (est.state === 'tracking' && est.confident && (est.li !== li || Math.hypot(est.x - x, est.y - y) > 80)) return;
  ses.filter.prior({ x, y, r: 60, li });
}

async function opened(info: Station3DEventMap['open']) {
  if (!info || !info.key || !INDOORLOC) return;
  if (isRailLayout(info.key)) { end(); return; }
  if (ses && ses.key === info.key) {          // the same station again: carry on (a new journey start counts)
    clearTimeout(ses.retainTimer); ses.open = true; ses.closedAt = null;
    if (ses.filter) { journeyPrior(info.route); push(); } else ses.pendingRoute = info.route;
    return;
  }
  end();
  const mine: Session = (ses = { key: info.key, model: null, filter: null, sensors: null, open: true, closedAt: null, live: false });
  const model = await INDOORLOC.load(info.key, undefined, Station3D.loadData);
  if (ses !== mine || !model) { if (ses === mine) ses = null; return; }
  mine.model = model;
  mine.filter = new INDOORLOC.Filter(model);
  mine.filter.on(push);
  const fresh = lastGps && performance.now() - lastGps.at < GPS_FRESH_MS ? lastGps : null;
  if (fresh) setUser(fresh.u, true, fresh.at);  // what GPS knows now (also decides whether we are here at all)
  journeyPrior(mine.pendingRoute || info.route);
  mine.pendingRoute = null;
  // signs Scan read before the station was open (even before this script loaded): recent ones count now
  const keep = pendingSigns.filter((p) => Date.now() - p.at < PENDING_SIGN_MS);
  pendingSigns = [];
  for (const p of keep) sign(p.text);
  // no permission to ask (Android, desktop): start the sensors now; iOS asks on the first tap in the view
  const D: AskPermission = window.DeviceMotionEvent, O: AskPermission = window.DeviceOrientationEvent;
  if (!(D && typeof D.requestPermission === 'function') && !(O && typeof O.requestPermission === 'function')) startSensors();
}

function closed() {
  if (!ses) return;
  ses.open = false; ses.closedAt = performance.now();
  clearTimeout(pushTimer); pushTimer = null;
  clearTimeout(ses.retainTimer);
  ses.retainTimer = setTimeout(end, RETAIN_MS);
  // the viewer keeps the last position for its next opening: give it back the plain GPS fix (not this station's
  // local coordinates, which would be wrong in another station)
  if (S3()) S3().setUser(lastGps ? lastGps.u : null);
}

// the traveller says where they are: { level } (a floor), and maybe { xy } (a tap on the model, or "I'm here")
function here(o: { level: number; xy?: XY }) {
  if (!ses || !ses.filter || !o) return;
  ses.filter.prior({ level: o.level, x: o.xy && o.xy[0], y: o.xy && o.xy[1], r: o.xy ? 15 : 60 });
  ses.live = true;
  push();
}

// called from a tap on iOS: motion + orientation permission (GPS is fed by the app)
/** Motion and orientation (on iOS from a tap: it asks for access). Nothing when no station is open or they run already. */
function startSensors() {
  if (!ses || !ses.filter || ses.sensors) return Promise.resolve(ses && ses.sensors && ses.sensors.state);
  ses.sensors = new INDOORLOC.Sensors(ses.filter, { onRaw: (type, d) => { if (recorder) recorder.add(type, d); }, noGeo: true });
  return ses.sensors.start();
}

// GPS from the app (same argument as Station3D.setUser: { ll, accuracy, heading }). at: when the fix came
// (performance.now()), for a fix kept and handed on later (the stand-in Station3D in station3d.ts); an older fix than the
// one already here is dropped, so the position never steps back
function setUser(u: Station3DUser | null, replay?: boolean, at?: number) {
  if (!(hook as Hook).done) hook();   // the viewer may load after the page (lazy loading): hook in as soon as it is there
  if (at != null && !replay && lastGps && lastGps.got >= at) return;
  const got = at != null ? at : performance.now();
  // when the fix was taken (u.at, ms since 1970, from the page): a cached fix can arrive minutes old
  const taken = u && u.at != null ? Math.min(got, performance.now() - Math.max(0, Date.now() - u.at)) : got;
  if (u && u.ll && !replay) lastGps = { u, at: taken, got, heading: u.heading };
  if (!ses || !ses.filter || !u || !u.ll) { if (S3() && !(ses && ses.open && ses.filter)) S3().setUser(u); return; }
  const [x, y] = ses.model!.fromLngLat(u.ll[0], u.ll[1]);
  const wasAway = away;
  away = outside(ses.model!, x, y) - (u.accuracy || 0) > FAR_M;
  if (away || !ses.open) { if (S3()) S3().setUser(u); } // not here (the viewer says so), or the viewer is closed
  if (away) return;
  if (recorder) recorder.add('gps', { lon: u.ll[0], lat: u.ll[1], acc: u.accuracy });
  if (performance.now() - taken < GPS_FRESH_MS) ses.live = true;  // near, and recent
  ses.filter.gps({ t: nowS(), lon: u.ll[0], lat: u.ll[1], acc: u.accuracy || 30 });
  if (wasAway) lastPush = 0;
  push();
}

// a sign read by Scan (or typed in) → evidence; the same text again within 15 s is the same sign
function sign(text: string | null | undefined, at?: number): IndoorNavSign | null {
  if (!text) return null;
  if (!ses || !ses.filter || !SIGNLOC) {
    pendingSigns = pendingSigns.filter((p) => Date.now() - p.at < PENDING_SIGN_MS).concat([{ text, at: at || Date.now() }]).slice(-5);
    return null;
  }
  const key = SIGNLOC.norm(text);
  const t = performance.now();
  for (const [k, at] of recentSigns) if (t - at > SIGN_REPEAT_MS) recentSigns.delete(k);
  const r = SIGNLOC.match(text, ses.model!);
  if (recentSigns.has(key)) return Object.assign(r, { repeated: true });
  recentSigns.set(key, t);
  if (recorder) recorder.add('sign', { text, explain: r.explain });
  if (r.observations.length) { SIGNLOC.apply(ses.filter, r, nowS()); ses.live = true; push(); }
  return r;
}

function hook() {
  const s3 = S3();
  if (!s3 || (hook as Hook).done) return;
  (hook as Hook).done = true;
  s3.on('open', opened);
  s3.on('close', closed);
  // another station replaces the one showing (no 'close' then): that session ends its showing now, so neither its
  // estimate nor its local coordinates reach the next station
  s3.on('opening', (o) => { if (ses && ses.open && o && ses.key !== o.key) closed(); });
}
// iOS: motion access may only be asked from a tap. The first tap while a station is open is that tap (the
// viewer's own compass request, for its heading, comes from a tap too, so the traveller sees one prompt).
// Only a tap inside the 3D view counts, and not its close button.
document.addEventListener('click', (e) => {
  if (!ses || !ses.open || !ses.filter || ses.sensors) return;
  const path = e.composedPath ? e.composedPath() : [e.target];
  const has = (cls: string) => path.some((n) => n && (n as Element).classList && (n as Element).classList.contains(cls));
  if (has('stv') && !has('stv-close')) startSensors();   // station-view.ts's view
}, true);
window.addEventListener('scan:text', (e) => sign(e.detail && e.detail.text, e.detail && e.detail.at));
hook();

export const INDOORNAV = {
  /**
   * GPS from the page, as for `Station3D.setUser`: goes through the indoor filter while a station is open in 3D.
   * `at` (performance.now()) is for a fix handed on later: it is dropped if a newer one is already there.
   */
  setUser: (u: Station3DUser | null, at?: number): void => setUser(u, false, at), sign: (text: string): IndoorNavSign | null => sign(text), startSensors,
  // a viewer that was already opening when this script arrived (a late load): start with that opening
  attach: (info: Station3DEventMap['open']) => { hook(); return opened(info); },
  // the traveller says where they are (see here() above)
  here,
  /** A raw sensor log for tuning, from now on (from the console). */
  record: (): IndoorRecorder => { recorder = new INDOORLOC.Recorder({ key: ses && ses.key }); return recorder; },
  stopRecording: (): IndoorRecorder | null => { const r = recorder; recorder = null; return r; },
  /** The recording as a JSON file (an `IndoorLog`). Without `r`: the one that is running. */
  exportLog: (r?: IndoorRecorder | null): Blob => new Blob([JSON.stringify((r || recorder)!.toJSON())], { type: 'application/json' }),
  state: (): IndoorNavState => ({ active: !!(ses && ses.filter), open: !!(ses && ses.open), live: !!(ses && ses.live), away, key: ses && ses.key,
    sensors: ses && ses.sensors && ses.sensors.state, estimate: ses && ses.filter && ses.filter.estimate() }),
  /** Development: the filter of the station that is open. */
  _filter: (): IndoorFilter | null => ses && ses.filter,
};
