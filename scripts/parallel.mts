// Run tests or type checks in parallel: node scripts/parallel.mts test [word…] | check
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const TSCONFIGS = ['tsconfig.json', 'src/pages', 'src/sw', 'scripts', 'tools', 'tools/tsconfig.page.json'];
const TSC = path.join(ROOT, 'node_modules/typescript/bin/tsc');
const OTHER_ZONE = ['test_clock.mts', 'test_shared_journey.mts'];

type Job = { name: string; args: string[]; env?: NodeJS.ProcessEnv };
const [what, ...words] = process.argv.slice(2);
let jobs: Job[];
if (what === 'check') {
  jobs = TSCONFIGS.map((p) => ({ name: `tsc -p ${p}`, args: [TSC, '-p', p] }));
} else if (what === 'test') {
  const files = fs.readdirSync(path.join(ROOT, 'tools'))
    .filter((f) => /^test_.*\.mts$/.test(f) && (!words.length || words.some((w) => f.includes(w))));
  jobs = files.sort().flatMap((f) => {
    const job = { name: `tools/${f}`, args: ['--experimental-test-module-mocks', `tools/${f}`] };
    return OTHER_ZONE.includes(f) ? [job, { ...job, name: `TZ=America/New_York ${job.name}`, env: { ...process.env, TZ: 'America/New_York' } }] : [job];
  });
} else {
  console.error('Usage: node scripts/parallel.mts test [word…] | check');
  process.exit(2);
}
if (!jobs.length) {
  console.error(`No test has ${words.join(' or ')} in its name`);
  process.exit(1);
}

function run(job: Job): Promise<boolean> {
  const started = Date.now();
  return new Promise((resolve) => {
    const child = spawn(process.execPath, job.args, { cwd: ROOT, env: job.env, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    const add = (d: unknown) => {
      out += String(d);
    };
    child.stdout.on('data', add);
    child.stderr.on('data', add);
    child.on('error', (e) => add(`${e}\n`));
    child.on('close', (code, signal) => {
      const ok = code === 0;
      const tail = `${out}${out && !out.endsWith('\n') ? '\n' : ''}`;
      process.stdout.write(`── ${job.name}: ${ok ? 'passed' : 'FAILED'}${signal ? ` (${signal})` : ''} in ${((Date.now() - started) / 1000).toFixed(1)} s\n${tail}`);
      resolve(ok);
    });
  });
}

const started = Date.now();
const failed: string[] = [];
const queue = [...jobs];
const at = Math.min(jobs.length, os.availableParallelism());
await Promise.all(Array.from({ length: at }, async () => {
  for (let job; (job = queue.shift());) if (!(await run(job))) failed.push(job.name);
}));
const took = `${((Date.now() - started) / 1000).toFixed(1)} s, ${at} at a time`;
console.log(failed.length ? `\n${failed.length} of ${jobs.length} failed (${took}): ${failed.join(', ')}` : `\nAll ${jobs.length} passed (${took})`);
process.exit(failed.length ? 1 : 0);
