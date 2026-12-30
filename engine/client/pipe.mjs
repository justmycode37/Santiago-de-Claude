// Python evaluation tools exchange one protobuf per line. The local session downloads only
// release files and live overlays. Source syntax matches local.mjs: FILES[,WASM[,LIVE]].
import { Code } from '@connectrpc/connect';
import { createInterface } from 'node:readline';
import { LocalEngine } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { open } from './local.mjs';

const methods = new Set(LocalEngine.methods.map((m) => m.name));
const [files, program, live = /^https?:\/\//.test(files) ? files : undefined] = process.argv[2].split(',');
const lines = createInterface({ input: process.stdin });
let engine;
try {
  for await (const line of lines) {
    const [method, bytes] = JSON.parse(line);
    if (!methods.has(method)) throw Error('Not a local method');
    engine ??= await open(files, program, live);
    const result = await engine.ask(method, Buffer.from(bytes, 'base64'));
    const reply =
      result.done == null
        ? [null, result.code ? (Code[result.code] ?? Code.Unknown) : Code.Unavailable, result.message]
        : [Buffer.from(result.done).toString('base64'), 0, null];
    process.stdout.write(JSON.stringify(reply) + '\n');
  }
} catch (error) {
  console.error('Local engine failed:', error.message);
  process.exitCode = 1;
} finally {
  lines.close();
  process.stdin.destroy();
  engine?.close();
}
