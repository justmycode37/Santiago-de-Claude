// Live geolocation handling, GPS filtering, accuracy halo, heading beam, and permission recovery.
import * as maplibregl from 'maplibre-gl';
import { CH_BOUNDS, LAST_LOCATION_KEY, map } from './map.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { destMarker, inputs, startMarker } from './search.ts';
import { scheduleProgress } from './live-line.ts';
import { YOU_MS, journey } from './state.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { SLOTS } from '../extensions/slots.ts';
import { GpsFilter, type Fix } from '../gps-filter.ts';
import { angDiff, askSensor, compassNow, courseOf, onCompass, sensorNeedsAsking, setCompassPlace, type Course, type CourseNeed } from '../compass.ts';
import { flagKey } from '../store.ts';
import { metresPerPixel, offset } from '../geo.ts';
import { mk } from '../dom.ts';
interface PositionFix {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: number | null; heading?: number | null }; timestamp: number; simulated?: boolean;
}
type FixListener = (fix: Fix, recent: readonly Fix[], taken: boolean) => void;
const accEl = mk('div', 'user-accuracy'), dotEl = mk('div', 'user-dot'), beam = mk('div', 'user-beam');
dotEl.setAttribute('aria-hidden', 'true');
const accMarker = new maplibregl.Marker({ element: accEl }), filter = new GpsFilter(), fixListeners = new Set<FixListener>();
export const userMarker = new maplibregl.Marker({ element: dotEl });
export let userLngLat: LngLat | null = null, userAccuracy = 0;
const FRESH_MS = 90000, WAIT_MS = 5000, CHAIN_MS = 2000, COURSE_FRESH = 20000, DENIED = flagKey('compassDenied');
const COURSE: CourseNeed = { withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1 }, WALK_COURSE = { spread: 45, ageMs: 10000 };
const S = {
  lastFixAt: 0, raw: null as Fix | null, taken: null as Fix | null, lastSimulated: false, centeredOnUser: false,
  fixLog: [] as Fix[], waiting: [] as (() => void)[], failed: false, waitedOut: 0, outside: false,
  lastSavedAt: 0, simulating: false, lastRealPos: null as PositionFix | null, newestAt: 0,
  permDenied: false, settingsOpened: false, silentProbe: false,
  course: null as Course | null, anchor: null as Fix | null, where: null as (() => LngLat | null) | null,
  frame: 0, staleTimer: undefined as ReturnType<typeof setTimeout> | undefined, asking: null as Promise<boolean> | null,
};
export const takenFix = () => S.taken, viewChosen = () => { S.centeredOnUser = true; }, viewChosenYet = () => S.centeredOnUser;
export const fixAge = () => (S.lastFixAt ? Date.now() - S.lastFixAt : Infinity), fixTime = () => S.lastFixAt;
/** Where you are now, however coarse, for what starts at "Your location"; null once the last fix is too old to say (`userLngLat` stays). */
export const hereNow = (): LngLat | null => (S.simulating || fixAge() < FRESH_MS ? userLngLat : null);
/** Where you are for a plan once no new fix came: up to 15 min old, better than the map's centre. */
export const hereLately = (): LngLat | null => hereNow() || (!S.outside && fixAge() < YOU_MS ? userLngLat : null);
export const gpsOn = () => !!userLngLat && fixAge() < FRESH_MS && (S.taken ? S.taken.acc : userAccuracy) < 400;
export const recentFixList = () => S.fixLog.slice(), isOutside = () => S.outside;
/** In place of an old position one is waited for each time, but once for what one tap starts; the first of all is waited for once (its prompt may stay open). */
export const fixComing = () => !hereNow() && !S.failed && !S.outside
  && (userLngLat ? Date.now() - S.waitedOut > CHAIN_MS : !S.waitedOut && !!window.EARLY_GEO?.started);
export const inSwitzerland = ([lng, lat]: LngLat) => lng >= CH_BOUNDS[0][0] && lng <= CH_BOUNDS[1][0] && lat >= CH_BOUNDS[0][1] && lat <= CH_BOUNDS[1][1];
export const onFix = (fn: FixListener): (() => void) => (fixListeners.add(fn), () => { fixListeners.delete(fn); });
const finite = (x: number | null | undefined): x is number => x != null && Number.isFinite(x);
const freshCourse = (): Course | null => (S.course && Date.now() - S.course.at < COURSE_FRESH ? S.course : null);
const compassHeading = () => ((c) => (c && c.spread <= 45 ? { deg: c.deg, spread: c.spread } : null))(compassNow());
export function headingFor(onRide: boolean): { deg: number; spread: number } | null {
  const k = freshCourse(), c = compassHeading();
  if (onRide || !c || !k) return onRide ? k : c || k;
  const d = angDiff(k.deg, c.deg), wc = 1 / (c.spread * c.spread), wk = 1 / (k.spread * k.spread);
  return Math.abs(d) > 60 ? c : { deg: (c.deg + (d * wk) / (wc + wk) + 360) % 360, spread: Math.min(c.spread, k.spread) };
}
function screenAngle(deg: number) {
  const flat = deg - map.getBearing(), at = S.where?.();
  if (!at || map.getPitch() < 1) return flat;
  const r = (deg * Math.PI) / 180, a = map.project(at), b = map.project(offset(at, 20 * Math.sin(r), 20 * Math.cos(r)));
  return Math.hypot(b.x - a.x, b.y - a.y) < 1 ? flat : (Math.atan2(b.x - a.x, a.y - b.y) * 180) / Math.PI;
}
function drawBeam() {
  const c = compassHeading(), src = c || freshCourse();
  S.frame = 0;
  beam.classList.toggle('on', !!src);
  clearTimeout(S.staleTimer);
  if (!src) return;
  beam.style.transform = `rotate(${screenAngle(src.deg).toFixed(1)}deg)`;
  beam.style.setProperty('--s', `${src.spread.toFixed(1)}deg`);
  beam.style.setProperty('--a', Math.min(1, 0.45 + 15 / src.spread).toFixed(2));
  if (!c) S.staleTimer = setTimeout(drawBeam, 1000);
}
const redrawBeam = () => { if (!S.frame) S.frame = requestAnimationFrame(drawBeam); };
export const walkCourse = (fixAt: number): number | null =>
  (S.course && fixAt - S.course.at <= WALK_COURSE.ageMs && S.course.at <= fixAt + 1000 && S.course.spread <= WALK_COURSE.spread ? S.course.deg : null);
function noteFix(fix: Fix, _recent: readonly Fix[], taken: boolean) {
  setCompassPlace(fix.ll[0]);
  if (!taken || (S.course && fix.t < S.course.at)) return;
  const before = S.course, good = fix.acc <= COURSE.maxAcc ? fix : null, slow = finite(fix.speed) && fix.speed < 0.5;
  const k = slow ? null : courseOf(S.anchor ? [S.anchor, fix] : [fix], COURSE);
  if (slow || k) Object.assign(S, { course: k, anchor: good });
  else if (good && (!S.anchor || fix.t - S.anchor.t > COURSE.withinMs || fix.t <= S.anchor.t)) S.anchor = good;
  if (S.course !== before) redrawBeam();
}
export function askForCompass(explicit: boolean): Promise<boolean> {
  if (!sensorNeedsAsking('orientation')) return Promise.resolve(!!window.DeviceOrientationEvent);
  if (compassNow()) return Promise.resolve(true);
  const off = () => (explicit && showToast('Compass access is off, so the map cannot show which way you face.', 6000), false);
  if (S.asking) return explicit ? S.asking.then((ok) => ok || off()) : S.asking;
  if (DENIED.get() && !explicit) return Promise.resolve(false);
  return (S.asking = askSensor('orientation').then((s) => (DENIED.set(s !== 'granted'), s === 'granted' || off()), off).finally(() => { S.asking = null; }));
}
export function startHeading(dot: HTMLElement, at: () => LngLat | null) {
  S.where = at;
  onFix(noteFix);
  dot.append(beam);
  (['rotate', 'pitch'] as const).forEach((ev) => map.on(ev, redrawBeam));
  if (!window.DeviceOrientationEvent) return;
  onCompass((e, read) => (!e || read) && redrawBeam());
  if (!sensorNeedsAsking('orientation')) return;
  askSensor('orientation').catch(() => {});
  document.addEventListener('click', (e) => ((t, onDot) => (onDot || !t.closest?.('input, textarea, select, [contenteditable]')) && (onDot || dot.isConnected)
    && void askForCompass(onDot))(e.target as Element, !!(e.target as Element).closest?.('.user-dot')), true);
}
function updateAccuracy() {
  if (!S.raw) return;
  const d = Math.min((2 * S.raw.acc) / metresPerPixel(S.raw.ll[1], map.getZoom()), 4000);
  Object.assign(accEl.style, { transition: map.isZooming() ? 'none' : '', width: `${d}px`, height: `${d}px`, display: d < 40 ? 'none' : '' });
}
const located = () => S.waiting.splice(0).forEach((fn) => fn());
const waitedOut = () => { if (!hereNow()) S.waitedOut = Date.now(); };
/** Asks for a new position, a still phone may send none by itself: a precise one, and a coarse one (indoors) once that failed or half of `ms` is over. */
function askAgain(ms: number) {
  let open = 1, coarse = false;
  const ask = (enableHighAccuracy: boolean, maximumAge: number, timeout: number) => navigator.geolocation?.getCurrentPosition(onPosition, lost, { enableHighAccuracy, maximumAge, timeout });
  const askCoarse = () => { if (!coarse && !hereNow()) ((coarse = true), open++, ask(false, 60000, ms / 2)); };
  const lost = (e: GeolocationPositionError) => {
    if (e.code === 1) onPositionError(e);
    else askCoarse();
    if (--open && e.code !== 1) return;
    coarse = true;
    waitedOut();
    located();
  };
  ask(true, 10000, ms);
  setTimeout(askCoarse, ms / 2);
}
/** Once `hereNow()` knows where you are, or none is coming within `ms`. */
export function whenLocated(ms = WAIT_MS): Promise<void> {
  if (hereNow() || S.failed || S.outside) return Promise.resolve();
  const there = new Promise<void>((ok) => (S.waiting.push(ok), setTimeout(() => (waitedOut(), ok()), ms)));
  if (userLngLat) askAgain(ms);
  return there;
}
/** Runs `go` at once, but where the position known is an old one: then after `whenLocated()`. */
export function onceHere(go: () => void) {
  if (!userLngLat || !fixComing()) return go();
  showToast('Finding where you are…', 2000);
  void whenLocated().then(go);
}
const restartWatch = () => void (typeof EARLY_GEO !== 'undefined' && EARLY_GEO.restart?.());
export function onPosition(pos: PositionFix) {
  const { longitude, latitude, accuracy, speed: v, heading: hd } = pos.coords, lngLat: LngLat = [longitude, latitude];
  if (!finite(longitude) || !finite(latitude) || !(accuracy >= 0)) return;
  if (!pos.simulated) {
    const dead = S.permDenied; // (a refusal ends the watch; this fix was asked for by itself, and allowed)
    Object.assign(S, { failed: false, permDenied: false, silentProbe: false, settingsOpened: false, lastRealPos: pos });
    if (dead) restartWatch();
    if (S.simulating) return;
  }
  const now = Date.now(), takenAt = pos.timestamp > now - 864e5 ? Math.min(pos.timestamp, now) : now;
  if (takenAt < S.newestAt) return;
  S.newestAt = takenAt;
  if (!inSwitzerland(lngLat)) return (!S.outside && showToast('You are outside Switzerland'), (S.outside = true), located());
  S.outside = false;
  S.raw = { ll: lngLat, acc: accuracy || 0, t: takenAt, simulated: !!pos.simulated, speed: finite(v) ? v : null, course: finite(hd) && hd >= 0 ? hd % 360 : null };
  S.fixLog = [...S.fixLog.filter((f) => f.t < takenAt && f.t > takenAt - 150000), S.raw];
  if (!!pos.simulated !== S.lastSimulated) ((S.lastSimulated = !!pos.simulated), filter.reset());
  const est = filter.update(S.raw);
  for (const fn of [...fixListeners]) try { fn(S.raw, S.fixLog, est.taken); } catch (e) { console.error(e); }
  accMarker.setLngLat(lngLat);
  if (!est.taken) return void (accMarker._map && updateAccuracy());
  [userLngLat, userAccuracy] = [est.ll, est.acc];
  Object.assign(S, { lastFixAt: takenAt, taken: S.raw });
  if (!pos.simulated && now - S.lastSavedAt > 30000) ((S.lastSavedAt = now), LAST_LOCATION_KEY.set(lngLat.map((x) => +x.toFixed(4)) as LngLat));
  userMarker.setLngLat(userLngLat);
  if (!userMarker._map) (accMarker.addTo(map), userMarker.addTo(map));
  updateAccuracy();
  inputs.from.placeholder = 'Your location';
  if (!S.centeredOnUser && !destMarker._map && !startMarker._map) ((S.centeredOnUser = true), map.jumpTo({ center: userLngLat, zoom: 15 }));
  if (journey.conn) scheduleProgress();
  if (hereNow()) ((S.waitedOut = 0), located()); // (a cached fix can be minutes old: a newer one is on its way)
}
const isIos = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const inApp = () => !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
export const blockedText = () => (inApp()
  ? 'Location is off for this app. Allow it in Android’s settings (Permissions › Location), then try again.'
  : isIos() ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
  : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.');
export const sayBlocked = () => showToast(blockedText(), 8000, inApp() ? appSettingsAction(() => { S.settingsOpened = true; }) : null);
export const recoverWatch = (silent = false) => void ((S.failed || S.permDenied)
  && (Object.assign(S, { failed: false, permDenied: false, silentProbe: silent }), restartWatch()));
export function onPositionError(err: GeolocationPositionError) {
  const wasSilent = S.silentProbe;
  Object.assign(S, { silentProbe: false, ...(err.code === 1 && { permDenied: true }) });
  if (userLngLat) return;
  S.failed = true;
  located();
  if (!wasSilent) err.code === 1 ? sayBlocked() : showToast('Your location could not be found.', 6000);
}
export function start() {
  map.on('zoom', updateAccuracy);
  map.on('movestart', (e) => (e as { originalEvent?: Event }).originalEvent && viewChosen());
  onFix((fix) => SLOTS.emit('position', fix));
  startHeading(dotEl, () => (userMarker._map ? (userMarker.getLngLat().toArray() as LngLat) : null));
  if (!window.isSecureContext) showToast('Open this page over HTTPS to use your location.', 8000);
  else if (!('geolocation' in navigator)) showToast('This browser does not support location.');
  else {
    setTimeout(() => EARLY_GEO.attach(onPosition, onPositionError), 0);
    document.addEventListener('visibilitychange', () => document.visibilityState === 'visible' && S.permDenied
      && (S.settingsOpened ? ((S.settingsOpened = false), recoverWatch(true))
        : navigator.permissions?.query?.({ name: 'geolocation' as PermissionName }).then((st) => st.state === 'granted' && S.permDenied && recoverWatch(true), () => {})));
  }
  WALK_PACE.attach({
    map, onFix,
    position: (pos) => (Object.assign(S, { simulating: true, centeredOnUser: true }), onPosition(pos)),
    restore: () => ((S.simulating = false), S.lastRealPos && (Object.assign(S, { lastFixAt: 0, newestAt: 0, raw: null, taken: null }), onPosition(S.lastRealPos))),
  });
}
