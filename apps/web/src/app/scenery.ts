// The land, and the houses, trees and landmarks on it, are the engine's (docs/map-engine.md, "What stands on the land"). It is told here what this page
// wants of them.
import { CHECK_STYLES, map } from './map.ts';
import { followCamOn } from './follow-cam.ts';
import { tripHere } from './tracking.ts';
import { SETTINGS } from '../settings.ts';
import { HOUSES, is3dWanted, level, onLevel, when3dWanted } from './map13-pace.ts';

let isLean = false;
function tell() {
  const is3d = SETTINGS.prefs().buildings3d && is3dWanted(),
    how = { much: HOUSES[level()], lean: isLean };
  map.update('scenery', JSON.stringify({ houses: is3d, ...how }));
  map.update('stations', JSON.stringify({ stations: is3d, ...how }));
}
/** Whether data or the battery have to last: a slow or paid connection, or one looks at the map for a whole ride. */
function lean(): boolean {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return !!c?.saveData || /^(slow-2g|2g|3g)$/.test(c?.effectiveType ?? '') || (followCamOn() && !!tripHere()?.onRide);
}

export function start() {
  map.hear('moves', () => isLean !== (isLean = lean()) && tell());
  SETTINGS.onChange((patch) => 'buildings3d' in patch && tell());
  onLevel(tell);
  isLean = lean();
  tell();
  when3dWanted(() => {
    map.update('land', 'true');
    tell();
  });
  if (CHECK_STYLES)
    for (const [name, part] of Object.entries({
      scenery: 'state',
      trees3d: 'trees',
      landmarks3d: 'landmarks',
      ropes3d: 'cableways',
    }))
      (window as unknown as Record<string, () => unknown>)[name] = () =>
        JSON.parse(map.hit(`scenery.${part}`, 0, 0) ?? 'null') as unknown;
}
