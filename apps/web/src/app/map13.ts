// What the map gets with the new look (?look=13), loaded beside its style: the ground's colours, the signs, the camera in 3D, the credit that fades.
import type { LayerSpecification, StyleSpecification } from 'maplibre-gl';
import { load } from '../lazy.ts';
import * as levelPlaces from './levels/places.ts';
import { map } from './map.ts';
import * as camera from './map13-camera.ts';
import * as credit from './map13-credit.ts';
import * as pace from './map13-pace.ts';
import { routeLook } from './map13-route.ts';
import { TONES } from './map13-signs.ts';
import * as twins from './map13-twins.ts';
export { sign13 } from './map13-signs.ts';
let started = false;
export function start() {
  if (started) return;
  started = true;
  camera.start();
  credit.start();
  pace.start(map);
  twins.start(map);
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
/** The last touch to a style that is about to be drawn: the app's own layers in the look's colours and sizes. */
export function finish(style: StyleSpecification, dark: boolean) {
  const theme = dark ? 'dark' : 'light',
    t = TONES[theme],
    at = (z: number, a: unknown, z1: number, b: unknown) => ['interpolate', ['linear'], ['zoom'], z, a, z1, b];
  const set = (id: string, paint?: object, layout?: object) =>
    ((l) =>
      l &&
      Object.assign(l, paint && { paint: { ...l.paint, ...paint } }, layout && { layout: { ...l.layout, ...layout } }))(
      style.layers.find((l) => l.id === id) as LayerSpecification & { paint?: object; layout?: object },
    );
  routeLook(style.layers, dark);
  // Platforms, bays and piers: those with a number on a small sheet, the others dots (the circle of a numbered one stays to be tapped, unseen)
  const numbered = ['!=', ['get', 'ref'], ''],
    only = (v: number) => ['case', numbered, 0, v];
  set('platform-dot', {
    'circle-color': t.accent,
    'circle-radius': at(17, ['case', numbered, 7, 2.5], 19, ['case', numbered, 11, 4.5]),
    'circle-opacity': at(17, 0, 17.4, only(1)),
    'circle-stroke-width': 1.5,
    'circle-stroke-color': t.sheet,
    'circle-stroke-opacity': at(17, 0, 17.4, only(1)),
  });
  const ref = style.layers.find((l) => l.id === 'platform-ref');
  if (ref)
    Object.assign(ref, {
      paint: { 'icon-opacity': at(17, 0, 17.4, 1) },
      layout: {
        'icon-image': ['concat', 's13|edge|', ['get', 'ref'], `|${theme}`],
        'icon-size': at(17, 7 / 11, 19, 1),
        'icon-padding': 0,
        'icon-ignore-placement': true,
        'icon-allow-overlap': true,
      },
    });
}
