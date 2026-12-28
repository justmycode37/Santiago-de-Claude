// The web app's AR scenarios (apps/web/tests/test_ar.mts) as a recording for the Swift tracker's test: everything each scenario tells the
// tracker (apps/web/src/artrack.ts) and what it answers. Writes SantiagoTests/Fixtures/ar-replays.json.
//   npm ci && node apps/ios/scripts/ar-replay-fixture.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..'),
  tmp = path.join(root, 'apps/web/tests', `_ar-replays-${process.pid}.mts`);
const { createArSession } = await import(pathToFileURL(path.join(root, 'apps/web/src/artrack.ts')).href);
const runs = [],
  round = (v) =>
    JSON.parse(JSON.stringify(v, (_, x) => (typeof x === 'number' && !Number.isInteger(x) ? +x.toFixed(6) : x)));
globalThis.recordArSession = (ride) => {
  const s = createArSession(ride),
    steps = [];
  runs.push({ ride: round(ride), steps });
  const answers = (at) => ({
    labels: s.labels(at).map((l) => ({ track: l.track, box: l.box, kind: l.kind, text: l.text, reason: l.reason })),
    banner: s.banner(at).text,
  });
  const tell = (op, at, more, run) => {
    run();
    steps.push(round({ op, at, ...more, ...answers(at) }));
  };
  return new Proxy(s, {
    get: (o, k) =>
      ({
        detections: (dets, at, shift = null, pan = null) =>
          tell('detections', at, { dets: dets.map((d) => ({ box: d.box, score: d.score })), shift, pan }, () =>
            s.detections(dets, at, shift, pan),
          ),
        words: (texts, capturedAt, now) =>
          tell('words', now, { capturedAt, texts }, () => s.words(texts, capturedAt, now)),
        board: (b) => tell('board', b.at, { board: b }, () => s.board(b)),
        boardFailed: (at) => tell('board_failed', at, {}, () => s.boardFailed(at)),
        labels: (at) => {
          steps.push(round({ op: 'look', at, ...answers(at) }));
          return s.labels(at);
        },
        readTarget: (at) => {
          const t = s.readTarget(at);
          steps.push(round({ op: 'target', at, target: t === 'road' ? null : t, ...answers(at) }));
          return t;
        },
      })[k] ?? o[k],
  });
};
const src = fs.readFileSync(path.join(root, 'apps/web/tests/test_ar.mts'), 'utf8'),
  end = src.indexOf("test('readTarget");
if (end < 0) throw new Error('apps/web/tests/test_ar.mts has changed: where do its scenarios end?');
const own = src
  .slice(0, end)
  .replace(/import \{\s*createArSession,\s*/, 'const createArSession = globalThis.recordArSession;\nimport { ');
if (!own.includes('recordArSession'))
  throw new Error('apps/web/tests/test_ar.mts has changed: how does it get createArSession?');
fs.writeFileSync(
  tmp,
  own +
    `\n{ const ses = createArSession(RIDE), dets = [LEFT, RIGHT, B(0.4, 0.1)].map((box) => ({ box, score: 0.9 }));
  ses.board({ at: 0, entries: BASE, complete: true });
  for (let i = 0; i < 40; i++) { const at = +(i * 0.3).toFixed(2); ses.detections(dets, at); if (i % 3 === 1) ses.words(displayOn(i % 2 ? LEFT : RIGHT, ...(i % 2 ? RUTI : WAB)), at, at); ses.readTarget(at); } }\n`,
);
try {
  await import(pathToFileURL(tmp).href);
} finally {
  fs.rmSync(tmp);
}
const out = path.join(root, 'apps/ios/SantiagoTests/Fixtures/ar-replays.json');
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out, '[\n' + runs.map((r) => JSON.stringify(r)).join(',\n') + '\n]\n');
console.log(
  `${runs.length} scenarios, ${runs.reduce((n, r) => n + r.steps.length, 0)} steps, ${fs.statSync(out).size} bytes`,
);
