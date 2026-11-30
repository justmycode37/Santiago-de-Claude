// The extras of the tilted map (terrain.ts loads them, before the first tilt): the layer that draws the glass
// stations, the stations, the road tunnels' icons, and the journey's walk at its floors' heights (docs/map-terrain.md).
import * as ghostLayer from './ghost-layer.ts';
import * as stationGhost from './station-ghost.ts';
import * as tunnelIcons from './tunnel-icons.ts';
import * as walkDepth from './walk-depth.ts';

export function start() {
  ghostLayer.start();
  stationGhost.start();
  tunnelIcons.start();
  walkDepth.start();
}
