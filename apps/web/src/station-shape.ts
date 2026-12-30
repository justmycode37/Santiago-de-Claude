// The line somebody walks in a station: through the middle of halls and passages, clear of walls, shops and openings (engine/rust/crates/ways: floor.rs, shape.rs).
import { rulesUrl } from './rules.ts';
import { pageBase } from './util.ts';
import type { WaysAnswer, WaysAsk } from './ways-worker.ts';

declare const __WAYS_WORKER__: string | undefined;
// (the types of the tests know no browser)
interface Beside {
  postMessage(ask: WaysAsk): void;
  terminate(): void;
  onmessage: ((e: { data: WaysAnswer }) => void) | null;
  onerror: (() => void) | null;
  onmessageerror: (() => void) | null;
}
declare const Worker: (new (url: URL) => Beside) | undefined;
/** Each drawing piece names its graph segment. Each graph point names its drawing point. */
export interface StationShape {
  pts: XYL[];
  segs: number[];
  starts: number[];
  dists: number[];
}

/** Send just the geometry. Rust selects barriers and matches track heights to levels. */
export const walkSolid = (s: StationSolid) => ({
  levels: s.levels.map(({ id, z }) => ({ id, z })),
  slabs: s.slabs.map(({ level, rings }) => ({ level, rings })),
  rooms: s.rooms.map(({ level, ring }) => ({ level, ring })),
  walls: s.walls.map(({ level, line, kind }) => ({ level, line, kind })),
  tracks: s.tracks.map(({ z, line }) => ({ z, line })),
  av: {
    pillars: (s.av?.pillars ?? []).map(({ level, ring }) => ({ level, ring })),
    walls: (s.av?.walls ?? []).map(({ level, line }) => ({ level, line })),
  },
});

// Reject invalid worker replies before caching a drawing for subsequent routes.
function validShape({ pts, segs, starts, dists }: StationShape, graph: number[]) {
  return (
    Array.isArray(pts) &&
    Array.isArray(segs) &&
    Array.isArray(starts) &&
    Array.isArray(dists) &&
    pts.length > 1 &&
    pts.length === segs.length + 1 &&
    pts.length === dists.length &&
    pts.every((p) => Array.isArray(p) && p.length === 3 && p.every(Number.isFinite)) &&
    Array.isArray(graph) &&
    starts.length === graph.length &&
    starts[0] === 0 &&
    starts.at(-1) === segs.length &&
    starts.every((k, i) => Number.isInteger(k) && (!i || k > starts[i - 1]) && dists[k] === graph[i]) &&
    segs.every((s, k) => Number.isInteger(s) && starts[s] <= k && k < starts[s + 1]) &&
    dists[0] === 0 &&
    dists.every((d, i) => Number.isFinite(d) && (!i || d >= dists[i - 1]))
  );
}

/** Nothing asked for so long (ms): the worker goes, and its memory with it. */
const REST = 60_000;
const numbers = new WeakMap<object, number>(),
  waiting = new Map<number, (a: WaysAnswer | null) => void>();
let worker: Beside | null = null,
  sent = new Set<number>(),
  asked = 0,
  stations = 0,
  rest: ReturnType<typeof setTimeout> | undefined;
function stop() {
  worker?.terminate();
  [worker, sent] = [null, new Set()];
  for (const done of [...waiting.values()]) done(null);
}
function post(ask: Omit<WaysAsk, 'id' | 'rules'>): Promise<WaysAnswer | null> {
  if (!worker) {
    worker = new Worker!(new URL(__WAYS_WORKER__!, pageBase()));
    worker.onmessage = (e) => waiting.get(e.data.id)?.(e.data);
    worker.onerror = worker.onmessageerror = stop;
  }
  clearTimeout(rest);
  const id = ++asked;
  return new Promise((done) => {
    waiting.set(id, (a) => {
      waiting.delete(id);
      clearTimeout(rest);
      if (!waiting.size) rest = setTimeout(stop, REST);
      done(a);
    });
    worker!.postMessage({ id, rules: rulesUrl(), ...ask } satisfies WaysAsk);
  });
}
/** Asks for a walk's line; null where there is none, and where it cannot be worked out. `model`: what the router's own model is loaded from. */
export async function askShape(of: object, model: () => object, query: object): Promise<StationShape | null> {
  if (typeof __WAYS_WORKER__ !== 'string' || typeof Worker !== 'function') return null;
  const station = numbers.get(of) ?? ++stations;
  numbers.set(of, station);
  try {
    let a = await post({ station, query, ...(!sent.has(station) && { load: (sent.add(station), model()) }) });
    // (it keeps the last four stations)
    if (a?.expired) a = await post({ station, query, load: model() });
    if (!a?.reply) sent.delete(station);
    const route = (a?.reply as { route?: { shape?: StationShape; dists: number[] } } | undefined)?.route;
    return route?.shape && validShape(route.shape, route.dists) ? route.shape : null;
  } catch {
    return null;
  }
}
/** So long (ms) a walk that is about to be shown waits for its line. */
const WAIT = 1500;
/** False when it takes longer. */
export const soon = (line: Promise<boolean>): Promise<boolean> =>
  Promise.race([line, new Promise<boolean>((done) => setTimeout(done, WAIT, false))]);
