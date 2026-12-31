import { tracking } from './state.ts';
import { endPin } from './transit.ts';

export * from './search-dom.ts';

export const destMarker = endPin('end'),
  startMarker = endPin('start'),
  viaMarkers = [0, 1, 2].map((i) => endPin(`via${i}`));
if (tracking?.hooks) tracking.hooks.destCoord = () => destMarker.at;
