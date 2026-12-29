import * as maplibregl from 'maplibre-gl';
import { mk } from '../dom.ts';
import { tracking } from './state.ts';
import { PIN_ART, type SearchField } from './search-dom.ts';

export * from './search-dom.ts';

const tripPin = (kind: SearchField, draggable = true) => {
  const n = Object.assign(mk('div', `trip-pin ${kind}`), { innerHTML: PIN_ART(kind) });
  n.setAttribute('aria-hidden', 'true');
  return new maplibregl.Marker({ element: n, anchor: 'bottom', offset: [0, 2], draggable });
};

export const destMarker = tripPin('to'),
  startMarker = tripPin('from'),
  viaMarkers = [0, 1, 2].map(() => tripPin('via', false));
if (tracking?.hooks)
  tracking.hooks.destCoord = () => (destMarker._map ? (destMarker.getLngLat().toArray() as LngLat) : null);
