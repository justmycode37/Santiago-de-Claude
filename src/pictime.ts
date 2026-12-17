// Presentation timestamp (ms, Date.now clock) of the current video frame via requestVideoFrameCallback.
const presented = new WeakMap<object, number>();
export function pictureTime(source: unknown, now = Date.now()): number {
  const v = source as { requestVideoFrameCallback?: (cb: (now: number, meta: { presentationTime?: number }) => void) => number } | null;
  if (typeof v?.requestVideoFrameCallback !== 'function') return now;
  if (presented.has(v)) return presented.get(v) || now;
  presented.set(v, 0);
  const next = () => v.requestVideoFrameCallback!((t, m) => {
    presented.set(v, Date.now() - Math.max(0, performance.now() - (typeof m.presentationTime === 'number' ? m.presentationTime : t)));
    next();
  });
  next();
  return now;
}
