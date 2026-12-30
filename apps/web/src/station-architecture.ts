import type { Rules } from './rules.ts';

/** Counterclockwise triangles and oriented fascia edges, in station metres. */
export interface StationFace {
  triangles: number[];
  sides: number[];
}
export function stationPolygon(ask: Rules, rings: readonly (readonly (readonly number[])[])[]): StationFace {
  return ask<StationFace>('architecture', { polygon: rings });
}

export interface StationStorey {
  id: number;
  height: number;
  thickness: number;
  overview: StationFace[];
  floors: StationFace[];
  ceilings: StationFace[];
  fills: StationFace[];
  walls: XY[][];
  shops: { i: number; lines: XY[][] }[];
  fronts: { i: number; line: XY[] }[];
}

export function stationArchitecture(
  ask: Rules,
  model: StationModel,
  solid: StationSolid,
  route: XYL[],
  view: 'levels' | 'overview' | 'firstPerson',
  zOf: (level: number) => number,
  trackLevel: (track: StationSolidTrack) => number,
  onLevel: (id: number) => boolean,
  lineIn: (line: XY[]) => boolean,
  inBox: (x: number, y: number) => boolean,
) {
  const detail = view !== 'overview';
  const node = ([x, y, id]: XYL) => [x, y, id, zOf(id)];
  const levels = solid.levels.map(({ id, z }) => {
    const track = solid.tracks.filter((t) => trackLevel(t) === id);
    return {
      id,
      z,
      hidden: !onLevel(id),
      track: track.some((t) => t.kind !== 'tram'),
      slabs: solid.slabs
        .filter((s) => s.level === id)
        .map((s) => ({ rings: s.rings, z: s.z, hidden: !lineIn(s.rings[0]) })),
      rooms: solid.rooms.flatMap((r, i) => (r.level === id && lineIn(r.ring) ? [{ i, ring: r.ring }] : [])),
      ...(detail && {
        walls: solid.walls
          .filter((w) => w.level === id && (w.kind === 'wall' || (id >= 0 && w.kind === 'edge')) && lineIn(w.line))
          .map((w) => w.line),
        measured: (solid.av?.walls ?? []).filter((w) => w.level === id && lineIn(w.line)).map((w) => w.line),
        tracks: track.map((t) => t.line),
        pins: solid.pins.flatMap((p, i) => (p.level === id && inBox(p.x, p.y) ? [{ i, at: [p.x, p.y] }] : [])),
        fills: (solid.av?.fills ?? []).filter((f) => f.level === id && lineIn(f.ring)).map((f) => f.ring),
      }),
    };
  });
  const plan = {
    levels,
    route: route.map(node),
    detail,
    overview: !detail,
    wallsOnly: view === 'levels',
    ...(detail && {
      nodes: model.graph.nodes.map(node),
      links: model.graph.edges.filter((e) => !e.inferred).map((e) => [e.a, e.b]),
      connectors: solid.connectors.flatMap((c) =>
        c.kind === 'elevator'
          ? []
          : [
              {
                pts: c.pts,
                width: c.width || 1.5,
                ramp: c.kind === 'ramp',
                hidden: !c.pts.some(([x, y]) => inBox(x, y)),
              },
            ],
      ),
      lifts: solid.connectors.flatMap((c) =>
        c.kind === 'elevator' && c.zs.length && inBox(...c.xy) ? [[...c.xy, Math.min(...c.zs), Math.max(...c.zs)]] : [],
      ),
    }),
  };
  return new Map(ask<StationStorey[]>('architecture', { plan }).map((level) => [level.id, level]));
}
