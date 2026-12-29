// MapLibre restores the last GPS point and also moves to saved places on its own.
// Only a completed, trusted pan can supply a viewport for a place request.
import { map } from './map.ts';
import { userLngLat } from './location.ts';
import { journey, searchState } from './state.ts';

const independent = () => !userLngLat && !searchState.tripStart && !journey.origin && !journey.dest && !journey.via;
let drag: LngLat | undefined, chosen: LngLat | undefined;
const reset = () => {
  drag = chosen = undefined;
};
const at = ([x, y]: LngLat) => {
  const c = map.getCenter().toArray();
  return x === c[0] && y === c[1];
};
map.on?.('movestart', reset);
map.on?.('dragstart', (e: { originalEvent?: Event }) => {
  if (e.originalEvent?.isTrusted && independent()) drag = [...map.getCenter().toArray()];
});
map.on?.('moveend', (e: { originalEvent?: Event }) => {
  chosen =
    drag && e.originalEvent?.isTrusted && independent() && !at(drag) ? [...map.getCenter().toArray()] : undefined;
  drag = undefined;
});
export const publicMap = () => !!chosen && independent() && at(chosen);
