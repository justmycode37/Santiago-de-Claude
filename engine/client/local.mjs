// The browser's engine in node, behind the same client as a server: for tests.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError } from '@connectrpc/connect';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { openEngine } from '../../apps/web/src/local-engine.ts';

export async function local(files, wasm, url) {
  const program = await import(pathToFileURL(resolve(wasm, 'kante_client.js')));
  const { memory } = await program.default({ module_or_path: await readFile(resolve(wasm, 'kante_client_bg.wasm')) });
  const live = async (name) => {
    const r = url && (await fetch(`${url}/live/${name}`));
    return r?.ok ? new Uint8Array(await r.arrayBuffer()) : null;
  };
  const { release } = JSON.parse(await readFile(resolve(files, 'release.json'), 'utf8')),
    file = async (name) => new Uint8Array(await readFile(resolve(files, release, name + '.bin')));
  const t0 = performance.now();
  const engine = openEngine(program.Kante, await file('base'), { live, file });
  console.log(
    `engine ready in ${(performance.now() - t0).toFixed(0)} ms, ${(memory.buffer.byteLength / 1e6).toFixed(0)} MB`,
  );
  if (url) await engine.setLive(await live('now'));
  const took = {};
  let plans = false;
  process.on('exit', () => {
    for (const [m, v] of Object.entries(took)) {
      const mid = (k) => v.map((t) => t[k]).sort((p, q) => p - q);
      const at = (k, p) => mid(k)[Math.floor(v.length * p)].toFixed(0);
      console.log(
        `  ${m}: ${v.length}, engine ${at('engine', 0.5)} ms (95% ${at('engine', 0.95)}), rounds ${at('rounds', 0.5)} (95% ${at('rounds', 0.95)}), files ${at('files', 0.5)} (95% ${at('files', 0.95)})`,
      );
    }
    console.log(`  ${JSON.stringify(engine.stats)}, ${(memory.buffer.byteLength / 1e6).toFixed(0)} MB`);
  });
  return {
    async unary(method, signal, _timeout, _header, input) {
      // (as the app does; every other time, for both ways to be compared)
      if (method.name === 'Plan' && (plans = !plans))
        await engine.prepare(toBinary(method.input, create(method.input, input)));
      const r = ['Plan', 'PlanWalk', 'Reach', 'Departures', 'GetTrip', 'Reverse', 'Search'].includes(method.name)
        ? await engine.ask(method.name, toBinary(method.input, create(method.input, input)), signal)
        : { elsewhere: true };
      if (r.elsewhere) throw new ConnectError('for the server', Code.Unimplemented);
      (took[method.name] ??= []).push(r.t);
      if (r.code) throw new ConnectError(r.message, Code[r.code]);
      return {
        stream: false,
        service: method.parent,
        method,
        header: new Headers(),
        trailer: new Headers(),
        message: fromBinary(method.output, r.done),
      };
    },
  };
}
