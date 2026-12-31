// Lines, areas, dots and signs of the app's own on the map: the engine lays them on the land, and signs make way for each other there
// (docs/map-engine.md, "Shapes" and "The traveller's layer"). Each owner has a set by its name, sent whole.
import { map } from './map.ts';
import { signTaps, type TransitHit } from './transit.ts';

export * from './shape.ts';
import type { Shape, Sign } from './shape.ts';

export const shapes = (set: string, list: Shape[]) => map.update(`shapes.${set}`, JSON.stringify(list));
export function signs(set: string, list: Sign[], tap?: (id: string, hit: TransitHit) => void) {
  map.update(`transit.signs.${set}`, JSON.stringify({ signs: [set, list] }));
  if (tap && list.length) signTaps.set(set, tap);
  else signTaps.delete(set);
}
/** The one a finger means: `distance` points beside it. */
export function shapeHit<T>(
  p: { x: number; y: number },
  set: string,
): { tap: T; place: LngLat; distance: number } | null {
  const found = map.hit('shapes', p.x, p.y),
    hit = found && (JSON.parse(found) as { set: string; tap: T; place: LngLat; distance: number });
  return hit && hit.set === set ? hit : null;
}
