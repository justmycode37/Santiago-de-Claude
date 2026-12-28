// The new look's one rule for slow frames (?look=13): while the map moves, the time from one picture to the next decides how much is drawn.
// Too many slow ones: one level less at once. A long calm stretch: one level more, but only once a visit, so that nothing comes and goes.
// Whoever draws in 3D (houses, trees, vehicles, landmarks) takes its share from `level()` or `onLevel()`; see docs/look-13.md.
import { lookIs13 } from '../shell/look.ts';
export const LEAST = 3,
  SLOW_MS = 28,
  WINDOW = 45,
  SHARE = 0.3,
  CALM = 600,
  PAUSE_MS = 250,
  BEAT = 1000 / 60,
  HELD = 34;
const REST_MS = 1000,
  LATEST_MS = 10_000;
/** Of the houses' reach and number at each level. */
export const HOUSES = [1, 0.75, 0.55, 0.4];
/** Nobody sees the map: Explore covers all of it, and Now does but on the desktop (`data-page` … of src/shell/frame.ts), until something of the app needs it. */
export const isCovered = (d: { page?: string; size?: string; busy?: string }) =>
  d.busy === undefined && (d.page === 'explore' || (d.page === 'now' && d.size !== 'desktop'));
/** Whether what stands on the map in 3D (land, houses, trees, vehicles) is worth asking for: once the map has been seen, or the page over it has what it shows and rests. */
let wanted = !lookIs13();
const waiting = new Set<() => void>();
export const is3dWanted = () => wanted;
/** Now if so, else as soon as. */
export const when3dWanted = (fn: () => void) => (wanted ? fn() : void waiting.add(fn));
function want3d() {
  if (wanted) return;
  wanted = true;
  waiting.forEach((fn) => fn());
  waiting.clear();
}
/** The page over the map has its answers: the map gets ready behind it, so that it is there when it is opened. */
export const restsOverMap = () =>
  void (
    wanted ||
    setTimeout(
      () => (typeof requestIdleCallback === 'function' ? requestIdleCallback(want3d, { timeout: 2000 }) : want3d()),
      REST_MS,
    )
  );
if (!wanted) {
  const d = document.documentElement.dataset,
    seen = new MutationObserver(() => {
      if (d.page && !isCovered(d)) seen.disconnect(), want3d();
    });
  seen.observe(document.documentElement, {
    attributes: true,
    attributeFilter: ['data-page', 'data-size', 'data-busy'],
  });
  setTimeout(want3d, LATEST_MS); // (no place known, no connection: nothing more comes)
}
/** Counts pictures; `frame(ms)` answers whether the level has changed. `beat`: the time from one picture to the next that the screen gives; saving power it is 33 ms, and that is not slow. */
export function pacer() {
  let level = 0,
    seen: boolean[] = [],
    calm = 0,
    rises = 1;
  return {
    level: () => level,
    frame(ms: number, beat = BEAT): boolean {
      if (!(ms > 0) || ms > PAUSE_MS) return false; // (the map stood still, or the page was away)
      const slow = ms > Math.max(SLOW_MS, beat * 1.35);
      seen.push(slow);
      if (seen.length > WINDOW) seen.shift();
      calm = slow ? Math.max(0, calm - 20) : calm + 1;
      if (level < LEAST && seen.length === WINDOW && seen.filter(Boolean).length > WINDOW * SHARE)
        return (([level, seen, calm] = [level + 1, [], 0]), true);
      if (level > 0 && rises > 0 && calm >= CALM)
        return (([level, seen, calm, rises] = [level - 1, [], 0, rises - 1]), true);
      return false;
    },
  };
}
const own = pacer(),
  told = new Set<(level: number) => void>();
export const level = own.level;
export const onLevel = (fn: (level: number) => void) => (told.add(fn), () => void told.delete(fn));
type Moving = {
  on(ev: string, fn: () => void): unknown;
  isMoving(): boolean;
  getPixelRatio(): number;
  setPixelRatio(r: number): void;
};
/** Measures the map's pictures while it moves. From level 2 on it is drawn with fewer points as well, once it rests. */
export function start(map: Moving) {
  let last = 0,
    beat = BEAT,
    askedAt = -Infinity;
  /** The shortest of a few pictures of the page while the map rests. */
  const listen = () => {
    if (performance.now() - askedAt < 10_000) return;
    askedAt = performance.now();
    let n = 0,
      was = 0,
      least = HELD;
    const step = (t: number) => {
      if (map.isMoving() || document.hidden) return void (askedAt = -Infinity);
      if (was) least = Math.min(least, t - was);
      was = t;
      if (++n < 9) requestAnimationFrame(step);
      else beat = least;
    };
    requestAnimationFrame(step);
  };
  map.on('render', () => {
    const now = performance.now(),
      before = last;
    last = map.isMoving() ? now : 0;
    if (before && last && own.frame(now - before, beat)) told.forEach((fn) => fn(own.level()));
  });
  map.on('moveend', () => {
    listen();
    const want = Math.min(devicePixelRatio, own.level() >= 2 ? 1.5 : 2);
    if (map.getPixelRatio() !== want) map.setPixelRatio(want);
  });
}
/** Answers yes or no that cost something: kept for good, or, as long as not all of the map is there to ask, for a second. */
export class Kept {
  private readonly of = new Map<string, { is: boolean; until: number }>();
  get(key: string, now: number): boolean | undefined {
    return ((a) => (a && now < a.until ? a.is : undefined))(this.of.get(key));
  }
  set(key: string, is: boolean, sure: boolean, now: number): boolean {
    if (this.of.size > 2000) this.of.clear();
    this.of.set(key, { is, until: sure ? Infinity : now + 1000 });
    return is;
  }
}
