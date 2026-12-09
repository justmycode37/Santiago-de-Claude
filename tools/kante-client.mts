// The Kante engine's API for the tools that run in Node: the same gRPC-Web client as the page's (src/engine.ts), on
// Node's fetch, without the page's clock and retries. The schema: kante/proto/kante/v1/engine.proto.
//
//   const kante = kanteClient('http://127.0.0.1:8161');
//   const meta = await kante.getMeta({});
import { createClient, type Client } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine } from '../src/gen/kante/v1/engine_pb.js';

/** A client of the engine at `baseUrl` (no trailing slash). Some hosts in front of the public engine refuse a client
 *  without a User-Agent of its own: `agent` is sent as it. It takes brotli as a browser does: Node's fetch asks only
 *  for gzip, and Cloudflare in front of the public engine passes a gRPC-Web answer to such a client uncompressed (a
 *  plan four times as large), so the times measured would not be the app's. */
export function kanteClient(baseUrl: string, agent = 'santiago-de-claude-tools/1.0'): Client<typeof Engine> {
  return createClient(Engine, createGrpcWebTransport({
    baseUrl,
    useBinaryFormat: true,
    fetch: (input, init) => {
      const headers = new Headers(init?.headers);
      headers.set('User-Agent', agent);
      headers.set('Accept-Encoding', 'gzip, deflate, br');
      return fetch(input, { ...init, headers });
    },
  }));
}
