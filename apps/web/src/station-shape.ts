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
/** `segs`: of which of the route's segments each piece of the line is. */
export interface StationShape {
  pts: XYL[];
  segs: number[];
}
/** What one can walk on, and what stands in the way: from the drawn station, so that a way lies on the floors one sees. */
export const floorOf = (s: StationSolid): StationFloor => ({
  slabs: s.slabs.map(({ level, rings }) => ({ level, rings })),
  blocks: [...s.rooms, ...(s.av?.pillars ?? [])].map(({ level, ring }) => ({ level, ring })),
  walls: [...s.walls.filter((w) => w.kind === 'wall' || w.kind === 'rail'), ...(s.av?.walls ?? [])].map(
    ({ level, line }) => ({ level, line }),
  ),
  // (rails in a square; those of a platform lie in their bed, where no floor is)
  tracks: s.tracks.flatMap((t) => {
    const on = s.levels.find((l) => Math.abs(l.z - t.z) < 0.3);
    return on ? [{ level: on.id, line: t.line }] : [];
  }),
});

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
    return (a?.reply as { route?: { shape?: StationShape } } | undefined)?.route?.shape ?? null;
  } catch {
    return null;
  }
}
/** So long (ms) a walk that is about to be shown waits for its line. */
const WAIT = 1500;
/** False when it takes longer. */
export const soon = (line: Promise<boolean>): Promise<boolean> =>
  Promise.race([line, new Promise<boolean>((done) => setTimeout(done, WAIT, false))]);
