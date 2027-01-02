// Run tests or type checks in parallel: node tools/parallel.mts test [word…] | check
import { rulesWasm } from '../apps/web/scripts/rules.mts';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const TESTS = 'apps/web/tests';
const TSCONFIGS = [
  'apps/web',
  'apps/web/src/pages',
  'apps/web/src/sw',
  'apps/web/scripts',
  'apps/web/tests',
  'apps/web/tests/tsconfig.page.json',
  'tools',
  'tools/tsconfig.page.json',
];
// The tests far slower than the others start first, each in this many parts at once (test-util.mts: a part runs every nth test()).
const SLOW: Record<string, number> = { 'test_station_route.mts': 4, 'test_extensions.mts': 4, 'test_ar.mts': 1 };
delete process.env.TEST_PART; // (one left in the shell would skip tests of every file)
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
        { name: 'handwritten Rust boundary', args: ['tools/check-rust-boundary.mts'] },
        { name: 'where the files are', args: ['tools/check-layout.mts'] },
        { name: 'one renderer for all apps', args: ['tools/check-one-renderer.mts'] },
        { name: 'the schema, and what is asked on the device', args: ['--test', 'engine/client/local.test.mjs'] },
      ]
    : what === 'test'
      ? fs
          .readdirSync(path.join(ROOT, TESTS))
          .filter((f) => /^test_.*\.mts$/.test(f) && (!words.length || words.some((w) => f.includes(w))))
          .sort()
          .sort((a, b) => Number(b in SLOW) - Number(a in SLOW))
          .flatMap((f) => {
            const job = { name: `${TESTS}/${f}`, args: ['--experimental-test-module-mocks', `${TESTS}/${f}`] };
            const ny = {
              ...job,
              name: `TZ=America/New_York ${job.name}`,
              env: { ...process.env, TZ: 'America/New_York' },
            };
            const zones: Job[] = ['test_clock.mts', 'test_shared_journey.mts'].includes(f) ? [job, ny] : [job],
              parts = SLOW[f] ?? 1;
            return parts === 1
              ? zones
              : zones.flatMap((z) =>
                  Array.from({ length: parts }, (_, i) => `${i + 1}/${parts}`).map((part) => ({
                    ...z,
                    name: `${z.name} (part ${part})`,
                    env: { ...process.env, ...z.env, TEST_PART: part },
                  })),
                );
          })
      : die('Usage: node tools/parallel.mts test [word…] | check', 2);
if (what === 'test' && (!words.length || words.some((w) => 'sim_indoorloc'.includes(w)))) {
  for (const legacy of [false, true]) {
    const args = ['tools/sim_indoorloc.cts', '--check'];
    if (legacy) args.push('--legacy-stride');
    jobs.push({ name: args.join(' '), args });
  }
}
if (!jobs.length) die(`No test has ${words.join(' or ')} in its name`, 1);
// Build the production rules once for the entire suite. Copy the file so
// every worker sees the same version even during another local build.
if (what === 'test' && !words.length) {
  const wasm = rulesWasm();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'santiago-test-'));
  process.on('exit', () => fs.rmSync(dir, { recursive: true, force: true }));
  const copy = path.join(dir, 'rules.wasm');
  fs.copyFileSync(wasm, copy);
  for (const job of jobs) job.env = { ...(job.env ?? process.env), SANTIAGO_TEST_WASM: copy };
}
const run = (job: Job) =>
  new Promise<boolean>((resolve) => {
    const started = Date.now(),
      child = spawn(process.execPath, job.args, { cwd: ROOT, env: job.env, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    const add = (d: unknown) => (out += String(d));
    [child.stdout, child.stderr].forEach((s) => s.on('data', add));
    child.on('error', (e) => add(`${e}\n`));
    child.on('close', (code, signal) => {
      const ok = code === 0,
        tail = out && !out.endsWith('\n') ? `${out}\n` : out;
      process.stdout.write(
        `── ${job.name}: ${ok ? 'passed' : 'FAILED'}${signal ? ` (${signal})` : ''} in ${sec(started)} s\n${tail}`,
      );
      resolve(ok);
    });
  });
const started = Date.now(),
  failed: string[] = [],
  queue = [...jobs],
  at = Math.min(jobs.length, os.availableParallelism());
await Promise.all(
  Array.from({ length: at }, async () => {
    for (let job; (job = queue.shift()); ) if (!(await run(job))) failed.push(job.name);
  }),
);
const took = `${sec(started)} s, ${at} at a time`;
console.log(
  failed.length
    ? `\n${failed.length} of ${jobs.length} failed (${took}): ${failed.join(', ')}`
    : `\nAll ${jobs.length} passed (${took})`,
);
process.exit(failed.length ? 1 : 0);
