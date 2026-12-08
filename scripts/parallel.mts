// The tests and the type checks, several at a time: each is a process of its own, and side by side they are done in
// about the time of the slowest instead of the sum of all. A job's output is printed in one piece when it ends, so
// the outputs of jobs running together do not mix. It fails if any job does.
//
//   node scripts/parallel.mts test [word…]   npm test: the tests, tools/test_*.mts (only those with a word in their name)
//   node scripts/parallel.mts check          npm run check: one tsc for each part with its own tsconfig
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
/** The type checks: the app, the other pages, the service worker, scripts/ and tools/. */
const TSCONFIGS = ['tsconfig.json', 'src/pages', 'src/sw', 'scripts', 'tools', 'tools/tsconfig.page.json'];
const TSC = path.join(ROOT, 'node_modules/typescript/bin/tsc');

type Job = { name: string; args: string[]; env?: NodeJS.ProcessEnv };
/** Tests also run in another time zone, to show Swiss time does not depend on the machine's. */
const OTHER_ZONE = ['test_clock.mts', 'test_shared_journey.mts'];
const [what, ...words] = process.argv.slice(2);
let jobs: Job[];
if (what === 'check') jobs = TSCONFIGS.map((p) => ({ name: `tsc -p ${p}`, args: [TSC, '-p', p] }));
else if (what === 'test') {
  const files = fs.readdirSync(path.join(ROOT, 'tools')).filter((f) => /^test_.*\.mts$/.test(f) && (!words.length || words.some((w) => f.includes(w))));
  // the flag lets a test stub modules (mock.module() of node:test); it changes nothing for the others
  jobs = files.sort().flatMap((f) => {
    const job = { name: `tools/${f}`, args: ['--experimental-test-module-mocks', `tools/${f}`] };
    // TZ set here, not in package.json: cmd.exe, which npm uses on Windows, has no `TZ=… node`
    return OTHER_ZONE.includes(f) ? [job, { ...job, name: `TZ=America/New_York ${job.name}`, env: { ...process.env, TZ: 'America/New_York' } }] : [job];
  });
} else {
  console.error('Usage: node scripts/parallel.mts test [word…] | check');
  process.exit(2);
}
if (!jobs.length) { console.error(`No test has ${words.join(' or ')} in its name`); process.exit(1); }

function run(job: Job): Promise<boolean> {
  const started = Date.now();
  return new Promise((resolve) => {
    const child = spawn(process.execPath, job.args, { cwd: ROOT, env: job.env, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    child.on('error', (e) => { out += `${e}\n`; });
    child.on('close', (code, signal) => {
      const ok = code === 0;
      process.stdout.write(`── ${job.name}: ${ok ? 'passed' : 'FAILED'}${signal ? ` (${signal})` : ''} in ${((Date.now() - started) / 1000).toFixed(1)} s\n${out}${out && !out.endsWith('\n') ? '\n' : ''}`);
      resolve(ok);
    });
  });
}

const started = Date.now(), failed: string[] = [], queue = [...jobs];
const at = Math.min(jobs.length, os.availableParallelism());
await Promise.all(Array.from({ length: at }, async () => {
  for (let job; (job = queue.shift());) if (!(await run(job))) failed.push(job.name);
}));
const took = `${((Date.now() - started) / 1000).toFixed(1)} s, ${at} at a time`;
console.log(failed.length ? `\n${failed.length} of ${jobs.length} failed (${took}): ${failed.join(', ')}` : `\nAll ${jobs.length} passed (${took})`);
process.exit(failed.length ? 1 : 0);
