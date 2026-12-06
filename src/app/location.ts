// ---------- Current location ----------
import * as maplibregl from 'maplibre-gl';
import { CH_BOUNDS, map } from './map.ts';
import { showToast } from '../toast.ts';
import { destMarker, inputs, startMarker } from './search.ts';
import { scheduleProgress } from './live-line.ts';
import { journey } from './state.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { SLOTS } from '../extensions/slots.ts';
import { noteFix, startHeading } from './heading.ts';
import { GpsFilter } from '../gps-filter.ts';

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
export const userMarker = new maplibregl.Marker({ element: dotEl });
/** Where you are and how sure (m): the fixes as gps-filter.ts makes them steadier where they are coarse. */
export let userLngLat: LngLat | null = null;
export let userAccuracy = 0;
let lastFixAt = 0;
const filter = new GpsFilter();
/** The newest fix as the phone gave it (where, when taken in ms, how accurate in m), left out or not: for telling
 *  which vehicle you are on (pill.ts checkRide()), which goes by the fixes themselves. */
let raw: { ll: LngLat; t: number; acc: number } | null = null;
export const rawFix = () => raw;
/** The fix behind where you are now (userLngLat), as the phone gave it: what tracking decides by where it must not
 *  go by a steadied position (being off the route, arriving), and how coarse GPS is for it. */
let taken: { ll: LngLat; t: number; acc: number } | null = null;
export const takenFix = () => taken;
let lastSimulated = false;
let centeredOnUser = false;
export const fixAge = () => (lastFixAt ? Date.now() - lastFixAt : Infinity);
/** When the last fix was taken (ms; 0: none): the same fix looked at again has the same time. */
export const fixTime = () => lastFixAt;
// A recent, usable GPS fix (watchPosition can stay quiet while you stand still, so allow a while), as accurate as the
// phone says it is (a steadied position can look surer than the fixes it comes from)
export const gpsOn = () => !!userLngLat && fixAge() < 90000 && (taken ? taken.acc : userAccuracy) < 400;
/** The fixes of the last two and a half minutes, oldest first (where, when taken in ms, how accurate in m): "I'm on
 *  board" (sheet-content.ts) tells from them which vehicle moves with you, the moment it is asked. */
let fixLog: { ll: LngLat; t: number; acc: number; hd?: number | null; v?: number | null }[] = [];
export const recentFixList = () => fixLog.slice();

export const inSwitzerland = ([lng, lat]: LngLat) =>
  lng >= CH_BOUNDS[0][0] && lng <= CH_BOUNDS[1][0] &&
  lat >= CH_BOUNDS[0][1] && lat <= CH_BOUNDS[1][1];

// Size the accuracy ring in metres around the fix itself, as accurate as it says it is
// (the dot is where you are made out to be; the halo, where GPS says)
function updateAccuracy() {
  if (!raw) return;
  const mPerPx = 40075016.686 * Math.cos(raw.ll[1] * Math.PI / 180) / (512 * 2 ** map.getZoom());
  const d = Math.min(2 * raw.acc / mPerPx, 4000);
  // No size animation while zooming: it would lay the page out again on every frame of a pinch
  accEl.style.transition = map.isZooming() ? 'none' : '';
  accEl.style.width = accEl.style.height = d + 'px';
  accEl.style.display = d < 40 ? 'none' : '';
}

// Waiting for the first fix (a journey from where you are, opened again by a reload: journey-nav.ts)
let waiting: (() => void)[] = [];
const located = () => { const w = waiting; waiting = []; w.forEach((fn) => fn()); };
/** Resolves with the first fix of this visit (at once when there is one), when location fails, or after `ms`. */
export function whenLocated(ms: number): Promise<void> {
  if (userLngLat) return Promise.resolve();
  return new Promise((ok) => { waiting.push(ok); setTimeout(ok, ms); });
}

let lastSavedAt = 0;
let simulating = false; // you are at a made-up position (developer options): the phone's own fixes wait until it is given up
let lastRealPos: PositionFix | null = null; // the newest fix from the phone itself, to come back to after a simulated walk
export function onPosition(pos: PositionFix) {
  const lngLat: LngLat = [pos.coords.longitude, pos.coords.latitude];
  // (a fix without a place or an accuracy says nothing)
  if (!Number.isFinite(lngLat[0]) || !Number.isFinite(lngLat[1]) || !(pos.coords.accuracy >= 0)) return;
  if (!pos.simulated) {
    lastRealPos = pos;
    if (simulating) return; // or the next fix would take you straight back
  }
  if (!inSwitzerland(lngLat)) {
    showToast('You are outside Switzerland');
    return;
  }
  // When the fix was taken: a cached one can be minutes old, and may arrive after a newer precise one
  const now = Date.now();
  const takenAt = pos.timestamp > now - 864e5 ? Math.min(pos.timestamp, now) : now;
  if (raw && takenAt < raw.t) return;
  const acc = pos.coords.accuracy || 0;
  raw = { ll: lngLat, t: takenAt, acc };
  // (back from a walk of the developer options to an older real fix: what came after it is not the way you went)
  fixLog = fixLog.filter((f) => f.t < takenAt && f.t > takenAt - 150000);
  const hd = pos.coords.heading, v = pos.coords.speed;
  fixLog.push({ ll: lngLat, t: takenAt, acc, hd: hd != null && Number.isFinite(hd) ? hd : null, v: v != null && Number.isFinite(v) ? v : null });
  // "Adjust to how I walk" (Settings) measures your pace from these fixes; it does nothing while switched off
  if (!pos.simulated) WALK_PACE.fix({ ll: lngLat, acc, speed: pos.coords.speed, t: takenAt });
  // every fix as it is, left out below or not: the GPS course of the beam (a walk of the developer options too: it
  // tests the follow camera), and the add-ons that follow you (the 3D station view, through its own indoor filter)
  noteFix(lngLat, acc, pos.coords.heading, pos.coords.speed, takenAt);
  const fix = { ll: lngLat, accuracy: acc, heading: Number.isFinite(pos.coords.heading) ? pos.coords.heading! : undefined, at: takenAt };
  SLOTS.render('position', (fn) => fn(fix));
  // where you are: a coarse fix that cannot be is left out (where you are stays), unless the next one agrees with it
  if (!!pos.simulated !== lastSimulated) { lastSimulated = !!pos.simulated; filter.reset(); }
  accMarker.setLngLat(lngLat);
  const est = filter.update({ ll: lngLat, acc, t: takenAt, speed: v });
  if (!est.taken) { if (accMarker._map) updateAccuracy(); return; }
  userLngLat = est.ll;
  userAccuracy = est.acc;
  lastFixAt = takenAt;
  taken = raw;
  if (!pos.simulated && now - lastSavedAt > 30000) {
    lastSavedAt = now;
    try { localStorage.setItem('lastLocation', JSON.stringify(lngLat.map((x) => +x.toFixed(4)))); } catch (e) {}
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

export function onPositionError(err: GeolocationPositionError) {
  if (userLngLat) return; // keep the last known position
  located();
  const msg = err.code === 1
    ? 'Location access is off. Allow it in Settings › Safari › Location.'
    : 'Your location could not be found.';
  showToast(msg, 6000);
}

export function start() {
  map.on('zoom', updateAccuracy);
  startHeading(dotEl, () => (userMarker._map ? userMarker.getLngLat().toArray() as LngLat : null)); // the beam of which way you face
  if (!window.isSecureContext) {
    showToast('Open this page over HTTPS to use your location.', 8000);
  } else if (!('geolocation' in navigator)) {
    showToast('This browser does not support location.');
  } else {
    // The quick coarse fix and the precise live updates were already asked for in the <head> (EARLY_GEO)
    // (after this script has run: onPosition uses things declared further down)
    setTimeout(() => EARLY_GEO.attach(onPosition, onPositionError), 0);
  }
  // Developer options: walking a path drawn on the map puts your position at its end
  WALK_PACE.attach({
    map,
    position: (pos) => { simulating = true; centeredOnUser = true; onPosition(pos); }, // (don't jump the map to the first made-up fix)
    restore: () => {
      simulating = false;
      if (!lastRealPos) return; // no real position: you stay where the walk ended
      lastFixAt = 0;
      raw = taken = null;
      onPosition(lastRealPos);
    },
  });
}
