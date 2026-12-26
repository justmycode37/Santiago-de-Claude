// What the map gets with the new look (?look=13), loaded beside its style: the ground's colours, the camera in 3D, the credit that fades.
import type { LayerSpecification, StyleSpecification } from 'maplibre-gl';
import { map } from './map.ts';
import * as camera from './map13-camera.ts';
export { groundStyle, photoStyle, sign13 } from './map13-ground.ts';
let started = false;
export function start() {
  if (started) return;
  started = true;
  camera.start();
  map.on('terrain', plans);
}
/** Under houses in 3D their plans have no edge: it would be a grey line round each. */
const EDGE = ['interpolate', ['linear'], ['zoom'], 14, 0, 15, 0.8], edge = () => (map.getPitch() > 0 ? ['interpolate', ['linear'], ['zoom'], 14, 0, 15, 0.8, 15.5, 0] : EDGE) as never;
const plans = () => { if (map.getLayer('building_casing')) map.setPaintProperty('building_casing', 'line-opacity', edge()); };
/** The last touch to a style that is about to be drawn: the app's own layers in the look's colours. */
export function finish(style: StyleSpecification, dark: boolean) {
  const paint = (id: string, own: Record<string, unknown>) => ((l) => l && (l.paint = { ...l.paint, ...own } as never))(style.layers.find((l) => l.id === id) as LayerSpecification & { paint?: object });
  paint('building_casing', { 'line-opacity': edge() });
  paint('platform-dot', { 'circle-color': dark ? '#212121' : '#FFFFFF', 'circle-stroke-width': 0.75, 'circle-stroke-color': dark ? '#444444' : '#DDDDDD' });
  paint('platform-ref', { 'text-color': dark ? '#65B5CE' : '#176B87', 'text-halo-width': 0 });
}
