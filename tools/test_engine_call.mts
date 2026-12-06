// src/engine.ts's call(), with the network stubbed: a request that cannot be put into protobuf (a NaN position) is
// refused without leaving the page and does not mark the engine down; a request that reaches no engine does.
// Offline; exit code 1 on any failure.
//
//   node tools/test_engine_call.mts
let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// an engine that answers every call with an empty message (gRPC-Web: the message's frame, then the trailers'), until
// it is gone
let sent = 0, up = true;
const frame = (flag: number, body: Uint8Array) => [flag, ...new Uint8Array(new Uint32Array([body.length]).buffer).reverse(), ...body];
const answer = new Uint8Array([...frame(0, new Uint8Array()), ...frame(0x80, new TextEncoder().encode('grpc-status: 0\r\n'))]);
Object.assign(globalThis, {
  location: { search: '?kante=http://localhost:1' },
  window: { APP_CONFIG: {} },
  fetch: async () => {
    sent++;
    if (!up) throw new TypeError('Failed to fetch');
    return new Response(answer, { headers: { 'content-type': 'application/grpc-web+proto' } });
  },
});
// (by its URL: engine.ts is the page's, typed against the DOM, which the tools' type check has not got)
const { KANTE } = await import(new URL('../src/engine.ts', import.meta.url).href);
const { coord } = await import('../src/kante-api.ts');
check(await KANTE.ready() && KANTE.available(), 'the engine answers');
sent = 0;
const reason = (p: Promise<unknown>) => p.then(() => 'answered', (e) => `${KANTE.failure(e)} ${(e as { code?: number }).code ?? ''} ${(e as Error).message}`);

console.log('A request with a NaN position');
{
  const r = await reason(KANTE.search({ q: 'Bern', near: coord([NaN, NaN]) }));
  check(r.startsWith('refused 3 '), `refused as INVALID_ARGUMENT: ${r}`);
  check(sent === 0, 'never sent');
  check(KANTE.available(), 'the engine is not marked down');
  const s = KANTE.streamVehicles({ $typeName: 'kante.v1.BBox', southWest: coord([NaN, 46.9]), northEast: coord([7.5, 47]) }, new AbortController().signal);
  const sr = await reason(s.next());
  check(sr.startsWith('refused 3 ') && KANTE.available() && sent === 0, `nor is a stream of one: ${sr}`);
}
console.log('A request that reaches no engine');
{
  up = false;
  const r = await reason(KANTE.search({ q: 'Bern', near: coord([7.44, 46.95]) }));
  check(r.startsWith('down ') && sent === 1, `down: ${r}`);
  check(!KANTE.available(), 'the engine is marked down');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
