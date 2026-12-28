// Where the new look's sheet with a journey stops, as in the iPhone app: half of the screen, and up to the top.
import type { Positions } from '../util.ts';
const HALF = 0.508,
  CLEAR = 60,
  SHOWN = 120;
/** Followed, the half sheet is the low one: it is never let down further. */
export function tripHeights<P extends Positions>(p: P, height: number, following: boolean): P {
  const half = Math.max(
    p.full + CLEAR,
    Math.min(following ? Math.max(p.full + CLEAR, p.low - SHOWN) : p.low, Math.round(height * HALF)),
  );
  return following ? { ...p, mid: half, low: half } : { ...p, mid: half };
}
