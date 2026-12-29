// Pure Geolocation state, GPS filtering, and permission recovery (MapLibre-free).
// location.ts attaches map markers, accuracy halo, and heading beam on top once MapLibre loads.
import { appSettingsAction, showToast } from '../toast.ts';
import { YOU_MS, journey } from './state.ts';
import { SLOTS } from '../extensions/slots.ts';
import { GpsFilter, type Fix } from '../gps-filter.ts';
import { jsonKey } from '../store.ts';
import { LAST_LOCATION } from '../storage-names.ts';

export const CH_BOUNDS: [LngLat, LngLat] = [
  [5.7, 45.6],
  [10.7, 48.0],
];
const cleanLocation = (v: unknown): LngLat | null =>
  Array.isArray(v) &&
  v.length === 2 &&
  v.every(Number.isFinite) &&
  v[0] >= CH_BOUNDS[0][0] &&
  v[0] <= CH_BOUNDS[1][0] &&
  v[1] >= CH_BOUNDS[0][1] &&
  v[1] <= CH_BOUNDS[1][1]
    ? (v as LngLat)
    : null;
export const LAST_LOCATION_KEY = jsonKey<LngLat | null>(LAST_LOCATION, { clean: cleanLocation, default: () => null });

export interface PositionFix {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: number | null; heading?: number | null };
  timestamp: number;
  simulated?: boolean;
}
export type FixListener = (fix: Fix, recent: readonly Fix[], taken: boolean) => void;

export interface GeoMapHooks {
  onRaw(ll: LngLat, taken: boolean): void;
  onTaken(ll: LngLat, firstCentered: boolean): boolean;
  onProgress(): void;
}

const filter = new GpsFilter(),
  fixListeners = new Set<FixListener>();
export let userLngLat: LngLat | null = null,
  userAccuracy = 0;
const FRESH_MS = 90000,
  WAIT_MS = 5000,
  CHAIN_MS = 2000;
let hooks: GeoMapHooks | null = null,
  geoCoreStarted = false;

export const geoS = {
  lastFixAt: 0,
  raw: null as Fix | null,
  taken: null as Fix | null,
  lastSimulated: false,
  centeredOnUser: false,
  fixLog: [] as Fix[],
  waiting: [] as (() => void)[],
  failed: false,
  waitedOut: 0,
  outside: false,
  lastSavedAt: 0,
  simulating: false,
  lastRealPos: null as PositionFix | null,
  newestAt: 0,
  permDenied: false,
  settingsOpened: false,
  silentProbe: false,
};

export function resetGeoCore() {
  userLngLat = null;
  userAccuracy = 0;
  filter.reset();
  fixListeners.clear();
  hooks = null;
  geoCoreStarted = false;
  Object.assign(geoS, {
    lastFixAt: 0,
    raw: null,
    taken: null,
    lastSimulated: false,
    centeredOnUser: false,
    fixLog: [],
    waiting: [],
    failed: false,
    waitedOut: 0,
    outside: false,
    lastSavedAt: 0,
    simulating: false,
    lastRealPos: null,
    newestAt: 0,
    permDenied: false,
    settingsOpened: false,
    silentProbe: false,
  });
}

export function registerGeoMapHooks(h: GeoMapHooks) {
  hooks = h;
  if (geoS.raw) h.onRaw(geoS.raw.ll, !!userLngLat);
  if (userLngLat) {
    if (h.onTaken(userLngLat, geoS.centeredOnUser)) geoS.centeredOnUser = true;
  }
}

export const takenFix = () => geoS.taken;
export const viewChosen = () => {
  geoS.centeredOnUser = true;
};
export const viewChosenYet = () => geoS.centeredOnUser;
export const fixAge = () => (geoS.lastFixAt ? Date.now() - geoS.lastFixAt : Infinity);
export const fixTime = () => geoS.lastFixAt;
export const hereNow = (): LngLat | null => (geoS.simulating || fixAge() < FRESH_MS ? userLngLat : null);
export const hereLately = (): LngLat | null => hereNow() || (!geoS.outside && fixAge() < YOU_MS ? userLngLat : null);
export const gpsOn = () => !!userLngLat && fixAge() < FRESH_MS && (geoS.taken ? geoS.taken.acc : userAccuracy) < 400;
export const recentFixList = () => geoS.fixLog.slice();
export const isOutside = () => geoS.outside;
export const fixComing = () =>
  !hereNow() &&
  !geoS.failed &&
  !geoS.outside &&
  (userLngLat ? Date.now() - geoS.waitedOut > CHAIN_MS : !geoS.waitedOut && !!window.EARLY_GEO?.started);
export const inSwitzerland = ([lng, lat]: LngLat) =>
  lng >= CH_BOUNDS[0][0] && lng <= CH_BOUNDS[1][0] && lat >= CH_BOUNDS[0][1] && lat <= CH_BOUNDS[1][1];
export const onFix = (fn: FixListener): (() => void) => (
  fixListeners.add(fn),
  () => {
    fixListeners.delete(fn);
  }
);
const finite = (x: number | null | undefined): x is number => x != null && Number.isFinite(x);

const located = () => geoS.waiting.splice(0).forEach((fn) => fn());
const waitedOut = () => {
  if (!hereNow()) geoS.waitedOut = Date.now();
};

function askAgain(ms: number) {
  let open = 1,
    coarse = false;
  const ask = (enableHighAccuracy: boolean, maximumAge: number, timeout: number) =>
    navigator.geolocation?.getCurrentPosition(onPosition, lost, { enableHighAccuracy, maximumAge, timeout });
  const askCoarse = () => {
    if (!coarse && !hereNow()) (coarse = true), open++, ask(false, 60000, ms / 2);
  };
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

export function whenLocated(ms = WAIT_MS): Promise<void> {
  if (hereNow() || geoS.failed || geoS.outside) return Promise.resolve();
  const there = new Promise<void>((ok) => (geoS.waiting.push(ok), setTimeout(() => (waitedOut(), ok()), ms)));
  if (userLngLat) askAgain(ms);
  return there;
}

export function onceHere(go: () => void) {
  if (!userLngLat || !fixComing()) return go();
  showToast('Finding where you are…', 2000);
  void whenLocated().then(go);
}

const restartWatch = () => void (typeof EARLY_GEO !== 'undefined' && EARLY_GEO.restart?.());

export function onPosition(pos: PositionFix) {
  const { longitude, latitude, accuracy, speed: v, heading: hd } = pos.coords,
    lngLat: LngLat = [longitude, latitude];
  if (!finite(longitude) || !finite(latitude) || !(accuracy >= 0)) return;
  if (!pos.simulated) {
    const dead = geoS.permDenied;
    Object.assign(geoS, {
      failed: false,
      permDenied: false,
      silentProbe: false,
      settingsOpened: false,
      lastRealPos: pos,
    });
    if (dead) restartWatch();
    if (geoS.simulating) return;
  }
  const now = Date.now(),
    takenAt = pos.timestamp > now - 864e5 ? Math.min(pos.timestamp, now) : now;
  if (takenAt < geoS.newestAt) return;
  geoS.newestAt = takenAt;
  if (!inSwitzerland(lngLat))
    return (!geoS.outside && showToast('You are outside Switzerland'), (geoS.outside = true), located());
  geoS.outside = false;
  geoS.raw = {
    ll: lngLat,
    acc: accuracy || 0,
    t: takenAt,
    simulated: !!pos.simulated,
    speed: finite(v) ? v : null,
    course: finite(hd) && hd >= 0 ? hd % 360 : null,
  };
  geoS.fixLog = [...geoS.fixLog.filter((f) => f.t < takenAt && f.t > takenAt - 150000), geoS.raw];
  if (!!pos.simulated !== geoS.lastSimulated) (geoS.lastSimulated = !!pos.simulated), filter.reset();
  const est = filter.update(geoS.raw);
  for (const fn of [...fixListeners])
    try {
      fn(geoS.raw, geoS.fixLog, est.taken);
    } catch (e) {
      console.error(e);
    }
  hooks?.onRaw(lngLat, est.taken);
  if (!est.taken) return;
  [userLngLat, userAccuracy] = [est.ll, est.acc];
  Object.assign(geoS, { lastFixAt: takenAt, taken: geoS.raw });
  if (!pos.simulated && now - geoS.lastSavedAt > 30000)
    (geoS.lastSavedAt = now), LAST_LOCATION_KEY.set(lngLat.map((x) => +x.toFixed(4)) as LngLat);
  const qFrom = document.getElementById?.('qFrom') as HTMLInputElement | null;
  if (qFrom) qFrom.placeholder = 'Your location';
  if (hooks?.onTaken(userLngLat, geoS.centeredOnUser)) geoS.centeredOnUser = true;
  if (journey.conn) hooks?.onProgress();
  if (hereNow()) (geoS.waitedOut = 0), located();
}

const isIos = () =>
  /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const inApp = () =>
  !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
export const blockedText = () =>
  inApp()
    ? 'Location is off for this app. Allow it in Android’s settings (Permissions › Location), then try again.'
    : isIos()
      ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
      : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.';
export const sayBlocked = () =>
  showToast(
    blockedText(),
    8000,
    inApp()
      ? appSettingsAction(() => {
          geoS.settingsOpened = true;
        })
      : null,
  );
export const recoverWatch = (silent = false) =>
  void (
    (geoS.failed || geoS.permDenied) &&
    (Object.assign(geoS, { failed: false, permDenied: false, silentProbe: silent }), restartWatch())
  );

export function onPositionError(err: GeolocationPositionError) {
  const wasSilent = geoS.silentProbe;
  Object.assign(geoS, { silentProbe: false, ...(err.code === 1 && { permDenied: true }) });
  if (userLngLat) return;
  geoS.failed = true;
  located();
  if (!wasSilent) err.code === 1 ? sayBlocked() : showToast('Your location could not be found.', 6000);
}

export function startGeoCore() {
  if (geoCoreStarted) return;
  geoCoreStarted = true;
  onFix((fix) => SLOTS.emit('position', fix));
  if (!window.isSecureContext) showToast('Open this page over HTTPS to use your location.', 8000);
  else if (!('geolocation' in navigator)) showToast('This browser does not support location.');
  else {
    setTimeout(() => EARLY_GEO.attach(onPosition, onPositionError), 0);
    document.addEventListener(
      'visibilitychange',
      () =>
        document.visibilityState === 'visible' &&
        geoS.permDenied &&
        (geoS.settingsOpened
          ? ((geoS.settingsOpened = false), recoverWatch(true))
          : navigator.permissions?.query?.({ name: 'geolocation' as PermissionName }).then(
              (st) => st.state === 'granted' && geoS.permDenied && recoverWatch(true),
              () => {},
            )),
    );
  }
}
