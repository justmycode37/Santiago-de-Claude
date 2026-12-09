// src/grpc-web.ts against Connect: its status codes are Connect's, and a request's headers are those Connect's
// gRPC-Web transport sends (so the meta asked as the page starts, src/engine.ts, is the request the client makes).
//   node tools/test_grpc_web.mts
import assert from 'node:assert/strict';
import { Code } from '@connectrpc/connect';
import { requestHeader } from '@connectrpc/connect/protocol-grpc-web';
import { CODE, REQUEST_HEADERS } from '../src/grpc-web.ts';

for (const [name, n] of Object.entries(CODE)) assert.equal(Code[name as keyof typeof Code], n, name);
assert.deepEqual(REQUEST_HEADERS, Object.fromEntries(requestHeader(true, undefined, undefined, false)));
console.log(`${Object.keys(CODE).length + 1} passed, 0 failed`);
