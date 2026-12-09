// The image models the site publishes under models/hf/ (src/util.ts hfFile()), downloaded when the site is built from
// the repository's own release "models" (MODELS_RELEASE: Hugging Face's files at the revisions the app names, each
// asset named by its SHA-256) and checked against it: the page fetches them from the site, never from GitHub. They are kept in node_modules/.cache/hf-models/ (the deploy keeps that folder between
// runs: .github/workflows/pages.yml), so a build downloads a model only once.
//
//   node scripts/models.mts          downloads the models not kept yet (scripts/build.mts runs this)
//   node scripts/models.mts --key    the models' SHA-256 in one line, for the deploy's cache key
//
// The models: PP-OCRv5's detector and recogniser (src/ppocr.ts PPOCR_MODELS, the AR camera's display reader) and Scan's
// photo model, DINOv2 (stop-images/index.js `model`, written by tools/build_stop_images.py).
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { PPOCR_MODELS } from '../src/ppocr.ts';
import { hfFile, type HfModel } from '../src/util.ts';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
/** Where the downloaded models are kept: <CACHE>/<hfFile() without "models/hf/">. */
export const MODELS_CACHE = path.join(ROOT, 'node_modules/.cache/hf-models');

/** Scan's photo model, as stop-images/index.js names it. */
function stopImagesModel(): HfModel {
  const sandbox = { window: {} as { STOP_IMAGES_INDEX?: { model: HfModel } } };
  vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'stop-images/index.js'), 'utf8'), sandbox);
  const m = sandbox.window.STOP_IMAGES_INDEX?.model;
  if (!m || !/^[0-9a-f]{64}$/.test(m.sha256 ?? '')) throw new Error('stop-images/index.js: the model has no SHA-256 (tools/build_stop_images.py writes it)');
  return { repo: m.repo, rev: m.rev, file: m.file, sha256: m.sha256 };
}

/** Every model the site publishes. */
export function models(): HfModel[] {
  return [PPOCR_MODELS.det, PPOCR_MODELS.rec, stopImagesModel()];
}

/** A model as kept here. */
export const cached = (m: HfModel) => path.join(MODELS_CACHE, hfFile(m).slice('models/hf/'.length));

/** Where the build downloads the models: a new model is uploaded there as <sha256>.onnx (`gh release upload models`). */
export const MODELS_RELEASE = 'https://github.com/justmycode37/Santiago-de-Claude/releases/download/models';
const sha256 = (b: Uint8Array) => crypto.createHash('sha256').update(b).digest('hex');

/** The models not kept yet (or kept with another SHA-256), downloaded and checked. Rejects when one cannot be had. */
export async function fetchModels(log: (s: string) => void = (s) => console.error(s)): Promise<void> {
  for (const m of models()) {
    const file = cached(m);
    if (fs.existsSync(file) && sha256(fs.readFileSync(file)) === m.sha256) continue;
    const url = `${MODELS_RELEASE}/${m.sha256}.onnx`;
    log(`downloading ${url}`);
    const r = await fetch(url);
    if (!r.ok) throw new Error(`${url}: HTTP ${r.status}`);
    const bytes = new Uint8Array(await r.arrayBuffer()), got = sha256(bytes);
    if (got !== m.sha256) throw new Error(`${url}: SHA-256 ${got}, expected ${m.sha256}`);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    // whole or not at all: a build stopped half way leaves no cut-off model behind
    fs.writeFileSync(file + '.part', bytes);
    fs.renameSync(file + '.part', file);
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.includes('--key')) console.log(models().map((m) => m.sha256).sort().join('-').replace(/(\w{12})\w+/g, '$1'));
  else await fetchModels().catch((e: unknown) => { console.error(e instanceof Error ? e.message : e); process.exit(1); });
}
