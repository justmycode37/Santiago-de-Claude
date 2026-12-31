// What still stands on the map in MapLibre's 3D. It is loaded with the tilt.
import { startBridgeLayer } from './bridge-layer.ts';
import * as scenery from './scenery.ts';
export function start() {
  scenery.start();
  startBridgeLayer();
}
