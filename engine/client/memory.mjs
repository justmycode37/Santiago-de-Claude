// node memory.mjs FILES PROGRAM QUESTIONS [LIVE]: how much memory the engine in the browser takes over a file of questions
// (questions.mjs), with a pause after every tenth. LIVE: a folder with what a server had under /live/, NOW: its clock then.
import { readFileSync } from 'node:fs';
import { open } from './local.mjs';

const [files, wasm, questions, live] = process.argv.slice(2),
  engine = await open(files, wasm, live, +process.env.NOW || 0),
  trips = [],
  asked = readFileSync(questions, 'utf8')
    .split('\n')
    .map((l) => l.split(' '))
    .filter(([m]) => m && m !== 'Due');
console.log(`open: ${engine.mb()} MB`);
let elsewhere = 0;
for (const [n, [method, hex]] of asked.entries()) {
  const t = performance.now(),
    a = await engine.ask(method, Buffer.from(hex, 'hex'));
  if (method === 'Plan') trips.push(performance.now() - t);
  if (a.servers) elsewhere++;
  else if (!a.done && !a.code) console.log(method, a);
  if (n % 10 === 9) await engine.pause(6000);
  if (n % 20 === 19) console.log(`${n + 1} questions: ${engine.mb()} MB`);
}
engine.close();
trips.sort((a, b) => a - b);
const within = (p) => trips[Math.floor(trips.length * p)]?.toFixed(0);
console.log(
  `${asked.length} questions, ${elsewhere} for the server: ${engine.mb()} MB; half of the trips within ${within(0.5)} ms, 90 % within ${within(0.9)} ms`,
);
