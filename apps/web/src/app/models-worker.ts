// Fetches and unpacks the vehicles and landmarks for src/app/model-layer.ts, off the main thread.
import {
  landmarkShape,
  openLandmark,
  openVehicle,
  pagePicture,
  shapeBuffers,
  vehicleShape,
  type LandmarkFile,
  type Shape,
  type VehicleCar,
} from './model-format.ts';

export type ModelAsk =
  | { id: number; kind: 'vehicle'; url: string; pages: string[]; side: 1024 | 512 }
  /** `level` -1: the coarsest, which comes first; `ways`: the materials that are a way over a bridge. */
  | { id: number; kind: 'landmark'; url: string; level: number; ways: number[] };
/** How high the way over a landmark's bridge is: metres above the sea in squares of `cell` metres, NaN beside it. */
export interface Deck {
  x: number;
  y: number;
  cell: number;
  wide: number;
  high: number;
  z: Float32Array;
}
export type ModelAnswer =
  | { id: number; kind: 'vehicle'; cars: VehicleCar[]; shapes: Shape[][]; pages: ImageBitmap[] }
  | { id: number; kind: 'landmark'; head: Omit<LandmarkFile, 'body'>; level: number; shape: Shape; deck: Deck | null }
  | { id: number; kind: 'error'; error: string };

const kept = new Map<string, Promise<LandmarkFile>>();
/** (no more than three are on their way at once: one that never answers would keep all others waiting) */
const get = async (url: string) => {
  const r = await fetch(url, { signal: AbortSignal.timeout?.(20_000) });
  return r.ok ? r : Promise.reject(new Error(`${url}: ${r.status}`));
};
const landmark = (url: string) => {
  const had = kept.get(url) ?? get(url).then(async (r) => openLandmark(await r.arrayBuffer()));
  kept.delete(url);
  kept.set(url, had);
  if (kept.size > 12) kept.delete(kept.keys().next().value!);
  had.catch(() => kept.delete(url));
  return had;
};
/** The upper sides of what is a way, from above: the highest in each square. */
export function deckOf(
  file: Pick<LandmarkFile, 'middle' | 'step'>,
  shape: Shape,
  ways: number[],
  cell = 1.5,
): Deck | null {
  const xyz = new Int16Array(shape.corners.buffer),
    b = shape.corners,
    n = shape.numbers,
    on = new Set(ways),
    flat: number[] = [];
  const at = (k: number): [number, number, number] => [
    file.middle[0] + xyz[k * 6] * file.step,
    file.middle[1] + xyz[k * 6 + 1] * file.step,
    file.middle[2] + xyz[k * 6 + 2] * file.step,
  ];
  let [w, s, e, north] = [Infinity, Infinity, -Infinity, -Infinity];
  for (let i = 0; i < n.length; i += 3) {
    if (!on.has(b[n[i] * 12 + 6]) || (b[n[i] * 12 + 10] << 24) >> 24 < 89) continue;
    flat.push(i);
    for (let k = 0; k < 3; k++) {
      const p = at(n[i + k]);
      [w, s, e, north] = [Math.min(w, p[0]), Math.min(s, p[1]), Math.max(e, p[0]), Math.max(north, p[1])];
    }
  }
  if (!flat.length) return null;
  const wide = Math.ceil((e - w) / cell) + 1,
    high = Math.ceil((north - s) / cell) + 1,
    z = new Float32Array(wide * high).fill(NaN);
  for (const i of flat) {
    const [p, q, r] = [at(n[i]), at(n[i + 1]), at(n[i + 2])],
      d = (q[0] - p[0]) * (r[1] - p[1]) - (r[0] - p[0]) * (q[1] - p[1]);
    if (Math.abs(d) < 1e-9) continue;
    const col = (v: number, from: number) => (v - from) / cell,
      x0 = Math.floor(col(Math.min(p[0], q[0], r[0]), w)),
      x1 = Math.ceil(col(Math.max(p[0], q[0], r[0]), w));
    const y0 = Math.floor(col(Math.min(p[1], q[1], r[1]), s)),
      y1 = Math.ceil(col(Math.max(p[1], q[1], r[1]), s));
    // (a little over its edge: between two triangles there is no gap)
    const slack = -0.02;
    for (let y = y0; y <= y1; y++)
      for (let x = x0; x <= x1; x++) {
        const px = w + x * cell - p[0],
          py = s + y * cell - p[1],
          u = (px * (r[1] - p[1]) - (r[0] - p[0]) * py) / d,
          v = ((q[0] - p[0]) * py - px * (q[1] - p[1])) / d,
          k = y * wide + x;
        if (u < slack || v < slack || u + v > 1 - slack || x < 0 || y < 0 || x >= wide || y >= high) continue;
        const h = p[2] + u * (q[2] - p[2]) + v * (r[2] - p[2]);
        if (!(z[k] >= h)) z[k] = h;
      }
  }
  return { x: w, y: s, cell, wide, high, z };
}
const scope = globalThis as unknown as {
  postMessage(m: ModelAnswer, transfer?: Transferable[]): void;
  onmessage: ((e: MessageEvent<ModelAsk>) => void) | null;
};
async function answer(ask: ModelAsk): Promise<void> {
  if (ask.kind === 'landmark') {
    const file = await landmark(ask.url),
      { body: _, ...head } = file,
      level = ask.level < 0 ? file.levels.length - 1 : ask.level,
      shape = await landmarkShape(file, level);
    const deck = ask.level < 0 && ask.ways.length ? deckOf(file, shape, ask.ways) : null;
    return scope.postMessage({ id: ask.id, kind: 'landmark', head, level, shape, deck }, [
      ...shapeBuffers(shape),
      ...(deck ? [deck.z.buffer as ArrayBuffer] : []),
    ]);
  }
  const [file, ...pages] = await Promise.all([
    get(ask.url).then(async (r) => openVehicle(await r.arrayBuffer())),
    ...ask.pages.map(async (p) => pagePicture(await (await get(p)).blob(), ask.side)),
  ]);
  const shapes = await Promise.all(
    file.cars.map((c, i) => Promise.all(c.levels.map((_, l) => vehicleShape(file, i, l)))),
  );
  scope.postMessage({ id: ask.id, kind: 'vehicle', cars: file.cars, shapes, pages }, [
    ...shapes.flat().flatMap(shapeBuffers),
    ...pages,
  ]);
}
if (typeof document === 'undefined' && typeof scope.postMessage === 'function')
  scope.onmessage = ({ data }) =>
    void answer(data).catch((e: unknown) => scope.postMessage({ id: data.id, kind: 'error', error: String(e) }));
