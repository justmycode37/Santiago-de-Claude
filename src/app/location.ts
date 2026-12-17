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

interface PositionFix {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: number | null; heading?: number | null };
  timestamp: number;
  simulated?: boolean;
}
type FixListener = (fix: Fix, recent: readonly Fix[]) => void;

const accEl = document.createElement('div');
accEl.className = 'user-accuracy';
const accMarker = new maplibregl.Marker({ element: accEl });
const dotEl = document.createElement('div');
dotEl.className = 'user-dot';
dotEl.setAttribute('aria-hidden', 'true');
export const userMarker = new maplibregl.Marker({ element: dotEl });

export let userLngLat: LngLat | null = null;
export let userAccuracy = 0;

const filter = new GpsFilter();
const fixListeners = new Set<FixListener>();
let lastFixAt = 0;
let raw: Fix | null = null;
let taken: Fix | null = null;
let lastSimulated = false;
let centeredOnUser = false;
let fixLog: Fix[] = [];
let waiting: (() => void)[] = [];
let failed = false;
let waitedOut = false;
let outside = false;
let lastSavedAt = 0;
let simulating = false;
let lastRealPos: PositionFix | null = null;
let newestAt = 0;
let permDenied = false;
let settingsOpened = false;
let silentProbe = false;

export const takenFix = () => taken;
export function viewChosen() { centeredOnUser = true; }
export const viewChosenYet = () => centeredOnUser;
export const fixAge = () => (lastFixAt ? Date.now() - lastFixAt : Infinity);
export const fixTime = () => lastFixAt;
export const gpsOn = () => !!userLngLat && fixAge() < 90000 && (taken ? taken.acc : userAccuracy) < 400;
export const recentFixList = () => fixLog.slice();
export const isOutside = () => outside;
export const fixComing = () => !userLngLat && !failed && !outside && !waitedOut && !!window.EARLY_GEO?.started;

export function onFix(fn: FixListener): () => void {
  fixListeners.add(fn);
  return () => { fixListeners.delete(fn); };
}

export const inSwitzerland = ([lng, lat]: LngLat) =>
  lng >= CH_BOUNDS[0][0] && lng <= CH_BOUNDS[1][0] && lat >= CH_BOUNDS[0][1] && lat <= CH_BOUNDS[1][1];

function updateAccuracy() {
  if (!raw) return;
  const d = Math.min((2 * raw.acc) / metresPerPixel(raw.ll[1], map.getZoom()), 4000);
  accEl.style.transition = map.isZooming() ? 'none' : '';
  accEl.style.width = accEl.style.height = `${d}px`;
  accEl.style.display = d < 40 ? 'none' : '';
}

function located() {
  const w = waiting;
  waiting = [];
  for (const fn of w) fn();
}

export function whenLocated(ms: number): Promise<void> {
  if (userLngLat || failed || outside) return Promise.resolve();
  return new Promise((ok) => {
    waiting.push(ok);
    setTimeout(() => { if (!userLngLat) waitedOut = true; ok(); }, ms);
  });
}

export function onPosition(pos: PositionFix) {
  const lngLat: LngLat = [pos.coords.longitude, pos.coords.latitude];
  if (!Number.isFinite(lngLat[0]) || !Number.isFinite(lngLat[1]) || !(pos.coords.accuracy >= 0)) return;
  if (!pos.simulated) {
    failed = false;
    permDenied = false;
    silentProbe = false;
    settingsOpened = false;
    lastRealPos = pos;
    if (simulating) return;
  }
  const now = Date.now();
  const takenAt = pos.timestamp > now - 864e5 ? Math.min(pos.timestamp, now) : now;
  if (takenAt < newestAt) return;
  newestAt = takenAt;
  if (!inSwitzerland(lngLat)) {
    if (!outside) showToast('You are outside Switzerland');
    outside = true;
    located();
    return;
  }
  outside = false;
  const hd = pos.coords.heading;
  const v = pos.coords.speed;
  raw = {
    ll: lngLat,
    acc: pos.coords.accuracy || 0,
    t: takenAt,
    speed: v != null && Number.isFinite(v) ? v : null,
    course: hd != null && Number.isFinite(hd) && hd >= 0 ? hd % 360 : null,
    simulated: !!pos.simulated,
  };
  fixLog = fixLog.filter((f) => f.t < takenAt && f.t > takenAt - 150000);
  fixLog.push(raw);
  for (const fn of [...fixListeners]) {
    try { fn(raw, fixLog); } catch (e) { console.error(e); }
  }
  if (!!pos.simulated !== lastSimulated) { lastSimulated = !!pos.simulated; filter.reset(); }
  accMarker.setLngLat(lngLat);
  const est = filter.update(raw);
  if (!est.taken) { if (accMarker._map) updateAccuracy(); return; }
  userLngLat = est.ll;
  userAccuracy = est.acc;
  lastFixAt = takenAt;
  taken = raw;
  if (!pos.simulated && now - lastSavedAt > 30000) {
    lastSavedAt = now;
    LAST_LOCATION_KEY.set(lngLat.map((x) => +x.toFixed(4)) as LngLat);
  }
  userMarker.setLngLat(userLngLat);
  if (!userMarker._map) { accMarker.addTo(map); userMarker.addTo(map); }
  updateAccuracy();
  inputs.from.placeholder = 'Your location';
  if (!centeredOnUser && !destMarker._map && !startMarker._map) {
    centeredOnUser = true;
    map.jumpTo({ center: userLngLat, zoom: 15 });
  }
  if (journey.conn) scheduleProgress();
  located();
}

const isIos = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const inApp = () => !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();

export const blockedText = () => (inApp()
  ? 'Location is off for this app. Allow it in Android’s settings (Permissions › Location), then try again.'
  : isIos()
    ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
    : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.');

export const sayBlocked = () => showToast(blockedText(), 8000, inApp() ? appSettingsAction(() => { settingsOpened = true; }) : null);

export function recoverWatch(silent = false) {
  if (!failed && !permDenied) return;
  failed = false;
  permDenied = false;
  silentProbe = silent;
  if (typeof EARLY_GEO !== 'undefined' && EARLY_GEO.restart) EARLY_GEO.restart();
}

export function onPositionError(err: GeolocationPositionError) {
  const wasSilent = silentProbe;
  silentProbe = false;
  if (err.code === 1) permDenied = true;
  if (userLngLat) return;
  failed = true;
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
  if (!window.isSecureContext) {
    showToast('Open this page over HTTPS to use your location.', 8000);
  } else if (!('geolocation' in navigator)) {
    showToast('This browser does not support location.');
  } else {
    setTimeout(() => EARLY_GEO.attach(onPosition, onPositionError), 0);
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState !== 'visible' || !permDenied) return;
      if (settingsOpened) { settingsOpened = false; recoverWatch(true); return; }
      navigator.permissions?.query?.({ name: 'geolocation' as PermissionName }).then((st) => {
        if (st.state === 'granted' && permDenied) recoverWatch(true);
      }, () => {});
    });
  }
  WALK_PACE.attach({
    map,
    onFix,
    position: (pos) => { simulating = true; centeredOnUser = true; onPosition(pos); },
    restore: () => {
      simulating = false;
      if (!lastRealPos) return;
      lastFixAt = newestAt = 0;
      raw = taken = null;
      onPosition(lastRealPos);
    },
  });
}
