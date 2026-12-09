// Made-up answers of the Kante engine for the tests: its messages (src/kante-api.ts) as the client decodes them,
// every field there (defaults filled in by create()).
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { coord } from '../src/kante-api.ts';
import { HopWaySchema, MotionSchema, OnwardSchema } from '../src/gen/kante/v1/engine_pb.js';

/** [longitude, latitude] → a Coord. */
export const C = coord;
/** A hop's way: its encoded polyline; `span`: the part of the whole way it is; `motion`: how the vehicle moves on it. */
export const way = (path: string | undefined, o: { span?: [number, number]; motion?: MessageInitShape<typeof MotionSchema> } = {}) =>
  create(HopWaySchema, { path, span: o.span && { start: o.span[0], end: o.span[1] }, motion: o.motion });
/** The hop a vehicle standing at a stop leaves on next. */
export const onward = (o: MessageInitShape<typeof OnwardSchema>) => create(OnwardSchema, o);
/** How a vehicle moves on a hop. */
export const motion = (accel: number, brake: number, cruise: number, lenM: number) => create(MotionSchema, { accel, brake, cruise, lenM });
