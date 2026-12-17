export const TWIST_DEG = 20;
export const MIN_ARC_PX = 25;
export const ZOOM_LOCK = 0.35;
export const LOCK_DEG = 10;

export interface FingerVector { x: number; y: number }
export interface Twist { start: FingerVector; zoomed: boolean; turned?: boolean }

export const turnDeg = (a: FingerVector, b: FingerVector): number =>
  Math.atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y) * 180 / Math.PI;

export const needDeg = (px: number): number =>
  Math.min(90, Math.max(TWIST_DEG, MIN_ARC_PX / (Math.PI * px) * 360));

export function twistStarts(t: Twist, now: FingerVector): boolean {
  if (t.zoomed) return false;
  const was = Math.hypot(t.start.x, t.start.y), is = Math.hypot(now.x, now.y);
  if (!(was > 0) || !(is > 0)) return false;
  const angle = Math.abs(turnDeg(t.start, now));
  if (angle >= needDeg(is)) return true;
  if (angle >= LOCK_DEG) t.turned = true;
  else if (!t.turned && Math.abs(Math.log2(is / was)) >= ZOOM_LOCK) t.zoomed = true;
  return false;
}
