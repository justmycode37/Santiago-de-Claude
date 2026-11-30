// The x-ray parts of the tilted map (terrain.ts loads them, before the first tilt): the layer that draws them, the
// ghost stations and the tunnels (docs/map-terrain.md).
import * as ghostLayer from './ghost-layer.ts';
import * as stationGhost from './station-ghost.ts';
import * as tunnelXray from './tunnel-xray.ts';

export function start() {
  ghostLayer.start();
  stationGhost.start();
  tunnelXray.start();
}
