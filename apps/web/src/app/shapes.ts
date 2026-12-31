// Lines, areas, dots and signs of the app's own on the map: the engine lays them on the land, and signs make way for each other there
// (docs/map-engine.md, "Shapes" and "The traveller's layer"). Each owner has a set by its name, sent whole.
import { map } from './map.ts';
import { signTaps, type TransitHit } from './transit.ts';

export type Ink = [r: number, g: number, b: number, a: number];
/** Points of the screen; or by the zoom, with all between. */
type Size = number | [zoom: number, points: number][];
interface Look {
  stroke?: Ink;
  fill?: Ink;
  width?: Size;
  radius?: Size;
  /** On and off, in widths of the line. */
  dash?: number[];
  butt?: boolean;
  zooms?: [from: number, to: number];
  /** The higher lies over the lower, in all sets. */
  order?: number;
  /** What a finger on it finds. */
  tap?: unknown;
}
export type Shape = Look & ({ lines: LngLat[][] } | { area: LngLat[][] } | { dot: LngLat });
export interface Sign {
  id?: string;
  at?: LngLat;
  /** Of shared/map-glyphs.json, or an SVG's paths; none: only the name, `room` points beside what is there. */
  glyph?: string;
  room?: number;
  name?: string;
  /** The name is written along it. */
  along?: LngLat[];
  zooms?: [from: number, to: number];
  /** From which zoom it says its name. */
  named?: number;
  /** The lower one stays where two have no room. */
  order?: number;
  alpha?: number;
}
export const ink = (hex: string, alpha = 1): Ink => {
  const n = parseInt(hex.slice(1), 16);
  return [(n >> 16) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255, alpha];
};
export const shapes = (set: string, list: Shape[]) => map.update(`shapes.${set}`, JSON.stringify(list));
export function signs(set: string, list: Sign[], tap?: (id: string, hit: TransitHit) => void) {
  map.update(`transit.signs.${set}`, JSON.stringify({ signs: [set, list] }));
  if (tap && list.length) signTaps.set(set, tap);
  else signTaps.delete(set);
}
/** The one a finger means: `distance` points beside it. */
export function shapeHit<T>(p: { x: number; y: number }, set: string): { tap: T; place: LngLat; distance: number } | null {
  const found = map.hit('shapes', p.x, p.y),
    hit = found && (JSON.parse(found) as { set: string; tap: T; place: LngLat; distance: number });
  return hit && hit.set === set ? hit : null;
}
