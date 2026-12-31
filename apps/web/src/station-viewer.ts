import { sceneBatch } from './rules-door.ts';
import type { StationRouteResult } from './station-route.ts';
import { z } from './station-route.ts';
import type { StationColours } from './station3d-colours.ts';

const encoder = new TextEncoder(),
  decoder = new TextDecoder();

/** Asks the station viewer in Rust (engine/rust/crates/rules/src/architecture/viewer). The answer is JSON, then packed numbers. */
export function stationPacket<T>(command: object) {
  const data = sceneBatch(130, [encoder.encode(JSON.stringify(command))]),
    n = new DataView(data).getUint32(0, true),
    result = JSON.parse(decoder.decode(new Uint8Array(data, 4, n))) as T & { wrong?: string };
  if (result?.wrong !== undefined) throw new Error(`the station viewer: ${result.wrong}`);
  return { result: result as T, vertices: new Float32Array(data, 4 + Math.ceil(n / 4) * 4) };
}
export const stationResult = <T>(command: object): T => stationPacket<T>(command).result;

/** A way as Rust takes it, the same for the scene, the line and the playback. */
export const routeRows = (model: StationModel, route: StationRouteResult | null) =>
  !route || route.same
    ? { points: [], steps: [], laid: false }
    : {
        points: route.points.map(([x, y, l], i) => [x, y, l, z(model, l), route.dists[i]]),
        steps: route.steps.map(({ kind, from, to, seconds }) => ({ kind, from, to, seconds: seconds || 0 })),
        laid: !!route.laid,
      };
export type RouteRows = ReturnType<typeof routeRows>;

interface Drawn {
  pov: boolean;
  /** How much the heights are drawn out from above. */
  stretch: number;
  centre: XY;
  colours: StationColours;
}
/** Everything but the way, the trains and who walks there. */
export const worldCommand = (
  station: number,
  route: RouteRows,
  { colours, ...drawn }: Drawn & { focused: boolean; buildings?: boolean },
) => {
  const { pins, youArea: _opacity, ...own } = colours;
  return {
    world: {
      ...{ station, route, ...drawn },
      colors: { ...own, ...pins, eyeWall: own.povWall, floor: own.povFloor, ceil: own.povCeil },
    },
  };
};
export interface WayDoor {
  board: boolean;
  spot: XY;
  inside: XY;
  z: number;
}
/** The way as drawn, or only the step at hand to lie over it. */
export const wayCommand = (
  route: RouteRows,
  way: object | null | undefined,
  { colours: c, ...drawn }: Drawn & { doors: WayDoor[]; step?: number },
) => ({
  route: {
    ...{ route, way, ...drawn, only: drawn.step !== undefined },
    colors: {
      ...{ line: c.route, case: c.routeCase, mark: c.onRoute, start: c.start, end: c.end, active: c.route },
      rim: c.rim,
    },
  },
});
/** The walk in time, or with `seek` when one has come so many metres. */
export const timelineCommand = (route: RouteRows, way: object | null | undefined, pov: boolean, seek?: number) => ({
  timeline: { route, way, pov, seek },
});
