// What the app draws on the map itself, as the engine takes it (shapes.ts sends it there).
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
  /** Its line is that of a lift: from near its ropes take the line's place. */
  lift?: 'open' | 'closed';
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
