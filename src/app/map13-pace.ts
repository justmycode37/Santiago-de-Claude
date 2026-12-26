// The new look's one rule for slow frames (?look=13): while the map moves, the time from one picture to the next decides how much is drawn.
// Too many slow ones: one level less at once. A long calm stretch: one level more, but only once a visit, so that nothing comes and goes.
// Whoever draws in 3D (houses, trees, vehicles, landmarks) takes its share from `level()` or `onLevel()`; see docs/look-13.md.
export const LEAST = 3, SLOW_MS = 28, WINDOW = 45, SHARE = 0.3, CALM = 600, PAUSE_MS = 250;
/** Of the houses' reach and number at each level. */
export const HOUSES = [1, 0.75, 0.55, 0.4];
/** Nobody sees the map: away from the desktop, Now and Explore cover all of it (`data-page` … of src/shell/frame.ts), until something of the app needs it. */
export const isCovered = (d: { page?: string; size?: string; busy?: string }) => !!d.page && d.page !== 'map' && d.size !== 'desktop' && d.busy === undefined;
/** Counts pictures; `frame(ms)` answers whether the level has changed. */
export function pacer() {
  let level = 0, seen: boolean[] = [], calm = 0, rises = 1;
  return {
    level: () => level,
    frame(ms: number): boolean {
      if (!(ms > 0) || ms > PAUSE_MS) return false; // (the map stood still, or the page was away)
      const slow = ms > SLOW_MS;
      seen.push(slow);
      if (seen.length > WINDOW) seen.shift();
      calm = slow ? Math.max(0, calm - 20) : calm + 1;
      if (level < LEAST && seen.length === WINDOW && seen.filter(Boolean).length > WINDOW * SHARE) return [level, seen, calm] = [level + 1, [], 0], true;
      if (level > 0 && rises > 0 && calm >= CALM) return [level, seen, calm, rises] = [level - 1, [], 0, rises - 1], true;
      return false;
    },
  };
}
const own = pacer(), told = new Set<(level: number) => void>();
export const level = own.level;
export const onLevel = (fn: (level: number) => void) => (told.add(fn), () => void told.delete(fn));
type Moving = { on(ev: string, fn: () => void): unknown; isMoving(): boolean; getPixelRatio(): number; setPixelRatio(r: number): void };
/** Measures the map's pictures while it moves. From level 2 on it is drawn with fewer points as well, once it rests. */
export function start(map: Moving) {
  let last = 0;
  map.on('render', () => {
    const now = performance.now(), before = last;
    last = map.isMoving() ? now : 0;
    if (before && last && own.frame(now - before)) told.forEach((fn) => fn(own.level()));
  });
  map.on('moveend', () => {
    const want = Math.min(devicePixelRatio, own.level() >= 2 ? 1.5 : 2);
    if (map.getPixelRatio() !== want) map.setPixelRatio(want);
  });
}
