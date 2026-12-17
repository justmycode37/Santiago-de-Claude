// Live geolocation handling, GPS filtering, accuracy halo, and location permission recovery.
import * as maplibregl from 'maplibre-gl';
import { CH_BOUNDS, LAST_LOCATION_KEY, map } from './map.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { destMarker, inputs, startMarker } from './search.ts';
import { scheduleProgress } from './live-line.ts';
import { journey } from './state.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { SLOTS } from '../extensions/slots.ts';
import { startHeading } from './heading.ts';
import { GpsFilter, type Fix } from '../gps-filter.ts';
import { metresPerPixel } from '../geo.ts';
import { mk } from '../dom.ts';

interface PositionFix {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: number | null; heading?: number | null };
  timestamp: number; simulated?: boolean;
}
type FixListener = (fix: Fix, recent: readonly Fix[]) => void;

const accEl = mk('div', 'user-accuracy'), dotEl = mk('div', 'user-dot');
dotEl.setAttribute('aria-hidden', 'true');
const accMarker = new maplibregl.Marker({ element: accEl });
export const userMarker = new maplibregl.Marker({ element: dotEl });
export let userLngLat: LngLat | null = null, userAccuracy = 0;

const filter = new GpsFilter(), fixListeners = new Set<FixListener>();
const S = {
  lastFixAt: 0, raw: null as Fix | null, taken: null as Fix | null, lastSimulated: false, centeredOnUser: false,
  fixLog: [] as Fix[], waiting: [] as (() => void)[], failed: false, waitedOut: false, outside: false,
  lastSavedAt: 0, simulating: false, lastRealPos: null as PositionFix | null, newestAt: 0,
  permDenied: false, settingsOpened: false, silentProbe: false,
};
export const takenFix = () => S.taken;
export const viewChosen = () => { S.centeredOnUser = true; };
export const viewChosenYet = () => S.centeredOnUser;
export const fixAge = () => (S.lastFixAt ? Date.now() - S.lastFixAt : Infinity);
export const fixTime = () => S.lastFixAt;
export const gpsOn = () => !!userLngLat && fixAge() < 90000 && (S.taken ? S.taken.acc : userAccuracy) < 400;
export const recentFixList = () => S.fixLog.slice();
export const isOutside = () => S.outside;
export const fixComing = () => !userLngLat && !S.failed && !S.outside && !S.waitedOut && !!window.EARLY_GEO?.started;
export const inSwitzerland = ([lng, lat]: LngLat) => lng >= CH_BOUNDS[0][0] && lng <= CH_BOUNDS[1][0] && lat >= CH_BOUNDS[0][1] && lat <= CH_BOUNDS[1][1];
export function onFix(fn: FixListener): () => void {
  fixListeners.add(fn);
  return () => { fixListeners.delete(fn); };
}

function updateAccuracy() {
  if (!S.raw) return;
  const d = Math.min((2 * S.raw.acc) / metresPerPixel(S.raw.ll[1], map.getZoom()), 4000);
  Object.assign(accEl.style, { transition: map.isZooming() ? 'none' : '', width: `${d}px`, height: `${d}px`, display: d < 40 ? 'none' : '' });
}
function located() {
  const w = S.waiting;
  S.waiting = [];
  for (const fn of w) fn();
}
export function whenLocated(ms: number): Promise<void> {
  if (userLngLat || S.failed || S.outside) return Promise.resolve();
  return new Promise((ok) => {
    S.waiting.push(ok);
    setTimeout(() => {
      if (!userLngLat) S.waitedOut = true;
      ok();
    }, ms);
  });
}

export function onPosition(pos: PositionFix) {
  const lngLat: LngLat = [pos.coords.longitude, pos.coords.latitude];
  if (!Number.isFinite(lngLat[0]) || !Number.isFinite(lngLat[1]) || !(pos.coords.accuracy >= 0)) return;
  if (!pos.simulated) {
    Object.assign(S, { failed: false, permDenied: false, silentProbe: false, settingsOpened: false, lastRealPos: pos });
    if (S.simulating) return;
  }
  const now = Date.now(), takenAt = pos.timestamp > now - 864e5 ? Math.min(pos.timestamp, now) : now;
  if (takenAt < S.newestAt) return;
  S.newestAt = takenAt;
  if (!inSwitzerland(lngLat)) {
    if (!S.outside) showToast('You are outside Switzerland');
    S.outside = true;
    return located();
  }
  S.outside = false;
  const { heading: hd, speed: v, accuracy } = pos.coords;
  S.raw = {
    ll: lngLat, acc: accuracy || 0, t: takenAt, simulated: !!pos.simulated,
    speed: v != null && Number.isFinite(v) ? v : null, course: hd != null && Number.isFinite(hd) && hd >= 0 ? hd % 360 : null,
  };
  S.fixLog = S.fixLog.filter((f) => f.t < takenAt && f.t > takenAt - 150000);
  S.fixLog.push(S.raw);
  for (const fn of [...fixListeners]) {
    try { fn(S.raw, S.fixLog); } catch (e) { console.error(e); }
  }
  if (!!pos.simulated !== S.lastSimulated) {
    S.lastSimulated = !!pos.simulated;
    filter.reset();
  }
  accMarker.setLngLat(lngLat);
  const est = filter.update(S.raw);
  if (!est.taken) return void (accMarker._map && updateAccuracy());
  userLngLat = est.ll;
  userAccuracy = est.acc;
  Object.assign(S, { lastFixAt: takenAt, taken: S.raw });
  if (!pos.simulated && now - S.lastSavedAt > 30000) {
    S.lastSavedAt = now;
    LAST_LOCATION_KEY.set(lngLat.map((x) => +x.toFixed(4)) as LngLat);
  }
  userMarker.setLngLat(userLngLat);
  if (!userMarker._map) {
    accMarker.addTo(map);
    userMarker.addTo(map);
  }
  updateAccuracy();
  inputs.from.placeholder = 'Your location';
  if (!S.centeredOnUser && !destMarker._map && !startMarker._map) {
    S.centeredOnUser = true;
    map.jumpTo({ center: userLngLat, zoom: 15 });
  }
  if (journey.conn) scheduleProgress();
  located();
}

const isIos = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const inApp = () => !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
export const blockedText = () => (inApp()
  ? 'Location is off for this app. Allow it in Android’s settings (Permissions › Location), then try again.'
  : isIos() ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
  : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.');
export const sayBlocked = () => showToast(blockedText(), 8000, inApp() ? appSettingsAction(() => { S.settingsOpened = true; }) : null);

export function recoverWatch(silent = false) {
  if (!S.failed && !S.permDenied) return;
  Object.assign(S, { failed: false, permDenied: false, silentProbe: silent });
  if (typeof EARLY_GEO !== 'undefined' && EARLY_GEO.restart) EARLY_GEO.restart();
}
export function onPositionError(err: GeolocationPositionError) {
  const wasSilent = S.silentProbe;
  S.silentProbe = false;
  if (err.code === 1) S.permDenied = true;
  if (userLngLat) return;
  S.failed = true;
  located();
  if (wasSilent) return;
  if (err.code === 1) sayBlocked();
  else showToast('Your location could not be found.', 6000);
}

export function start() {
  map.on('zoom', updateAccuracy);
  map.on('movestart', (e) => { if ((e as { originalEvent?: Event }).originalEvent) viewChosen(); });
  onFix((fix) => SLOTS.emit('position', fix));
  startHeading(dotEl, () => (userMarker._map ? (userMarker.getLngLat().toArray() as LngLat) : null));
  if (!window.isSecureContext) showToast('Open this page over HTTPS to use your location.', 8000);
  else if (!('geolocation' in navigator)) showToast('This browser does not support location.');
  else {
    setTimeout(() => EARLY_GEO.attach(onPosition, onPositionError), 0);
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState !== 'visible' || !S.permDenied) return;
      if (S.settingsOpened) {
        S.settingsOpened = false;
        return recoverWatch(true);
      }
      navigator.permissions?.query?.({ name: 'geolocation' as PermissionName }).then((st) => {
        if (st.state === 'granted' && S.permDenied) recoverWatch(true);
      }, () => {});
    });
  }
  WALK_PACE.attach({
    map, onFix,
    position: (pos) => {
      Object.assign(S, { simulating: true, centeredOnUser: true });
      onPosition(pos);
    },
    restore: () => {
      S.simulating = false;
      if (!S.lastRealPos) return;
      Object.assign(S, { lastFixAt: 0, newestAt: 0, raw: null, taken: null });
      onPosition(S.lastRealPos);
    },
  });
}
