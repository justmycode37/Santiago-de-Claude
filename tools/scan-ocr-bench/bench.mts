// Scan sign-reading benchmark (PP-OCRv5 vs Tesseract.js) and photo fetcher (--fetch / --record).
//   node tools/scan-ocr-bench/bench.mts [--fetch] [--record]
//   node tools/scan-ocr-bench/bench.mts [--engines tesseract,ppocr] [--det scan,960,p1280]
//     [--only id,id] [--out results.json] [--models DIR] [--batch 8] [--lines 30] [--no-signloc] [--verbose]
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import vm from 'node:vm';
import { PPOCR_LIMITS, ctcDecode, dbBoxes, detInput, loadModels, readRegion, recInput, resizeRegion } from '../../src/ppocr.ts';
import type { OcrImage, OcrLimits, OcrModels, OcrRuntime, OcrWord } from '../../src/ppocr.ts';
import { platformKey } from '../../src/util.ts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const HERE = path.join(ROOT, 'tools', 'scan-ocr-bench'), CACHE = path.join(ROOT, 'tools', 'cache', 'scan-ocr-bench');
const MANIFEST = path.join(HERE, 'manifest.json'), args = process.argv.slice(2);
const arg = (k: string) => (args.includes(k) ? args[args.indexOf(k) + 1] : undefined);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const die = (msg: string, code = 2): never => {
  console.log(msg);
  process.exit(code);
};

interface BenchPhoto {
  id: string; commons: string; source: string; author: string; licence: string; sha256?: string; uic: string; sign: string;
  region: 'de' | 'fr' | 'it'; polarity: 'light-on-dark' | 'dark-on-light'; distance: 'near' | 'far'; edge: string | null; gps: LngLat; note?: string;
}

async function runFetch(record: boolean) {
  const outDir = path.join(CACHE, 'images'), uaFile = path.join(os.homedir(), '.config', 'scan-ocr-bench', 'user-agent.txt');
  const ua = process.env.WIKIMEDIA_UA?.trim() || (fs.existsSync(uaFile) ? fs.readFileSync(uaFile, 'utf8').split('\n')[0].trim() : '') || null;
  if (!ua) console.log('No Wikimedia User-Agent with a contact ($WIKIMEDIA_UA or ~/.config/scan-ocr-bench/user-agent.txt): expect refusals.');
  const get = async (url: string) => {
    for (let i = 0; i < 4; i++) {
      const r = await fetch(url, { headers: { 'User-Agent': ua || 'ScanOcrBench/1.0' } });
      if (r.ok) return Buffer.from(await r.arrayBuffer());
      if (r.status !== 429 && r.status < 500) return r.status;
      await sleep(10000 * (i + 1));
    }
    return 429;
  };
  const manifest = JSON.parse(fs.readFileSync(MANIFEST, 'utf8')) as { photos: BenchPhoto[] };
  fs.mkdirSync(outDir, { recursive: true });
  let bad = 0, fetched = 0;
  for (const p of manifest.photos) {
    const file = path.join(outDir, `${p.id}.jpg`);
    if (!fs.existsSync(file)) {
      const name = p.commons.split('/').pop()!;
      let got = await get(`https://upload.wikimedia.org/wikipedia/commons/thumb/${p.commons}/1280px-${name}`);
      if (typeof got === 'number' && got !== 429) got = await get(`https://upload.wikimedia.org/wikipedia/commons/${p.commons}`);
      if (typeof got === 'number') {
        console.log(`${p.id}: HTTP ${got}`);
        bad++;
        continue;
      }
      fs.writeFileSync(file, got);
      fetched++;
      await sleep(1000);
    }
    const sum = crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
    if (record) p.sha256 = sum;
    else if (p.sha256 !== sum) {
      console.log(`${p.id}: SHA-256 differs (${p.commons})`);
      bad++;
    }
  }
  if (record) fs.writeFileSync(MANIFEST, JSON.stringify(manifest, null, 1) + '\n');
  die(`${manifest.photos.length} photos, ${fetched} downloaded, ${bad} missing or different`, bad ? 1 : 0);
}
if (args.includes('--fetch') || args.includes('--record')) await runFetch(args.includes('--record'));

type Box = { x0: number; y0: number; x1: number; y1: number };
type ScanWord = { text: string; n: string; toks: string[]; box: Box; h: number; block: number; line: number; conf: number };
type ScanLayout = { words: ScanWord[]; lines: ScanWord[][]; medianH: number; maxH: number; confident: number };
type StopEdge = { ref: string; key: string; ll: LngLat; bearing?: number | null };
type StopVisionStop = { name: string; mode: 'train' | 'tram' | 'bus' | 'boat' | 'cable'; edges: StopEdge[] };
type StopCand = { uic: string; st: StopVisionStop };
type Scan = {
  STOPVISION: {
    _debug: {
      evidence: Map<string, unknown>; tiles: Map<string, { pack?: string }>; candidates(): StopCand[]; findCandidates(): void;
      useText(text: string, wasTap: boolean, layout: ScanLayout, heading: number | null): Promise<void>;
      recognised(c: StopCand): 'sign' | 'photo' | null; edgeOf(c: StopCand): { i: number; why: string; maybe?: boolean } | null;
      norm(s: string | null | undefined): string; setApp(hooks: object): void;
    };
  };
  SIGN_LIMITS: Partial<OcrLimits>;
  layoutOf(found: OcrWord[], r: { x: number; y: number; w: number; h: number }): { layout: ScanLayout; text: string };
};

Object.assign(globalThis, {
  window: globalThis, location: { href: pathToFileURL(ROOT + '/').href },
  document: {
    createElement: () => ({}), querySelectorAll: () => [],
    head: {
      appendChild(s: { src: string; onload?: () => void; onerror?: (e: unknown) => void }) {
        setImmediate(() => {
          try {
            vm.runInThisContext(fs.readFileSync(path.join(ROOT, s.src), 'utf8'));
            s.onload?.();
          } catch (e) {
            s.onerror?.(e);
          }
        });
      },
    },
  },
});
const { STOPVISION, SIGN_LIMITS, layoutOf } = (await import('../../src/stopvision.ts' as string)) as Scan;
const SV = STOPVISION._debug, sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'platforms.js'), 'utf8'), sandbox);
const MODES: Record<string, StopVisionStop['mode']> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
const PLATFORMS = new Map<string, StopVisionStop>(Object.entries(sandbox.window.PLATFORM_DATA!.stops).map(([id, [name, m, raw]]) => [id, {
  name, mode: MODES[m] || 'bus',
  edges: Array.from(raw, ([x, y, ref = '', bearing = null]) => ({ ref: ref || '', key: platformKey(ref), bearing, ll: [x / 1e5, y / 1e5] as LngLat })),
}]));
let gps: LngLat = [0, 0];
const hooks: { PLATFORMS: Map<string, StopVisionStop>; signs?: () => unknown; [k: string]: unknown } = {
  PLATFORMS, position: () => ({ ll: gps, acc: 15, age: 0 }), openStop() {}, toast() {},
};
if (!args.includes('--no-signloc')) {
  const { SIGNLOC } = (await import('../../src/signloc.ts' as string)) as { SIGNLOC: unknown };
  hooks.signs = () => SIGNLOC;
}
SV.setApp(hooks);

const only = arg('--only')?.split(',');
const photos = (JSON.parse(fs.readFileSync(MANIFEST, 'utf8')) as { photos: BenchPhoto[] }).photos.filter((p) => !only || only.includes(p.id));
type JpegMod = { decode(b: Buffer, o: object): { width: number; height: number; data: Uint8Array }; encode(i: object, q: number): { data: Buffer } };
const jpegErr = 'jpeg-js is not installed: npm i --no-save onnxruntime-web@1.20.1 tesseract.js@6.0.1 jpeg-js@0.4.4';
const jpeg = (await import('jpeg-js' as string).catch(() => die(jpegErr))).default as JpegMod;
const readJpeg = (id: string): OcrImage => {
  const file = path.join(CACHE, 'images', `${id}.jpg`);
  if (!fs.existsSync(file)) die(`${file} is missing: node tools/scan-ocr-bench/bench.mts --fetch`);
  const d = jpeg.decode(fs.readFileSync(file), { useTArray: true, formatAsRGBA: true, maxMemoryUsageInMB: 1024 });
  return { data: d.data, width: d.width, height: d.height };
};

type TessWord = { text: string; confidence: number; bbox: Box };
type TessPage = { text: string; blocks?: Array<{ paragraphs?: Array<{ lines?: Array<{ words?: TessWord[] }> }> }> | null };
type TessWorker = {
  setParameters(p: Record<string, string>): Promise<unknown>;
  recognize(i: Buffer, o: object, out: object): Promise<{ data: TessPage }>;
  terminate(): Promise<unknown>;
};
const ocrLanguage = ([lon, lat]: LngLat) =>
  lat < 46.45 && lon > 8.38 ? 'ita' : lon < 6.95 || (lat < 46.4 && lon < 7.55) ? 'fra' : lon < 7.35 && lat < 47.25 ? 'fra+deu' : 'deu';
const norm = SV.norm, nameKey = (name: string) => norm(name.split(',').pop());
const near = (a: string, b: string) => PLATFORMS.get(a)!.edges.some((x) =>
  PLATFORMS.get(b)!.edges.some((y) => Math.hypot((x.ll[0] - y.ll[0]) * 73000, (x.ll[1] - y.ll[1]) * 111000) < 500));

function tesseractLayout(data: TessPage, r: { x: number; y: number }, scale: number): ScanLayout {
  const words: ScanWord[] = [], lines = new Map<number, ScanWord[]>();
  let lineNo = 0;
  (data.blocks || []).forEach((bl, bi) => {
    for (const pa of bl.paragraphs || []) for (const ln of pa.lines || []) {
      lineNo++;
      for (const w of ln.words || []) {
        const toks = norm(w.text).split(' ').filter(Boolean), n = toks.join('');
        if (!n) continue;
        const bb = w.bbox, box = { x0: r.x + bb.x0 / scale, y0: r.y + bb.y0 / scale, x1: r.x + bb.x1 / scale, y1: r.y + bb.y1 / scale };
        const sw = { text: w.text, n, toks, box, h: box.y1 - box.y0, block: bi, line: lineNo, conf: w.confidence };
        words.push(sw);
        lines.set(lineNo, [...(lines.get(lineNo) || []), sw]);
      }
    }
  });
  const hs = words.filter((w) => w.n.length >= 3 && w.conf >= 50).map((w) => w.h).sort((x, y) => x - y);
  return { words, lines: [...lines.values()], medianH: hs[hs.length >> 1] ?? 0, maxH: hs.at(-1) ?? 0, confident: hs.length };
}

async function judge(p: BenchPhoto, readings: { text: string; layout: ScanLayout }[]) {
  gps = p.gps;
  SV.evidence.clear();
  SV.findCandidates();
  for (let i = 0; i < 20 && [...SV.tiles.values()].some((t) => t.pack); i++) await new Promise((r) => setImmediate(r));
  for (const r of readings) await SV.useText(r.text, false, r.layout, null);
  const truth = PLATFORMS.get(p.uic)!, recognised = SV.candidates().filter((c) => SV.recognised(c) === 'sign');
  const same = (a: string, b: string) => nameKey(a) === nameKey(b) || norm(a).replace(/ /g, '') === norm(b).replace(/ /g, '');
  const right = (uic: string) => uic === p.uic || (same(PLATFORMS.get(uic)!.name, truth.name) && near(uic, p.uic));
  const mine = SV.candidates().find((c) => c.uic === p.uic), e = mine && SV.edgeOf(mine);
  const fromSign = !!e && (e.why === 'Platform sign read' || e.why === 'Destination read');
  const edgeRead = fromSign ? truth.edges[e!.i].key || truth.edges[e!.i].ref || `#${e!.i}` : null, wantEdge = p.edge ? platformKey(p.edge) : null;
  return {
    stop: recognised.some((c) => right(c.uic)), wrongStop: recognised.some((c) => !right(c.uic)),
    recognised: recognised.map((c) => `${c.uic} ${c.st.name}`), edgeRead, edgeWhy: fromSign ? e!.why : null,
    edgeOk: !!wantEdge && edgeRead === wantEdge, edgeWrong: !!wantEdge && !!edgeRead && edgeRead !== wantEdge,
  };
}

const tessWorkers = new Map<string, TessWorker>();
async function tesseractReader(lang: string) {
  if (!tessWorkers.has(lang)) {
    const T = (await import('tesseract.js' as string)).default as { createWorker(l: string[], oem: number, o: object): Promise<TessWorker> };
    const cachePath = path.join(CACHE, 'tessdata');
    fs.mkdirSync(cachePath, { recursive: true });
    tessWorkers.set(lang, await T.createWorker(lang.split('+'), 1, { cachePath }));
  }
  return tessWorkers.get(lang)!;
}

function tesseractShot(img: OcrImage, r: { x: number; y: number; w: number; h: number }, flip: boolean) {
  const scale = Math.min(1, 1400 / r.w), w = Math.round(r.w * scale), h = Math.round(r.h * scale);
  const s = resizeRegion(img, r.x, r.y, r.w, r.h, w, h), out = Buffer.alloc(w * h * 4);
  for (let i = 0; i < w * h; i++) {
    const grey = 0.2126 * s.data[i * 4] + 0.7152 * s.data[i * 4 + 1] + 0.0722 * s.data[i * 4 + 2];
    let v = Math.min(255, Math.max(0, (grey - 127.5) * 1.35 + 127.5));
    if (flip) v = 255 - v;
    out[i * 4] = out[i * 4 + 1] = out[i * 4 + 2] = Math.round(v);
    out[i * 4 + 3] = 255;
  }
  return { image: jpeg.encode({ data: out, width: w, height: h }, 92).data, scale };
}

function isDark(img: OcrImage, r: { x: number; y: number; w: number; h: number }) {
  const s = resizeRegion(img, r.x, r.y, r.w, r.h, 24, 24);
  let sum = 0;
  for (let i = 0; i < s.data.length; i += 4) sum += s.data[i] * 0.3 + s.data[i + 1] * 0.59 + s.data[i + 2] * 0.11;
  return sum / 576 < 100;
}

async function readTesseract(p: BenchPhoto, img: OcrImage) {
  const reader = await tesseractReader(ocrLanguage(p.gps)), readings: { text: string; layout: ScanLayout; ms: number }[] = [];
  const { width: w, height: h } = img;
  for (let pass = 1; pass <= 4; pass++) {
    const r = pass % 4 >= 2 ? { x: w * 0.05, y: h * 0.03, w: w * 0.9, h: h * 0.94 } : { x: w * 0.05, y: h * 0.05, w: w * 0.9, h: h * 0.75 };
    const dark = isDark(img, r), shot = tesseractShot(img, r, pass === 2 ? !dark : dark);
    await reader.setParameters({ tessedit_pageseg_mode: pass % 2 ? '3' : '11' });
    const t0 = performance.now(), { data } = await reader.recognize(shot.image, {}, { text: true, blocks: true });
    readings.push({ text: data.text || '', layout: tesseractLayout(data, r, shot.scale), ms: performance.now() - t0 });
  }
  return readings;
}

let models: OcrModels | null = null;
async function ppocrModels() {
  if (models) return models;
  type OrtMod = OcrRuntime & { env: { wasm: { numThreads: number } } };
  const ort = (await import('onnxruntime-web' as string)
    .catch(() => die('onnxruntime-web is not installed: npm i --no-save onnxruntime-web@1.20.1'))) as OrtMod;
  ort.env.wasm.numThreads = 1;
  const dir = arg('--models') || (fs.existsSync(path.join(CACHE, 'det.onnx')) ? CACHE : undefined);
  const fetchBytes = async (u: string) => {
    const file = u.includes('_det_') ? 'det.onnx' : 'rec.onnx';
    if (dir) {
      const b = fs.readFileSync(path.join(dir, file));
      return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer;
    }
    const b = await (await fetch(u)).arrayBuffer();
    fs.mkdirSync(CACHE, { recursive: true });
    fs.writeFileSync(path.join(CACHE, file), Buffer.from(b));
    return b;
  };
  return (models = await loadModels(ort, fetchBytes));
}

const BATCH = Number(arg('--batch') || 8), MAX_LINES = Number(arg('--lines') || 30);

async function readBatched(m: OcrModels, img: OcrImage, L: OcrLimits): Promise<OcrWord[]> {
  const det = detInput(img, L);
  const dout = await m.det.run({ [m.det.inputNames[0]]: new m.rt.Tensor('float32', det.data, [1, 3, det.height, det.width]) });
  const boxes = dbBoxes(Object.values(dout)[0].data as Float32Array, det.width, det.height, L).slice(0, L.MAX_LINES);
  const lines: { x: number; y: number; w: number; h: number; rec: { data: Float32Array; width: number } }[] = [];
  for (const [bx0, by0, bx1, by1] of boxes) {
    const pad = (by1 - by0) * L.REC_PAD_Y, ty0 = Math.max(0, by0 - pad), ty1 = Math.min(1, by1 + pad);
    const x = bx0 * img.width, y = ty0 * img.height, w = (bx1 - bx0) * img.width, h = (ty1 - ty0) * img.height;
    if (w >= 5 && h >= 5) lines.push({ x, y, w, h, rec: recInput(img, x, y, w, h, L) });
  }
  lines.sort((a, b) => a.rec.width - b.rec.width);
  const words: OcrWord[] = [];
  for (let i = 0; i < lines.length;) {
    let j = i + 1;
    while (j < lines.length && j - i < BATCH && lines[j].rec.width <= lines[i].rec.width * 1.5) j++;
    const batch = lines.slice(i, j), W = batch.at(-1)!.rec.width, n = 48 * W, data = new Float32Array(batch.length * 3 * n);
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

async function readPpocr(img: OcrImage, limits: Partial<OcrLimits>, batched = false) {
  const m = await ppocrModels(), t0 = performance.now();
  const lines = batched ? await readBatched(m, img, { ...PPOCR_LIMITS, ...limits }) : await readRegion(m, img, undefined, limits);
  return [{ ...layoutOf(lines, { x: 0, y: 0, w: img.width, h: img.height }), ms: performance.now() - t0 }];
}

const engines = (arg('--engines') || 'tesseract,ppocr').split(','), sides = (arg('--det') || 'scan').split(',');
const variants = [...(engines.includes('tesseract') ? ['tesseract'] : []), ...(engines.includes('ppocr') ? sides.map((s) => `ppocr-${s}`) : [])];
const runPpocr = (img: OcrImage, v: string) => (v === 'ppocr-scan'
  ? readPpocr(img, SIGN_LIMITS)
  : readPpocr(img, { DET_SIDE: Number(v.replace(/\D/g, '')), MAX_LINES, REC_PAD_Y: v.includes('-p') ? 0 : PPOCR_LIMITS.REC_PAD_Y }, v.includes('-b')));
type Result = Awaited<ReturnType<typeof judge>> & { id: string; ms: number; text: string };
const results: Record<string, Result[]> = Object.fromEntries(variants.map((v) => [v, []]));

if (photos.length) {
  const img0 = readJpeg(photos[0].id);
  if (engines.includes('tesseract')) {
    const full = { x: 0, y: 0, w: img0.width, h: img0.height };
    for (const lang of new Set(photos.map((p) => ocrLanguage(p.gps)))) {
      await (await tesseractReader(lang)).recognize(tesseractShot(img0, full, false).image, {}, { text: true });
    }
  }
  if (engines.includes('ppocr')) for (const v of variants.filter((v) => v !== 'tesseract')) await runPpocr(img0, v);
}
for (const p of photos) {
  const img = readJpeg(p.id);
  for (const v of variants) {
    const readings = v === 'tesseract' ? await readTesseract(p, img) : await runPpocr(img, v), verdict = await judge(p, readings);
    const text = readings.map((r) => r.text.replace(/\s+/g, ' ').trim()).join(' | ').slice(0, 300);
    results[v].push({ id: p.id, ...verdict, ms: readings.reduce((t, r) => t + r.ms, 0), text });
  }
  if (args.includes('--verbose')) {
    console.log(p.id, p.sign, variants.map((v) => {
      const r = results[v].at(-1)!;
      return `${v}: ${r.stop ? 'stop' : r.wrongStop ? 'WRONG' : '-'}${r.edgeRead ? ' edge ' + r.edgeRead : ''} ${Math.round(r.ms)} ms`;
    }).join(' · '));
  }
}
for (const w of tessWorkers.values()) await w.terminate();

const pct = (a: number, b: number) => (b ? `${((100 * a) / b).toFixed(1)} %` : '-');
const median = (a: number[]) => a.slice().sort((x, y) => x - y)[a.length >> 1] ?? 0;
const summary = (rs: Result[], ps: BenchPhoto[]) => {
  const withEdge = rs.filter((r) => ps.find((p) => p.id === r.id)!.edge);
  return {
    photos: rs.length, stopRecall: rs.filter((r) => r.stop).length, wrongStop: rs.filter((r) => r.wrongStop).length,
    edgePhotos: withEdge.length, edgeRecall: withEdge.filter((r) => r.edgeOk).length, edgeWrong: withEdge.filter((r) => r.edgeWrong).length,
    msMedian: Math.round(median(rs.map((r) => r.ms))), msMean: Math.round(rs.reduce((t, r) => t + r.ms, 0) / Math.max(1, rs.length)),
  };
};
const groups: [string, (p: BenchPhoto) => boolean][] = [
  ['all', () => true], ['de', (p) => p.region === 'de'], ['fr', (p) => p.region === 'fr'], ['it', (p) => p.region === 'it'],
  ['light-on-dark', (p) => p.polarity === 'light-on-dark'], ['dark-on-light', (p) => p.polarity === 'dark-on-light'],
  ['near', (p) => p.distance === 'near'], ['far', (p) => p.distance === 'far'],
];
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
    const cols = [
      `${s.stopRecall} ${pct(s.stopRecall, s.photos)}`.padEnd(17), `${s.wrongStop} ${pct(s.wrongStop, s.photos)}`.padEnd(16),
      `${s.edgeRecall}/${s.edgePhotos} ${pct(s.edgeRecall, s.edgePhotos)}`.padEnd(17), `${s.edgeWrong} ${pct(s.edgeWrong, s.edgePhotos)}`.padEnd(15),
    ].join('');
    console.log(`${name.padEnd(15)}${v.padEnd(16)}${String(s.photos).padStart(6)}  ${cols}${s.msMedian}, ${s.msMean}`);
  }
}
const out = arg('--out');
if (out) fs.writeFileSync(out, JSON.stringify({ when: new Date().toISOString(), maxLines: MAX_LINES, report, results }, null, 1));
