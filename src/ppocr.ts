// PP-OCRv5 (DB text detector + latin CTC recogniser) on RGBA pixels in onnxruntime-web.
import { PPOCR_LATIN_CHARS } from './ppocr-chars.ts';
import { hfFile, hfOldKey, modelBytes, pageBase, type HfModel, type ModelCache } from './util.ts';
export { modelBytes, type ModelCache } from './util.ts';

export const PPOCR_MODELS: { det: HfModel; rec: HfModel } = {
  det: {
    repo: 'PaddlePaddle/PP-OCRv5_mobile_det_onnx',
    rev: 'e6f4fa85f00e168c862bc462aebca69eef9b3d3d',
    file: 'inference.onnx',
    sha256: 'a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d',
  },
  rec: {
    repo: 'PaddlePaddle/latin_PP-OCRv5_mobile_rec_onnx',
    rev: '89d3a50e2c27e2e7cceeab0e944c25c807d5db4f',
    file: 'inference.onnx',
    sha256: '7888113072263cb471b93f66dd5e2ad70548dc526fa1ace760d0d973dd121498',
  },
};
export interface OcrImage { data: Uint8ClampedArray | Uint8Array; width: number; height: number }
export interface OcrWord { text: string; score: number; box: [number, number, number, number] }
export type OcrFrame = { width: number; height: number; x: number; y: number };
export interface OcrRuntime {
  InferenceSession: { create(model: Uint8Array, options?: object): Promise<OcrSession> };
  Tensor: new (type: 'float32', data: Float32Array, dims: number[]) => unknown;
}
export interface OcrSession {
  readonly inputNames: readonly string[];
  run(feeds: Record<string, unknown>): Promise<Record<string, { data: unknown; dims: readonly number[] }>>;
}
export interface OcrModels { rt: OcrRuntime; det: OcrSession; rec: OcrSession }
export const PPOCR_LIMITS = { DET_SIDE: 640, DET_UPSCALE: 2, DET_THRESH: 0.3, BOX_THRESH: 0.6, UNCLIP: 1.6, MAX_LINES: 8, REC_H: 48, REC_MAX_W: 960, REC_PAD_Y: 0.2 };
export type OcrLimits = typeof PPOCR_LIMITS;
export const PPOCR_CACHE = 'ar-models-v1';

const clamp = (v: number, hi: number) => Math.min(hi, Math.max(0, v));
const keys = (t: number) => {
  const u = Math.abs(t);
  return u <= 1 ? 1.25 * u ** 3 - 2.25 * u ** 2 + 1 : u < 2 ? -0.75 * u ** 3 + 3.75 * u ** 2 - 6 * u + 3 : 0;
};

/** Resize RGBA region: bicubic (a = -0.75) when enlarging both axes, k×k supersampled bilinear when shrinking. */
export function resizeRegion(img: OcrImage, x: number, y: number, w: number, h: number, outW: number, outH: number): OcrImage {
  const out = new Uint8ClampedArray(outW * outH * 4), sx = w / outW, sy = h / outH, { width: W, height: H, data: d } = img, acc = [0, 0, 0, 0];
  const cubic = sx < 1 && sy < 1, kx = Math.max(1, Math.ceil(sx - 1e-9)), ky = Math.max(1, Math.ceil(sy - 1e-9)), wx = new Float64Array(4), wy = new Float64Array(4);
  for (let oy = 0; oy < outH; oy++) {
    const fy0 = y + (oy + 0.5) * sy - 0.5, cy0 = Math.floor(fy0);
    if (cubic) for (let j = 0; j < 4; j++) wy[j] = keys(fy0 - (cy0 - 1 + j));
    for (let ox = 0; ox < outW; ox++) {
      acc.fill(0);
      if (cubic) {
        const fx0 = x + (ox + 0.5) * sx - 0.5, cx0 = Math.floor(fx0);
        for (let i = 0; i < 4; i++) wx[i] = keys(fx0 - (cx0 - 1 + i));
        for (let j = 0; j < 4; j++) for (let i = 0; i < 4; i++) {
          const p = (clamp(cy0 - 1 + j, H - 1) * W + clamp(cx0 - 1 + i, W - 1)) * 4, wgt = wx[i] * wy[j];
          for (let k = 0; k < 4; k++) acc[k] += d[p + k] * wgt;
        }
      } else for (let j = 0; j < ky; j++) for (let i = 0; i < kx; i++) {
        const fx = clamp(x + (ox + (i + 0.5) / kx) * sx - 0.5, W - 1), fy = clamp(y + (oy + (j + 0.5) / ky) * sy - 0.5, H - 1);
        const x0 = Math.floor(fx), x1 = Math.min(W - 1, x0 + 1), tx = fx - x0, y0 = Math.floor(fy), y1 = Math.min(H - 1, y0 + 1), ty = fy - y0;
        const a = (y0 * W + x0) * 4, b = (y0 * W + x1) * 4, c = (y1 * W + x0) * 4, e = (y1 * W + x1) * 4;
        for (let k = 0; k < 4; k++) acc[k] += ((d[a + k] * (1 - tx) + d[b + k] * tx) * (1 - ty) + (d[c + k] * (1 - tx) + d[e + k] * tx) * ty) / (kx * ky);
      }
      for (let k = 0; k < 4; k++) out[(oy * outW + ox) * 4 + k] = acc[k];
    }
  }
  return { data: out, width: outW, height: outH };
}

function bgrPlanar(r: OcrImage, outW: number, mean: readonly number[], std: readonly number[]) {
  const n = outW * r.height, out = new Float32Array(3 * n);
  for (let y = 0; y < r.height; y++) for (let x = 0; x < r.width; x++) {
    const i = (y * r.width + x) * 4, o = y * outW + x;
    for (let ch = 0; ch < 3; ch++) out[ch * n + o] = (r.data[i + (2 - ch)] / 255 - mean[ch]) / std[ch];
  }
  return out;
}
export function detInput(img: OcrImage, L: OcrLimits = PPOCR_LIMITS): { data: Float32Array; width: number; height: number } {
  const sc = Math.min(L.DET_UPSCALE, L.DET_SIDE / Math.max(img.width, img.height));
  const width = Math.max(32, Math.round(img.width * sc / 32) * 32), height = Math.max(32, Math.round(img.height * sc / 32) * 32);
  return { data: bgrPlanar(resizeRegion(img, 0, 0, img.width, img.height, width, height), width, [0.485, 0.456, 0.406], [0.229, 0.224, 0.225]), width, height };
}
export function recInput(img: OcrImage, x = 0, y = 0, lw = img.width, lh = img.height, L: OcrLimits = PPOCR_LIMITS): { data: Float32Array; width: number } {
  const w = Math.min(L.REC_MAX_W, Math.max(16, Math.ceil(L.REC_H * lw / Math.max(1, lh)))), width = Math.max(320, w);
  return { data: bgrPlanar(resizeRegion(img, x, y, lw, lh, w, L.REC_H), width, [0.5, 0.5, 0.5], [0.5, 0.5, 0.5]), width };
}

/** DB post-processing: threshold, 2×2 dilate, connected components scored on undilated pixels, unclip by area/perimeter. */
export function dbBoxes(prob: Float32Array, width: number, height: number, L: OcrLimits = PPOCR_LIMITS): [number, number, number, number][] {
  const on = new Uint8Array(width * height), seen = new Uint8Array(width * height), stack: number[] = [];
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    if (prob[y * width + x] <= L.DET_THRESH) continue;
    for (let dy = 0; dy < 2 && y + dy < height; dy++) for (let dx = 0; dx < 2 && x + dx < width; dx++) on[(y + dy) * width + x + dx] = 1;
  }
  const out: { box: [number, number, number, number]; area: number }[] = [];
  for (let start = 0; start < prob.length; start++) {
    if (seen[start] || !on[start]) continue;
    let x0 = width, y0 = height, x1 = -1, y1 = -1, sum = 0, count = 0;
    seen[start] = 1;
    stack.push(start);
    while (stack.length) {
      const p = stack.pop()!, px = p % width, py = (p - px) / width;
      if (prob[p] > L.DET_THRESH) {
        sum += prob[p];
        count++;
      }
      [x0, y0, x1, y1] = [Math.min(x0, px), Math.min(y0, py), Math.max(x1, px), Math.max(y1, py)];
      for (const q of [px > 0 ? p - 1 : -1, px < width - 1 ? p + 1 : -1, py > 0 ? p - width : -1, py < height - 1 ? p + width : -1]) {
        if (q < 0 || seen[q] || !on[q]) continue;
        seen[q] = 1;
        stack.push(q);
      }
    }
    if (count < 6 || sum / count < L.BOX_THRESH) continue;
    const w = x1 - x0 + 1, h = y1 - y0 + 1, g = (w * h * L.UNCLIP) / (2 * (w + h));
    out.push({ box: [Math.max(0, (x0 - g) / width), Math.max(0, (y0 - g) / height), Math.min(1, (x1 + 1 + g) / width), Math.min(1, (y1 + 1 + g) / height)], area: w * h });
  }
  return out.sort((a, b) => b.area - a.area).map((o) => o.box);
}

export function ctcDecode(probs: ArrayLike<number>, steps: number, classes: number, chars: readonly string[] = PPOCR_LATIN_CHARS) {
  let text = '', sum = 0, kept = 0, prev = -1;
  for (let t = 0; t < steps; t++) {
    let best = 0, p = -Infinity;
    for (let c = 0; c < classes; c++) if (probs[t * classes + c] > p) [p, best] = [probs[t * classes + c], c];
    if (best !== 0 && best !== prev) {
      text += chars[best] ?? '';
      sum += p;
      kept++;
    }
    prev = best;
  }
  return { text: text.trim(), score: kept ? sum / kept : 0 };
}

const running = new WeakMap<OcrModels, Promise<unknown>>();
const runNet = async (rt: OcrRuntime, s: OcrSession, data: Float32Array, dims: number[]) =>
  Object.values(await s.run({ [s.inputNames[0]]: new rt.Tensor('float32', data, dims) }))[0];

export function readRegion(m: OcrModels, img: OcrImage, frame: OcrFrame = { width: img.width, height: img.height, x: 0, y: 0 }, limits?: Partial<OcrLimits>): Promise<OcrWord[]> {
  const L = limits ? { ...PPOCR_LIMITS, ...limits } : PPOCR_LIMITS;
  const mine = (running.get(m) || Promise.resolve()).then(async () => {
    const det = detInput(img, L), pm = await runNet(m.rt, m.det, det.data, [1, 3, det.height, det.width]), words: OcrWord[] = [];
    for (const [bx0, by0, bx1, by1] of dbBoxes(pm.data as Float32Array, det.width, det.height, L).slice(0, L.MAX_LINES)) {
      const pad = (by1 - by0) * L.REC_PAD_Y, ty0 = Math.max(0, by0 - pad), ty1 = Math.min(1, by1 + pad);
      const x = bx0 * img.width, y = ty0 * img.height, w = (bx1 - bx0) * img.width, h = (ty1 - ty0) * img.height;
      if (w < 5 || h < 5) continue;
      const rec = recInput(img, x, y, w, h, L), r = await runNet(m.rt, m.rec, rec.data, [1, 3, L.REC_H, rec.width]);
      const { text, score } = ctcDecode(r.data as Float32Array, r.dims[1], r.dims[2]);
      if (text) words.push({ text, score, box: [(frame.x + x) / frame.width, (frame.y + y) / frame.height, w / frame.width, h / frame.height] });
    }
    return words;
  });
  running.set(m, mine.catch(() => {}));
  return mine;
}
export async function fetchModels(
  fetchBytes?: (url: string) => Promise<ArrayBuffer>,
  cache: ModelCache | null = null,
  base: string | undefined = pageBase(),
): Promise<{ det: ArrayBuffer; rec: ArrayBuffer }> {
  const get = (m: HfModel) => modelBytes({ url: base ? new URL(hfFile(m), base).href : hfFile(m), sha256: m.sha256, old: hfOldKey(m) }, cache, fetchBytes);
  const [det, rec] = await Promise.all([get(PPOCR_MODELS.det), get(PPOCR_MODELS.rec)]);
  return { det, rec };
}
export async function openModels(rt: OcrRuntime, bytes: { det: ArrayBuffer; rec: ArrayBuffer }): Promise<OcrModels> {
  const open = (b: ArrayBuffer) => rt.InferenceSession.create(new Uint8Array(b), { executionProviders: ['wasm'], graphOptimizationLevel: 'all' });
  const [det, rec] = await Promise.all([open(bytes.det), open(bytes.rec)]);
  return { rt, det, rec };
}
export const loadModels = async (
  rt: OcrRuntime,
  fetchBytes?: (url: string) => Promise<ArrayBuffer>,
  cache: ModelCache | null = null,
  base: string | undefined = pageBase(),
): Promise<OcrModels> => openModels(rt, await fetchModels(fetchBytes, cache, base));
