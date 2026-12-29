// Run tests or type checks in parallel: node tools/parallel.mts test [word…] | check
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const TESTS = 'apps/web/tests';
const TSCONFIGS = ['apps/web', 'apps/web/src/sw', 'apps/web/scripts', 'apps/web/tests', 'tools'];
const TZ_SENSITIVE = new Set(['test_format.mts', 'test_share.mts']);

const sec = (t: number) => ((Date.now() - t) / 1000).toFixed(1);

type Job = { name: string; args: string[]; env?: NodeJS.ProcessEnv };

function die(msg: string, code: number): never {
  console.error(msg);
  process.exit(code);
}

const [what, ...words] = process.argv.slice(2);
const jobs: Job[] =
  what === 'check'
    ? [
        ...TSCONFIGS.map((p) => ({
          name: `tsc -p ${p}`,
          args: [path.join(ROOT, 'node_modules/typescript/bin/tsc'), '-p', p],
        })),
        { name: 'the copies of the shared data', args: ['tools/shared.mts', '--check'] },
        { name: 'where the files are', args: ['tools/check-layout.mts'] },
      ]
    : what === 'test'
      ? fs
          .readdirSync(path.join(ROOT, TESTS))
          .filter((f) => /^test_.*\.mts$/.test(f) && (!words.length || words.some((w) => f.includes(w))))
          .sort()
          .flatMap((f) => {
            const job: Job = { name: `${TESTS}/${f}`, args: [`${TESTS}/${f}`] };
            if (!TZ_SENSITIVE.has(f)) return [job];
            return [
              job,
              {
                ...job,
                name: `TZ=America/New_York ${job.name}`,
                env: { ...process.env, TZ: 'America/New_York' },
              },
            ];
          })
      : die('Usage: node tools/parallel.mts test [word…] | check', 2);

if (!jobs.length) die(`No test has ${words.join(' or ')} in its name`, 1);

const run = (job: Job) =>
  new Promise<boolean>((resolve) => {
    const started = Date.now();
    const child = spawn(process.execPath, job.args, {
      cwd: ROOT,
      env: job.env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let out = '';
    const add = (d: unknown) => {
      out += String(d);
    };
    child.stdout.on('data', add);
    child.stderr.on('data', add);
    child.on('error', (e) => add(`${e}\n`));
    child.on('close', (code, signal) => {
      const ok = code === 0;
      const tail = out && !out.endsWith('\n') ? `${out}\n` : out;
      process.stdout.write(
        `── ${job.name}: ${ok ? 'passed' : 'FAILED'}${signal ? ` (${signal})` : ''} in ${sec(started)} s\n${tail}`,
      );
      resolve(ok);
    });
  });

const started = Date.now();
const failed: string[] = [];
const queue = [...jobs];
const at = Math.min(jobs.length, os.availableParallelism());

await Promise.all(
  Array.from({ length: at }, async () => {
    for (let job = queue.shift(); job; job = queue.shift()) {
      if (!(await run(job))) failed.push(job.name);
    }
  }),
);

const took = `${sec(started)} s, ${at} at a time`;
console.log(
  failed.length
    ? `\n${failed.length} of ${jobs.length} failed (${took}): ${failed.join(', ')}`
    : `\nAll ${jobs.length} passed (${took})`,
);
process.exit(failed.length ? 1 : 0);
