// ---- Two fingers on the map: when they turn it. MapLibre turns the map as soon as the fingers have moved some 25 px
//      along their circle (about 10° for fingers 300 px apart), and a pinch to zoom always turns a little: the map
//      turned while you only meant to zoom. Here a turn starts only once the fingers have turned TWIST_DEG since they
//      touched, and not at all in a gesture that has zoomed ZOOM_LOCK before that: that one zooms. app/map.ts puts it
//      in place of MapLibre's own test; Settings › "Turn the map with two fingers" switches turning off altogether.
//      No imports: tools/test_pinch_twist.mts runs it in Node. ----

/** Degrees the line between the two fingers must turn, from where they touched, before the map turns. */
export const TWIST_DEG = 20;
/** Zoom levels (log2 of how much further apart or closer the fingers are) after which a gesture only zooms. 0.35:
 *  the fingers 27 % further apart, or 22 % closer. */
export const ZOOM_LOCK = 0.35;

/** A vector between the two fingers, in screen pixels. */
export interface FingerVector { x: number; y: number }
/** One gesture: the vector when the fingers touched, and whether it has zoomed past ZOOM_LOCK (then it never turns). */
export interface Twist { start: FingerVector; zoomed: boolean }

/** Degrees from `a` to `b`, −180 … 180. */
export function turnDeg(a: FingerVector, b: FingerVector): number {
  return Math.atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y) * 180 / Math.PI;
}
/** Whether the gesture turns the map now that the fingers are at `now`. Marks `t` zoomed once it has zoomed far
 *  enough without turning: from then on it does not turn. */
export function twistStarts(t: Twist, now: FingerVector): boolean {
  if (t.zoomed) return false;
  const was = Math.hypot(t.start.x, t.start.y), is = Math.hypot(now.x, now.y);
  if (!(was > 0) || !(is > 0)) return false;
  const turned = Math.abs(turnDeg(t.start, now)) >= TWIST_DEG;
  if (!turned && Math.abs(Math.log2(is / was)) >= ZOOM_LOCK) { t.zoomed = true; return false; }
  return turned;
}
