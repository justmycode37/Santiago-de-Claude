// Desktop hover preview of a Now card's route on the MapLibre map (loaded with app-boot).
import { map } from './map.ts';
import type { Journey } from '../engine-journey.ts';
import { buildSteps, stepCoords } from './journey-steps.ts';
import { fitCoords } from './pill.ts';
import { journey } from './state.ts';

import { previewRoute } from './journey-map.ts';
const REST_MS = 160;
let shown: Journey | null = null,
  timer = 0,
  was: { center: LngLat; zoom: number; bearing: number; pitch: number } | null = null;
const free = () => !journey.conn && !journey.dest;

function line(j: Journey | null) {
  if (free()) previewRoute(j ? buildSteps(j, '') : []);
}
export function showWayOnMap(j: Journey) {
  clearTimeout(timer);
  if (j === shown) return;
  timer = window.setTimeout(() => {
    if (!free()) return;
    const center = map.getCenter().toArray() as LngLat;
    was ??= { center, zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch() };
    shown = j;
    line(j);
    fitCoords(buildSteps(j, '').flatMap(stepCoords), 16);
  }, REST_MS);
}

export function hideWayOnMap() {
  clearTimeout(timer);
  if (!shown) return;
  timer = window.setTimeout(() => {
    const back = was;
    [shown, was] = [null, null];
    line(null);
    if (back && free()) map.easeTo({ ...back, duration: 900 }, { look: true });
  }, REST_MS);
}
