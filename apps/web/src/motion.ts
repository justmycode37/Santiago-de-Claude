// What the phone feels as it is carried, for the steps that the shared rules count (own.ts). One listener for all who ask, and none while nobody does.
// Nobody is asked for it here: a browser that wants a permission first (Safari) hands out nothing without one, and all stays as it is without steps.
import type { Felt } from './own-wire.ts';

/** Told of together, this often (s): a step more or less a moment later changes nothing. */
const PIECE_S = 0.4;
type Listener = (felt: Felt[]) => void;
const listeners = new Set<Listener>();
let piece: Felt[] = [];

function feel(e: DeviceMotionEvent) {
  const g = e.accelerationIncludingGravity;
  if (document.hidden || g?.x == null || g.y == null || g.z == null) return;
  // (when it was felt, by the clock the fixes go by)
  const t = (Date.now() - Math.max(0, performance.now() - e.timeStamp)) / 1000;
  piece.push({ t, x: g.x, y: g.y, z: g.z });
  if (Math.abs(t - piece[0].t) < PIECE_S) return;
  const felt = piece;
  piece = [];
  for (const tell of listeners) tell(felt);
}
/** Tells of it until the function that comes back is called. */
export function onMotion(fn: Listener): () => void {
  // (each a listener of its own, though it be the same function)
  const tell: Listener = (felt) => fn(felt);
  if (!listeners.size) globalThis.addEventListener('devicemotion', feel);
  listeners.add(tell);
  return () => {
    if (!listeners.delete(tell) || listeners.size) return;
    globalThis.removeEventListener('devicemotion', feel);
    piece = [];
  };
}
