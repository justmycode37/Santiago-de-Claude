// ---------- Which way the phone faces: the compass, from the device orientation ----------
// No page state here, so the tests can run it (tools/test_compass.mts); the live compass at the end listens to the page
// only once something asks for it. The map's beam (src/app/heading.ts), Scan, AR and the indoor position use it.
import type { Fix } from './gps-filter.ts';

/** The parts of a DeviceOrientationEvent read here (iOS adds the webkit ones). */
export interface OrientationLike {
  alpha: number | null;
  beta: number | null;
  gamma: number | null;
  absolute?: boolean;
  webkitCompassHeading?: number | null;
  /** ± degrees; negative: the compass needs calibrating. */
  webkitCompassAccuracy?: number | null;
}

/** One compass reading: where you face (deg, clockwise from north) and how sure the phone is of it. */
interface CompassReading {
  deg: number;
  /** ± degrees as the phone reports it; null: it does not say (Android). */
  acc: number | null;
}

const R = Math.PI / 180;
export const angDiff = (a: number, b: number) => ((((a - b) % 360) + 540) % 360) - 180;
const norm = (d: number) => ((d % 360) + 360) % 360;

/** iOS says it has no usable compass heading (accuracy −1: unavailable or needing calibration, heading then 0). */
export const compassOff = (e: OrientationLike) => typeof e.webkitCompassAccuracy === 'number' && e.webkitCompassAccuracy < 0;

/** Where you face, from one orientation event; `screenAngle` is how the screen is turned (screen.orientation.angle).
 *  Flat, it is where the top of the screen points; upright, where the back camera looks; in between, a blend of the
 *  two weighted by how flat the screen lies, so tilting the phone never flips it and a roll of the wrist barely moves
 *  it. Null when the phone cannot tell: no compass relative to north (iOS's alpha is not), the screen facing the
 *  ground, or tilted about 55° away from you (top down, screen up), where you could be on either side of it. */
export function compassReading(e: OrientationLike, screenAngle = 0): CompassReading | null {
  if (typeof e.webkitCompassHeading === 'number' && e.webkitCompassHeading >= 0) {
    if (compassOff(e)) return null;
    // iOS: the compass heading of the phone's top, corrected for how the screen is turned
    const acc = typeof e.webkitCompassAccuracy === 'number' ? e.webkitCompassAccuracy : null;
    return { deg: norm(e.webkitCompassHeading + screenAngle), acc };
  }
  // W3C angles (R = Rz(α)·Rx(β)·Ry(γ), x east, y north, z up), only when relative to north
  if (e.absolute !== true || ![e.alpha, e.beta, e.gamma].every(Number.isFinite)) return null;
  const cA = Math.cos(e.alpha! * R), sA = Math.sin(e.alpha! * R), cB = Math.cos(e.beta! * R), sB = Math.sin(e.beta! * R);
  const cG = Math.cos(e.gamma! * R), sG = Math.sin(e.gamma! * R);
  const up = cB * cG; // how much the screen faces the sky: 1 flat, 0 upright, below 0 past it
  if (up < -0.7) return null; // the screen faces the ground
  // the top of the screen: the device's +y, or its +x / −x / −y when the screen is turned
  const sT = Math.sin(screenAngle * R), cT = Math.cos(screenAngle * R);
  const xE = cA * cG - sA * sB * sG, xN = sA * cG + cA * sB * sG; // device +x
  const yE = -sA * cB, yN = cA * cB; // device +y
  const camE = -cA * sG - sA * sB * cG, camN = -sA * sG + cA * sB * cG; // device −z: the back camera
  // the screen's top as much as the screen lies flat, the camera as much as it stands up
  const top = Math.max(up, 0), cam = 1 - up;
  const east = top * (sT * xE + cT * yE) + cam * camE;
  const north = top * (sT * xN + cT * yN) + cam * camN;
  if (Math.hypot(east, north) < 0.25) return null;
  return { deg: norm(Math.atan2(east, north) / R), acc: null };
}

/** cameraReading(): where the back camera looks, how sure the phone is of it (± deg), and how far up it looks (W3C:
 *  −1 straight down … 1 straight up; iOS: not known). */
interface CameraReading { deg: number; acc: number; up: number | null }
/** Where the back camera looks (deg, clockwise from north), from one orientation event, as Scan and AR need it: the
 *  camera's own direction (W3C: device −z), not the blend of compassReading(). iOS: its compass heading corrected for
 *  how the screen is turned, less sure (±60°) while the phone lies flat (the camera looks at the ground). Null when the
 *  phone cannot tell: no compass relative to north, iOS's compass needing calibration, or the camera pointing (nearly)
 *  straight down or up. How steep is too steep beyond that is the caller's (`up`). */
export function cameraReading(e: OrientationLike, screenAngle = 0): CameraReading | null {
  if (typeof e.webkitCompassHeading === 'number' && e.webkitCompassHeading >= 0) {
    if (compassOff(e)) return null;
    const a = e.webkitCompassAccuracy;
    const acc = e.beta != null && Math.abs(e.beta) < 25 ? 60 : typeof a === 'number' && a > 0 ? Math.max(10, a) : 30;
    return { deg: norm(e.webkitCompassHeading + screenAngle), acc, up: null };
  }
  if (e.absolute !== true || ![e.alpha, e.beta].every(Number.isFinite)) return null;
  const a = e.alpha! * R, b = e.beta! * R, g = (e.gamma || 0) * R;
  const east = -(Math.cos(a) * Math.sin(g) + Math.sin(a) * Math.sin(b) * Math.cos(g));
  const north = -(Math.sin(a) * Math.sin(g) - Math.cos(a) * Math.sin(b) * Math.cos(g));
  const up = -Math.cos(b) * Math.cos(g);
  if (Math.hypot(east, north) < 0.35) return null; // pointing at the ground or the sky
  return { deg: norm(Math.atan2(east, north) / R), acc: 25, up };
}

/** How far true north lies east of magnetic north in Switzerland (deg), at a longitude and a time (ms). The phones'
 *  compasses point to magnetic north (iOS's webkitCompassHeading, as Apple documents it; the absolute angles of the
 *  W3C event, whose frame is magnetic north), GPS's course and the map to true north. Fitted to NOAA's World Magnetic
 *  Model 2025 (Geneva 3.1°, Bern 3.4°, Zürich 3.7°, St. Gallen 3.8° in late 2026; +0.13° a year): within 0.1° of it
 *  across the country, against the model's own ±0.4°. The model holds until 2030. */
export function swissDeclination(lng: number, t: number) {
  const year = 1970 + t / 31557600000;
  return 3.28 + 0.234 * (lng - 7.44) + 0.126 * (Math.min(2030, Math.max(2026, year)) - 2026);
}

/** Which way b lies from a (deg clockwise from north; flat, fine over the few hundred metres it is used for). */
export function bearingDeg(a: readonly [number, number], b: readonly [number, number]) {
  const kx = Math.cos(((a[1] + b[1]) / 2) * R);
  return norm(Math.atan2((b[0] - a[0]) * kx, b[1] - a[1]) / R);
}
const metres = (a: readonly [number, number], b: readonly [number, number]) =>
  Math.hypot((b[0] - a[0]) * 111320 * Math.cos(((a[1] + b[1]) / 2) * R), (b[1] - a[1]) * 110540);

/** The direction you go, as the GPS fixes say it: deg, half the angle it may be off (deg), when (ms: the fix it is of). */
export interface Course { deg: number; spread: number; at: number }
/** What a caller asks of a direction from the fixes: measured between fixes at most `withinMs` apart, both as accurate
 *  as `maxAcc` (m), and at least `minM` apart (and further than both may be off); the phone's own course counts from
 *  `courseMinV` (m/s). */
export interface CourseNeed { withinMs: number; maxAcc: number; minM: number; courseMinV: number }

/** The direction you go at the newest of `fixes` (oldest first), as the fixes say it: the course the phone reports with
 *  it (iOS does while you move, Android often does not) at `need.courseMinV` or faster, else the line to it from the
 *  newest fix before it that is clearly further away than both may be off. Null: not moved far enough within
 *  `need.withinMs`, or the fixes too rough. The one way the page tells which way you go from GPS: the beam and the
 *  follow camera (src/app/heading.ts), the walks asked again from where you are, and which vehicle you are on
 *  (src/app/ride-detect.ts), each with its own need. */
export function courseOf(fixes: readonly Fix[], need: CourseNeed): Course | null {
  const z = fixes[fixes.length - 1];
  if (!z) return null;
  if (z.course != null && Number.isFinite(z.course) && z.course >= 0 && z.speed != null && Number.isFinite(z.speed) && z.speed >= need.courseMinV) {
    return { deg: norm(z.course), spread: 25, at: z.t };
  }
  if (!(z.acc <= need.maxAcc)) return null;
  for (let k = fixes.length - 2; k >= 0; k--) {
    const a = fixes[k];
    if (z.t - a.t > need.withinMs) break;
    if (!(a.acc <= need.maxAcc) || a.t >= z.t) continue; // (a rough fix is no place to measure from)
    const d = metres(a.ll, z.ll), noise = a.acc + z.acc;
    if (d < Math.max(need.minM, noise)) continue; // not yet clearly further than the fixes may be off
    return { deg: bearingDeg(a.ll, z.ll), spread: Math.min(45, Math.max(12, Math.atan2(noise, d) / R)), at: z.t };
  }
  return null;
}

/** Narrowest and widest the beam gets (half its angle, deg). */
export const SPREAD_MIN = 15, SPREAD_MAX = 70;
/** Half-angle for a phone that does not say how sure it is, when it holds steady. */
const SPREAD_UNKNOWN = 22;

/** Smooths the readings into the beam's direction and its width: half the angle it covers (deg), the uncertainty.
 *  The width is what the phone reports (iOS), at least how much the readings jump about, never under SPREAD_MIN. */
export class CompassFilter {
  deg: number | null = null;
  spread = SPREAD_MAX;
  at = -Infinity;
  private jitter = 0; // mean squared jump between a reading and the smoothed direction (deg²)

  update(r: CompassReading, t: number) {
    const gap = t - this.at > 2000;
    this.at = t;
    if (this.deg == null || gap) {
      this.deg = r.deg;
      this.jitter = 15 * 15;
    } else {
      const d = angDiff(r.deg, this.deg);
      this.deg = norm(this.deg + d * 0.25);
      this.jitter = 0.92 * this.jitter + 0.08 * d * d;
    }
    const reported = r.acc != null ? r.acc : SPREAD_UNKNOWN;
    const target = Math.min(SPREAD_MAX, Math.max(SPREAD_MIN, reported, 1.5 * Math.sqrt(this.jitter)));
    this.spread = gap ? target : this.spread + (target - this.spread) * 0.1;
    return this;
  }
}

// ---------- The phone's compass, live: the one the page reads ----------
// Listened to once something asks for it (startCompass(), onCompass()): every reading, turned from magnetic to true
// north where you are (setCompassPlace()) and smoothed (CompassFilter), twice: where the phone faces (compassReading():
// the top of the screen as it lies flat, the back camera as it stands up; compassNow()), and where the camera looks
// (cameraReading(); cameraNow()). The beam on the map (src/app/heading.ts), Scan and
// AR (src/stopvision.ts, src/extensions/ar/) and the indoor position (src/indoorloc.ts) all read this one. Nothing here
// touches the page until then, so the tests import this file as it is.

/** Where the phone faces now (deg clockwise from true north), half the angle it may be off (deg), and when it was last
 *  read (ms, Date.now()). */
export interface CompassNow { deg: number; spread: number; at: number }
/** Called with every orientation event (`e`, its angles; `read`: it gave a reading of where the phone faces; `camera`:
 *  of where the camera looks, cameraNow()), and with null when the compass is gone (iOS says it is off, the sensor is
 *  gone, the page is hidden). */
type CompassListener = (e: OrientationLike | null, read: boolean, camera: boolean) => void;
/** cameraNow(): also the newest reading's own accuracy (± deg, as the phone or cameraReading() gives it). */
export interface CameraNow extends CompassNow { acc: number }

/** The page, as far as the live compass needs it (none in the tests, which run in node: checked without the DOM's
 *  types). */
interface PageLike {
  addEventListener(type: string, fn: (e: Event) => void): void;
  removeEventListener(type: string, fn: (e: Event) => void): void;
  DeviceOrientationEvent?: unknown;
  DeviceMotionEvent?: unknown;
  screen?: { orientation?: { angle: number } };
  /** Older iOS: how the screen is turned, before screen.orientation. */
  orientation?: number;
  document: { hidden: boolean; addEventListener(type: string, fn: () => void): void };
}
const page = (): PageLike | null => ('document' in globalThis ? (globalThis as unknown as PageLike) : null);

// where the camera looks: every reading of it (AR), and those not steeply down (Scan, as it read them: cameraNow(true))
const live = new CompassFilter(), liveCam = new CompassFilter(), liveLevel = new CompassFilter();
let camLast: CameraReading | null = null, levelLast: CameraReading | null = null;
const liveFns = new Set<CompassListener>();
let liveOn = false, liveSource = '', liveLng = 7.44; // (Bern until where you are is known)

/** Where the phone faces now, while the compass is on (it stays on while the phone holds still: browsers send no
 *  reading then, so a quiet compass is not a gone one); null when off. Callers ask for it as fresh as they need it. */
export function compassNow(): CompassNow | null {
  return live.deg != null && live.at > -Infinity ? { deg: live.deg, spread: live.spread, at: live.at } : null;
}
/** Where the back camera looks now (as compassNow()), while the compass is on and the camera's direction can be told;
 *  `level`: from the readings with the camera not looking steeply down only. */
export function cameraNow(level = false): CameraNow | null {
  const f = level ? liveLevel : liveCam, last = level ? levelLast : camLast;
  return f.deg != null && f.at > -Infinity && last ? { deg: f.deg, spread: f.spread, at: f.at, acc: last.acc } : null;
}
const notify = (e: OrientationLike | null, read: boolean, camera = false) => {
  for (const fn of [...liveFns]) { try { fn(e, read, camera); } catch (err) { console.error(err); } }
};
/** The compass is gone until its next reading. */
function dropCompass() { live.at = liveCam.at = liveLevel.at = -Infinity; notify(null, false); }
function onLiveOrientation(ev: Event) {
  const e = ev as Event & OrientationLike, W = page()!;
  const turn = (W.screen && W.screen.orientation ? W.screen.orientation.angle : W.orientation) || 0;
  const r = compassReading(e, turn), cam = cameraReading(e, turn), now = Date.now();
  if (cam) {
    const seen = { deg: (cam.deg + swissDeclination(liveLng, now) + 360) % 360, acc: cam.acc };
    camLast = cam;
    liveCam.update(seen, now);
    if (cam.up == null || cam.up >= -0.85) { levelLast = cam; liveLevel.update(seen, now); }
  }
  if (!r) {
    // iOS says its compass is off, or the sensor is gone (an event without angles); else held at an angle that
    // cannot tell, or an event not relative to north: the last direction stays. Only the stream the readings come
    // from can say it is gone (Chrome sends both kinds, and one without angles at first on a computer).
    if (compassOff(e) || (ev.type === liveSource && e.alpha == null && e.webkitCompassHeading == null)) dropCompass();
    else notify(e, false, !!cam);
    return;
  }
  liveSource = ev.type;
  live.update({ deg: (r.deg + swissDeclination(liveLng, now) + 360) % 360, acc: r.acc }, now);
  notify(e, true, !!cam);
}
/** Listens to the compass (again: WebKit starts the sensor for a listener added once access is granted). Android: the
 *  absolute event is the one relative to north; iOS has only the other, with its compass heading. Both are listened
 *  to: the reading decides which one says where north is (compassReading()). */
export function startCompass() {
  const W = page();
  if (!W || !W.DeviceOrientationEvent) return;
  for (const type of ['deviceorientationabsolute', 'deviceorientation']) {
    W.removeEventListener(type, onLiveOrientation);
    W.addEventListener(type, onLiveOrientation);
  }
  if (liveOn) return;
  liveOn = true;
  W.document.addEventListener('visibilitychange', () => { if (W.document.hidden) dropCompass(); });
}
/** fn is called with every orientation event (CompassListener); the compass is listened to from then on. Returns its
 *  remover. */
export function onCompass(fn: CompassListener): () => void {
  liveFns.add(fn);
  if (!liveOn) startCompass();
  return () => { liveFns.delete(fn); };
}
/** Where you are (longitude), for the declination. */
export function setCompassPlace(lng: number) { if (Number.isFinite(lng)) liveLng = lng; }

/** The motion and orientation sensors' constructors: on iOS (13+), access must be asked for, from a tap. */
type Askable = { requestPermission?: (absolute?: boolean) => Promise<string> };
const sensorOf = (which: 'orientation' | 'motion') => {
  const W = page();
  return (W && (which === 'orientation' ? W.DeviceOrientationEvent : W.DeviceMotionEvent)) as Askable | undefined;
};
const askerOf = (which: 'orientation' | 'motion'): Askable | null => {
  const C = sensorOf(which);
  return C && typeof C.requestPermission === 'function' ? C : null;
};
/** The page must ask for the sensor (iOS) before it sends anything. */
export const sensorNeedsAsking = (which: 'orientation' | 'motion') => !!askerOf(which);
/** Asks for the orientation sensor (the compass; with the magnetometer: W3C's `absolute`) or the motion sensor (the
 *  gyro), where the browser wants it asked (iOS, from a tap: put both questions in the same one): 'granted' or
 *  'denied'; 'granted' where nothing needs asking, 'unavailable' where the browser has no such sensor. Rejects when the
 *  question could not be put (not from a tap). Access to the compass given: it is listened to again. */
export function askSensor(which: 'orientation' | 'motion'): Promise<'granted' | 'denied' | 'unavailable'> {
  if (!sensorOf(which)) return Promise.resolve('unavailable');
  const ask = askerOf(which);
  if (!ask) return Promise.resolve('granted');
  let p: Promise<string>;
  try { p = which === 'orientation' ? ask.requestPermission!(true) : ask.requestPermission!(); } catch (e) { return Promise.reject(e); }
  return p.then((s) => {
    if (s !== 'granted') return 'denied';
    if (which === 'orientation' && liveOn) startCompass();
    return 'granted';
  });
}
