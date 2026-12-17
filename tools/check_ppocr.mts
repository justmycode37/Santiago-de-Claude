// Checks src/ppocr.ts in Node (onnxruntime-web) on rendered LED display fixtures.
// Usage: node tools/check_ppocr.mts [--models DIR]
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';
import { loadModels, readRegion, type OcrImage, type OcrRuntime } from '../src/ppocr.ts';
import { ARCORE } from '../src/arcore.ts';
import { MODELS_CACHE, fetchModels } from '../scripts/models.mts';
import { opt } from './lib.mts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function readPng(file: string): OcrImage {
  const b = fs.readFileSync(file), idat: Buffer[] = [];
  let width = 0, height = 0, type = 0;
  for (let p = 8; p < b.length;) {
    const len = b.readUInt32BE(p), kind = b.toString('latin1', p + 4, p + 8), chunk = b.subarray(p + 8, p + 8 + len);
    if (kind === 'IHDR') {
      width = chunk.readUInt32BE(0);
      height = chunk.readUInt32BE(4);
      type = chunk[9];
      if (chunk[8] !== 8 || chunk[12]) throw new Error('unsupported PNG');
    } else if (kind === 'IDAT') idat.push(chunk);
    p += 12 + len;
  }
  const bpp = type === 6 ? 4 : type === 2 ? 3 : 0;
  if (!bpp) throw new Error(`unsupported PNG colour type ${type}`);
  const raw = zlib.inflateSync(Buffer.concat(idat)), stride = width * bpp;
  const px = new Uint8Array(height * stride), data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++) {
    const f = raw[y * (stride + 1)], row = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const a = x >= bpp ? px[y * stride + x - bpp] : 0;
      const up = y ? px[(y - 1) * stride + x] : 0;
      const ul = y && x >= bpp ? px[(y - 1) * stride + x - bpp] : 0;
      const pa = Math.abs(up - ul), pb = Math.abs(a - ul), pc = Math.abs(a + up - 2 * ul);
      const paeth = pa <= pb && pa <= pc ? a : pb <= pc ? up : ul;
      px[y * stride + x] = (row[x] + [0, a, up, (a + up) >> 1, paeth][f]) & 255;
    }
  }
  for (let i = 0; i < width * height; i++) {
    for (let k = 0; k < 4; k++) data[i * 4 + k] = k < bpp ? px[i * bpp + k] : 255;
  }
  return { data, width, height };
}

const ort = (await import('onnxruntime-web' as string)) as OcrRuntime & { env: { wasm: { numThreads: number } } };
ort.env.wasm.numThreads = 1;
const dir = opt('--models');
if (!dir) await fetchModels();
const tLoad = Date.now();
const models = await loadModels(ort, async (u) => {
  const file = dir
    ? path.join(dir, u.includes('_det_') ? 'det.onnx' : 'rec.onnx')
    : path.join(MODELS_CACHE, u.slice('models/hf/'.length));
  const b = fs.readFileSync(file);
  return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer;
});
console.log(`models ready in ${Date.now() - tLoad} ms`);

const board = [
  { line: '10', destination: 'Ostermundigen, Rüti' },
  { line: '10', destination: 'Köniz, Schliern' },
  { line: '9', destination: 'Wabern, Tram-Endstation' },
];
let failed = 0;
for (const name of ['near', 'far']) {
  const img = readPng(path.join(ROOT, 'tools', 'fixtures', `ppocr-display-${name}.png`)), t0 = Date.now();
  const words = await readRegion(models, img);
  const m = ARCORE.match(words.map(({ text, box, score }) => ({ text, box, score })), board);
  const ok = m.outcome === 'matched'
    && m.best!.candidate.destination === 'Ostermundigen, Rüti'
    && m.best!.line === 'exact';
  if (!ok) failed++;
  const found = words.map((w) => `"${w.text}" ${w.score.toFixed(2)}`).join(', ');
  const best = m.best ? `${m.best.candidate.line} ${m.best.candidate.destination} (${m.best.line})` : '';
  console.log(`${ok ? 'ok  ' : 'FAIL'}  ${name} ${img.width}×${img.height}, ${Date.now() - t0} ms: ${found} → ${m.outcome} ${best}`);
}
process.exit(failed ? 1 : 0);
