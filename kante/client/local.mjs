// The browser's engine in node, behind the same client as a server: for tests.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError } from '@connectrpc/connect';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { open } from './engine.mjs';

export async function local(files, wasm, url) {
  const program = await import(pathToFileURL(resolve(wasm, 'kante_client.js')));
  const { memory } = await program.default({ module_or_path: await readFile(resolve(wasm, 'kante_client_bg.wasm')) });
  const live = async (name) => { const r = await fetch(`${url}/live/${name.replace('live/', '')}`); return r.ok ? new Uint8Array(await r.arrayBuffer()) : null; };
  const t0 = performance.now();
  const engine = await open({ Kante: program.Kante, live, file: (name) => readFile(resolve(files, name + '.bin')).then((b) => new Uint8Array(b), () => null) });
  console.log(`engine ready in ${(performance.now() - t0).toFixed(0)} ms, ${(memory.buffer.byteLength / 1e6).toFixed(0)} MB`);
  if (url) await engine.setLive(await live('now'));
  const took = {};
  process.on('exit', () => {
    for (const [m, v] of Object.entries(took)) {
      const mid = (k) => v.map((t) => t[k]).sort((p, q) => p - q);
      const at = (k, p) => mid(k)[Math.floor(v.length * p)].toFixed(0);
      console.log(`  ${m}: ${v.length}, engine ${at('engine', .5)} ms (95% ${at('engine', .95)}), rounds ${at('rounds', .5)} (95% ${at('rounds', .95)}), files ${at('files', .5)} (95% ${at('files', .95)})`);
    }
    console.log(`  ${JSON.stringify(engine.stats)}, ${(memory.buffer.byteLength / 1e6).toFixed(0)} MB`);
  });
  return {
    async unary(method, signal, _timeout, _header, input) {
      const r = ['Plan', 'PlanWalk', 'Reach', 'Departures', 'GetTrip', 'Reverse', 'Search'].includes(method.name)
        ? await engine.ask(method.name, toBinary(method.input, create(method.input, input)), signal) : { elsewhere: true };
      if (r.elsewhere) throw new ConnectError('for the server', Code.Unimplemented);
      (took[method.name] ??= []).push(r.t);
      if (r.code) throw new ConnectError(r.message, Code[r.code]);
      return { stream: false, service: method.parent, method, header: new Headers(), trailer: new Headers(), message: fromBinary(method.output, r.done) };
    },
  };
}
