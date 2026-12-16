// What the page knows of gRPC-Web without Connect: the status codes it tells apart, and the headers of a request.
// Connect's own module has them too, but importing it brings the whole of Connect and protobuf's runtime along,
// which the page loads only when it first talks to the engine (src/engine-rpc.ts). tools/test_grpc_web.mts checks
// both against Connect's.
import type { Code } from '@connectrpc/connect';

/** The gRPC status codes (grpc/doc/statuscodes.md) by Connect's names. */
export const CODE = {
  DeadlineExceeded: 4,
  FailedPrecondition: 9,
  Internal: 13,
  InvalidArgument: 3,
  NotFound: 5,
  OutOfRange: 11,
  PermissionDenied: 7,
  ResourceExhausted: 8,
  Unavailable: 14,
  Unimplemented: 12,
} as const satisfies Record<string, Code>;

/** The headers of a binary gRPC-Web request, as Connect's transport sends them (no deadline header: the page aborts
 *  a call itself). */
export const REQUEST_HEADERS: Readonly<Record<string, string>> = {
  'content-type': 'application/grpc-web+proto',
  'x-grpc-web': '1',
  'x-user-agent': 'connect-es/2.3.0',
};
