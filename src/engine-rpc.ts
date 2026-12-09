// The Kante engine's client as Connect makes it: gRPC-Web, binary, from the schema's service (src/gen/). With what
// it imports (Connect, protobuf's runtime, the schema) it is some 140 kB, and making it builds the descriptors of the
// whole schema, so src/engine.ts loads this module only when the page first talks to the engine, or once the map has
// drawn (KANTE.load()). Connect's errors are read here too: they bring protobuf's runtime along.
import { Code, ConnectError, createClient, type Client } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine } from './gen/kante/v1/engine_pb.js';

export interface EngineRpc {
  /** The client of the engine. */
  client: Client<typeof Engine>;
  /** What a call threw, as Connect tells it. */
  errorOf: (e: unknown) => RpcFailure;
}
/** A failed call: `code` the gRPC status (`codeName` its name), `rawMessage` the failure's own words, `message`
 *  with the status in front. */
export interface RpcFailure { code: Code; codeName: string; rawMessage: string; message: string }

/** The client of the engine at `baseUrl`; `fetch` sends its requests. */
export const engineRpc = (baseUrl: string, fetch: typeof globalThis.fetch): EngineRpc => ({
  client: createClient(Engine, createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch })),
  errorOf: (e) => {
    const err = ConnectError.from(e);
    return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
  },
});
