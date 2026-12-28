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
export interface CompassNow {
  deg: number;
  spread: number;
  at: number;
}
export type Course = CompassNow;
export interface CourseNeed {
  withinMs: number;
  maxAcc: number;
  minM: number;
  courseMinV: number;
}
export interface CameraNow extends CompassNow {
  acc: number;
}
interface PageLike {
  DeviceOrientationEvent?: { requestPermission?: (a?: boolean) => Promise<string> };
  DeviceMotionEvent?: { requestPermission?: () => Promise<string> };
  orientation?: number;
  screen?: { orientation?: { angle?: number } };
  document: { hidden: boolean; addEventListener(t: string, fn: () => void): void };
  addEventListener(t: string, fn: (ev: Event) => void): void;
  removeEventListener(t: string, fn: (ev: Event) => void): void;
}
const R = Math.PI / 180,
  SPREAD_UNKNOWN = 22,
  norm = (d: number) => ((d % 360) + 360) % 360;
export const SPREAD_MIN = 15,
  SPREAD_MAX = 70,
  angDiff = (a: number, b: number) => ((((a - b) % 360) + 540) % 360) - 180;
export const compassOff = (e: OrientationLike) =>
  typeof e.webkitCompassAccuracy === 'number' && e.webkitCompassAccuracy < 0;
function readOrientation(
  e: OrientationLike,
  turn: number,
  cam: boolean,
): { deg: number; acc: number | null; up: number | null } | null {
  const h = e.webkitCompassHeading,
    a = e.webkitCompassAccuracy;
  if (typeof h === 'number' && h >= 0)
    return compassOff(e)
      ? null
      : {
          deg: norm(h + turn),
          up: null,
          acc: cam
            ? e.beta != null && Math.abs(e.beta) < 25
              ? 60
              : typeof a === 'number' && a > 0
                ? Math.max(10, a)
                : 30
            : typeof a === 'number'
              ? a
              : null,
        };
  if (
    e.absolute !== true ||
    !Number.isFinite(e.alpha) ||
    !Number.isFinite(e.beta) ||
    (!cam && !Number.isFinite(e.gamma))
  )
    return null;
  const [cA, sA, cB, sB, cG, sG, cT, sT] = [e.alpha!, e.beta!, e.gamma || 0, turn].flatMap((v) => [
    Math.cos(v * R),
    Math.sin(v * R),
  ]);
  const up = cB * cG,
    camE = -cA * sG - sA * sB * cG,
    camN = -sA * sG + cA * sB * cG,
    top = cam ? 0 : Math.max(up, 0),
    w = cam ? 1 : 1 - up;
  if (!cam && up < -0.7) return null;
  const east = top * (sT * (cA * cG - sA * sB * sG) - cT * sA * cB) + w * camE,
    north = top * (sT * (sA * cG + cA * sB * sG) + cT * cA * cB) + w * camN;
  return Math.hypot(east, north) < (cam ? 0.35 : 0.25)
    ? null
    : { deg: norm(Math.atan2(east, north) / R), acc: cam ? 25 : null, up: cam ? -up : null };
}
export const compassReading = (e: OrientationLike, screenAngle = 0): { deg: number; acc: number | null } | null =>
  readOrientation(e, screenAngle, false);
export const cameraReading = (e: OrientationLike, screenAngle = 0) =>
  readOrientation(e, screenAngle, true) as { deg: number; acc: number; up: number | null } | null;
export const swissDeclination = (lng: number, t: number) =>
  3.28 + 0.234 * (lng - 7.44) + 0.126 * (Math.min(2030, Math.max(2026, 1970 + t / 31557600000)) - 2026);
export function courseOf(fixes: readonly Fix[], need: CourseNeed): Course | null {
  const z = fixes.at(-1);
  if (!z) return null;
  if (Number.isFinite(z.course) && z.course! >= 0 && Number.isFinite(z.speed) && z.speed! >= need.courseMinV)
    return { deg: norm(z.course!), spread: 25, at: z.t };
  if (z.acc <= need.maxAcc)
    for (let k = fixes.length - 2; k >= 0 && z.t - fixes[k].t <= need.withinMs; k--) {
      const a = fixes[k],
        d = distM(a.ll, z.ll),
        noise = a.acc + z.acc;
      if (a.acc <= need.maxAcc && a.t < z.t && d >= Math.max(need.minM, noise))
        return { deg: bearingDeg(a.ll, z.ll), spread: Math.min(45, Math.max(12, Math.atan2(noise, d) / R)), at: z.t };
    }
  return null;
}
export interface CompassFilter {
  deg: number | null;
  spread: number;
  at: number;
  acc: number | null;
}
export class CompassFilter {
  private jitter = 0;
  constructor() {
    Object.assign(this, { deg: null, spread: SPREAD_MAX, at: -Infinity, acc: null });
  }
  update(r: { deg: number; acc: number | null }, t: number) {
    const gap = this.deg == null || t - this.at > 2000,
      d = gap ? 0 : angDiff(r.deg, this.deg!);
    const jitter = gap ? 225 : 0.92 * this.jitter + 0.08 * d * d,
      target = Math.min(SPREAD_MAX, Math.max(SPREAD_MIN, r.acc ?? SPREAD_UNKNOWN, 1.5 * Math.sqrt(jitter)));
    Object.assign(this, {
      at: t,
      acc: r.acc,
      deg: gap ? r.deg : norm(this.deg! + d * 0.25),
      jitter,
      spread: gap ? target : this.spread + (target - this.spread) * 0.1,
    });
    return this;
  }
  now(): CompassNow | null {
    return this.deg != null && this.at > -Infinity ? { deg: this.deg, spread: this.spread, at: this.at } : null;
  }
}
const page = (): PageLike | null => ('document' in globalThis ? (globalThis as unknown as PageLike) : null);
const live = new CompassFilter(),
  liveCam = new CompassFilter(),
  liveLevel = new CompassFilter();
const liveFns = new Set<(e: OrientationLike | null, read: boolean, camera: boolean) => void>();
let liveOn = false,
  liveSource = '',
  liveLng = 7.44;
export const compassNow = (): CompassNow | null => live.now();
export const cameraNow = (level = false): CameraNow | null =>
  ((f) => ((s) => (s && f.acc != null ? { ...s, acc: f.acc } : null))(f.now()))(level ? liveLevel : liveCam);
const notify = (e: OrientationLike | null, read: boolean, camera = false) =>
  [...liveFns].forEach((fn) => {
    try {
      fn(e, read, camera);
    } catch (err) {
      console.error(err);
    }
  });
const dropCompass = () => ((live.at = liveCam.at = liveLevel.at = -Infinity), notify(null, false));
function onLiveOrientation(ev: Event) {
  const e = ev as Event & OrientationLike,
    W = page()!,
    turn = (W.screen?.orientation?.angle ?? W.orientation) || 0;
  const r = readOrientation(e, turn, false),
    cam = readOrientation(e, turn, true),
    now = Date.now(),
    decl = swissDeclination(liveLng, now);
  for (const [f, x] of [
    [liveCam, cam],
    [liveLevel, cam && (cam.up == null || cam.up >= -0.85) ? cam : null],
    [live, r],
  ] as const)
    if (x) f.update({ deg: norm(x.deg + decl), acc: x.acc }, now);
  if (!r && (compassOff(e) || (ev.type === liveSource && e.alpha == null && e.webkitCompassHeading == null)))
    return dropCompass();
  if (r) liveSource = ev.type;
  notify(e, !!r, !!cam);
}
export function startCompass() {
  const W = page();
  if (!W?.DeviceOrientationEvent) return;
  for (const op of ['removeEventListener', 'addEventListener'] as const)
    for (const type of ['deviceorientationabsolute', 'deviceorientation']) W[op](type, onLiveOrientation);
  if (!liveOn)
    W.document.addEventListener('visibilitychange', () => {
      if (W.document.hidden) dropCompass();
    });
  liveOn = true;
}
export const onCompass = (fn: (e: OrientationLike | null, read: boolean, camera: boolean) => void): (() => void) => (
  liveFns.add(fn),
  !liveOn && startCompass(),
  () => {
    liveFns.delete(fn);
  }
);
export const setCompassPlace = (lng: number) => {
  if (Number.isFinite(lng)) liveLng = lng;
};
const sensorOf = (w: 'orientation' | 'motion') =>
  page()?.[w === 'orientation' ? 'DeviceOrientationEvent' : 'DeviceMotionEvent'];
export const sensorNeedsAsking = (w: 'orientation' | 'motion') => typeof sensorOf(w)?.requestPermission === 'function';
export async function askSensor(which: 'orientation' | 'motion'): Promise<'granted' | 'denied' | 'unavailable'> {
  const s = sensorOf(which);
  if (!s) return 'unavailable';
  const ok =
    typeof s.requestPermission !== 'function' ||
    (await (which === 'orientation' ? s.requestPermission(true) : s.requestPermission())) === 'granted';
  if (ok && which === 'orientation' && liveOn) startCompass();
  return ok ? 'granted' : 'denied';
}
