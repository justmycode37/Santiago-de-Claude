// Scan's sign reading, measured on real stop-sign photos: PP-OCRv5 (what Scan reads signs with, and the AR camera
// vehicle displays) against Tesseract.js (what Scan used before), each through Scan's own matching. Both engines' words go into stopvision.ts's
// useText() with the stops around the photo's place (platforms.js) and their timetable lines (stop-images/), and the
// bench reads what Scan concluded: which stop it recognised (recognised() === 'sign') and which edge it took from the
// sign (edgeOf(): a bay/platform letter or a destination read). Not part of `npm test`: it needs the photos
// (manifest.json, images/), tesseract.js with its language data, onnxruntime-web and the two PP-OCR models.
//
//   npm i --no-save onnxruntime-web@1.20.1 tesseract.js@6.0.1 jpeg-js@0.4.4
//   node tools/scan-ocr-bench/bench.mts [--engines tesseract,ppocr] [--det scan,960,p1280] [--only id,id] [--out results.json]
//                                       [--models DIR]   # det.onnx and rec.onnx from DIR instead of Hugging Face
//
// PP-OCR reads the whole picture once, as Scan does (readRegion with SIGN_LIMITS, then layoutOf, both from the app).
// Tesseract is run as Scan ran it on a photo until it moved to PP-OCR (readSigns in stopvision.ts before then): four
// readings, page mode / sparse text in turn, the upper part / the whole picture in turn, the polarity guessed from the
// picture and flipped on the second; each reading grey, contrast 1.35, at most 1400 px wide, as a JPEG (quality 0.92),
// in the language of the place. Times: each engine's own work per photo, one thread.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { PPOCR_LIMITS, ctcDecode, dbBoxes, detInput, loadModels, readRegion, recInput, resizeRegion } from '../../src/ppocr.ts';
import type { OcrImage, OcrLimits, OcrModels, OcrRuntime, OcrWord } from '../../src/ppocr.ts';
import { platformKey } from '../../src/util.ts';

// What of Scan (src/stopvision.ts) the bench uses. Scan is imported without its types: they bring in most of the page,
// which does not type-check together with Node's (tools/tsconfig.json).
interface ScanBox { x0: number; y0: number; x1: number; y1: number }
interface ScanWord { text: string; n: string; toks: string[]; box: ScanBox; h: number; block: number; line: number; conf: number }
interface ScanLayout { words: ScanWord[]; lines: ScanWord[][]; medianH: number; maxH: number; confident: number }
interface StopVisionStop { name: string; mode: 'train' | 'tram' | 'bus' | 'boat' | 'cable'; edges: { ref: string; key: string; ll: LngLat; bearing?: number | null }[] }
interface StopVisionCandidate { uic: string; st: StopVisionStop }
interface Scan {
  STOPVISION: { _debug: {
    evidence: Map<string, unknown>; tiles: Map<string, { pack?: string }>; candidates(): StopVisionCandidate[]; findCandidates(): void;
    useText(text: string, wasTap: boolean, layout: ScanLayout, heading: number | null): Promise<void>;
    recognised(c: StopVisionCandidate): 'sign' | 'photo' | null; edgeOf(c: StopVisionCandidate): { i: number; why: string; maybe?: boolean } | null;
    norm(s: string | null | undefined): string; setApp(hooks: object): void;
  } };
  SIGN_LIMITS: Partial<OcrLimits>;
  layoutOf(found: OcrWord[], r: { x: number; y: number; w: number; h: number }): { layout: ScanLayout; text: string };
}

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const HERE = path.join(ROOT, 'tools', 'scan-ocr-bench');
const CACHE = path.join(ROOT, 'tools', 'cache', 'scan-ocr-bench');
const arg = (k: string) => { const i = process.argv.indexOf(k); return i > 0 ? process.argv[i + 1] : undefined; };

// ---------------------------------------------------------------- what Scan needs of a page, in Node
// loadScript() in stopvision.ts appends a <script>: here that runs the file from the repository (stop-images/).
const g = globalThis as Record<string, unknown>;
g.window = globalThis;
g.location = { href: pathToFileURL(ROOT + '/').href };
g.document = {
  createElement: () => ({}),
  querySelectorAll: () => [],
  head: { appendChild(s: { src: string; onload?: () => void; onerror?: (e: unknown) => void }) {
    setImmediate(() => {
      try { vm.runInThisContext(fs.readFileSync(path.join(ROOT, s.src), 'utf8')); } catch (e) { s.onerror?.(e); return; }
      s.onload?.();
    });
  } },
};
const { STOPVISION, SIGN_LIMITS, layoutOf } = await import('../../src/stopvision.ts' as string) as Scan;
const SV = STOPVISION._debug;

// PLATFORMS as the page has it (src/platform-index.ts): name, mode and edges of every stop
const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'platforms.js'), 'utf8'), sandbox);
const MODES: Record<string, StopVisionStop['mode']> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
const PLATFORMS = new Map<string, StopVisionStop>(Object.entries(sandbox.window.PLATFORM_DATA!.stops).map(([id, [name, m, raw]]) => [id, {
  name, mode: MODES[m] || 'bus',
  edges: Array.from(raw, ([x, y, ref = '', bearing = null]) => ({ ref: ref || '', key: platformKey(ref), bearing, ll: [x / 1e5, y / 1e5] as LngLat })),
}]));

let gps: LngLat = [0, 0];
const hooks: { PLATFORMS: Map<string, StopVisionStop>; signs?: () => unknown; [k: string]: unknown } = { PLATFORMS, position: () => ({ ll: gps, acc: 15, age: 0 }), openStop() {}, toast() {} };
if (!process.argv.includes('--no-signloc')) {
  // the AR camera gives Scan the sign parser of indoor positioning (signloc.ts) once loaded
  const { SIGNLOC } = await import('../../src/signloc.ts' as string) as { SIGNLOC: unknown };
  hooks.signs = () => SIGNLOC;
}
SV.setApp(hooks);

// ---------------------------------------------------------------- the photos
interface BenchPhoto {
  id: string; commons: string; source: string; author: string; licence: string;
  uic: string; sign: string; region: 'de' | 'fr' | 'it'; polarity: 'light-on-dark' | 'dark-on-light';
  distance: 'near' | 'far'; edge: string | null; gps: LngLat; note?: string;
}
const manifest = JSON.parse(fs.readFileSync(path.join(HERE, 'manifest.json'), 'utf8')) as { photos: BenchPhoto[] };
const only = arg('--only')?.split(',');
const photos = manifest.photos.filter((p) => !only || only.includes(p.id));

let jpeg: { decode(b: Buffer, o: object): { width: number; height: number; data: Uint8Array }; encode(i: object, q: number): { data: Buffer } };
try { jpeg = (await import('jpeg-js' as string)).default; } catch (e) {
  console.log('jpeg-js is not installed: npm i --no-save onnxruntime-web@1.20.1 tesseract.js@6.0.1 jpeg-js@0.4.4');
  process.exit(2);
}
// the photos as fetch.mts downloads them
const readJpeg = (id: string): OcrImage => {
  const file = path.join(CACHE, 'images', `${id}.jpg`);
  if (!fs.existsSync(file)) { console.log(`${file} is missing: node tools/scan-ocr-bench/fetch.mts`); process.exit(2); }
  const d = jpeg.decode(fs.readFileSync(file), { useTArray: true, formatAsRGBA: true, maxMemoryUsageInMB: 1024 });
  return { data: d.data, width: d.width, height: d.height };
};

// ---------------------------------------------------------------- Scan's matching
/** What tesseract.js 6 returns with output { blocks: true } (src/types/stopvision.d.ts). */
interface TessWord { text: string; confidence: number; bbox: { x0: number; y0: number; x1: number; y1: number } }
interface TessPage { text: string; blocks?: Array<{ paragraphs?: Array<{ lines?: Array<{ words?: TessWord[] }> }> }> | null }
// Scan's former ocrLanguage(): the Tesseract language from the position
function ocrLanguage([lon, lat]: LngLat) {
  if (lat < 46.45 && lon > 8.38) return 'ita';
  if (lon < 6.95 || (lat < 46.4 && lon < 7.55)) return 'fra';
  if (lon < 7.35 && lat < 47.25) return 'fra+deu';
  return 'deu';
}
const norm = SV.norm;
/** As layoutOf() in stopvision.ts finishes a layout: lines, typical and biggest height of the confident words. */
function finishLayout(words: ScanWord[]): ScanLayout {
  const hs = words.filter((w) => w.n.length >= 3 && w.conf >= 50).map((w) => w.h).sort((x, y) => x - y);
  const lines = new Map<number, ScanWord[]>();
  for (const w of words) { if (!lines.has(w.line)) lines.set(w.line, []); lines.get(w.line)!.push(w); }
  return { words, lines: [...lines.values()], medianH: hs.length ? hs[hs.length >> 1] : 0, maxH: hs.length ? hs[hs.length - 1] : 0, confident: hs.length };
}
/** Scan's former Tesseract layoutOf(): Tesseract's blocks → words with boxes in picture pixels. */
function tesseractLayout(data: TessPage, r: { x: number; y: number }, scale: number): ScanLayout {
  const words: ScanWord[] = [];
  let lineNo = 0;
  (data.blocks || []).forEach((bl, bi) => {
    for (const pa of bl.paragraphs || []) for (const ln of pa.lines || []) {
      lineNo++;
      for (const w of ln.words || []) {
        const toks = norm(w.text).split(' ').filter(Boolean), n = toks.join('');
        if (!n) continue;
        const bb = w.bbox, box = { x0: r.x + bb.x0 / scale, y0: r.y + bb.y0 / scale, x1: r.x + bb.x1 / scale, y1: r.y + bb.y1 / scale };
        words.push({ text: w.text, n, toks, box, h: box.y1 - box.y0, block: bi, line: lineNo, conf: w.confidence });
      }
    }
  });
  return finishLayout(words);
}
/** Scan's verdict after the readings of one photo: the stops recognised, and the edge taken from the sign. */
async function judge(p: BenchPhoto, readings: { text: string; layout: ScanLayout }[]) {
  gps = p.gps;
  SV.evidence.clear();
  SV.findCandidates();
  for (let i = 0; i < 20 && [...SV.tiles.values()].some((t) => t.pack); i++) await new Promise((r) => setImmediate(r)); // timetable lines
  // the readings follow each other within milliseconds: Scan's 12 s freshness holds as it does for a photo
  for (const r of readings) await SV.useText(r.text, false, r.layout, null);
  const truth = PLATFORMS.get(p.uic)!;
  const recognised = SV.candidates().filter((c) => SV.recognised(c) === 'sign');
  // the stop, or one of the same name close by (the bus stop "Mendrisio, S. Martino" at the station "Mendrisio S. Martino")
  const same = (a: string, b: string) => nameKey(a) === nameKey(b) || norm(a).replace(/ /g, '') === norm(b).replace(/ /g, '');
  const right = (uic: string) => uic === p.uic || (same(PLATFORMS.get(uic)!.name, truth.name) && near(uic, p.uic));
  const stopOk = recognised.some((c) => right(c.uic)), wrongStop = recognised.some((c) => !right(c.uic));
  const mine = SV.candidates().find((c) => c.uic === p.uic);
  const e = mine && SV.edgeOf(mine);
  const fromSign = !!e && (e.why === 'Platform sign read' || e.why === 'Destination read');
  const edgeRead = fromSign ? truth.edges[e!.i].key || truth.edges[e!.i].ref || `#${e!.i}` : null;
  const wantEdge = p.edge ? platformKey(p.edge) : null;
  return {
    stop: stopOk, wrongStop, recognised: recognised.map((c) => `${c.uic} ${c.st.name}`),
    edgeRead, edgeWhy: fromSign ? e!.why : null,
    edgeOk: !!wantEdge && edgeRead === wantEdge, edgeWrong: !!wantEdge && !!edgeRead && edgeRead !== wantEdge,
  };
}
const nameKey = (name: string) => norm(name.split(',').pop());
const near = (a: string, b: string) => {
  const ea = PLATFORMS.get(a)!.edges, eb = PLATFORMS.get(b)!.edges;
  return ea.some((x) => eb.some((y) => Math.hypot((x.ll[0] - y.ll[0]) * 73000, (x.ll[1] - y.ll[1]) * 111000) < 500));
};

// ---------------------------------------------------------------- Tesseract, as Scan runs it on a photo
type TessWorker = { setParameters(p: Record<string, string>): Promise<unknown>; recognize(i: Buffer, o: object, out: object): Promise<{ data: TessPage }>; terminate(): Promise<unknown> };
const tessWorkers = new Map<string, TessWorker>();
async function tesseractReader(lang: string) {
  if (!tessWorkers.has(lang)) {
    const T = (await import('tesseract.js' as string)).default as { createWorker(l: string[], oem: number, o: object): Promise<TessWorker> };
    fs.mkdirSync(path.join(CACHE, 'tessdata'), { recursive: true });
    tessWorkers.set(lang, await T.createWorker(lang.split('+'), 1, { cachePath: path.join(CACHE, 'tessdata') }));
  }
  return tessWorkers.get(lang)!;
}
/** Scan's former Tesseract ocrImage(): the region grey (CSS grayscale), contrast 1.35, inverted when asked, at most 1400 px
 *  wide, as a JPEG of quality 0.92. */
function tesseractShot(img: OcrImage, r: { x: number; y: number; w: number; h: number }, flip: boolean) {
  const scale = Math.min(1, 1400 / r.w), w = Math.round(r.w * scale), h = Math.round(r.h * scale);
  const s = resizeRegion(img, r.x, r.y, r.w, r.h, w, h), out = Buffer.alloc(w * h * 4);
  for (let i = 0; i < w * h; i++) {
    const grey = 0.2126 * s.data[i * 4] + 0.7152 * s.data[i * 4 + 1] + 0.0722 * s.data[i * 4 + 2];
    let v = Math.min(255, Math.max(0, (grey - 127.5) * 1.35 + 127.5));
    if (flip) v = 255 - v;
    out[i * 4] = out[i * 4 + 1] = out[i * 4 + 2] = Math.round(v); out[i * 4 + 3] = 255;
  }
  return { image: jpeg.encode({ data: out, width: w, height: h }, 92).data, scale };
}
/** Scan's former isDark(): the region's mean brightness (24 × 24 samples) below 100. */
function isDark(img: OcrImage, r: { x: number; y: number; w: number; h: number }) {
  const s = resizeRegion(img, r.x, r.y, r.w, r.h, 24, 24);
  let sum = 0;
  for (let i = 0; i < s.data.length; i += 4) sum += s.data[i] * 0.3 + s.data[i + 1] * 0.59 + s.data[i + 2] * 0.11;
  return sum / 576 < 100;
}
async function readTesseract(p: BenchPhoto, img: OcrImage) {
  const reader = await tesseractReader(ocrLanguage(p.gps));
  const readings: { text: string; layout: ScanLayout; ms: number }[] = [];
  const { width: w, height: h } = img;
  for (let pass = 1; pass <= 4; pass++) {
    const r = pass % 4 >= 2 ? { x: w * 0.05, y: h * 0.03, w: w * 0.9, h: h * 0.94 } : { x: w * 0.05, y: h * 0.05, w: w * 0.9, h: h * 0.75 };
    const dark = isDark(img, r), flip = pass === 2 ? !dark : dark;
    const shot = tesseractShot(img, r, flip);
    await reader.setParameters({ tessedit_pageseg_mode: pass % 2 ? '3' : '11' });
    const t0 = performance.now();
    const { data } = await reader.recognize(shot.image, {}, { text: true, blocks: true });
    readings.push({ text: data.text || '', layout: tesseractLayout(data, r, shot.scale), ms: performance.now() - t0 });
  }
  return readings;
}

// ---------------------------------------------------------------- PP-OCR on the whole picture
let models: OcrModels | null = null;
async function ppocrModels() {
  if (models) return models;
  let ort: OcrRuntime & { env: { wasm: { numThreads: number } } };
  try { ort = await import('onnxruntime-web' as string) as typeof ort; } catch (e) {
    console.log('onnxruntime-web is not installed: npm i --no-save onnxruntime-web@1.20.1');
    process.exit(2);
  }
  ort.env.wasm.numThreads = 1;
  const dir = arg('--models') || (fs.existsSync(path.join(CACHE, 'det.onnx')) ? CACHE : undefined);
  const fetchBytes = async (u: string) => {
    if (dir) { const b = fs.readFileSync(path.join(dir, u.includes('_det_') ? 'det.onnx' : 'rec.onnx')); return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer; }
    const b = await (await fetch(u)).arrayBuffer();
    fs.mkdirSync(CACHE, { recursive: true });
    fs.writeFileSync(path.join(CACHE, u.includes('_det_') ? 'det.onnx' : 'rec.onnx'), Buffer.from(b)); // checked by loadModels
    return b;
  };
  return models = await loadModels(ort, fetchBytes);
}
/** readRegion() of ppocr.ts with the lines read in batches (as PaddleOCR does): lines of about the same width
 *  together, each padded with zeros to the widest of its batch. */
async function readBatched(m: OcrModels, img: OcrImage, L: OcrLimits): Promise<OcrWord[]> {
  const det = detInput(img, L);
  const dout = await m.det.run({ [m.det.inputNames[0]]: new m.rt.Tensor('float32', det.data, [1, 3, det.height, det.width]) });
  const boxes = dbBoxes(Object.values(dout)[0].data as Float32Array, det.width, det.height, L).slice(0, L.MAX_LINES);
  const lines: { x: number; y: number; w: number; h: number; rec: { data: Float32Array; width: number } }[] = [];
  for (const [bx0, by0, bx1, by1] of boxes) {
    const pad = (by1 - by0) * L.REC_PAD_Y, ty0 = Math.max(0, by0 - pad), ty1 = Math.min(1, by1 + pad);
    const x = bx0 * img.width, y = ty0 * img.height, w = (bx1 - bx0) * img.width, h = (ty1 - ty0) * img.height;
    if (w < 5 || h < 5) continue;
    lines.push({ x, y, w, h, rec: recInput(img, x, y, w, h, L) });
  }
  lines.sort((a, b) => a.rec.width - b.rec.width);
  const words: OcrWord[] = [];
  for (let i = 0; i < lines.length;) {
    // a batch: up to BATCH lines whose widths are within 1.5× of the first one's
    let j = i + 1;
    while (j < lines.length && j - i < BATCH && lines[j].rec.width <= lines[i].rec.width * 1.5) j++;
    const batch = lines.slice(i, j), W = batch[batch.length - 1].rec.width, n = 48 * W, data = new Float32Array(batch.length * 3 * n);
    batch.forEach((l, b) => {
      const w = l.rec.width, src = l.rec.data, sn = 48 * w;
      for (let ch = 0; ch < 3; ch++) for (let y = 0; y < 48; y++) data.set(src.subarray(ch * sn + y * w, ch * sn + (y + 1) * w), b * 3 * n + ch * n + y * W);
    });
    const rout = await m.rec.run({ [m.rec.inputNames[0]]: new m.rt.Tensor('float32', data, [batch.length, 3, 48, W]) });
    const r = Object.values(rout)[0], [, steps, classes] = r.dims, all = r.data as Float32Array;
    batch.forEach((l, b) => {
      const { text, score } = ctcDecode(all.subarray(b * steps * classes, (b + 1) * steps * classes), steps, classes);
      if (text) words.push({ text, score, box: [l.x / img.width, l.y / img.height, l.w / img.width, l.h / img.height] });
    });
    i = j;
  }
  return words;
}
const BATCH = Number(arg('--batch') || 8);
/** PP-OCR on the whole picture with `limits`, its lines turned into Scan's words by Scan's own layoutOf(). */
async function readPpocr(img: OcrImage, limits: Partial<OcrLimits>, batched = false) {
  const m = await ppocrModels();
  const t0 = performance.now();
  const lines = batched ? await readBatched(m, img, { ...PPOCR_LIMITS, ...limits }) : await readRegion(m, img, undefined, limits);
  const { layout, text } = layoutOf(lines, { x: 0, y: 0, w: img.width, h: img.height });
  return [{ text, layout, ms: performance.now() - t0 }];
}
const MAX_LINES = Number(arg('--lines') || 30);

// ---------------------------------------------------------------- run
const engines = (arg('--engines') || 'tesseract,ppocr').split(',');
// --det: PP-OCR variants. "scan" is what Scan does (SIGN_LIMITS in stopvision.ts). The others are how it was chosen:
// "960" = the detector's long side, each line read 20 % taller as for the AR camera's displays; "p960": each line read
// as the detector boxed it (PaddleOCR's way); "b960": the lines read in batches. --lines: lines per picture (default 30).
const sides = (arg('--det') || 'scan').split(',');
const variants = [...(engines.includes('tesseract') ? ['tesseract'] : []), ...(engines.includes('ppocr') ? sides.map((s) => `ppocr-${s}`) : [])];
const runPpocr = (img: OcrImage, v: string) => (v === 'ppocr-scan' ? readPpocr(img, SIGN_LIMITS)
  : readPpocr(img, { DET_SIDE: Number(v.replace(/\D/g, '')), MAX_LINES, REC_PAD_Y: v.includes('-p') ? 0 : PPOCR_LIMITS.REC_PAD_Y }, v.includes('-b')));
type Result = Awaited<ReturnType<typeof judge>> & { id: string; ms: number; text: string };
const results: Record<string, Result[]> = Object.fromEntries(variants.map((v) => [v, []]));
// first use of each engine (model and language loading) is not timed: one photo read before the bench
if (photos.length) {
  const img0 = readJpeg(photos[0].id);
  if (engines.includes('tesseract')) for (const lang of new Set(photos.map((p) => ocrLanguage(p.gps)))) await (await tesseractReader(lang)).recognize(tesseractShot(img0, { x: 0, y: 0, w: img0.width, h: img0.height }, false).image, {}, { text: true });
  if (engines.includes('ppocr')) for (const v of variants.filter((v) => v !== 'tesseract')) await runPpocr(img0, v);
}
for (const p of photos) {
  const img = readJpeg(p.id);
  for (const v of variants) {
    const readings = v === 'tesseract' ? await readTesseract(p, img) : await runPpocr(img, v);
    const verdict = await judge(p, readings);
    results[v].push({ id: p.id, ...verdict, ms: readings.reduce((t, r) => t + r.ms, 0), text: readings.map((r) => r.text.replace(/\s+/g, ' ').trim()).join(' | ').slice(0, 300) });
  }
  if (process.argv.includes('--verbose')) console.log(p.id, p.sign, variants.map((v) => { const r = results[v].at(-1)!; return `${v}: ${r.stop ? 'stop' : r.wrongStop ? 'WRONG' : '-'}${r.edgeRead ? ' edge ' + r.edgeRead : ''} ${Math.round(r.ms)} ms`; }).join(' · '));
}
for (const w of tessWorkers.values()) await w.terminate();

// ---------------------------------------------------------------- report
const pct = (a: number, b: number) => (b ? `${(100 * a / b).toFixed(1)} %` : '-');
const median = (a: number[]) => { const s = a.slice().sort((x, y) => x - y); return s.length ? s[s.length >> 1] : 0; };
function summary(rs: Result[], ps: BenchPhoto[]) {
  const withEdge = rs.filter((r) => ps.find((p) => p.id === r.id)!.edge);
  return {
    photos: rs.length,
    stopRecall: rs.filter((r) => r.stop).length, wrongStop: rs.filter((r) => r.wrongStop).length,
    edgePhotos: withEdge.length, edgeRecall: withEdge.filter((r) => r.edgeOk).length, edgeWrong: withEdge.filter((r) => r.edgeWrong).length,
    msMedian: Math.round(median(rs.map((r) => r.ms))), msMean: Math.round(rs.reduce((t, r) => t + r.ms, 0) / Math.max(1, rs.length)),
  };
}
const groups: [string, (p: BenchPhoto) => boolean][] = [['all', () => true], ['de', (p) => p.region === 'de'], ['fr', (p) => p.region === 'fr'], ['it', (p) => p.region === 'it'],
  ['light-on-dark', (p) => p.polarity === 'light-on-dark'], ['dark-on-light', (p) => p.polarity === 'dark-on-light'], ['near', (p) => p.distance === 'near'], ['far', (p) => p.distance === 'far']];
const report: Record<string, Record<string, ReturnType<typeof summary>>> = {};
console.log(`\n${photos.length} photos · PP-OCR: at most ${MAX_LINES} lines\n`);
console.log('group          engine          photos  stop recall      wrong stop      edge recall      wrong edge     ms/photo (median, mean)');
for (const [name, f] of groups) {
  const ps = photos.filter(f);
  if (!ps.length) continue;
  report[name] = {};
  for (const v of variants) {
    const s = summary(results[v].filter((r) => ps.some((p) => p.id === r.id)), ps);
    report[name][v] = s;
    console.log(`${name.padEnd(15)}${v.padEnd(16)}${String(s.photos).padStart(6)}  ${`${s.stopRecall} ${pct(s.stopRecall, s.photos)}`.padEnd(17)}${`${s.wrongStop} ${pct(s.wrongStop, s.photos)}`.padEnd(16)}${`${s.edgeRecall}/${s.edgePhotos} ${pct(s.edgeRecall, s.edgePhotos)}`.padEnd(17)}${`${s.edgeWrong} ${pct(s.edgeWrong, s.edgePhotos)}`.padEnd(15)}${s.msMedian}, ${s.msMean}`);
  }
}
const out = arg('--out');
if (out) fs.writeFileSync(out, JSON.stringify({ when: new Date().toISOString(), maxLines: MAX_LINES, report, results }, null, 1));
