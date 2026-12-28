// What the web app's sign reader (PP-OCR) reads on the photos of tools/scan-ocr-bench and which stop Scan takes from it, for the Swift
// test of the same rules (SantiagoTests/ScanSessionTests). Writes SantiagoTests/Fixtures/scan-signs.json.
//   npm ci && npm i --no-save onnxruntime-web@1.20.1 jpeg-js@0.4.4 && node apps/web/scripts/models.mts
//   node apps/ios/scripts/scan-fixture.mjs PHOTOS      (the folder `tools/scan-ocr-bench/bench.mts --fetch` fills)
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..'),
  photos = path.resolve(process.argv[2] || '');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'scan-fixture-')),
  out = path.join(work, 'out.json');
const hf = path.join(root, 'node_modules/.cache/hf-models'),
  onnx = fs.readdirSync(hf, { recursive: true }).filter((f) => f.endsWith('.onnx'));
for (const k of ['det', 'rec'])
  fs.symlinkSync(
    path.join(
      hf,
      onnx.find((f) => f.includes(`_${k}_`)),
    ),
    path.join(work, `${k}.onnx`),
  );
const tmp = path.join(root, 'tools/scan-ocr-bench', `_scan-fixture-${process.pid}.mts`);
// (however its lines break)
const swap = (s, a, b) => {
  const found = new RegExp(
    a
      .trim()
      .split(/\s+/)
      .map((w) => w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
      .join('\\s+'),
  );
  if (!found.test(s)) throw new Error(`tools/scan-ocr-bench/bench.mts has changed: ${a}`);
  return s.replace(found, () => b);
};
let src = fs.readFileSync(path.join(root, 'tools/scan-ocr-bench/bench.mts'), 'utf8');
src = swap(src, "path.join(CACHE, 'images', `${id}.jpg`)", `path.join(${JSON.stringify(photos)}, \`\${id}.jpg\`)`);
src = swap(src, '  return [{ ...layoutOf(lines', '  globalThis.scanLines = lines;\n  return [{ ...layoutOf(lines');
src = swap(
  src,
  'results[v].push({ id: p.id,',
  'results[v].push({ lines: globalThis.scanLines, width: img.width, height: img.height, id: p.id,',
);
// (the tiles are asked for a moment after the stops are found: the bench looks too early and may judge without the timetable's lines)
src = swap(
  src,
  'for (let i = 0; i < 20 && [...SV.tiles',
  'await new Promise((r) => setTimeout(r, 5));\n  for (let i = 0; i < 500 && [...SV.tiles',
);
src = swap(
  src,
  '!only || only.includes(p.id)',
  `fs.existsSync(path.join(${JSON.stringify(photos)}, p.id + '.jpg')) && (!only || only.includes(p.id))`,
);
fs.writeFileSync(tmp, src);
process.argv = [process.argv[0], tmp, '--engines', 'ppocr', '--models', work, '--out', out];
try {
  await import(pathToFileURL(tmp).href);
} finally {
  fs.rmSync(tmp);
}
const bench = JSON.parse(fs.readFileSync(path.join(root, 'tools/scan-ocr-bench/manifest.json'), 'utf8')).photos;
const rows = JSON.parse(fs.readFileSync(out, 'utf8')).results['ppocr-scan'].map((r) => ({
  id: r.id,
  uic: +bench.find((p) => p.id === r.id).uic,
  gps: bench.find((p) => p.id === r.id).gps,
  width: r.width,
  height: r.height,
  recognised: r.recognised.map((x) => +x.split(' ')[0]),
  stop: r.stop,
  edge: r.edgeRead,
  why: r.edgeWhy,
  lines: r.lines.map((l) => [l.text, +l.score.toFixed(3), ...l.box.map((v) => +v.toFixed(5))]),
}));
fs.writeFileSync(
  path.join(root, 'apps/ios/SantiagoTests/Fixtures/scan-signs.json'),
  '[\n' + rows.map((r) => JSON.stringify(r)).join(',\n') + '\n]\n',
);
fs.rmSync(work, { recursive: true });
console.log(`${rows.length} photos, right stop from ${rows.filter((r) => r.stop).length}`);
