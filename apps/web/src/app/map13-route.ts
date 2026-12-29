// A journey on the map in the new look (?look=13), after JourneyMapLayer.swift: rides are round lines without a dark edge, walks are dots, stops white dots in their line.
import type { LayerSpecification } from 'maplibre-gl';
import { NAMES } from './map13-ground.ts';
import { TONES } from './map13-signs.ts';
type Layer = {
  id: string;
  minzoom?: number;
  filter?: unknown;
  paint?: Record<string, unknown>;
  layout?: Record<string, unknown>;
};
const zoom = (...stops: unknown[]) => ['interpolate', ['linear'], ['zoom'], ...stops],
  end = (a: number, b: number) => ['case', ['get', 'end'], a, b];
const DOTS = { 'line-dasharray': [0.01, 1.75] },
  ROUND = { 'line-cap': 'round', 'line-join': 'round' };
/** What says how deep a way lies, and a walk's edge: here its dots are fainter below the ground, that is all. */
const NOTHING = ['==', ['get', 'kind'], '-'];
/** Changes the layers of journey-map.ts (`routeLayers`) that are about to be drawn. */
export function routeLook(layers: LayerSpecification[], dark: boolean) {
  const t = TONES[dark ? 'dark' : 'light'],
    walk = { 'line-color': t.ink },
    change: Record<string, Pick<Layer, 'paint' | 'layout'>> = {
      'route-veil': { paint: { 'background-color': t.ground } },
      'route-friend': { paint: { 'line-color': dark ? '#8E8E8E' : '#767676' } },
      'route-ride-tunnel': { layout: ROUND, paint: { 'line-dasharray': [1, 0] } },
      'route-walk': { paint: { ...walk, ...DOTS } },
      'route-walk-tunnel': { layout: ROUND, paint: { ...walk, ...DOTS } },
      'route-walk-approx': { layout: ROUND, paint: { ...walk, ...DOTS } },
      'route-walk-covered': {
        paint: { ...walk, 'line-dasharray': [1, 0], 'line-width': zoom(14.9, 0, 15, 1, 17, 1.5) },
      },
      'route-walk-arrows': { layout: { 'symbol-spacing': 70, 'icon-size': 1 } },
      'route-walk-arrows-under': { layout: { 'symbol-spacing': 70, 'icon-size': 1 } },
      'route-stops': {
        paint: {
          'circle-color': '#FFFFFF',
          'circle-stroke-width': end(2.5, 2),
          'circle-radius': zoom(9, end(4, 2), 14, end(5, 3), 17, end(5.5, 3.5)),
        },
      },
      'route-interchange': { paint: { 'circle-color': t.sheet, 'circle-stroke-color': t.ink, 'circle-radius': 8 } },
      'route-labels': {
        layout: {
          'text-font': NAMES.semibold,
          'text-size': ['case', ['get', 'end'], 14, ['==', ['get', 'next'], true], 13, 12],
        },
        paint: {
          'text-color': dark ? '#FFFFFF' : '#151515',
          'text-halo-color': dark ? 'rgba(21,21,21,0.85)' : 'rgba(255,255,255,0.9)',
          'text-halo-width': 2,
        },
      },
      'route-pins': { layout: { 'icon-anchor': 'bottom', 'icon-offset': [0, 8] } },
      'route-door': {
        paint: {
          'circle-radius': 3.5,
          'circle-color': t.accent,
          'circle-stroke-color': t.sheet,
          'circle-stroke-width': 1.5,
        },
      },
      'route-signs': { layout: { 'icon-size': 1 } },
    };
  for (const l of layers as unknown as Layer[]) {
    const c = change[l.id];
    if (c?.paint) l.paint = { ...l.paint, ...c.paint };
    if (c?.layout) l.layout = { ...l.layout, ...c.layout };
    if (/^route-walk-arrows/.test(l.id)) l.minzoom = 15.5; // (once there is room between the dots)
    if (/^route-(depth-|walk-casing)/.test(l.id)) l.filter = NOTHING;
  }
}
