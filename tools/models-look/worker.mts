// Loads one model off the main thread, as the map will: shapes and pages are handed over, not copied.
import {
  landmarkShape,
  openLandmark,
  openVehicle,
  pagePicture,
  shapeBuffers,
  vehicleShape,
} from '../../apps/web/src/app/model-format.ts';

const scope = self as unknown as {
  postMessage(m: unknown, transfer: Transferable[]): void;
  onmessage: ((e: MessageEvent<{ kind: 'vehicle' | 'landmark'; id: string; level: number }>) => void) | null;
};
const get = async (name: string) => {
  const r = await fetch(name);
  if (!r.ok) throw new Error(`${name}: ${r.status}`);
  return r;
};
scope.onmessage = async ({ data: { kind, id, level } }) => {
  const file = await (await get(`/${kind}s3d/${id}.bin`)).arrayBuffer(),
    from = performance.now();
  if (kind === 'landmark') {
    const { body, ...head } = openLandmark(file),
      shape = await landmarkShape({ body, ...head }, level);
    return scope.postMessage({ head, shapes: [shape], pages: [], ms: performance.now() - from }, shapeBuffers(shape));
  }
  const { body, ...head } = openVehicle(file),
    shapes = await Promise.all(head.cars.map((_, i) => vehicleShape({ body, ...head }, i, level))),
    ms = performance.now() - from;
  const pages = await Promise.all(
    Array.from({ length: 1 + Math.max(...head.cars.map((c) => c.page)) }, async (_, i) =>
      pagePicture(await (await get(`/vehicles3d/${id}-${i}.webp`)).blob()),
    ),
  );
  scope.postMessage({ head, shapes, pages, ms }, [...shapes.flatMap(shapeBuffers), ...pages]);
};
