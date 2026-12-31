import type { Rules } from './rules.ts';

/** Counterclockwise triangles and oriented fascia edges, in station metres. */
export interface StationFace {
  triangles: number[];
  sides: number[];
}
export function stationPolygon(ask: Rules, rings: readonly (readonly (readonly number[])[])[]): StationFace {
  return ask<StationFace>('architecture', { polygon: rings });
}

/** The walls of every floor of an open station (`openStation`) with gaps where one walks through. */
export const stationWalls = (ask: Rules, station: number): Map<number, XY[][]> =>
  new Map(ask<[number, XY[][]][]>('architecture', { walls: station }));
