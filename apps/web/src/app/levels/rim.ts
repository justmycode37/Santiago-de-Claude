// The cut through the ground round the place one looks into, and its rounded edge that lies on the land: the rules make it (docs/shared-logic.md) for the land there is, and anew when another has come.
import { scenePacket } from '../../rules-door.ts';
import type { SceneFloor } from './scene.ts';

export interface Rim {
  vertices: Uint8Array<ArrayBuffer>;
  indices: Uint32Array;
  /** The land along it, to see whether another one makes a difference: x, y, metres over the station's level 0 (0 where nobody knew it). */
  land: number[];
  /** So many metres make one. */
  off: number;
}
/** Metres over the station's level 0; undefined: nobody knows. */
export type Land = (x: number, y: number) => number | undefined;

export function rimOf({ id, top, rings: { sizes, points, asked } }: SceneFloor, land: Land): Rim {
  const at = (k: number) => [asked[2 * k], asked[2 * k + 1]] as const,
    heights = Float32Array.from({ length: asked.length / 2 }, (_, k) => land(...at(k)) ?? NaN);
  const { result, data, from } = scenePacket<{ vertices: number; indices: number; watched: number[]; off: number }>(
    132,
    [Float32Array.of(id, top), Uint32Array.of(sizes.length, ...sizes), points, heights],
  );
  return {
    vertices: new Uint8Array(data, from, result.vertices),
    indices: new Uint32Array(data, from + result.vertices, result.indices),
    land: result.watched.flatMap((k) => [...at(k), heights[k] || 0]),
    off: result.off,
  };
}
/** Whether the land along it is another one now, by more than one sees. */
export function isOff(r: Rim, land: Land): boolean {
  for (let k = 0; k < r.land.length; k += 3) {
    const h = land(r.land[k], r.land[k + 1]);
    if (h !== undefined && Math.abs(h - r.land[k + 2]) > r.off) return true;
  }
  return false;
}
