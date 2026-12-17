// User heading beam (compass + GPS course fusion) and iOS DeviceOrientation permission flow.
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { angDiff, askSensor, compassNow, courseOf, onCompass, sensorNeedsAsking, setCompassPlace, type Course, type CourseNeed } from '../compass.ts';
import { onFix } from './location.ts';
import type { Fix } from '../gps-filter.ts';
import { flagKey } from '../store.ts';
import { offset } from '../geo.ts';

const COURSE_FRESH = 20000;
const DENIED = flagKey('compassDenied');
const COURSE: CourseNeed = { withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1 };
const WALK_COURSE = { spread: 45, ageMs: 10000 };

const beam = document.createElement('div');
beam.className = 'user-beam';

let course: Course | null = null;
let anchor: Fix | null = null;
let where: (() => LngLat | null) | null = null;
let frame = 0;
let staleTimer: ReturnType<typeof setTimeout> | undefined;
let asking: Promise<boolean> | null = null;

const freshCourse = (): Course | null => (course && Date.now() - course.at < COURSE_FRESH ? course : null);
const compassHeading = () => {
  const c = compassNow();
  return c ? { deg: c.deg, spread: c.spread } : null;
};

export function headingFor(onRide: boolean): { deg: number; spread: number } | null {
  const k = freshCourse();
  const c = compassHeading();
  if (onRide) return k;
  if (!c || !k) return c || k;
  const d = angDiff(k.deg, c.deg);
  if (Math.abs(d) > 60) return c;
  const wc = 1 / (c.spread * c.spread);
  const wk = 1 / (k.spread * k.spread);
  return { deg: (c.deg + (d * wk) / (wc + wk) + 360) % 360, spread: Math.min(c.spread, k.spread) };
}

function screenAngle(deg: number) {
  const flat = deg - map.getBearing();
  const at = where?.();
  if (!at || map.getPitch() < 1) return flat;
  const r = (deg * Math.PI) / 180;
  const to = offset(at, 20 * Math.sin(r), 20 * Math.cos(r));
  const a = map.project(at);
  const b = map.project(to);
  return Math.hypot(b.x - a.x, b.y - a.y) < 1 ? flat : (Math.atan2(b.x - a.x, a.y - b.y) * 180) / Math.PI;
}

function draw() {
  frame = 0;
  const c = compassHeading();
  const src = c || freshCourse();
  beam.classList.toggle('on', !!src);
  clearTimeout(staleTimer);
  if (!src) return;
  beam.style.transform = `rotate(${screenAngle(src.deg).toFixed(1)}deg)`;
  beam.style.setProperty('--s', `${src.spread.toFixed(1)}deg`);
  beam.style.setProperty('--a', Math.min(1, 0.45 + 15 / src.spread).toFixed(2));
  if (!c) staleTimer = setTimeout(draw, 1000);
}

const redraw = () => { if (!frame) frame = requestAnimationFrame(draw); };

export function walkCourse(fixAt: number): number | null {
  const k = course;
  return k && fixAt - k.at <= WALK_COURSE.ageMs && k.at <= fixAt + 1000 && k.spread <= WALK_COURSE.spread ? k.deg : null;
}

function noteFix(fix: Fix) {
  setCompassPlace(fix.ll[0]);
  if (course && fix.t < course.at) return;
  const before = course;
  const good = fix.acc <= COURSE.maxAcc ? fix : null;
  if (fix.speed != null && Number.isFinite(fix.speed) && fix.speed < 0.5) {
    course = null;
    anchor = good;
  } else {
    const k = courseOf(anchor ? [anchor, fix] : [fix], COURSE);
    if (k) { course = k; anchor = good; }
    else if (good && (!anchor || fix.t - anchor.t > COURSE.withinMs || fix.t <= anchor.t)) anchor = good;
  }
  if (course !== before) redraw();
}

export function askForCompass(explicit: boolean): Promise<boolean> {
  if (!sensorNeedsAsking('orientation')) return Promise.resolve(!!window.DeviceOrientationEvent);
  if (compassNow()) return Promise.resolve(true);
  const off = () => {
    if (explicit) showToast('Compass access is off, so the map cannot show which way you face.', 6000);
    return false;
  };
  if (asking) return explicit ? asking.then((ok) => ok || off()) : asking;
  if (DENIED.get() && !explicit) return Promise.resolve(false);
  asking = askSensor('orientation')
    .then((s) => { DENIED.set(s !== 'granted'); return s === 'granted' || off(); }, off)
    .finally(() => { asking = null; });
  return asking;
}

export function startHeading(dot: HTMLElement, at: () => LngLat | null) {
  where = at;
  onFix(noteFix);
  dot.append(beam);
  map.on('rotate', redraw);
  map.on('pitch', redraw);
  if (!window.DeviceOrientationEvent) return;
  onCompass((e, read) => { if (!e || read) redraw(); });
  if (sensorNeedsAsking('orientation')) {
    askSensor('orientation').catch(() => {});
    document.addEventListener('click', (e) => {
      const t = e.target as Element;
      const onDot = !!t.closest?.('.user-dot');
      if (!onDot && t.closest?.('input, textarea, select, [contenteditable]')) return;
      if (onDot || dot.isConnected) void askForCompass(onDot);
    }, true);
  }
}
