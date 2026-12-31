// Where you are on the map: marker, accuracy halo, heading beam, and walk-pace attachment.
// Pure GPS state & permission recovery live in geo-core.ts so Now/shell don't pull in the map.
import { Mark } from '../map-engine/marks.ts';
import { LIES, map } from './map.ts';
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
const accMarker = new Mark(accEl);
export const userMarker = new Mark(dotEl);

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
  const flat = deg - map.bearing,
    at = S.where?.();
  if (!at || map.pitch < 1) return flat;
  const r = (deg * Math.PI) / 180,
    a = map.spot(at),
    b = map.spot(offset(at, 20 * Math.sin(r), 20 * Math.cos(r)));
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
  let lay = '';
  map.hear('moves', () => {
    const now = [map.bearing, map.pitch].join();
    if (now !== lay) (lay = now), redrawBeam();
  });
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

let shownZoom = NaN;
function updateAccuracy() {
  const fix = takenFix(),
    zooms = map.moves && map.zoom !== shownZoom;
  shownZoom = map.zoom;
  if (!fix) return;
  const d = Math.min((2 * fix.acc) / metresPerPixel(fix.ll[1], map.zoom), 4000);
  Object.assign(accEl.style, {
    transition: zooms ? 'none' : '',
    width: `${d}px`,
    height: `${d}px`,
    display: d < 40 ? 'none' : '',
  });
}

registerGeoMapHooks({
  onTaken(ll, alreadyCentered) {
    accMarker.show(map, takenFix()!.ll);
    userMarker.show(map, ownDot() || ll);
    updateAccuracy();
    if (!alreadyCentered && !destMarker.at && !startMarker.at) {
      map.go({ center: ll, zoom: 15, pitch: LIES });
      return true;
    }
    return false;
  },
  onProgress: () => scheduleProgress(),
  offscreen: (ll) => !map.sees(ll),
  onClear() {
    accMarker.remove();
    userMarker.remove();
    S.anchor = S.course = null;
    clearTimeout(S.staleTimer);
    beam.classList.remove('on');
  },
});

export function start() {
  map.hear('moves', () => map.zoom !== shownZoom && updateAccuracy());
  map.hear('rests', syncWatch);
  map.hear('starts', ({ hand }) => hand && viewChosen());
  startHeading(dotEl, () => (userMarker.isOn ? userMarker.at : null));
  startGeoCore();
  WALK_PACE.attach({
    map,
    onFix,
    position: simulatePosition,
    restore: restorePosition,
  });
}
