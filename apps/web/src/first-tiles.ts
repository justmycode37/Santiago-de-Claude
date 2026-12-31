// The map's first tiles, asked for before its program is there: it then finds them in the browser's cache. The engine asks for what is missing.
import { mercX, mercY } from './geo.ts';

const BASE = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0',
  DEEPEST = 14;
/** Those under a flat map of that size. */
export function firstTiles(center: LngLat, zoom: number, width: number, height: number): string[] {
  const z = Math.min(DEEPEST, Math.floor(zoom)),
    n = 2 ** z,
    tile = 512 * 2 ** (zoom - z),
    reach = (at: number, size: number) =>
      [at - size / 2, at + size / 2].map((p) => Math.min(n - 1, Math.max(0, Math.floor(p / tile)))),
    [w, e] = reach(mercX(center[0]) * n * tile, width),
    [top, bottom] = reach(mercY(center[1]) * n * tile, height),
    urls: string[] = [];
  for (let x = w; x <= e; x++) for (let y = top; y <= bottom; y++) urls.push(`${BASE}/${z}/${x}/${y}.pbf`);
  return urls;
}
export const prefetch = (urls: string[]): Promise<unknown> =>
  Promise.all(
    urls.map((u) =>
      fetch(u)
        .then((r) => r.arrayBuffer())
        .catch(() => {}),
    ),
  );
