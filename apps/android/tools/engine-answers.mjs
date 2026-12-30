// On-device query latency and memory using the shared local query generator.
// Build engine/client/program first with engine/client/build.sh. Then, from apps/android:
//   tools/build-engine.sh && ./gradlew :app:installDebug :app:installDebugAndroidTest
// then
//   node apps/android/tools/engine-answers.mjs https://engine.example [questions] [seed] [day] [days] [adb serial]
// The origin must serve the release files. No journey, stop or search is submitted to it.
import { fromBinary } from '@bufbuild/protobuf';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { LocalEngine } from '../../web/src/gen/kante/v1/engine_pb.js';

const [url, n = '100', seed = '1', day = '2027-01-11', days = '2', serial] = process.argv.slice(2),
  sdk = process.env.ANDROID_HOME ?? join(process.env.LOCALAPPDATA ?? process.env.HOME, 'Android', 'Sdk'),
  adb = (...a) =>
    execFileSync(join(sdk, 'platform-tools', 'adb'), [...(serial ? ['-s', serial] : []), ...a], { maxBuffer: 1 << 30 }),
  folder = mkdtempSync(join(tmpdir(), 'engine-answers-')),
  APP = 'app.omniroute.santiago';

const generate = fileURLToPath(new URL('../../../engine/client/questions.mjs', import.meta.url)),
  file = join(folder, 'questions');
execFileSync(process.execPath, [generate, url, file, n, seed, day, days], { stdio: 'inherit' });
const questions = readFileSync(file, 'utf8').trim().split('\n');
if (!questions[0]) throw Error('No questions generated');
adb('push', file, '/data/local/tmp/engine-questions');
adb('shell', 'run-as', APP, 'mkdir', '-p', 'files');
adb('shell', 'run-as', APP, 'cp', '/data/local/tmp/engine-questions', 'files/engine-questions');
const told = String(
  adb(
    'shell',
    'am',
    'instrument',
    '-w',
    '-e',
    'engine',
    url,
    '-e',
    'class',
    `${APP}.kante.EngineAnswersTest`,
    `${APP}.androidtest/androidx.test.runner.AndroidJUnitRunner`,
  ),
);
if (!told.includes('OK (1 test)')) throw Error(told);
const lines = gunzipSync(adb('exec-out', 'run-as', APP, 'cat', 'files/engine-answers.gz'))
  .toString()
  .trim()
  .split('\n');

const times = new Map(),
  peaks = [],
  mb = (kb) => Math.round(kb / 1024);
let failed = 0,
  refused = 0,
  answered = 0;
for (const line of lines) {
  if (!line.startsWith('result ')) {
    console.log(line);
    continue;
  }
  const [, method, reply, ms, base, peak] = line.split(' ');
  if (questions[answered++]?.split(' ')[0] !== method) throw Error('Unexpected answer order');
  if (![ms, base, peak].every((v) => /^\d+$/.test(v))) throw Error('Invalid measurement');
  peaks.push(+peak);
  if (['none', 'not_ready', 'paths_later', 'paths_held'].includes(reply)) {
    failed++;
    console.log(`${method}: ${reply}`);
    continue;
  }
  if (/^!\d+$/.test(reply)) refused++;
  else {
    const { output } = LocalEngine.method[method[0].toLowerCase() + method.slice(1)];
    fromBinary(output, Buffer.from(reply, 'base64'));
  }
  if (!times.has(method)) times.set(method, []);
  times.get(method).push(+ms);
}
if (answered !== questions.length) throw Error('Incomplete answers');
const at = (v, p) => [...v].sort((a, b) => a - b)[Math.min(v.length - 1, Math.floor(v.length * p))];
for (const [method, samples] of times)
  console.log(`${method}: ${samples.length}, median ${at(samples, 0.5)} ms, p90 ${at(samples, 0.9)} ms`);
console.log(
  `Process memory: median ${mb(at(peaks, 0.5))} MB, p90 ${mb(at(peaks, 0.9))} MB, peak ${mb(Math.max(...peaks))} MB`,
);
console.log(`${answered - refused - failed} decoded, ${refused} refused, ${failed} unavailable`);
process.exitCode = failed || refused === answered ? 1 : 0;
