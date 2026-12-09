// ---- Two fingers on the map: when they turn it. MapLibre turns the map as soon as the fingers have moved some 25 px
//      along their circle (about 10° for fingers 300 px apart), and a pinch to zoom always turns a little: the map
//      turned while you only meant to zoom. Here a turn starts only once the fingers have turned TWIST_DEG since they
//      touched (more for fingers close together: never less than MapLibre's 25 px along their circle), and not at all
//      in a gesture that has zoomed ZOOM_LOCK while hardly turning (under LOCK_DEG): that one zooms. A twist already
//      under way when the fingers spread that far is let through. app/map.ts puts it in place of MapLibre's own test;
//      Settings › "Turn the map with two fingers" switches turning off altogether.
//      No imports: tools/test_pinch_twist.mts runs it in Node. ----

/** Degrees the line between the two fingers must turn, from where they touched, before the map turns. */
export const TWIST_DEG = 20;
/** Pixels the fingers must move along their circle before the map turns, as MapLibre has it: fingers under 143 px
 *  apart need more than TWIST_DEG (48° at 60 px). */
export const MIN_ARC_PX = 25;
/** Zoom levels (log2 of how much further apart or closer the fingers are) after which a gesture that has hardly
 *  turned only zooms. 0.35: the fingers 27 % further apart, or 22 % closer. */
export const ZOOM_LOCK = 0.35;
/** "Hardly turned": under this many degrees when the gesture reaches ZOOM_LOCK. */
export const LOCK_DEG = 10;

/** A vector between the two fingers, in screen pixels. */
export interface FingerVector { x: number; y: number }
/** One gesture: the vector when the fingers touched, whether it has zoomed past ZOOM_LOCK (then it never turns), and
 *  the smallest distance between the fingers so far. */
export interface Twist { start: FingerVector; zoomed: boolean; min?: number }

/** Degrees from `a` to `b`, −180 … 180. */
export function turnDeg(a: FingerVector, b: FingerVector): number {
  return Math.atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y) * 180 / Math.PI;
}
/** Degrees the fingers must turn when they have been as close as `minPx` apart. */
export function needDeg(minPx: number): number {
  return Math.max(TWIST_DEG, MIN_ARC_PX / (Math.PI * minPx) * 360);
}
/** Whether the gesture turns the map now that the fingers are at `now`. Marks `t` zoomed once it has zoomed far
 *  enough while hardly turning: from then on it does not turn. */
export function twistStarts(t: Twist, now: FingerVector): boolean {
  if (t.zoomed) return false;
  const was = Math.hypot(t.start.x, t.start.y), is = Math.hypot(now.x, now.y);
  if (!(was > 0) || !(is > 0)) return false;
  t.min = Math.min(t.min ?? was, is);
  const angle = Math.abs(turnDeg(t.start, now));
  if (angle >= needDeg(t.min)) return true;
  if (angle < LOCK_DEG && Math.abs(Math.log2(is / was)) >= ZOOM_LOCK) t.zoomed = true;
  return false;
}
