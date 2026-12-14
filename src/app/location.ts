// ---------- Current location ----------
import * as maplibregl from 'maplibre-gl';
import { LAST_LOCATION_KEY, map } from './map.ts';
import { inCoverage, onCoverage, swissOnly } from '../map-regions.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { destMarker, inputs, startMarker } from './search.ts';
import { scheduleProgress } from './live-line.ts';
import { journey } from './state.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { SLOTS } from '../extensions/slots.ts';
import { startHeading } from './heading.ts';
import { GpsFilter, type Fix } from '../gps-filter.ts';
import { metresPerPixel } from '../geo.ts';

/** A position as onPosition() (location.ts) takes it: the browser's GeolocationPosition, or the made-up one at
 *  the end of a path walked in the developer options (walk-pace.ts), which says `simulated`. */
interface PositionFix {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: number | null; heading?: number | null };
  /** When it was taken (ms). */
  timestamp: number;
  simulated?: boolean;
}

const accEl = document.createElement('div');
accEl.className = 'user-accuracy';
const accMarker = new maplibregl.Marker({ element: accEl });
const dotEl = document.createElement('div');
dotEl.className = 'user-dot';
dotEl.setAttribute('aria-hidden', 'true'); // (the map is one region to a screen reader: its markers are not read)
export const userMarker = new maplibregl.Marker({ element: dotEl });
/** Where you are and how sure (m): the fixes as gps-filter.ts makes them steadier where they are coarse. */
export let userLngLat: LngLat | null = null;
export let userAccuracy = 0;
let lastFixAt = 0;
const filter = new GpsFilter();
/** The newest fix as the phone gave it, left out or not. */
let raw: Fix | null = null;
/** The fix behind where you are now (userLngLat), as the phone gave it: what tracking decides by where it must not
 *  go by a steadied position (being off the route, arriving), and how coarse GPS is for it. */
let taken: Fix | null = null;
export const takenFix = () => taken;
let lastSimulated = false;
let centeredOnUser = false;
/** The map is placed where you asked (a stop's board from the widget or the search, your own drag or zoom): the first
 *  fix of the visit, which may come seconds later, does not move it to you. */
export function viewChosen() { centeredOnUser = true; }
/** The map has been placed by you (or on you, or where you asked) since the page opened. */
export const viewChosenYet = () => centeredOnUser;
export const fixAge = () => (lastFixAt ? Date.now() - lastFixAt : Infinity);
/** When the last fix was taken (ms; 0: none): the same fix looked at again has the same time. */
export const fixTime = () => lastFixAt;
// A recent, usable GPS fix (watchPosition can stay quiet while you stand still, so allow a while), as accurate as the
// phone says it is (a steadied position can look surer than the fixes it comes from)
export const gpsOn = () => !!userLngLat && fixAge() < 90000 && (taken ? taken.acc : userAccuracy) < 400;
/** The fixes of the last two and a half minutes, oldest first: which vehicle you are on (pill.ts checkRide(), and
 *  "I'm on board" in sheet-content.ts) is told from them. */
let fixLog: Fix[] = [];
export const recentFixList = () => fixLog.slice();
/** Called with every fix as it comes, left out of where you are or not (the walking pace, the GPS course of the beam,
 *  the add-ons' 'position' slot), and the fixes of the last two and a half minutes up to it (oldest first). */
type FixListener = (fix: Fix, recent: readonly Fix[]) => void;
const fixListeners = new Set<FixListener>();
/** fn() is called with every fix (FixListener); returns its remover. */
export function onFix(fn: FixListener): () => void { fixListeners.add(fn); return () => { fixListeners.delete(fn); }; }

/** In the area the app covers (src/map-regions.ts: Switzerland with Liechtenstein, and the regions the engine names). */
export { inCoverage };
/** As inCoverage(): the name from when the app covered Switzerland alone (the events add-on still asks by it). */
export const inSwitzerland = inCoverage;
/** What is said for a location outside the area the app covers, and for a pin put there: by its name while that area
 *  is Switzerland alone. */
export const outsideText = () => (swissOnly() ? 'You are outside Switzerland' : 'You are outside the area this app covers');
export const pinOutsideText = () => (swissOnly() ? 'Pins can only be placed in Switzerland.' : 'Pins can only be placed in the area this app covers.');

// Size the accuracy ring in metres around the fix itself, as accurate as it says it is
// (the dot is where you are made out to be; the halo, where GPS says)
function updateAccuracy() {
  if (!raw) return;
  const mPerPx = metresPerPixel(raw.ll[1], map.getZoom());
  const d = Math.min(2 * raw.acc / mPerPx, 4000);
  // No size animation while zooming: it would lay the page out again on every frame of a pinch
  accEl.style.transition = map.isZooming() ? 'none' : '';
  accEl.style.width = accEl.style.height = d + 'px';
  accEl.style.display = d < 40 ? 'none' : '';
}

// Waiting for the first fix (a journey from where you are, opened again by a reload: journey-nav.ts; a trip planned
// before it has come: startJourney() in pill.ts)
let waiting: (() => void)[] = [];
let failed = false, waitedOut = false; // location refused or failed; a wait for the first fix ran out
let outside = false; // the last fix was outside the area the app covers (said once, not with every fix)
/** The newest fix was outside the area the app covers (where you are, userLngLat, is then the last place inside it, or none). */
export const isOutside = () => outside;
const located = () => { const w = waiting; waiting = []; w.forEach((fn) => fn()); };
/** Resolves with the first fix of this visit (at once when there is one, or location has failed or is outside the
 *  area the app covers), when location fails or is outside that area, or after `ms`. */
export function whenLocated(ms: number): Promise<void> {
  if (userLngLat || failed || outside) return Promise.resolve(); // (outside the area the app covers: no usable location to wait for)
  return new Promise((ok) => { waiting.push(ok); setTimeout(() => { if (!userLngLat) waitedOut = true; ok(); }, ms); });
}
/** The first fix of this visit may still come: location asked for, and neither a fix nor a failure yet, nor has a
 *  wait for it run out (whenLocated()): worth waiting for, once. */
export const fixComing = () => !userLngLat && !failed && !outside && !waitedOut && !!window.EARLY_GEO?.started;

let lastSavedAt = 0;
let simulating = false; // you are at a made-up position (developer options): the phone's own fixes wait until it is given up
let lastRealPos: PositionFix | null = null; // the newest fix from the phone itself, to come back to after a simulated walk
let newestAt = 0; // when the newest fix taken was taken, inside the area the app covers or out (raw: only those inside)
export function onPosition(pos: PositionFix) {
  const lngLat: LngLat = [pos.coords.longitude, pos.coords.latitude];
  // (a fix without a place or an accuracy says nothing)
  if (!Number.isFinite(lngLat[0]) || !Number.isFinite(lngLat[1]) || !(pos.coords.accuracy >= 0)) return;
  if (!pos.simulated) {
    failed = false;
    permDenied = false;
    silentProbe = false;
    settingsOpened = false;
    lastRealPos = pos;
    if (simulating) return; // or the next fix would take you straight back
  }
  // When the fix was taken: a cached one can be minutes old, and may arrive after a newer precise one (also before
  // it is told inside or outside the area the app covers: an old fix says nothing about where you are now)
  const now = Date.now();
  const takenAt = pos.timestamp > now - 864e5 ? Math.min(pos.timestamp, now) : now;
  if (takenAt < newestAt) return;
  newestAt = takenAt;
  if (!inCoverage(lngLat)) {
    if (!outside) showToast(outsideText());
    outside = true;
    located(); // no usable location: those waiting go on without it (as when location fails)
    return;
  }
  outside = false;
  const acc = pos.coords.accuracy || 0;
  const hd = pos.coords.heading, v = pos.coords.speed;
  raw = { ll: lngLat, acc, t: takenAt, speed: v != null && Number.isFinite(v) ? v : null,
    course: hd != null && Number.isFinite(hd) && hd >= 0 ? hd % 360 : null, simulated: !!pos.simulated };
  // (back from a walk of the developer options to an older real fix: what came after it is not the way you went)
  fixLog = fixLog.filter((f) => f.t < takenAt && f.t > takenAt - 150000);
  fixLog.push(raw);
  // every fix as it is, left out below or not: "Adjust to how I walk" (Settings), the GPS course of the beam (a walk of
  // the developer options too: it tests the follow camera), and the add-ons that follow you (the 3D station view,
  // through its own indoor filter)
  for (const fn of [...fixListeners]) { try { fn(raw, fixLog); } catch (e) { console.error(e); } }
  // where you are: a coarse fix that cannot be is left out (where you are stays), unless the next one agrees with it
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
  if (journey.conn) scheduleProgress(); // follow the trip with every fix
  located();
}

/** The area the app covers has changed: the newest fix, left out as outside it, is taken again. */
export function retake() {
  if (!outside || simulating || !lastRealPos) return;
  newestAt = 0; // (the same fix again: not older than itself)
  onPosition(lastRealPos);
}

const isIos = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const inApp = () => !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
/** What to do when the browser (or Android, for the app) does not let the page have the location: where to allow it,
 *  on this device (Safari's settings only on an iPhone or iPad; elsewhere the browser's own site settings). */
export const blockedText = () => (inApp()
  ? 'Location is off for this app. Allow it in Android’s settings (Permissions › Location), then try again.'
  : isIos()
    ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
    : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.');
let permDenied = false;
let settingsOpened = false;
let silentProbe = false;
/** Location refused: what to do about it, for this phone and browser (the app: a button to Android's page for it). */
export const sayBlocked = () => showToast(blockedText(), 8000, inApp() ? appSettingsAction(() => { settingsOpened = true; }) : null);

/** Restarts the live geolocation watch if a prior permission error or failure killed it. */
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
  if (userLngLat) return; // keep the last known position
  failed = true;
  located();
  if (wasSilent) return;
  if (err.code === 1) sayBlocked();
  else showToast('Your location could not be found.', 6000);
}

export function start() {
  map.on('zoom', updateAccuracy);
  map.on('movestart', (e) => { if ((e as { originalEvent?: Event }).originalEvent) viewChosen(); }); // (by your hand)
  onFix((fix) => SLOTS.emit('position', fix)); // the add-ons that follow you (one that starts later gets the last fix)
  startHeading(dotEl, () => (userMarker._map ? userMarker.getLngLat().toArray() as LngLat : null)); // the beam of which way you face
  if (!window.isSecureContext) {
    showToast('Open this page over HTTPS to use your location.', 8000);
  } else if (!('geolocation' in navigator)) {
    showToast('This browser does not support location.');
  } else {
    // The quick coarse fix and the precise live updates were already asked for in the <head> (EARLY_GEO)
    // (after this script has run: onPosition uses things declared further down)
    setTimeout(() => EARLY_GEO.attach(onPosition, onPositionError), 0);
    // Returning from Settings after granting Location: restart the watch without looping prompts/toasts when still denied
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState !== 'visible' || !permDenied) return;
      if (settingsOpened) { settingsOpened = false; recoverWatch(true); return; }
      navigator.permissions?.query?.({ name: 'geolocation' as PermissionName }).then((st) => {
        if (st.state === 'granted' && permDenied) recoverWatch(true);
      }, () => {});
    });
  }
  // The engine names a region you are in (after the page's start: a first visit knows only the default): the fix that
  // was left out as outside is where you are
  onCoverage(retake);
  // Developer options: walking a path drawn on the map puts your position at its end
  WALK_PACE.attach({
    map,
    onFix,
    position: (pos) => { simulating = true; centeredOnUser = true; onPosition(pos); }, // (don't jump the map to the first made-up fix)
    restore: () => {
      simulating = false;
      if (!lastRealPos) return; // no real position: you stay where the walk ended
      lastFixAt = newestAt = 0;
      raw = taken = null;
      onPosition(lastRealPos);
    },
  });
}
