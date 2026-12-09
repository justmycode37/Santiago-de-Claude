// ---------- The tilted map's shaders, compiled while flat (docs/map-terrain.md) ----------
// MapLibre compiles a shader the first time a frame needs it, and with the terrain on every layer needs a shader of its
// own (the same one with the terrain's code in it), as does the terrain itself. So the first tilted frame compiled
// some 30 shaders at once: about 90 ms on a laptop, a long frame just as the tilt begins. Here, once the map has
// warmed up (terrain.ts), the terrain's twin of each shader the flat map has drawn with is compiled in a quiet
// moment, one at a time; the tilt then finds them all ready. Only while the map is at rest: compiling waits for the
// GPU's work before it, so while the map moves or takes in tiles one could hold a frame up.
import { map } from './map.ts';

/** What MapLibre's program cache is asked for (its ProgramCache.getProgram, in the version this app pins,
 *  package.json). */
interface Variant {
  name: string;
  programConfiguration?: unknown;
  projectionShaderVariant: unknown;
  showOverdrawInspector: boolean;
  useTerrain: boolean;
  defines?: string[];
}
interface Programs { getProgram(v: Variant): object }

/** Shaders a flat map never asks for: the terrain's own, and the slope lighting's first pass (flat, its light is
 *  zero, and MapLibre skips it). */
const OWN = ['terrain', 'terrainDepth', 'sky', 'hillshadePrepare'];

/** The program cache watched: a new painter (MapLibre makes one when the phone gives the map's WebGL back) has a
 *  new one. */
let cache: Programs | null = null;
let compile: ((v: Variant) => object) | null = null;
let queue: Variant[] = [];
let warm = false;
let waiting = false;

const painterCache = () => (map as unknown as { painter?: { programCache?: Programs } }).painter?.programCache;

/** Notes each shader the map asks for while flat, for its terrain twin. */
export function watchShaders(): void {
  const c = painterCache();
  if (!c || c === cache || typeof c.getProgram !== 'function') return;
  const get = c.getProgram.bind(c);
  cache = c; compile = get; queue = [];
  const seen = new WeakSet<object>();
  let own = false;
  c.getProgram = (v) => {
    const p = get(v);
    if (!v.useTerrain && !seen.has(p)) {
      seen.add(p);
      queue.push({ ...v, useTerrain: true });
      if (!own) {
        own = true;
        for (const name of OWN) {
          queue.push({ name, projectionShaderVariant: v.projectionShaderVariant, showOverdrawInspector: false, useTerrain: true, defines: [] });
        }
      }
      next();
    }
    return p;
  };
}

/** From now on, the twins are compiled (the terrain's tiles and code are loading too). */
export function warmShaders(): void {
  warm = true;
  next();
}

// Nothing here is urgent: a compile waits for the GPU (tens of ms on a phone), so it runs only in a real idle moment
// with time left, and not within 300 ms of the user's last touch, key or wheel. Safari has no requestIdleCallback:
// a slower timer there, with the same check of the last input.
let lastInput = 0;
for (const type of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'touchstart']) {
  addEventListener(type, () => { lastInput = performance.now(); }, { capture: true, passive: true });
}
const QUIET_MS = 300;
function whenIdle(f: () => void): void {
  const ready = () => performance.now() - lastInput >= QUIET_MS;
  if (typeof requestIdleCallback === 'function') {
    requestIdleCallback((d) => { if (d.timeRemaining() >= 8 && ready()) f(); else whenIdle(f); });
  } else {
    setTimeout(() => { if (ready()) f(); else whenIdle(f); }, 250);
  }
}

function next() {
  if (!warm || waiting || !queue.length) return;
  waiting = true;
  const step = () => whenIdle(() => {
    if (map.isMoving() || !map.loaded()) { map.once('idle', step); return; }
    waiting = false;
    if (painterCache() !== cache) { queue = []; return; } // (the WebGL lost: its shaders went with it)
    const v = queue.shift();
    // (a cached one costs nothing; a failure is MapLibre's to report when the map draws with it)
    try { if (v) compile?.(v); } catch (e) { /* see above */ }
    next();
  });
  step();
}
