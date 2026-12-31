// Pure Geolocation state, GPS filtering, and permission recovery (without the map).
// location.ts attaches map markers, accuracy halo, and heading beam on top once the map is there.
import { STARTUP } from '../startup-policy.ts';
import { showToast } from '../toast.ts';
import { journey } from './state.ts';
import { dispatch } from '../application.ts';
import { CH_BOUNDS, cleanLocation } from '../map-style.ts';
import { distM } from '../geo.ts';
import { browserWatch } from './geo-watch.ts';
import { SLOTS } from '../extensions/slots.ts';
import { GpsFilter, type Fix } from '../gps-filter.ts';
import { jsonKey } from '../store.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { forgetPlace, noteForgotten, noteGranted, wasTaken } from '../place-kept.ts';

export { CH_BOUNDS };
export const LAST_LOCATION_KEY = jsonKey<LngLat | null>(LAST_LOCATION, { clean: cleanLocation, default: () => null });

export interface PositionFix {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: number | null; heading?: number | null };
  timestamp: number;
  simulated?: boolean;
}
export type FixListener = (fix: Fix, recent: readonly Fix[], taken: boolean) => void;

export interface GeoMapHooks {
  onTaken(ll: LngLat, firstCentered: boolean): boolean;
  onProgress(): void;
  onClear(): void;
  offscreen(ll: LngLat): boolean;
}

const filter = new GpsFilter(),
  fixListeners = new Set<FixListener>();
export let userLngLat: LngLat | null = null,
  userAccuracy = 0;
const WAIT_MS: number = STARTUP.positionWaitMs,
  CHAIN_MS = STARTUP.positionChainMs;
let stopWatch: (() => void) | undefined;
let epoch = 0;
export const syncWatch = () => {
  if (geoCoreStarted) window.EARLY_GEO?.sync?.();
};
/** What wants good fixes though nothing on the screen does (`needs` of the location's plan in the rules). */
let needs: () => string[] = () => [];
export const wantFixes = (fn: typeof needs) => void (needs = fn);
let hooks: GeoMapHooks | null = null,
  geoCoreStarted = false;

const initialState = () => ({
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
  silentProbe: false,
});
const geoS = initialState();

export function resetGeoCore() {
  stopWatch?.();
  stopWatch = undefined;
  epoch++;
  release();
  clearPosition();
  fixListeners.clear();
  forgetListeners.clear();
  accessListeners.clear();
  access = undefined;
  hooks = null;
  geoCoreStarted = false;
  Object.assign(geoS, initialState());
}

export function registerGeoMapHooks(h: GeoMapHooks) {
  hooks = h;
  if (userLngLat) {
    if (h.onTaken(userLngLat, geoS.centeredOnUser)) geoS.centeredOnUser = true;
  }
}

export const takenFix = () => geoS.taken;
export const viewChosen = () => {
  geoS.centeredOnUser = true;
};
export const viewChosenYet = () => geoS.centeredOnUser;
export const fixAge = () => (geoS.taken ? Date.now() - geoS.taken.t : Infinity);
export const fixTime = () => geoS.taken?.t ?? 0;
const quality = () =>
  geoS.taken && !geoS.outside
    ? dispatch({
        observation: {
          ageMs: fixAge(),
          accuracy: geoS.taken.acc,
          simulated: geoS.taken.simulated,
        },
      })
    : null;
export const hereNow = (): LngLat | null => (quality()?.fresh ? userLngLat : null);
export const hereLately = (): LngLat | null => (quality()?.recent ? userLngLat : null);
export const gpsOn = () => quality()?.tracking ?? false;
export const recentFixList = () => geoS.fixLog.slice();
export const isOutside = () => geoS.outside;
export const fixComing = () =>
  !hereNow() &&
  !geoS.failed &&
  !geoS.outside &&
  (userLngLat ? Date.now() - geoS.waitedOut > CHAIN_MS : !geoS.waitedOut && !!window.EARLY_GEO?.started);
/** The position they had is not theirs to go by any more: `switched`, it was a simulated one, or is one from now on. */
export type Forgotten = (switched: boolean) => void;
const forgetListeners = new Set<Forgotten>();
/** Whatever is worked out from positions goes with them, at once: a permission taken back, a place abroad, a simulation begun or ended. */
export const onForgotten = (fn: Forgotten) => void forgetListeners.add(fn);
export const inSwitzerland = (ll: LngLat) => !!cleanLocation(ll);
export const onFix = (fn: FixListener): (() => void) => (
  fixListeners.add(fn),
  () => {
    fixListeners.delete(fn);
  }
);
/** What the browser says of the permission. 'here': a position came, whatever it says. */
export type Access = PermissionState | 'here';
const accessListeners = new Set<(access: Access) => void>();
let access: Access | undefined;
function sayAccess(now: Access | undefined) {
  if (!now || now === access) return;
  access = now;
  for (const fn of [...accessListeners]) fn(now);
}
export const onAccess = (fn: (access: Access) => void) => {
  accessListeners.add(fn);
  if (access) fn(access);
};
const finite = (x: number | null | undefined): x is number => x != null && Number.isFinite(x);

const release = () => geoS.waiting.splice(0).forEach((fn) => fn());
const located = () => {
  release();
  syncWatch();
};
const waitedOut = () => {
  if (!hereNow()) geoS.waitedOut = Date.now();
};

// Web one-shot requests cannot be cancelled. Ignore the result once a grant
// has been withdrawn, a simulation started or the active watch was retired.
export function requestPosition(
  onFix: PositionCallback,
  onError: (error: Pick<GeolocationPositionError, 'code'>) => void,
  options: PositionOptions = { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 },
) {
  const token = epoch;
  const refused = (code: number) => onError({ code });
  const { runs } = dispatch({
    location: {
      foreground: !document.hidden,
      locating: true,
      blocked:
        geoS.permDenied ||
        geoS.simulating ||
        !!document.documentElement?.dataset?.onboarding ||
        !!window.EARLY_GEO?.held,
    },
  });
  if (!runs || !navigator.geolocation) return refused(geoS.permDenied ? 1 : 2);
  try {
    navigator.geolocation.getCurrentPosition(
      (fix) => (token === epoch ? onFix(fix) : refused(2)),
      (error) => (token === epoch ? onError(error) : refused(2)),
      options,
    );
  } catch {
    refused(2);
  }
}
function askAgain(ms: number) {
  const token = epoch;
  let open = 1,
    coarse = false;
  const ask = (enableHighAccuracy: boolean, maximumAge: number, timeout: number) =>
    requestPosition(onPosition, lost, { enableHighAccuracy, maximumAge, timeout });
  const askCoarse = () => {
    if (token === epoch && !coarse && geoS.waiting.length && !hereNow())
      (coarse = true), open++, ask(false, 60000, ms / 2);
  };
  const lost = (e: Pick<GeolocationPositionError, 'code'>) => {
    if (token !== epoch) return;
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
  const there = new Promise<void>((ok) => {
    const done = () => {
      clearTimeout(timer);
      ok();
    };
    const timer = setTimeout(() => {
      geoS.waiting = geoS.waiting.filter((fn) => fn !== done);
      waitedOut();
      ok();
      syncWatch();
    }, ms);
    geoS.waiting.push(done);
    syncWatch();
  });
  if (userLngLat) askAgain(ms);
  return there;
}

export function onceHere(go: () => void) {
  if (!userLngLat || !fixComing()) return go();
  showToast('Finding where you are…', 2000);
  void whenLocated().then(go);
}

const restartWatch = () => void (typeof EARLY_GEO !== 'undefined' && EARLY_GEO.restart?.());

function clearPosition(switched = false) {
  userLngLat = null;
  userAccuracy = 0;
  filter.reset();
  Object.assign(geoS, {
    taken: null,
    fixLog: [],
    newestAt: 0,
    outside: false,
    lastSimulated: false,
  });
  hooks?.onClear();
  for (const fn of [...forgetListeners]) {
    try {
      fn(switched);
    } catch (e) {
      console.error('position forgotten', (e as Error).name); // (what went wrong may say where they were)
    }
  }
}

export function simulatePosition(position: PositionFix) {
  if (!geoS.simulating) {
    geoS.simulating = geoS.centeredOnUser = true;
    epoch++;
    syncWatch();
  }
  onPosition(position);
}

export function restorePosition() {
  if (!geoS.simulating) return;
  geoS.simulating = false;
  clearPosition(true);
  if (geoS.lastRealPos && !geoS.permDenied) onPosition(geoS.lastRealPos);
  syncWatch();
}

export function onPosition(pos: PositionFix) {
  const { longitude, latitude, accuracy, speed: v, heading: hd } = pos.coords;
  if (
    !finite(longitude) ||
    !finite(latitude) ||
    Math.abs(longitude) > 180 ||
    Math.abs(latitude) > 90 ||
    !finite(accuracy) ||
    accuracy < 0 ||
    !finite(pos.timestamp) ||
    pos.timestamp <= 0
  )
    return;
  const simulated = pos.simulated === true,
    now = Date.now(),
    t = Math.min(now, pos.timestamp);
  if (!simulated && geoS.simulating) return;
  const ll: LngLat = [longitude, latitude],
    changed = simulated !== geoS.lastSimulated;
  const previous = changed ? null : geoS.taken;
  const decision = dispatch({
    observation: {
      accuracy,
      ageMs: now - pos.timestamp,
      simulated,
      oldAccuracy: previous?.acc,
      distance: previous ? distM(previous.ll, ll) : undefined,
      gapMs: previous ? t - previous.t : undefined,
      sinceLatestMs: changed ? undefined : t - geoS.newestAt,
      sinceSavedMs: geoS.lastSavedAt ? now - geoS.lastSavedAt : undefined,
    },
  });
  if (!decision.follows) return;
  if (changed) clearPosition(true);
  if (!simulated) {
    if (access !== 'granted') sayAccess('here');
    const dead = geoS.permDenied;
    Object.assign(geoS, { failed: false, permDenied: false, silentProbe: false, lastRealPos: pos });
    if (dead) restartWatch();
  }
  if (!inSwitzerland(ll)) {
    if (!geoS.outside) showToast('You are outside Switzerland');
    clearPosition();
    Object.assign(geoS, { outside: true, newestAt: t, lastSimulated: simulated });
    located();
    return;
  }
  const raw: Fix = {
    ll,
    acc: accuracy,
    t,
    simulated,
    speed: finite(v) && v >= 0 ? v : null,
    course: finite(hd) && hd >= 0 ? hd % 360 : null,
  };
  Object.assign(geoS, { outside: false, newestAt: t, lastSimulated: simulated });
  const estimate = decision.display ? filter.update(raw) : null;
  if (decision.fresh) {
    geoS.fixLog = [...geoS.fixLog.filter((f) => f.t < t && f.t > t - 150000), raw];
    for (const fn of [...fixListeners]) {
      try {
        fn(raw, geoS.fixLog, estimate?.taken ?? false);
      } catch (e) {
        console.error(e);
      }
    }
  }
  if (!estimate?.taken) return;
  geoS.taken = raw;
  [userLngLat, userAccuracy] = [estimate.ll, estimate.acc];
  if (decision.remember) {
    geoS.lastSavedAt = now;
    LAST_LOCATION_KEY.set(ll.map((x) => +x.toFixed(4)) as LngLat);
  }
  const qFrom = document.getElementById?.('qFrom') as HTMLInputElement | null;
  if (qFrom) qFrom.placeholder = 'Your location';
  if (hooks?.onTaken(userLngLat, geoS.centeredOnUser)) geoS.centeredOnUser = true;
  if (journey.conn && decision.fresh) hooks?.onProgress();
  if (decision.fresh) (geoS.waitedOut = 0), located();
  else syncWatch();
}

const isIos = () =>
  /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
export const blockedText = () =>
  isIos()
    ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
    : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.';
export const sayBlocked = () => showToast(blockedText(), 8000);
export const recoverWatch = (silent = false) =>
  void (
    (geoS.failed || geoS.permDenied) &&
    (Object.assign(geoS, { failed: false, permDenied: false, silentProbe: silent }), restartWatch())
  );

/** The page may not know the position any more: neither this page nor the next start goes by the last one. */
function withdrawn(now: 'denied' | 'prompt') {
  epoch++;
  geoS.lastRealPos = null;
  geoS.lastSavedAt = 0;
  if (!geoS.lastSimulated) clearPosition();
  LAST_LOCATION_KEY.remove();
  forgetPlace();
  sayAccess(now);
  if (!navigator.serviceWorker) noteForgotten(); // (else once the worker was told: map-keep.ts)
}
function denied() {
  withdrawn('denied');
  geoS.permDenied = geoS.failed = true;
  located();
}
export function onPositionError(err: Pick<GeolocationPositionError, 'code'>) {
  const silent = geoS.silentProbe;
  geoS.silentProbe = false;
  if (err.code === 1) {
    denied();
    if (!silent) sayBlocked();
  } else if (!userLngLat) {
    geoS.failed = true;
    located();
    if (!silent) showToast('Your location could not be found.', 6000);
  }
}

export function startGeoCore() {
  if (geoCoreStarted) return;
  geoCoreStarted = true;
  onFix((fix) => SLOTS.emit('position', fix));
  if (!window.isSecureContext || !navigator.geolocation) {
    geoS.failed = true;
    located();
    showToast(
      !window.isSecureContext
        ? 'Open this page over HTTPS to use your location.'
        : 'This browser does not support location.',
      8000,
    );
    return;
  }
  const geo = window.EARLY_GEO;
  if (!geo) {
    geoS.failed = true;
    release();
    return;
  }
  const watch = browserWatch(navigator.geolocation, onPosition, onPositionError);
  const listeners = new AbortController();
  const { signal } = listeners;
  const root = document.documentElement;
  let ready = false,
    unavailable = false;
  const sync = (restart = false) => {
    if (restart) unavailable = false;
    const body = document.body.classList;
    const hidden = document.hidden;
    const held = !geo.requested || geo.held || !!root.dataset.onboarding;
    const screen = body.contains('searching')
      ? 'search'
      : root.hasAttribute('data-busy')
        ? 'map'
        : (root.dataset.page ?? 'map');
    const started = watch.apply(
      {
        blocked: !ready || held || unavailable || geoS.permDenied || geoS.simulating,
        foreground: !hidden,
        screen,
        ready: true,
        locating: !!geoS.waiting.length,
        tracking: body.contains('following') ? 'precise' : 'off',
        hasFix: !!userLngLat,
        settled: !!userLngLat,
        locked: body.contains('following-position') || body.contains('following-here'),
        needs: needs(),
        covered: root.hasAttribute('data-busy'),
        picking: body.contains('pin-armed'),
        offscreen: !!userLngLat && hooks?.offscreen(userLngLat),
      },
      restart,
    );
    geo.started = started === true;
    if (started === null) {
      unavailable = geoS.failed = true;
      release();
      showToast('Your location could not be found.', 6000);
    }
  };
  geo.sync = sync;
  const observer = new MutationObserver(() => sync());
  observer.observe(root, { attributes: true, attributeFilter: ['data-page', 'data-busy', 'data-onboarding'] });
  observer.observe(document.body, { attributes: true, attributeFilter: ['class'] });
  let permission: PermissionStatus | undefined;
  const update = () => {
    if (signal.aborted) return;
    ready = true;
    const state = permission?.state;
    if (state === 'granted') noteGranted();
    if (state === 'prompt' && wasTaken(state)) withdrawn(state);
    sayAccess(state);
    if (state === 'denied') denied();
    else if (state === 'granted' && geoS.permDenied) recoverWatch(true);
    else sync();
  };
  async function checkPermission() {
    let next: PermissionStatus | undefined;
    try {
      next = await navigator.permissions?.query?.({ name: 'geolocation' });
    } catch {
      /* Some browsers expose geolocation without a Permissions API. */
    }
    if (signal.aborted) return;
    if (permission !== next) {
      permission?.removeEventListener?.('change', update);
      permission = next;
      permission?.addEventListener?.('change', update, { signal });
    }
    update();
  }
  document.addEventListener(
    'visibilitychange',
    () => {
      if (document.hidden) epoch++;
      if (!document.hidden && geoS.permDenied) void checkPermission();
      sync();
    },
    { signal },
  );
  stopWatch = () => {
    listeners.abort();
    observer.disconnect();
    geo.sync = undefined;
    geo.started = false;
    watch.stop();
  };
  void checkPermission();
}
