// The engine on a phone against a server's: the same questions (engine/client/cases.mjs) to both, and where the answers
// differ, with the time and the memory they take on the phone. Builds and installs nothing: first, in apps/android,
//   tools/build-engine.sh && ./gradlew :app:installDebug :app:installDebugAndroidTest
// then
//   node apps/android/tools/engine-answers.mjs https://engine.example [questions] [seed] [day] [days] [adb serial]
// (the server has to offer its files; kante serve does where `kante client` made them)
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { createClient } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { cases, diff, TOWNS } from '../../../engine/client/cases.mjs';
import { Engine } from '../../web/src/gen/kante/v1/engine_pb.js';

const [url, n = '100', seed = '1', day = '2027-01-11', days = '2', serial] = process.argv.slice(2),
  sdk = process.env.ANDROID_HOME ?? join(process.env.LOCALAPPDATA ?? process.env.HOME, 'Android', 'Sdk'),
  adb = (...a) =>
    execFileSync(join(sdk, 'platform-tools', 'adb'), [...(serial ? ['-s', serial] : []), ...a], { maxBuffer: 1 << 30 }),
  folder = mkdtempSync(join(tmpdir(), 'engine-answers-')),
  APP = 'app.omniroute.santiago';

const server = createClient(Engine, createGrpcWebTransport({ baseUrl: url, useBinaryFormat: true })),
  stations = (await Promise.all(TOWNS.map((q) => server.search({ q, limit: 1 }))))
    .map((r) => r.results[0])
    .filter((p) => p?.kind === 1),
  from = Math.floor(Date.parse(`${day}T00:00:00+01:00`) / 1000),
  file = join(folder, 'questions');
writeFileSync(
  file,
  cases(stations, from, +n, +seed, +days)
    .filter(([m]) => m !== 'due') // (only the server's)
    .map(([m, q]) => {
      const { input } = Engine.method[m];
      return `${m[0].toUpperCase()}${m.slice(1)} ${Buffer.from(toBinary(input, create(input, q))).toString('hex')}`;
    })
    .join('\n'),
);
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

let same = 0,
  differ = 0,
  moved = 0,
  left = 0,
  failed = 0;
const took = {},
  races = {},
  peaks = [],
  mb = (kb) => Math.round(kb / 1024);
for (const line of lines) {
  const raced = /^(both|alone) Plan: (.+), (\d+) ms$/.exec(line),
    f = line.split(' ');
  if (raced) {
    const [, what, by, ms] = raced;
    ((races[what] ??= {})[by] ??= []).push(+ms);
    continue;
  }
  if (f.length < 9) {
    console.log(f.map((x) => (/^\d+$/.test(x) ? `${mb(+x)} MB` : x)).join(' '));
    continue;
  }
  const [method, hex, one, here, two, ms, serverMs, base, peak, steady] = f,
    { input, output } = Engine.method[method[0].toLowerCase() + method.slice(1)],
    read = (s) => (s[0] === '!' ? { refused: s } : fromBinary(output, Buffer.from(s, 'base64')));
  peaks.push([+peak, +base]);
  if (here === 'servers') {
    left++;
    continue;
  }
  if (here === 'none') {
    failed++;
    console.log(`${method}: ${here}`);
    continue;
  }
  (took[method] ??= []).push([+ms, +serverMs]);
  if (steady !== 'true' || diff(read(one), read(two)).length) {
    moved++;
    continue;
  }
  const d = diff(read(two), read(here));
  if (!d.length) same++;
  else if (++differ <= 8)
    console.log(
      method,
      JSON.stringify(fromBinary(input, Buffer.from(hex, 'hex')), (_, v) => (typeof v === 'bigint' ? `${v}` : v)).slice(
        0,
        300,
      ),
      '\n   ',
      d.slice(0, 6).join('\n    '),
    );
}
const at = (v, p) => [...v].sort((a, b) => a - b)[Math.min(v.length - 1, Math.floor(v.length * p))];
for (const [m, v] of Object.entries(took))
  console.log(
    `${m}: ${v.length}, phone ${at(
      v.map((x) => x[0]),
      0.5,
    )} ms (90%: ${at(
      v.map((x) => x[0]),
      0.9,
    )}), server ${at(
      v.map((x) => x[1]),
      0.5,
    )} ms (90%: ${at(
      v.map((x) => x[1]),
      0.9,
    )})`,
  );
for (const [what, by] of Object.entries(races)) {
  const all = Object.values(by).flat();
  console.log(
    `trips, ${what === 'both' ? 'phone and server asked at once' : 'without the server'}: ${at(all, 0.5)} ms (90%: ${at(all, 0.9)}), answered by`,
    Object.entries(by)
      .map(([who, v]) => `${who} ${v.length}`)
      .join(', '),
  );
}
console.log(
  `the app's own memory while a question is worked out: median ${mb(
    at(
      peaks.map((p) => p[0]),
      0.5,
    ),
  )} MB, 90% ${mb(
    at(
      peaks.map((p) => p[0]),
      0.9,
    ),
  )} MB, most ${mb(Math.max(...peaks.map((p) => p[0])))} MB`,
);
console.log(
  `${same} the same, ${differ} differ, ${left} left to the server, ${failed} without an answer, ${moved} not compared (the live data changed meanwhile)`,
);
process.exit(differ || failed || same < lines.length / 2 ? 1 : 0);
