// What the map gets with the new look (?look=13), loaded beside its style: the ground's colours, the signs, the camera in 3D, the credit that fades.
import { load } from '../lazy.ts';
import * as levelPlaces from './levels/places.ts';
import { map } from './map.ts';
import * as camera from './map13-camera.ts';
import * as credit from './map13-credit.ts';
import * as pace from './map13-pace.ts';
export { sign13 } from './map13-signs.ts';
let started = false;
export function start() {
  if (started) return;
  started = true;
  camera.start();
  credit.start();
  pace.start(map);
  map.on('style.load', ownNames);
  map.on('idle', trees);
  levelPlaces.start(map);
}
/** Trees come last, once the map and its first houses stand. */
function trees() {
  if (!map.getTerrain() || !map.getLayer('buildings')) return;
  map.off('idle', trees);
  const start = (m: { start(): void }) => m.start(),
    failed = (e: unknown) => console.warn(e);
  load(import.meta.url, () => import('./map13-dug.ts'))
    .then(start)
    .catch(failed);
  load(import.meta.url, () => import('./map13-trees.ts'))
    .then(start)
    .catch(failed);
}
type Glyphs = {
  entries: Record<string, { glyphs: Record<string, Record<string, unknown>> } | undefined>;
  _getAndCacheGlyphsPromise?(stack: string, id: string, variant: string): Promise<unknown>;
  _drawGlyph?(entry: unknown, stack: string, id: string): Promise<unknown>;
};
/** The app's own names are drawn with the device's typeface, as MapLibre draws Chinese: without this it would first ask swisstopo for a font of that name, and then do the same. */
function ownNames() {
  const g = (map.style as unknown as { glyphManager?: Glyphs }).glyphManager,
    get = g?._getAndCacheGlyphsPromise;
  if (!g || !get || !g._drawGlyph || Object.hasOwn(g, '_getAndCacheGlyphsPromise')) return;
  g._getAndCacheGlyphsPromise = async (stack, id, variant) => {
    if (!stack.startsWith('Santiago') || variant !== 'default') return get.call(g, stack, id, variant);
    const entry = (g.entries[stack] ??= { glyphs: { default: {} }, requests: {} } as NonNullable<
        Glyphs['entries'][string]
      >),
      known = (entry.glyphs.default ??= {});
    return { stack, id, variant, glyph: (known[id] ??= await g._drawGlyph!(entry, stack, id)) };
  };
}
