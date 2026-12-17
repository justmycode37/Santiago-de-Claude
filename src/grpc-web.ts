import type { Code } from '@connectrpc/connect';

export const CODE = {
  DeadlineExceeded: 4,
  FailedPrecondition: 9,
  Internal: 13,
  InvalidArgument: 3,
  NotFound: 5,
  OutOfRange: 11,
  ResourceExhausted: 8,
  Unavailable: 14,
  Unimplemented: 12,
} as const satisfies Record<string, Code>;

export const REQUEST_HEADERS: Readonly<Record<string, string>> = {
  'content-type': 'application/grpc-web+proto',
  'x-grpc-web': '1',
  'x-user-agent': 'connect-es/2.3.0',
};
