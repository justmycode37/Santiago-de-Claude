// gRPC-Web by hand, for the tools of stream H (docs/dach/app-identity.md): one call to an engine, and the two frames
// an engine answers with (what tools/dach/mock-engine.mjs serves). The messages are src/gen's.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import * as pb from '../../src/gen/kante/v1/engine_pb.js';

/** The calls of the engine's service: their request and answer messages, by name ("Search"). */
export const CALLS = Object.fromEntries(Object.values(pb.Engine.method).map((m) => [m.name, { in: m.input, out: m.output, stream: m.methodKind !== 'unary' }]));

/** One frame: a flag (0 a message, 0x80 the trailers), the length, the bytes. */
export function frame(bytes, flag = 0) {
  const out = new Uint8Array(5 + bytes.length);
  out[0] = flag;
  new DataView(out.buffer).setUint32(1, bytes.length);
  out.set(bytes, 5);
  return out;
}
/** The frames of a body: [{ flag, bytes }]. */
export function frames(body) {
  const out = [];
  for (let at = 0; at + 5 <= body.length;) {
    const n = new DataView(body.buffer, body.byteOffset + at + 1, 4).getUint32(0);
    out.push({ flag: body[at], bytes: body.subarray(at + 5, at + 5 + n) });
    at += 5 + n;
  }
  return out;
}
const text = new TextEncoder();
/** An answer's body: the message, then the trailers (status 0), or the trailers alone for a refusal. */
export const answer = (call, message) => Buffer.concat([frame(toBinary(CALLS[call].out, create(CALLS[call].out, message))), frame(text.encode('grpc-status: 0\r\n'), 0x80)]);
export const refusal = (code, message) => Buffer.from(frame(text.encode(`grpc-status: ${code}\r\ngrpc-message: ${encodeURIComponent(message)}\r\n`), 0x80));
/** A request's message, from its body. */
export const asked = (call, body) => fromBinary(CALLS[call].in, frames(body)[0]?.bytes ?? new Uint8Array());

/** One unary call to an engine: its answer as a message; throws { code, message } when it says no. */
export async function call(engine, name, request = {}) {
  const c = CALLS[name];
  const res = await fetch(`${engine}/kante.v1.Engine/${name}`, { method: 'POST', headers: { 'content-type': 'application/grpc-web+proto', 'x-grpc-web': '1' },
    body: frame(toBinary(c.in, create(c.in, request))) });
  const fs = frames(new Uint8Array(await res.arrayBuffer()));
  const trailers = new TextDecoder().decode(fs.find((f) => f.flag & 0x80)?.bytes ?? new Uint8Array());
  const status = Number(/grpc-status:\s*(\d+)/i.exec(trailers)?.[1] ?? res.headers.get('grpc-status') ?? 0);
  if (status) throw Object.assign(new Error(decodeURIComponent(/grpc-message:\s*(.*)/i.exec(trailers)?.[1] ?? res.headers.get('grpc-message') ?? '')), { code: status });
  return fromBinary(c.out, fs.find((f) => !(f.flag & 0x80)).bytes);
}
