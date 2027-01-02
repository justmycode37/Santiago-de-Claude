import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { kanteClient } from '../../tools/lib.mts';
import { Engine, LocalEngine, ViaSchema } from '../../apps/web/src/gen/kante/v1/engine_pb.js';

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

const program = new URL('program/kante_client_bg.wasm', import.meta.url);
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
