// Device compass & heading (DOM-free core + lazy live browser adapter).
import type { Fix } from './gps-filter.ts';
import { bearingDeg, distM } from './geo.ts';

export interface OrientationLike {
  alpha: number | null;
  beta: number | null;
  gamma: number | null;
  absolute?: boolean;
  webkitCompassHeading?: number | null;
  webkitCompassAccuracy?: number | null;
}
export interface Course { deg: number; spread: number; at: number }
export interface CourseNeed { withinMs: number; maxAcc: number; minM: number; courseMinV: number }
export interface CompassNow { deg: number; spread: number; at: number }
export interface CameraNow extends CompassNow { acc: number }
type CompassReading = { deg: number; acc: number | null };
type CompassListener = (e: OrientationLike | null, read: boolean, camera: boolean) => void;

const R = Math.PI / 180, SPREAD_UNKNOWN = 22;
export const SPREAD_MIN = 15, SPREAD_MAX = 70;
export const angDiff = (a: number, b: number) => ((((a - b) % 360) + 540) % 360) - 180;
const norm = (d: number) => ((d % 360) + 360) % 360;
export const compassOff = (e: OrientationLike) => typeof e.webkitCompassAccuracy === 'number' && e.webkitCompassAccuracy < 0;
const iosDeg = (e: OrientationLike, turn: number) =>
  typeof e.webkitCompassHeading === 'number' && e.webkitCompassHeading >= 0 ? (compassOff(e) ? null : norm(e.webkitCompassHeading + turn)) : undefined;

/** Blended heading (deg CW from magnetic north): screen top when flat, back camera when upright (W3C R = Rz·Rx·Ry). */
export function compassReading(e: OrientationLike, screenAngle = 0): CompassReading | null {
  const ios = iosDeg(e, screenAngle);
  if (ios !== undefined) return ios == null ? null : { deg: ios, acc: typeof e.webkitCompassAccuracy === 'number' ? e.webkitCompassAccuracy : null };
  if (e.absolute !== true || ![e.alpha, e.beta, e.gamma].every(Number.isFinite)) return null;
  const cA = Math.cos(e.alpha! * R), sA = Math.sin(e.alpha! * R), cB = Math.cos(e.beta! * R), sB = Math.sin(e.beta! * R);
  const cG = Math.cos(e.gamma! * R), sG = Math.sin(e.gamma! * R), up = cB * cG;
  if (up < -0.7) return null;
  const sT = Math.sin(screenAngle * R), cT = Math.cos(screenAngle * R), top = Math.max(up, 0), cam = 1 - up;
  const east = top * (sT * (cA * cG - sA * sB * sG) - cT * sA * cB) + cam * (-cA * sG - sA * sB * cG);
  const north = top * (sT * (sA * cG + cA * sB * sG) + cT * cA * cB) + cam * (-sA * sG + cA * sB * cG);
  return Math.hypot(east, north) < 0.25 ? null : { deg: norm(Math.atan2(east, north) / R), acc: null };
}
/** Back camera direction (device -z, deg CW from magnetic north), accuracy (±deg), and pitch up (-1..1). */
export function cameraReading(e: OrientationLike, screenAngle = 0): { deg: number; acc: number; up: number | null } | null {
  const ios = iosDeg(e, screenAngle);
  if (ios !== undefined) {
    const a = e.webkitCompassAccuracy;
    const acc = e.beta != null && Math.abs(e.beta) < 25 ? 60 : typeof a === 'number' && a > 0 ? Math.max(10, a) : 30;
    return ios == null ? null : { deg: ios, acc, up: null };
  }
  if (e.absolute !== true || ![e.alpha, e.beta].every(Number.isFinite)) return null;
  const a = e.alpha! * R, b = e.beta! * R, g = (e.gamma || 0) * R;
  const east = -(Math.cos(a) * Math.sin(g) + Math.sin(a) * Math.sin(b) * Math.cos(g));
  const north = -(Math.sin(a) * Math.sin(g) - Math.cos(a) * Math.sin(b) * Math.cos(g));
  return Math.hypot(east, north) < 0.35 ? null : { deg: norm(Math.atan2(east, north) / R), acc: 25, up: -Math.cos(b) * Math.cos(g) };
}
/** Swiss magnetic declination (deg east of magnetic north, WMM 2025 fit for 2026–2030). */
export const swissDeclination = (lng: number, t: number) =>
  3.28 + 0.234 * (lng - 7.44) + 0.126 * (Math.min(2030, Math.max(2026, 1970 + t / 31557600000)) - 2026);
export function courseOf(fixes: readonly Fix[], need: CourseNeed): Course | null {
  const z = fixes[fixes.length - 1];
  if (!z) return null;
  if (Number.isFinite(z.course) && z.course! >= 0 && Number.isFinite(z.speed) && z.speed! >= need.courseMinV) {
    return { deg: norm(z.course!), spread: 25, at: z.t };
  }
  if (!(z.acc <= need.maxAcc)) return null;
  for (let k = fixes.length - 2; k >= 0; k--) {
    const a = fixes[k];
    if (z.t - a.t > need.withinMs) break;
    if (!(a.acc <= need.maxAcc) || a.t >= z.t) continue;
    const d = distM(a.ll, z.ll), noise = a.acc + z.acc;
    if (d >= Math.max(need.minM, noise)) {
      return { deg: bearingDeg(a.ll, z.ll), spread: Math.min(45, Math.max(12, Math.atan2(noise, d) / R)), at: z.t };
    }
  }
  return null;
}
export class CompassFilter {
  deg: number | null = null;
  spread = SPREAD_MAX;
  at = -Infinity;
  acc: number | null = null;
  private jitter = 0;
  update(r: CompassReading, t: number) {
    const gap = this.deg == null || t - this.at > 2000, d = gap ? 0 : angDiff(r.deg, this.deg!);
    [this.at, this.acc, this.deg, this.jitter] = [t, r.acc, gap ? r.deg : norm(this.deg! + d * 0.25), gap ? 225 : 0.92 * this.jitter + 0.08 * d * d];
    const target = Math.min(SPREAD_MAX, Math.max(SPREAD_MIN, r.acc ?? SPREAD_UNKNOWN, 1.5 * Math.sqrt(this.jitter)));
    this.spread = gap ? target : this.spread + (target - this.spread) * 0.1;
    return this;
  }
  now(): CompassNow | null {
    return this.deg != null && this.at > -Infinity ? { deg: this.deg, spread: this.spread, at: this.at } : null;
  }
}

interface PageLike {
  addEventListener(type: string, fn: (e: Event) => void): void;
  removeEventListener(type: string, fn: (e: Event) => void): void;
  DeviceOrientationEvent?: unknown;
  DeviceMotionEvent?: unknown;
  screen?: { orientation?: { angle: number } };
  orientation?: number;
  document: { hidden: boolean; addEventListener(type: string, fn: () => void): void };
}
const page = (): PageLike | null => ('document' in globalThis ? (globalThis as unknown as PageLike) : null);
const live = new CompassFilter(), liveCam = new CompassFilter(), liveLevel = new CompassFilter(), liveFns = new Set<CompassListener>();
let liveOn = false, liveSource = '', liveLng = 7.44;
export const compassNow = (): CompassNow | null => live.now();
export function cameraNow(level = false): CameraNow | null {
  const f = level ? liveLevel : liveCam, s = f.now();
  return s && f.acc != null ? { ...s, acc: f.acc } : null;
}
const notify = (e: OrientationLike | null, read: boolean, camera = false) => {
  for (const fn of [...liveFns]) try { fn(e, read, camera); } catch (err) { console.error(err); }
};
const dropCompass = () => {
  live.at = liveCam.at = liveLevel.at = -Infinity;
  notify(null, false);
};
function onLiveOrientation(ev: Event) {
  const e = ev as Event & OrientationLike, W = page()!, turn = (W.screen?.orientation?.angle ?? W.orientation) || 0;
  const r = compassReading(e, turn), cam = cameraReading(e, turn), now = Date.now(), decl = swissDeclination(liveLng, now);
  const feed = (f: CompassFilter, x: CompassReading) => f.update({ deg: norm(x.deg + decl), acc: x.acc }, now);
  if (cam) feed(liveCam, cam);
  if (cam && (cam.up == null || cam.up >= -0.85)) feed(liveLevel, cam);
  if (r) {
    liveSource = ev.type;
    feed(live, r);
    notify(e, true, !!cam);
  } else if (compassOff(e) || (ev.type === liveSource && e.alpha == null && e.webkitCompassHeading == null)) dropCompass();
  else notify(e, false, !!cam);
}
export function startCompass() {
  const W = page();
  if (!W?.DeviceOrientationEvent) return;
  for (const type of ['deviceorientationabsolute', 'deviceorientation']) {
    W.removeEventListener(type, onLiveOrientation);
    W.addEventListener(type, onLiveOrientation);
  }
  if (liveOn) return;
  liveOn = true;
  W.document.addEventListener('visibilitychange', () => { if (W.document.hidden) dropCompass(); });
}
export function onCompass(fn: CompassListener): () => void {
  liveFns.add(fn);
  if (!liveOn) startCompass();
  return () => { liveFns.delete(fn); };
}
export const setCompassPlace = (lng: number) => { if (Number.isFinite(lng)) liveLng = lng; };
type SensorCtor = { requestPermission?: (absolute?: boolean) => Promise<string> };
const sensorOf = (w: 'orientation' | 'motion') =>
  page()?.[w === 'orientation' ? 'DeviceOrientationEvent' : 'DeviceMotionEvent'] as SensorCtor | undefined;
export const sensorNeedsAsking = (w: 'orientation' | 'motion') => typeof sensorOf(w)?.requestPermission === 'function';
export async function askSensor(which: 'orientation' | 'motion'): Promise<'granted' | 'denied' | 'unavailable'> {
  const s = sensorOf(which);
  if (!s) return 'unavailable';
  if (typeof s.requestPermission !== 'function') return 'granted';
  if ((await (which === 'orientation' ? s.requestPermission(true) : s.requestPermission())) !== 'granted') return 'denied';
  if (which === 'orientation' && liveOn) startCompass();
  return 'granted';
}
