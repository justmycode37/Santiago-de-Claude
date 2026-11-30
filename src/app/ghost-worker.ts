// ---- The tilted map's glass stations, built off the page's own thread (src/app/ghost-build.ts starts it; the build
//      makes it dist/ghost-worker-<hash>.js): a station's glass from its data (ghost-geometry.ts stationGhost), and the
//      base map's buildings over it (stationExtras). Building a big station takes a few hundred milliseconds; here it
//      never holds up the map's frames. The meshes go back to the page without being copied (their buffers move). ----
import { stationExtras, stationGhost, type GhostMesh, type MapBuilding, type StationGhostOptions } from '../ghost-geometry.ts';

/** What the page asks. */
export type GhostAsk =
  | { type: 'station'; id: number; solid: StationSolid; opts: StationGhostOptions }
  | { type: 'extras'; id: number; buildings: MapBuilding[]; floors: XY[][]; outside: XY[][] };
/** What it answers (`error`: it could not be built). */
export type GhostAnswer =
  | { id: number; mesh: GhostMesh; floors?: XY[][]; outside?: XY[][] }
  | { id: number; error: string };

const buffers = (m: GhostMesh) => [m.lines.buffer, m.fills.buffer, m.veil.buffer] as ArrayBuffer[];

self.onmessage = (e: MessageEvent<GhostAsk>) => {
  const ask = e.data;
  try {
    if (ask.type === 'station') {
      const { mesh, floors, outside } = stationGhost(ask.solid, ask.opts);
      (self as unknown as Worker).postMessage({ id: ask.id, mesh, floors, outside } satisfies GhostAnswer, buffers(mesh));
    } else {
      const mesh = stationExtras(ask.buildings, ask.floors, ask.outside);
      (self as unknown as Worker).postMessage({ id: ask.id, mesh } satisfies GhostAnswer, buffers(mesh));
    }
  } catch (err) {
    (self as unknown as Worker).postMessage({ id: ask.id, error: String(err) } satisfies GhostAnswer);
  }
};
