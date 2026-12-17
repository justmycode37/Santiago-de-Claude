// YOLOX COCO vehicle detector (bus/train) in onnxruntime-web: 416×416 BGR 0–255 letterboxed input, strides 8/16/32.
import type { OcrImage, OcrRuntime, OcrSession } from './ppocr.ts';

export const YOLOX_MODELS = {
  nano: {
    url: 'https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx',
    file: 'models/yolox/yolox_nano.onnx',
    sha256: 'c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d',
  },
  tiny: {
    url: 'https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx',
    sha256: '427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7',
  },
  tiny_int8: {
    file: 'models/yolox/yolox_tiny_int8.onnx',
    sha256: '133f59eee2aff39d5e0cf7e19438d4c677fb64392ce7141b6afdb085db4cafaf',
  },
};
export type YoloxModel = 'nano' | 'tiny_int8';
export const YOLOX_CLASSES: Record<number, string> = { 5: 'bus', 6: 'train' };
export const YOLOX_SIDE = 416;
export interface YoloxBox { box: [number, number, number, number]; score: number; cls: string }

export function yoloxInput(img: OcrImage): { data: Float32Array; r: number } {
  const S = YOLOX_SIDE, r = Math.min(S / img.width, S / img.height);
  const w = Math.round(img.width * r), h = Math.round(img.height * r), n = S * S;
  const out = new Float32Array(3 * n).fill(114), sx = img.width / w, sy = img.height / h;
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const y0 = Math.floor(y * sy), y1 = Math.max(y0 + 1, Math.floor((y + 1) * sy));
    const x0 = Math.floor(x * sx), x1 = Math.max(x0 + 1, Math.floor((x + 1) * sx));
    for (let ch = 0; ch < 3; ch++) {
      let s = 0;
      for (let yy = y0; yy < y1; yy++) for (let xx = x0; xx < x1; xx++) s += img.data[(yy * img.width + xx) * 4 + (2 - ch)];
      out[ch * n + y * S + x] = s / ((y1 - y0) * (x1 - x0));
    }
  }
  return { data: out, r };
}
export function yoloxTensor(rgba: ArrayLike<number>): Float32Array {
  const n = YOLOX_SIDE * YOLOX_SIDE, out = new Float32Array(3 * n);
  for (let i = 0; i < n; i++) for (let ch = 0; ch < 3; ch++) out[ch * n + i] = rgba[i * 4 + (2 - ch)];
  return out;
}
const iou = (a: YoloxBox['box'], b: YoloxBox['box']) => {
  const ix = Math.max(0, Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0])), iy = Math.max(0, Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]));
  return (ix * iy) / (a[2] * a[3] + b[2] * b[3] - ix * iy);
};
export function yoloxDecode(raw: ArrayLike<number>, r: number, width: number, height: number, min = 0.3, max = 6): YoloxBox[] {
  const found: YoloxBox[] = [], kept: YoloxBox[] = [];
  let k = 0;
  for (const s of [8, 16, 32]) for (let g = YOLOX_SIDE / s, gy = 0; gy < g; gy++) for (let gx = 0; gx < g; gx++, k++) {
    const o = k * 85, obj = raw[o + 4];
    if (obj < min) continue;
    let c = 0;
    for (let q = 1; q < 80; q++) if (raw[o + 5 + q] > raw[o + 5 + c]) c = q;
    const score = obj * raw[o + 5 + c];
    if (!(c in YOLOX_CLASSES) || score < min) continue;
    const cx = (raw[o] + gx) * s, cy = (raw[o + 1] + gy) * s, hw = Math.exp(raw[o + 2]) * s / 2, hh = Math.exp(raw[o + 3]) * s / 2;
    const x0 = Math.max(0, (cx - hw) / r), y0 = Math.max(0, (cy - hh) / r), x1 = Math.min(width, (cx + hw) / r), y1 = Math.min(height, (cy + hh) / r);
    if (x1 > x0 && y1 > y0) found.push({ box: [x0 / width, y0 / height, (x1 - x0) / width, (y1 - y0) / height], score, cls: YOLOX_CLASSES[c] });
  }
  for (const f of found.sort((a, b) => b.score - a.score)) {
    if (kept.every((k2) => iou(k2.box, f.box) < 0.45)) kept.push(f);
    if (kept.length === max) break;
  }
  return kept;
}
export async function loadYolox(rt: OcrRuntime, bytes: ArrayBuffer, which: YoloxModel = 'nano'): Promise<OcrSession> {
  const sum = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map((x) => x.toString(16).padStart(2, '0')).join('');
  if (sum !== YOLOX_MODELS[which].sha256) throw new Error(`yolox_${which}.onnx: SHA-256 ${sum}, expected ${YOLOX_MODELS[which].sha256}`);
  return rt.InferenceSession.create(new Uint8Array(bytes), { executionProviders: ['wasm'], graphOptimizationLevel: 'all' });
}
const runYolox = async (rt: OcrRuntime, s: OcrSession, data: Float32Array, r: number, w: number, h: number, min: number) =>
  yoloxDecode(Object.values(await s.run({ [s.inputNames[0]]: new rt.Tensor('float32', data, [1, 3, YOLOX_SIDE, YOLOX_SIDE]) }))[0].data as Float32Array, r, w, h, min);
export const yoloxDetectLetterboxed = (rt: OcrRuntime, s: OcrSession, rgba: ArrayLike<number>, r: number, width: number, height: number, min = 0.3) =>
  runYolox(rt, s, yoloxTensor(rgba), r, width, height, min);
export const yoloxDetect = (rt: OcrRuntime, s: OcrSession, img: OcrImage, min = 0.3) => {
  const { data, r } = yoloxInput(img);
  return runYolox(rt, s, data, r, img.width, img.height, min);
};
