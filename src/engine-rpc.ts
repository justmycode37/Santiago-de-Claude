import { Code, ConnectError, createClient, type Client } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine } from './gen/kante/v1/engine_pb.js';

export interface EngineRpc {
  client: Client<typeof Engine>;
  errorOf: (e: unknown) => RpcFailure;
}

export interface RpcFailure { code: Code; codeName: string; rawMessage: string; message: string }

export const engineRpc = (baseUrl: string, fetch: typeof globalThis.fetch): EngineRpc => ({
  client: createClient(Engine, createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch })),
  errorOf: (e) => {
    const err = ConnectError.from(e);
    return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
  },
});
