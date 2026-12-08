// The Kante engine's client as Connect makes it: gRPC-Web, binary, from the schema's service (src/gen/). Making it
// builds the descriptors of the whole schema (engine_pb.js), some 30 ms on a slow phone, so src/engine.ts loads this
// module only when the page first talks to the engine, or once the map has drawn (KANTE.load()).
import { createClient, type Client } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine } from './gen/kante/v1/engine_pb.js';

export type EngineClient = Client<typeof Engine>;

/** The client of the engine at `baseUrl`; `fetch` sends its requests. */
export const engineClient = (baseUrl: string, fetch: typeof globalThis.fetch): EngineClient =>
  createClient(Engine, createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch }));
