// node memory.mjs FILES PROGRAM QUESTIONS [LIVE]: how much memory the engine in the browser takes over a file of questions
// (questions.mjs), with a pause after every tenth. LIVE: a folder with what a server had under /live/, NOW: its clock then.
import { existsSync, readFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { openEngine } from '../../apps/web/src/local-engine.ts';

const [files, wasm, questions, live] = process.argv.slice(2),
  program = await import(pathToFileURL(resolve(wasm, 'kante_client.js'))),
  { memory } = await program.default({ module_or_path: await readFile(resolve(wasm, 'kante_client_bg.wasm')) }),
  mb = () => Math.round(memory.buffer.byteLength / 1e6),
  { release } = JSON.parse(await readFile(resolve(files, 'release.json'), 'utf8')),
  file = (name) => readFile(resolve(files, release, `${name}.bin`)),
  ofNow = async (name) => (live && existsSync(resolve(live, name)) ? readFile(resolve(live, name)) : null);
const engine = openEngine(program.Kante, await file('base'), { file, live: ofNow });
console.log(`open: ${mb()} MB`);
if (live) await engine.setLive(await ofNow('now'), +process.env.NOW || undefined);
const trips = [],
  asked = readFileSync(questions, 'utf8')
    .split('\n')
    .map((l) => l.split(' '))
    .filter(([m]) => m !== 'Due');
let elsewhere = 0;
for (const [n, [method, hex]] of asked.entries()) {
  const t = performance.now(),
    a = await engine.ask(method, Buffer.from(hex, 'hex')).catch((e) => console.log(method, String(e)));
  if (method === 'Plan') trips.push(performance.now() - t);
  if (a?.elsewhere) elsewhere++;
  if (n % 10 === 9) await engine.rest();
  if (n % 20 === 19) console.log(`${n + 1} questions: ${mb()} MB`);
}
trips.sort((a, b) => a - b);
const within = (p) => trips[Math.floor(trips.length * p)]?.toFixed(0);
console.log(
  `${asked.length} questions, ${elsewhere} for the server: ${mb()} MB; half of the trips within ${within(0.5)} ms, 90 % within ${within(0.9)} ms`,
);
