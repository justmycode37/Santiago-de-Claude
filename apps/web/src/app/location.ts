// MapLibre geolocation markers, accuracy halo, heading beam, and walk-pace attachment.
// Pure GPS state & permission recovery live in geo-core.ts so Now/shell don't pull in MapLibre.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { destMarker, startMarker } from './search.ts';
import { scheduleProgress } from './live-line.ts';
import { WALK_PACE } from '../walk-pace.ts';
import type { Fix } from '../gps-filter.ts';
import {
  angDiff,
  askSensor,
  compassNow,
  courseOf,
  onCompass,
  sensorNeedsAsking,
  setCompassPlace,
  type Course,
  type CourseNeed,
} from '../compass.ts';
import { flagKey } from '../store.ts';
import { metresPerPixel, offset } from '../geo.ts';
import { ownDot } from './own-vehicle.ts';
import { mk } from '../dom.ts';
import {
  blockedText,
  fixAge,
  fixComing,
  fixTime,
  gpsOn,
  hereLately,
  hereNow,
  inSwitzerland,
  isOutside,
  onFix,
  onPosition,
  onPositionError,
  requestPosition,
  onceHere,
  recentFixList,
  recoverWatch,
  registerGeoMapHooks,
  resetGeoCore,
  restorePosition,
  simulatePosition,
  syncWatch,
  sayBlocked,
  startGeoCore,
  takenFix,
  userAccuracy,
  userLngLat,
  viewChosen,
  viewChosenYet,
  whenLocated,
} from './geo-core.ts';

if (import.meta.url.includes('?')) resetGeoCore();

export {
  blockedText,
  fixAge,
  fixComing,
  fixTime,
  gpsOn,
  hereLately,
  hereNow,
  inSwitzerland,
  isOutside,
  onFix,
  onPosition,
  onPositionError,
  requestPosition,
  onceHere,
  recentFixList,
  recoverWatch,
  sayBlocked,
  takenFix,
  userAccuracy,
  userLngLat,
  viewChosen,
  viewChosenYet,
  whenLocated,
};

const accEl = mk('div', 'user-accuracy'),
  dotEl = mk('div', 'user-dot'),
  beam = mk('div', 'user-beam');
dotEl.setAttribute('aria-hidden', 'true');
const accMarker = new maplibregl.Marker({ element: accEl });
export const userMarker = new maplibregl.Marker({ element: dotEl });

const COURSE_FRESH = 20000,
  DENIED = flagKey('compassDenied');
const COURSE: CourseNeed = { withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1 },
  WALK_COURSE = { spread: 45, ageMs: 10000 };
const S = {
  course: null as Course | null,
  anchor: null as Fix | null,
  where: null as (() => LngLat | null) | null,
  frame: 0,
  staleTimer: undefined as ReturnType<typeof setTimeout> | undefined,
  asking: null as Promise<boolean> | null,
};

const finite = (x: number | null | undefined): x is number => x != null && Number.isFinite(x);
const freshCourse = (): Course | null => (S.course && Date.now() - S.course.at < COURSE_FRESH ? S.course : null);
const compassHeading = () => ((c) => (c && c.spread <= 45 ? { deg: c.deg, spread: c.spread } : null))(compassNow());

export function headingFor(onRide: boolean): { deg: number; spread: number } | null {
  const k = freshCourse(),
    c = compassHeading();
  if (onRide || !c || !k) return onRide ? k : c || k;
  const d = angDiff(k.deg, c.deg),
    wc = 1 / (c.spread * c.spread),
    wk = 1 / (k.spread * k.spread);
  return Math.abs(d) > 60
    ? c
    : { deg: (c.deg + (d * wk) / (wc + wk) + 360) % 360, spread: Math.min(c.spread, k.spread) };
}

function screenAngle(deg: number) {
  const flat = deg - map.getBearing(),
    at = S.where?.();
  if (!at || map.getPitch() < 1) return flat;
  const r = (deg * Math.PI) / 180,
    a = map.project(at),
    b = map.project(offset(at, 20 * Math.sin(r), 20 * Math.cos(r)));
  return Math.hypot(b.x - a.x, b.y - a.y) < 1 ? flat : (Math.atan2(b.x - a.x, a.y - b.y) * 180) / Math.PI;
}

function drawBeam() {
  const c = compassHeading(),
    src = c || freshCourse();
  S.frame = 0;
  beam.classList.toggle('on', !!src);
  clearTimeout(S.staleTimer);
  if (!src) return;
  beam.style.transform = `rotate(${screenAngle(src.deg).toFixed(1)}deg)`;
  beam.style.setProperty('--s', `${src.spread.toFixed(1)}deg`);
  beam.style.setProperty('--a', Math.min(1, 0.45 + 15 / src.spread).toFixed(2));
  if (!c) S.staleTimer = setTimeout(drawBeam, 1000);
}
const redrawBeam = () => {
  if (!S.frame) S.frame = requestAnimationFrame(drawBeam);
};

export const walkCourse = (fixAt: number): number | null =>
  S.course &&
  fixAt - S.course.at <= WALK_COURSE.ageMs &&
  S.course.at <= fixAt + 1000 &&
  S.course.spread <= WALK_COURSE.spread
    ? S.course.deg
    : null;

function noteFix(fix: Fix, _recent: readonly Fix[], taken: boolean) {
  setCompassPlace(fix.ll[0]);
  if (!taken || (S.course && fix.t < S.course.at)) return;
  const before = S.course,
    good = fix.acc <= COURSE.maxAcc ? fix : null,
    slow = finite(fix.speed) && fix.speed < 0.5;
  const k = slow ? null : courseOf(S.anchor ? [S.anchor, fix] : [fix], COURSE);
  if (slow || k) Object.assign(S, { course: k, anchor: good });
  else if (good && (!S.anchor || fix.t - S.anchor.t > COURSE.withinMs || fix.t <= S.anchor.t)) S.anchor = good;
  if (S.course !== before) redrawBeam();
}

export function askForCompass(explicit: boolean): Promise<boolean> {
  if (!sensorNeedsAsking('orientation')) return Promise.resolve(!!window.DeviceOrientationEvent);
  if (compassNow()) return Promise.resolve(true);
  const off = () => (
    explicit && showToast('Compass access is off, so the map cannot show which way you face.', 6000), false
  );
  if (S.asking) return explicit ? S.asking.then((ok) => ok || off()) : S.asking;
  if (DENIED.get() && !explicit) return Promise.resolve(false);
  return (S.asking = askSensor('orientation')
    .then((s) => (DENIED.set(s !== 'granted'), s === 'granted' || off()), off)
    .finally(() => {
      S.asking = null;
    }));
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
  document.addEventListener(
    'click',
    (e) =>
      ((t, onDot) =>
        (onDot || !t.closest?.('input, textarea, select, [contenteditable]')) &&
        (onDot || dot.isConnected) &&
        void askForCompass(onDot))(e.target as Element, !!(e.target as Element).closest?.('.user-dot')),
    true,
  );
}

function updateAccuracy() {
  const fix = takenFix();
  if (!fix) return;
  const d = Math.min((2 * fix.acc) / metresPerPixel(fix.ll[1], map.getZoom()), 4000);
  Object.assign(accEl.style, {
    transition: map.isZooming() ? 'none' : '',
    width: `${d}px`,
    height: `${d}px`,
    display: d < 40 ? 'none' : '',
  });
}

registerGeoMapHooks({
  onTaken(ll, alreadyCentered) {
    accMarker.setLngLat(takenFix()!.ll);
    userMarker.setLngLat(ownDot() || ll);
    if (!userMarker._map) accMarker.addTo(map), userMarker.addTo(map);
    updateAccuracy();
    if (!alreadyCentered && !destMarker._map && !startMarker._map) {
      map.jumpTo({ center: ll, zoom: 15 });
      return true;
    }
    return false;
  },
  onProgress: () => scheduleProgress(),
  offscreen: (ll) => !map.getBounds().contains(ll),
  onClear() {
    accMarker.remove?.();
    userMarker.remove?.();
    S.anchor = S.course = null;
    clearTimeout(S.staleTimer);
    beam.classList.remove('on');
  },
});

export function start() {
  map.on('zoom', updateAccuracy);
  map.on('moveend', syncWatch);
  map.on('movestart', (e) => (e as { originalEvent?: Event }).originalEvent && viewChosen());
  startHeading(dotEl, () => (userMarker._map ? (userMarker.getLngLat().toArray() as LngLat) : null));
  startGeoCore();
  WALK_PACE.attach({
    map,
    onFix,
    position: simulatePosition,
    restore: restorePosition,
  });
}
