// Presentation timestamp (ms, Date.now clock) of the current video frame via requestVideoFrameCallback.
type FrameVideo = { requestVideoFrameCallback?: (cb: (now: number, meta: { presentationTime?: number }) => void) => number };
const presented = new WeakMap<object, { at: number }>();

export function pictureTime(source: unknown, now = Date.now()): number {
  const v = source as FrameVideo | null;
  if (typeof v?.requestVideoFrameCallback !== 'function') return now;
  const s = presented.get(v);
  if (s) return s.at || now;
  const state = { at: 0 };
  presented.set(v, state);
  const next = () => v.requestVideoFrameCallback!((t, m) => {
    state.at = Date.now() - Math.max(0, performance.now() - (typeof m.presentationTime === 'number' ? m.presentationTime : t));
    next();
  });
  next();
  return now;
}
