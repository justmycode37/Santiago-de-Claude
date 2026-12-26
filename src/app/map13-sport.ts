// The ski and bike add-ons on the new look's map (?look=13), as the iPhone's SportMapLayer has them: their places are the small white signs of all places, from near and
// never one over the other; a street of a bike area is there only while the add-on's own sheet is open; and all of it steps back while a journey or a way of its own lies over it.
import type { LayerSpecification } from 'maplibre-gl';
import { NAMES } from './map13-ground.ts';
export type SportOver = 'nothing' | 'journey' | 'way';
const PLACES = 13.2, NAMED = 14, GLYPH: Record<string, string> = { restaurant: 'fork', cafe: 'cup', bar: 'glass', pub: 'glass', alpine_hut: 'shelter', bicycle: 'bike', bicycle_rental: 'bike', bicycle_repair_station: 'wrench' };
/** Whose sign stays where two would lie on each other: what there is one of before what there are many of. */
const FIRST = ['bicycle', 'bicycle_rental', 'bicycle_repair_station', 'alpine_hut', 'restaurant', 'cafe'];
export const placeProps13 = (kind: string) => ({ gl: GLYPH[kind] ?? 'bag', o: (FIRST.indexOf(kind) + 1 || FIRST.length + 1) - 1 });
/** Part of a bike area for getting about only: a street, a farm track. A trail is a path, or has a grade or a name that says so. */
export const isStreet = (t: { k?: string; d?: number; n?: string; r?: string }) => t.d === undefined && !['', 'path', 'bridleway'].includes(t.k ?? '')
  && !/trail|flow|downhill|pumptrack|bikepark/i.test(t.n || t.r || '');
const by = (z: number, a: unknown, z1: number, b: unknown) => ['interpolate', ['linear'], ['zoom'], z, a, z1, b], street = (yes: unknown, no: unknown) => ['case', ['==', ['get', 's'], 1], yes, no];
export function sportLayers13(id: string, layers: LayerSpecification[], dark: boolean): LayerSpecification[] {
  const ink = dark ? '#D1D1D6' : '#2C2C2E', text = { 'text-color': ink, 'text-halo-color': dark ? '#151515' : '#FFFFFF', 'text-halo-width': 1.5 };
  return layers.flatMap((l): LayerSpecification[] => {
    const as = (o: object) => [{ ...l, ...o } as LayerSpecification];
    switch (l.id) {
      case `${id}-place-names`: return []; // (each is with its sign)
      case `${id}-places`: return [{
        id: l.id, type: 'symbol', source: id, minzoom: PLACES, filter: ['==', ['get', 't'], 'h'],
        layout: { 'icon-image': ['concat', 'pl|', ['get', 'gl'], `|x|${dark ? 'dark' : 'light'}`], 'icon-padding': 0, 'symbol-sort-key': ['get', 'o'], 'text-field': ['step', ['zoom'], '', NAMED, ['get', 'n']],
          'text-font': NAMES.medium, 'text-size': 12, 'text-anchor': 'top', 'text-offset': [0, 1.05], 'text-max-width': 9, 'text-optional': true },
        paint: text,
      } as LayerSpecification];
      case `${id}-lifts`: return as({ paint: { ...l.paint, 'line-color': dark ? '#8E8E8E' : '#767676' } });
      case `${id}-roads`: return as({ paint: { ...l.paint, 'line-width': by(10, street(0.5, 0.6), 15, street(1, 2)) } });
      case `${id}-line-names`: return as({ filter: ['all', ['!=', ['get', 't'], 'h'], ['!=', ['get', 's'], 1]], layout: { ...l.layout, 'text-font': NAMES.medium }, paint: text });
      default: return [l];
    }
  });
}
/** How strong each of its layers is; `open`: its own sheet is. */
export function sportStrength(id: string, over: SportOver, open: boolean): [layer: string, prop: string, value: unknown][] {
  const now = over === 'journey' && open ? 'nothing' : over, lines = { nothing: 1, journey: 0.35, way: 0.25 }[now], signs = now === 'nothing' ? 1 : 0.45, names = now === 'nothing' ? 1 : 0;
  return [[`${id}-roads`, 'line-opacity', street(open ? 0.5 * lines : 0, 0.8 * lines)], [`${id}-places`, 'icon-opacity', by(PLACES, 0, PLACES + 0.3, signs)], [`${id}-places`, 'text-opacity', now === 'journey' ? 0 : signs],
    [`${id}-line-names`, 'text-opacity', names], ...['trails', 'trails-hard', 'pistes'].map((k): [string, string, unknown] => [`${id}-${k}`, 'line-opacity', lines]),
    [`${id}-lifts`, 'line-opacity', id === 'ski' ? ['*', lines, ['case', ['get', 'x'], 0.3, 1]] : lines]];
}
