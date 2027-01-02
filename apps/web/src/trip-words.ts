// The engine's messages as the shared rules read them (kante.v1, base64). Apart from told.ts, as the page does without the descriptors until it asks the engine.
import { create, toBinary, type DescMessage, type MessageInitShape } from '@bufbuild/protobuf';
import { base64Encode } from '@bufbuild/protobuf/wire';
import { JourneySaidSchema, JourneySchema, TripSchema, WalkSchema } from './gen/kante/v1/engine_pb.js';

const written =
  <S extends DescMessage>(schema: S) =>
  (message: MessageInitShape<S>) =>
    base64Encode(toBinary(schema, create(schema, message)));
export const journey = written(JourneySchema),
  said = written(JourneySaidSchema),
  trip = written(TripSchema),
  walk = written(WalkSchema);
