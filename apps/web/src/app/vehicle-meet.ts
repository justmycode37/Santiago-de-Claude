import { VehicleLayout, type LayoutVehicle } from '../live.ts';

/** Preserve displayed positions when the 3D resources finish loading. */
export class MeetingLayout<V extends LayoutVehicle> extends VehicleLayout<V> {
  constructor(was?: VehicleLayout<V>) {
    super();
    if (was) for (const [k, s] of was.shown) this.shown.set(k, s);
  }
}
