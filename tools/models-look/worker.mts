// Loads one landmark off the main thread, as the map does: its shape is handed over, not copied.
import { landmarkShape, openLandmark, shapeBuffers } from '../../apps/web/src/app/model-format.ts';

const scope = self as unknown as {
  postMessage(m: unknown, transfer: Transferable[]): void;
  onmessage: ((e: MessageEvent<{ id: string; level: number }>) => void) | null;
};
const get = async (name: string) => {
  const r = await fetch(name);
  if (!r.ok) throw new Error(`${name}: ${r.status}`);
  return r;
};
scope.onmessage = async ({ data: { id, level } }) => {
  const file = await (await get(`/landmarks3d/${id}.bin`)).arrayBuffer(),
    from = performance.now();
  const { body, ...head } = openLandmark(file),
    shape = await landmarkShape({ body, ...head }, level);
  scope.postMessage({ head, shape, ms: performance.now() - from }, shapeBuffers(shape));
};
