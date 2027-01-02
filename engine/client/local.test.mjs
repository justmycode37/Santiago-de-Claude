import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { loadProgram } from './local.mjs';
import { kanteClient } from '../../tools/lib.mts';
import { fromBinary, toJson } from '@bufbuild/protobuf';
import { FileDescriptorProtoSchema } from '@bufbuild/protobuf/wkt';
import { Engine, file_kante_v1_engine, LocalEngine, ViaSchema } from '../../apps/web/src/gen/kante/v1/engine_pb.js';

test('generated RPCs expose only metadata and formation and use one via representation', () => {
  assert.deepEqual(Object.keys(Engine.method).sort(), ['getFormation', 'getMeta']);
  assert.deepEqual(Object.keys(LocalEngine.method).sort(), [
    'aboard',
    'around',
    'departures',
    'due',
    'getTrip',
    'identify',
    'match',
    'plan',
    'planWalk',
    'reach',
    'refresh',
    'reverse',
    'search',
    'vehicles',
  ]);
  assert.deepEqual(
    ViaSchema.fields.map((f) => f.localName),
    ['stayS', 'place'],
  );
});

test('the schema for Python is the one the web app has', () => {
  const python = readFileSync(new URL('../tools/pb/kante/v1/engine_pb2.py', import.meta.url), 'utf8');
  // (a Python literal of bytes, in which each character is one)
  const literal = /AddSerializedFile\(b'((?:[^'\\]|\\.)*)'\)/s.exec(python)[1];
  const plain = { n: 10, r: 13, t: 9 };
  const bytes = literal.replace(/\\(?:x([0-9a-f]{2})|([0-7]{1,3})|(.))/g, (_, hex, octal, one) =>
    String.fromCharCode(hex ? parseInt(hex, 16) : octal ? parseInt(octal, 8) : (plain[one] ?? one.charCodeAt(0))),
  );
  const names = (k, v) => (k === 'jsonName' ? undefined : v); // (each generator has its own way with them)
  const [theirs, ours] = [
    fromBinary(FileDescriptorProtoSchema, Buffer.from(bytes, 'latin1')),
    file_kante_v1_engine.proto,
  ].map((d) => JSON.stringify(toJson(FileDescriptorProtoSchema, d), names));
  assert.ok(theirs === ours, 'Run npm run proto after a change of engine/proto, and commit engine/tools/pb');
});

const program = new URL('program/kante_client_bg.wasm', import.meta.url);
test('the default program starts a shared Rayon pool and opens a session', {
  skip: !existsSync(program) && 'Build the Rust program with engine/client/build.sh first.',
}, async () => {
  const { program: engine, memory } = await loadProgram();
  assert.ok(memory.buffer instanceof SharedArrayBuffer);
  const session = new engine.Session(undefined, false, 0);
  session.front(true, 0);
  const task = session.next(0);
  assert.equal(task.kind, 'get');
  task.free();
  session.free();
});

test('the worker leaves the standalone rules ABI out of its binary', {
  skip: !existsSync(program) && 'Build the Rust program with engine/client/build.sh first.',
}, () => {
  const module = new WebAssembly.Module(readFileSync(program));
  const names = WebAssembly.Module.exports(module).map((e) => e.name);
  assert.ok(names.includes('session_ask'));
  for (const entry of ['ask', 'room', 'len']) assert.ok(!names.includes(entry), entry);
});

test('Node tools can fetch metadata and formations, but a missing release cannot redirect any local query to HTTP', {
  skip: !existsSync(program) && 'Build the Rust program with engine/client/build.sh first.',
}, async () => {
  const calls = [];
  const c = kanteClient('https://test.invalid', 'test', async (url, init) => {
    const path = new URL(url).pathname;
    calls.push([init?.method || 'GET', path]);
    if (path === '/client/release.json') return new Response(null, { status: 404 });
    const trailer = new TextEncoder().encode('grpc-status: 0\r\n');
    return new Response(Uint8Array.of(0, 0, 0, 0, 0, 128, 0, 0, 0, trailer.length, ...trailer), {
      headers: { 'content-type': 'application/grpc-web+proto' },
    });
  });
  try {
    await c.getMeta({});
    await c.getFormation({});
    const responses = await Promise.allSettled(Object.keys(LocalEngine.method).map((m) => c[m]({})));
    assert.ok(responses.length);
    for (const r of responses) assert.equal(r.status, 'rejected');
    assert.deepEqual(calls, [
      ['POST', '/kante.v1.Engine/GetMeta'],
      ['POST', '/kante.v1.Engine/GetFormation'],
      ['GET', '/client/release.json'],
    ]);
  } finally {
    c.close();
  }
});
