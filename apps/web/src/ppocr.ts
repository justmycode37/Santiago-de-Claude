// PP-OCRv5 (DB text detector + latin CTC recogniser) and YOLOX COCO vehicle detector in onnxruntime-web.
import { hfFile, hfOldKey, modelBytes, pageBase, type HfModel, type ModelCache } from './util.ts';
export { modelBytes, type ModelCache } from './util.ts';
// PaddlePaddle latin_PP-OCRv5_mobile_rec (Apache-2.0) dictionary: CTC blank, 836 chars, space.
export const PPOCR_LATIN_CHARS: readonly string[] = [
  '',
  '0',
  '1',
  '2',
  '3',
  '4',
  '5',
  '6',
  '7',
  '8',
  '9',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  'a',
  'b',
  'c',
  'd',
  'e',
  'f',
  'g',
  'h',
  'i',
  'j',
  'k',
  'l',
  'm',
  'n',
  'o',
  'p',
  'q',
  'r',
  's',
  't',
  'u',
  'v',
  'w',
  'x',
  'y',
  'z',
  '\u00c0',
  '\u00c1',
  '\u00c2',
  '\u00c3',
  '\u00c4',
  '\u00c5',
  '\u00c6',
  '\u00c7',
  '\u00c8',
  '\u00c9',
  '\u00ca',
  '\u00cb',
  '\u00cc',
  '\u00cd',
  '\u00ce',
  '\u00cf',
  '\u00d0',
  '\u00d1',
  '\u00d2',
  '\u00d3',
  '\u00d4',
  '\u00d5',
  '\u00d6',
  '\u00d7',
  '\u00d8',
  '\u00d9',
  '\u00da',
  '\u00db',
  '\u00dc',
  '\u00dd',
  '\u00de',
  '\u00df',
  '\u00e0',
  '\u00e1',
  '\u00e2',
  '\u00e3',
  '\u00e4',
  '\u00e5',
  '\u00e6',
  '\u00e7',
  '\u00e8',
  '\u00e9',
  '\u00ea',
  '\u00eb',
  '\u00ec',
  '\u00ed',
  '\u00ee',
  '\u00ef',
  '\u00f0',
  '\u00f1',
  '\u00f2',
  '\u00f3',
  '\u00f4',
  '\u00f5',
  '\u00f6',
  '\u00f7',
  '\u00f8',
  '\u00f9',
  '\u00fa',
  '\u00fb',
  '\u00fc',
  '\u00fd',
  '\u00fe',
  '\u00ff',
  '\u0100',
  '\u0101',
  '\u0102',
  '\u0103',
  '\u0104',
  '\u0105',
  '\u0106',
  '\u0107',
  '\u0108',
  '\u0109',
  '\u010a',
  '\u010b',
  '\u010c',
  '\u010d',
  '\u010e',
  '\u010f',
  '\u0110',
  '\u0111',
  '\u0112',
  '\u0113',
  '\u0114',
  '\u0115',
  '\u0116',
  '\u0117',
  '\u0118',
  '\u0119',
  '\u011a',
  '\u011b',
  '\u011c',
  '\u011d',
  '\u011e',
  '\u011f',
  '\u0120',
  '\u0121',
  '\u0122',
  '\u0123',
  '\u0124',
  '\u0125',
  '\u0126',
  '\u0127',
  '\u0128',
  '\u0129',
  '\u012a',
  '\u012b',
  '\u012c',
  '\u012d',
  '\u012e',
  '\u012f',
  '\u0130',
  '\u0131',
  '\u0132',
  '\u0133',
  '\u0134',
  '\u0135',
  '\u0136',
  '\u0137',
  '\u0138',
  '\u0139',
  '\u013a',
  '\u013b',
  '\u013c',
  '\u013d',
  '\u013e',
  '\u013f',
  '\u0140',
  '\u0141',
  '\u0142',
  '\u0143',
  '\u0144',
  '\u0145',
  '\u0146',
  '\u0147',
  '\u0148',
  '\u0149',
  '\u014a',
  '\u014b',
  '\u014c',
  '\u014d',
  '\u014e',
  '\u014f',
  '\u0150',
  '\u0151',
  '\u0152',
  '\u0153',
  '\u0154',
  '\u0155',
  '\u0156',
  '\u0157',
  '\u0158',
  '\u0159',
  '\u015a',
  '\u015b',
  '\u015c',
  '\u015d',
  '\u015e',
  '\u015f',
  '\u0160',
  '\u0161',
  '\u0162',
  '\u0163',
  '\u0164',
  '\u0165',
  '\u0166',
  '\u0167',
  '\u0168',
  '\u0169',
  '\u016a',
  '\u016b',
  '\u016c',
  '\u016d',
  '\u016e',
  '\u016f',
  '\u0170',
  '\u0171',
  '\u0172',
  '\u0173',
  '\u0174',
  '\u0175',
  '\u0176',
  '\u0177',
  '\u0178',
  '\u0179',
  '\u017a',
  '\u017b',
  '\u017c',
  '\u017d',
  '\u017e',
  '\u017f',
  '\u0180',
  '\u0181',
  '\u0182',
  '\u0183',
  '\u0184',
  '\u0185',
  '\u0186',
  '\u0187',
  '\u0188',
  '\u0189',
  '\u018a',
  '\u018b',
  '\u018c',
  '\u018d',
  '\u018e',
  '\u018f',
  '\u0190',
  '\u0191',
  '\u0192',
  '\u0193',
  '\u0194',
  '\u0195',
  '\u0196',
  '\u0197',
  '\u0198',
  '\u0199',
  '\u019a',
  '\u019b',
  '\u019c',
  '\u019d',
  '\u019e',
  '\u019f',
  '\u01a0',
  '\u01a1',
  '\u01a2',
  '\u01a3',
  '\u01a4',
  '\u01a5',
  '\u01a6',
  '\u01a7',
  '\u01a8',
  '\u01a9',
  '\u01aa',
  '\u01ab',
  '\u01ac',
  '\u01ad',
  '\u01ae',
  '\u01af',
  '\u01b0',
  '\u01b1',
  '\u01b2',
  '\u01b3',
  '\u01b4',
  '\u01b5',
  '\u01b6',
  '\u01b7',
  '\u01b8',
  '\u01b9',
  '\u01ba',
  '\u01bb',
  '\u01bc',
  '\u01bd',
  '\u01be',
  '\u01bf',
  '\u01c0',
  '\u01c1',
  '\u01c2',
  '\u01c3',
  '\u01c4',
  '\u01c5',
  '\u01c6',
  '\u01c7',
  '\u01c8',
  '\u01c9',
  '\u01ca',
  '\u01cb',
  '\u01cc',
  '\u01cd',
  '\u01ce',
  '\u01cf',
  '\u01d0',
  '\u01d1',
  '\u01d2',
  '\u01d3',
  '\u01d4',
  '\u01d5',
  '\u01d6',
  '\u01d7',
  '\u01d8',
  '\u01d9',
  '\u01da',
  '\u01db',
  '\u01dc',
  '\u01dd',
  '\u01de',
  '\u01df',
  '\u01e0',
  '\u01e1',
  '\u01e2',
  '\u01e3',
  '\u01e4',
  '\u01e5',
  '\u01e6',
  '\u01e7',
  '\u01e8',
  '\u01e9',
  '\u01ea',
  '\u01eb',
  '\u01ec',
  '\u01ed',
  '\u01ee',
  '\u01ef',
  '\u01f0',
  '\u01f1',
  '\u01f2',
  '\u01f3',
  '\u01f4',
  '\u01f5',
  '\u01f6',
  '\u01f7',
  '\u01f8',
  '\u01f9',
  '\u01fa',
  '\u01fb',
  '\u01fc',
  '\u01fd',
  '\u01fe',
  '\u01ff',
  '\u0200',
  '\u0201',
  '\u0202',
  '\u0203',
  '\u0204',
  '\u0205',
  '\u0206',
  '\u0207',
  '\u0208',
  '\u0209',
  '\u020a',
  '\u020b',
  '\u020c',
  '\u020d',
  '\u020e',
  '\u020f',
  '\u0210',
  '\u0211',
  '\u0212',
  '\u0213',
  '\u0214',
  '\u0215',
  '\u0216',
  '\u0217',
  '\u0218',
  '\u0219',
  '\u021a',
  '\u021b',
  '\u021c',
  '\u021d',
  '\u021e',
  '\u021f',
  '\u0220',
  '\u0221',
  '\u0222',
  '\u0223',
  '\u0224',
  '\u0225',
  '\u0226',
  '\u0227',
  '\u0228',
  '\u0229',
  '\u022a',
  '\u022b',
  '\u022c',
  '\u022d',
  '\u022e',
  '\u022f',
  '\u0230',
  '\u0231',
  '\u0232',
  '\u0233',
  '\u0234',
  '\u0235',
  '\u0236',
  '\u0237',
  '\u0238',
  '\u0239',
  '\u023a',
  '\u023b',
  '\u023c',
  '\u023d',
  '\u023e',
  '\u023f',
  '\u0240',
  '\u0241',
  '\u0242',
  '\u0243',
  '\u0244',
  '\u0245',
  '\u0246',
  '\u0247',
  '\u0248',
  '\u0249',
  '\u024a',
  '\u024b',
  '\u024c',
  '\u024d',
  '\u024e',
  '\u024f',
  '!',
  '"',
  '#',
  '$',
  '%',
  '&',
  "'",
  '(',
  ')',
  '*',
  '+',
  ',',
  '-',
  '.',
  '/',
  ':',
  ';',
  '<',
  '=',
  '>',
  '?',
  '@',
  '[',
  '\\',
  ']',
  '_',
  '`',
  '{',
  '|',
  '}',
  '^',
  '~',
  '\u00a9',
  '\u00ae',
  '\u2109',
  '\u2116',
  '\u2126',
  '\u212e',
  '\u2122',
  '\u2206',
  '\u2713',
  '\u2714',
  '\u2717',
  '\u2718',
  '\u2715',
  '\u2611',
  '\u2612',
  '\u25cf',
  '\u25aa',
  '\u25ab',
  '\u25fc',
  '\u25b6',
  '\u25c0',
  '\u2b06',
  '\u00a4',
  '\u00a6',
  '\u00a7',
  '\u00a8',
  '\u00aa',
  '\u00ab',
  '\u00ac',
  '\u00af',
  '\u00b0',
  '\u00b2',
  '\u00b3',
  '\u00b4',
  '\u00b5',
  '\u00b6',
  '\u00b8',
  '\u00b9',
  '\u00ba',
  '\u00bb',
  '\u00bc',
  '\u00bd',
  '\u00be',
  '\u00bf',
  '\u00d7',
  '\u2010',
  '\u2011',
  '\u2012',
  '\u2014',
  '\u2015',
  '\u2016',
  '\u2017',
  '\u2018',
  '\u2019',
  '\u201a',
  '\u201b',
  '\u201c',
  '\u201d',
  '\u201e',
  '\u201f',
  '\u2020',
  '\u2021',
  '\u2023',
  '\u2024',
  '\u2026',
  '\u2027',
  '\u2030',
  '\u2034',
  '\u2035',
  '\u2036',
  '\u2037',
  '\u2038',
  '\u2039',
  '\u203a',
  '\u203b',
  '\u203c',
  '\u203d',
  '\u203e',
  '\u2212',
  '\u20a4',
  '\u20a1',
  '\u20b9',
  '\u20bd',
  '\u20b4',
  '\u20bf',
  '\u00a2',
  '\u20ac',
  '\u00a3',
  '\u00a5',
  '\u2160',
  '\u2161',
  '\u2162',
  '\u2163',
  '\u2164',
  '\u2165',
  '\u2166',
  '\u2167',
  '\u2168',
  '\u2169',
  '\u216a',
  '\u216b',
  '\u2170',
  '\u2171',
  '\u2172',
  '\u2173',
  '\u2174',
  '\u2175',
  '\u2176',
  '\u2177',
  '\u2178',
  '\u2179',
  '\u217a',
  '\u217b',
  '\u2780',
  '\u2781',
  '\u2782',
  '\u2783',
  '\u2784',
  '\u2785',
  '\u2786',
  '\u2787',
  '\u2788',
  '\u2789',
  '\u278a',
  '\u278b',
  '\u278c',
  '\u278d',
  '\u278e',
  '\u278f',
  '\u2790',
  '\u2791',
  '\u2792',
  '\u2793',
  '\u2776',
  '\u2777',
  '\u2778',
  '\u2779',
  '\u277a',
  '\u277b',
  '\u277c',
  '\u277d',
  '\u277e',
  '\u277f',
  '\u2460',
  '\u2461',
  '\u2462',
  '\u2463',
  '\u2464',
  '\u2465',
  '\u2466',
  '\u2467',
  '\u2468',
  '\u2469',
  '\u2191',
  '\u2192',
  '\u2193',
  '\u2195',
  '\u2190',
  '\u2194',
  '\u21d2',
  '\u21d0',
  '\u21d4',
  '\u2200',
  '\u2203',
  '\u2204',
  '\u2234',
  '\u2235',
  '\u221d',
  '\u221e',
  '\u2229',
  '\u222a',
  '\u2202',
  '\u222b',
  '\u222c',
  '\u222d',
  '\u222e',
  '\u222f',
  '\u2230',
  '\u2211',
  '\u220f',
  '\u221a',
  '\u221b',
  '\u221c',
  '\u2231',
  '\u2232',
  '\u2233',
  '\u2236',
  '\u2237',
  '\u223c',
  '\u2216',
  '\u2217',
  '\u2248',
  '\u2260',
  '\u2261',
  '\u2264',
  '\u2265',
  '\u2282',
  '\u2283',
  '\u22a5',
  '\u22be',
  '\u22bf',
  '\u25a1',
  '\u2225',
  '\u220b',
  '\u0192',
  '\u2032',
  '\u2033',
  '\u00c0',
  '\u00c1',
  '\u00c2',
  '\u00c3',
  '\u00c4',
  '\u00c5',
  '\u00c6',
  '\u00c7',
  '\u00c8',
  '\u00c9',
  '\u00ca',
  '\u00cb',
  '\u00cc',
  '\u00cd',
  '\u00ce',
  '\u00cf',
  '\u00d0',
  '\u00d1',
  '\u00d2',
  '\u00d3',
  '\u00d4',
  '\u00d5',
  '\u00d6',
  '\u00d8',
  '\u00d9',
  '\u00da',
  '\u00db',
  '\u00dc',
  '\u00dd',
  '\u00de',
  '\u00e0',
  '\u00e1',
  '\u00e2',
  '\u00e3',
  '\u00e4',
  '\u00e5',
  '\u00e6',
  '\u00e7',
  '\u00e8',
  '\u00e9',
  '\u00ea',
  '\u00eb',
  '\u00ec',
  '\u00ed',
  '\u00ee',
  '\u00ef',
  '\u00f0',
  '\u00f1',
  '\u00f2',
  '\u00f3',
  '\u00f4',
  '\u00f5',
  '\u00f6',
  '\u00f8',
  '\u00f9',
  '\u00fa',
  '\u00fb',
  '\u00fc',
  '\u00fd',
  '\u00fe',
  '\u00ff',
  '\u0391',
  '\u0392',
  '\u0393',
  '\u0394',
  '\u0395',
  '\u0396',
  '\u0397',
  '\u0398',
  '\u0399',
  '\u039a',
  '\u039b',
  '\u039c',
  '\u039d',
  '\u039e',
  '\u039f',
  '\u03a0',
  '\u03a1',
  '\u03a3',
  '\u03a4',
  '\u03a5',
  '\u03a6',
  '\u03a7',
  '\u03a8',
  '\u03a9',
  '\u03b1',
  '\u03b2',
  '\u03b3',
  '\u03b4',
  '\u03b5',
  '\u03b6',
  '\u03b7',
  '\u03b8',
  '\u03b9',
  '\u03ba',
  '\u03bb',
  '\u03bc',
  '\u03bd',
  '\u03be',
  '\u03bf',
  '\u03c0',
  '\u03c1',
  '\u03c3',
  '\u03c2',
  '\u03c4',
  '\u03c5',
  '\u03c6',
  '\u03c7',
  '\u03c8',
  '\u03c9',
  '\u212b',
  '\u210f',
  '\u2300',
  '\u237a',
  '\u2375',
  '\ud835\udc62',
  '\ud835\udf13',
  '\u0966',
  '\u2025',
  '\ufe3d',
  '\ufe65',
  '\u2022',
  '\u00f7',
  '\u2215',
  '\u2219',
  '\u22c5',
  '\u00b7',
  '\u00b1',
  '\u2213',
  '\u221f',
  '\u2220',
  '\u2221',
  '\u2222',
  '\u2127',
  '\u263a',
  ' ',
];
const hf = (repo: string, rev: string, sha256: string): HfModel => ({ repo, rev, file: 'inference.onnx', sha256 });
export const PPOCR_MODELS: { det: HfModel; rec: HfModel } = {
  det: hf(
    'PaddlePaddle/PP-OCRv5_mobile_det_onnx',
    'e6f4fa85f00e168c862bc462aebca69eef9b3d3d',
    'a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d',
  ),
  rec: hf(
    'PaddlePaddle/latin_PP-OCRv5_mobile_rec_onnx',
    '89d3a50e2c27e2e7cceeab0e944c25c807d5db4f',
    '7888113072263cb471b93f66dd5e2ad70548dc526fa1ace760d0d973dd121498',
  ),
};
export interface OcrImage {
  data: Uint8ClampedArray | Uint8Array;
  width: number;
  height: number;
}
export interface OcrWord {
  text: string;
  score: number;
  box: [number, number, number, number];
}
export type OcrFrame = { width: number; height: number; x: number; y: number };
export interface OcrRuntime {
  InferenceSession: { create(model: Uint8Array, options?: object): Promise<OcrSession> };
  Tensor: new (type: 'float32', data: Float32Array, dims: number[]) => unknown;
}
export interface OcrSession {
  readonly inputNames: readonly string[];
  run(feeds: Record<string, unknown>): Promise<Record<string, { data: unknown; dims: readonly number[] }>>;
}
export interface OcrModels {
  rt: OcrRuntime;
  det: OcrSession;
  rec: OcrSession;
}
export const PPOCR_LIMITS = {
  DET_SIDE: 640,
  DET_UPSCALE: 2,
  DET_THRESH: 0.3,
  BOX_THRESH: 0.6,
  UNCLIP: 1.6,
  MAX_LINES: 8,
  REC_H: 48,
  REC_MAX_W: 960,
  REC_PAD_Y: 0.2,
};
export type OcrLimits = typeof PPOCR_LIMITS;
export const PPOCR_CACHE = 'ar-models-v1';
const clamp = (v: number, hi: number) => Math.min(hi, Math.max(0, v));
const keys = (t: number, u = Math.abs(t)) =>
  u <= 1 ? 1.25 * u ** 3 - 2.25 * u ** 2 + 1 : u < 2 ? -0.75 * u ** 3 + 3.75 * u ** 2 - 6 * u + 3 : 0;
export const mkSession = (rt: OcrRuntime, bytes: ArrayBuffer) =>
  rt.InferenceSession.create(new Uint8Array(bytes), { executionProviders: ['wasm'], graphOptimizationLevel: 'all' });
export function resizeRegion(
  img: OcrImage,
  x: number,
  y: number,
  w: number,
  h: number,
  outW: number,
  outH: number,
): OcrImage {
  const out = new Uint8ClampedArray(outW * outH * 4),
    sx = w / outW,
    sy = h / outH,
    { width: W, height: H, data: d } = img,
    acc = [0, 0, 0, 0];
  const cubic = sx < 1 && sy < 1,
    kx = Math.max(1, Math.ceil(sx - 1e-9)),
    ky = Math.max(1, Math.ceil(sy - 1e-9)),
    wx = new Float64Array(4),
    wy = new Float64Array(4);
  for (let oy = 0; oy < outH; oy++) {
    const fy0 = y + (oy + 0.5) * sy - 0.5,
      cy0 = Math.floor(fy0);
    if (cubic) for (let j = 0; j < 4; j++) wy[j] = keys(fy0 - (cy0 - 1 + j));
    for (let ox = 0; ox < outW; ox++) {
      acc.fill(0);
      if (cubic) {
        const fx0 = x + (ox + 0.5) * sx - 0.5,
          cx0 = Math.floor(fx0);
        for (let i = 0; i < 4; i++) wx[i] = keys(fx0 - (cx0 - 1 + i));
        for (let j = 0; j < 4; j++)
          for (let i = 0; i < 4; i++) {
            const p = (clamp(cy0 - 1 + j, H - 1) * W + clamp(cx0 - 1 + i, W - 1)) * 4,
              wgt = wx[i] * wy[j];
            for (let k = 0; k < 4; k++) acc[k] += d[p + k] * wgt;
          }
      } else
        for (let j = 0; j < ky; j++)
          for (let i = 0; i < kx; i++) {
            const fx = clamp(x + (ox + (i + 0.5) / kx) * sx - 0.5, W - 1),
              fy = clamp(y + (oy + (j + 0.5) / ky) * sy - 0.5, H - 1);
            const x0 = Math.floor(fx),
              x1 = Math.min(W - 1, x0 + 1),
              tx = fx - x0,
              y0 = Math.floor(fy),
              y1 = Math.min(H - 1, y0 + 1),
              ty = fy - y0;
            const a = (y0 * W + x0) * 4,
              b = (y0 * W + x1) * 4,
              c = (y1 * W + x0) * 4,
              e = (y1 * W + x1) * 4;
            for (let k = 0; k < 4; k++)
              acc[k] +=
                ((d[a + k] * (1 - tx) + d[b + k] * tx) * (1 - ty) + (d[c + k] * (1 - tx) + d[e + k] * tx) * ty) /
                (kx * ky);
          }
      for (let k = 0; k < 4; k++) out[(oy * outW + ox) * 4 + k] = acc[k];
    }
  }
  return { data: out, width: outW, height: outH };
}
function bgrPlanar(r: OcrImage, outW: number, mean: readonly number[], std: readonly number[]) {
  const n = outW * r.height,
    out = new Float32Array(3 * n);
  for (let y = 0; y < r.height; y++)
    for (let x = 0; x < r.width; x++)
      for (let ch = 0; ch < 3; ch++)
        out[ch * n + y * outW + x] = (r.data[(y * r.width + x) * 4 + (2 - ch)] / 255 - mean[ch]) / std[ch];
  return out;
}
export function detInput(
  img: OcrImage,
  L: OcrLimits = PPOCR_LIMITS,
): { data: Float32Array; width: number; height: number } {
  const sc = Math.min(L.DET_UPSCALE, L.DET_SIDE / Math.max(img.width, img.height));
  const width = Math.max(32, Math.round((img.width * sc) / 32) * 32),
    height = Math.max(32, Math.round((img.height * sc) / 32) * 32);
  return {
    data: bgrPlanar(
      resizeRegion(img, 0, 0, img.width, img.height, width, height),
      width,
      [0.485, 0.456, 0.406],
      [0.229, 0.224, 0.225],
    ),
    width,
    height,
  };
}
export function recInput(
  img: OcrImage,
  x = 0,
  y = 0,
  lw = img.width,
  lh = img.height,
  L: OcrLimits = PPOCR_LIMITS,
): { data: Float32Array; width: number } {
  const w = Math.min(L.REC_MAX_W, Math.max(16, Math.ceil((L.REC_H * lw) / Math.max(1, lh)))),
    width = Math.max(320, w);
  return {
    data: bgrPlanar(resizeRegion(img, x, y, lw, lh, w, L.REC_H), width, [0.5, 0.5, 0.5], [0.5, 0.5, 0.5]),
    width,
  };
}
export function dbBoxes(
  prob: Float32Array,
  width: number,
  height: number,
  L: OcrLimits = PPOCR_LIMITS,
): [number, number, number, number][] {
  const on = new Uint8Array(width * height),
    stack: number[] = [],
    out: { box: [number, number, number, number]; area: number }[] = [];
  const push = (q: number) => {
    if (q < 0 || !on[q]) return;
    on[q] = 0;
    stack.push(q);
  };
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++)
      if (prob[y * width + x] > L.DET_THRESH)
        for (let dy = 0; dy < 2 && y + dy < height; dy++)
          for (let dx = 0; dx < 2 && x + dx < width; dx++) on[(y + dy) * width + x + dx] = 1;
  for (let start = 0; start < prob.length; start++) {
    if (!on[start]) continue;
    let x0 = width,
      y0 = height,
      x1 = -1,
      y1 = -1,
      sum = 0,
      count = 0;
    push(start);
    while (stack.length) {
      const p = stack.pop()!,
        px = p % width,
        py = (p - px) / width;
      if (prob[p] > L.DET_THRESH) [sum, count] = [sum + prob[p], count + 1];
      [x0, y0, x1, y1] = [Math.min(x0, px), Math.min(y0, py), Math.max(x1, px), Math.max(y1, py)];
      for (const q of [
        px > 0 ? p - 1 : -1,
        px < width - 1 ? p + 1 : -1,
        py > 0 ? p - width : -1,
        py < height - 1 ? p + width : -1,
      ])
        push(q);
    }
    if (count < 6 || sum / count < L.BOX_THRESH) continue;
    const w = x1 - x0 + 1,
      h = y1 - y0 + 1,
      g = (w * h * L.UNCLIP) / (2 * (w + h));
    out.push({
      box: [
        Math.max(0, (x0 - g) / width),
        Math.max(0, (y0 - g) / height),
        Math.min(1, (x1 + 1 + g) / width),
        Math.min(1, (y1 + 1 + g) / height),
      ],
      area: w * h,
    });
  }
  return out.sort((a, b) => b.area - a.area).map((o) => o.box);
}
export function ctcDecode(
  probs: ArrayLike<number>,
  steps: number,
  classes: number,
  chars: readonly string[] = PPOCR_LATIN_CHARS,
) {
  let text = '',
    sum = 0,
    kept = 0,
    prev = -1;
  for (let t = 0; t < steps; t++) {
    let best = 0,
      p = -Infinity;
    for (let c = 0; c < classes; c++) if (probs[t * classes + c] > p) [p, best] = [probs[t * classes + c], c];
    if (best !== 0 && best !== prev) [text, sum, kept] = [text + (chars[best] ?? ''), sum + p, kept + 1];
    prev = best;
  }
  return { text: text.trim(), score: kept ? sum / kept : 0 };
}
const running = new WeakMap<OcrModels, Promise<unknown>>();
const runNet = async (rt: OcrRuntime, s: OcrSession, data: Float32Array, dims: number[]) =>
  Object.values(await s.run({ [s.inputNames[0]]: new rt.Tensor('float32', data, dims) }))[0];
export function readRegion(
  m: OcrModels,
  img: OcrImage,
  frame: OcrFrame = { width: img.width, height: img.height, x: 0, y: 0 },
  limits?: Partial<OcrLimits>,
): Promise<OcrWord[]> {
  const L = limits ? { ...PPOCR_LIMITS, ...limits } : PPOCR_LIMITS;
  const mine = (running.get(m) || Promise.resolve()).then(async () => {
    const det = detInput(img, L),
      pm = await runNet(m.rt, m.det, det.data, [1, 3, det.height, det.width]),
      words: OcrWord[] = [];
    for (const [bx0, by0, bx1, by1] of dbBoxes(pm.data as Float32Array, det.width, det.height, L).slice(
      0,
      L.MAX_LINES,
    )) {
      const pad = (by1 - by0) * L.REC_PAD_Y,
        y = Math.max(0, by0 - pad) * img.height,
        x = bx0 * img.width,
        w = (bx1 - bx0) * img.width,
        h = Math.min(1, by1 + pad) * img.height - y;
      if (w < 5 || h < 5) continue;
      const rec = recInput(img, x, y, w, h, L),
        r = await runNet(m.rt, m.rec, rec.data, [1, 3, L.REC_H, rec.width]);
      const { text, score } = ctcDecode(r.data as Float32Array, r.dims[1], r.dims[2]);
      if (text)
        words.push({
          text,
          score,
          box: [(frame.x + x) / frame.width, (frame.y + y) / frame.height, w / frame.width, h / frame.height],
        });
    }
    return words;
  });
  running.set(
    m,
    mine.catch(() => {}),
  );
  return mine;
}
const mapPair = <T, R>(p: { det: T; rec: T }, fn: (x: T) => Promise<R>) =>
  Promise.all([fn(p.det), fn(p.rec)]).then(([det, rec]) => ({ det, rec }));
export const fetchModels = (
  fetchBytes?: (url: string) => Promise<ArrayBuffer>,
  cache: ModelCache | null = null,
  base: string | undefined = pageBase(),
) =>
  mapPair(PPOCR_MODELS, (m) =>
    modelBytes(
      { url: base ? new URL(hfFile(m), base).href : hfFile(m), sha256: m.sha256, old: hfOldKey(m) },
      cache,
      fetchBytes,
    ),
  );
export const openModels = (rt: OcrRuntime, bytes: { det: ArrayBuffer; rec: ArrayBuffer }): Promise<OcrModels> =>
  mapPair(bytes, (b) => mkSession(rt, b)).then((m) => ({ rt, ...m }));
export const loadModels = async (
  rt: OcrRuntime,
  fetchBytes?: (url: string) => Promise<ArrayBuffer>,
  cache: ModelCache | null = null,
  base: string | undefined = pageBase(),
): Promise<OcrModels> => openModels(rt, await fetchModels(fetchBytes, cache, base));

const YOLOX_REL = 'https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/';
export type YoloxModel = 'nano' | 'tiny_int8';
export interface YoloxBox {
  box: [number, number, number, number];
  score: number;
  cls: string;
}
export const YOLOX_SIDE = 416,
  YOLOX_CLASSES: Record<number, string> = { 5: 'bus', 6: 'train' },
  YOLOX_MODELS = {
    nano: {
      url: YOLOX_REL + 'yolox_nano.onnx',
      file: 'models/yolox/yolox_nano.onnx',
      sha256: 'c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d',
    },
    tiny: {
      url: YOLOX_REL + 'yolox_tiny.onnx',
      sha256: '427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7',
    },
    tiny_int8: {
      file: 'models/yolox/yolox_tiny_int8.onnx',
      sha256: '133f59eee2aff39d5e0cf7e19438d4c677fb64392ce7141b6afdb085db4cafaf',
    },
  };
export function yoloxInput(img: OcrImage): { data: Float32Array; r: number } {
  const S = YOLOX_SIDE,
    r = Math.min(S / img.width, S / img.height),
    w = Math.round(img.width * r),
    h = Math.round(img.height * r),
    n = S * S;
  const data = new Float32Array(3 * n).fill(114),
    sx = img.width / w,
    sy = img.height / h;
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const y0 = Math.floor(y * sy),
        y1 = Math.max(y0 + 1, Math.floor((y + 1) * sy)),
        x0 = Math.floor(x * sx),
        x1 = Math.max(x0 + 1, Math.floor((x + 1) * sx));
      const area = (y1 - y0) * (x1 - x0),
        rgb = [0, 0, 0];
      for (let yy = y0; yy < y1; yy++)
        for (let xx = x0; xx < x1; xx++)
          for (let ch = 0; ch < 3; ch++) rgb[ch] += img.data[(yy * img.width + xx) * 4 + (2 - ch)];
      for (let ch = 0; ch < 3; ch++) data[ch * n + y * S + x] = rgb[ch] / area;
    }
  return { data, r };
}
export function yoloxTensor(rgba: ArrayLike<number>): Float32Array {
  const n = YOLOX_SIDE * YOLOX_SIDE,
    out = new Float32Array(3 * n);
  for (let i = 0; i < n; i++) for (let ch = 0; ch < 3; ch++) out[ch * n + i] = rgba[i * 4 + (2 - ch)];
  return out;
}
export function yoloxDecode(
  raw: ArrayLike<number>,
  r: number,
  width: number,
  height: number,
  min = 0.3,
  max = 6,
): YoloxBox[] {
  const found: YoloxBox[] = [],
    kept: YoloxBox[] = [];
  for (let k = 0, s = 8; s <= 32; s *= 2)
    for (let g = YOLOX_SIDE / s, gy = 0; gy < g; gy++)
      for (let gx = 0; gx < g; gx++, k++) {
        const o = k * 85,
          obj = raw[o + 4];
        if (obj < min) continue;
        let c = 0;
        for (let q = 1; q < 80; q++) if (raw[o + 5 + q] > raw[o + 5 + c]) c = q;
        const score = obj * raw[o + 5 + c];
        if (!(c in YOLOX_CLASSES) || score < min) continue;
        const cx = (raw[o] + gx) * s,
          cy = (raw[o + 1] + gy) * s,
          hw = (Math.exp(raw[o + 2]) * s) / 2,
          hh = (Math.exp(raw[o + 3]) * s) / 2;
        const x0 = Math.max(0, (cx - hw) / r),
          y0 = Math.max(0, (cy - hh) / r),
          x1 = Math.min(width, (cx + hw) / r),
          y1 = Math.min(height, (cy + hh) / r);
        if (x1 > x0 && y1 > y0)
          found.push({
            box: [x0 / width, y0 / height, (x1 - x0) / width, (y1 - y0) / height],
            score,
            cls: YOLOX_CLASSES[c],
          });
      }
  for (const f of found.sort((a, b) => b.score - a.score))
    if (
      kept.every(({ box: a }) => {
        const b = f.box,
          ix = Math.max(0, Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0])),
          iy = Math.max(0, Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]));
        return (ix * iy) / (a[2] * a[3] + b[2] * b[3] - ix * iy) < 0.45;
      }) &&
      kept.push(f) === max
    )
      break;
  return kept;
}
export async function checkYolox(bytes: ArrayBuffer, which: YoloxModel): Promise<void> {
  const sum = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))]
    .map((x) => x.toString(16).padStart(2, '0'))
    .join('');
  if (sum !== YOLOX_MODELS[which].sha256)
    throw new Error(`yolox_${which}.onnx: SHA-256 ${sum}, expected ${YOLOX_MODELS[which].sha256}`);
}
const runYolox = async (
  rt: OcrRuntime,
  s: OcrSession,
  { data, r }: { data: Float32Array; r: number },
  w: number,
  h: number,
  min: number,
) => yoloxDecode((await runNet(rt, s, data, [1, 3, YOLOX_SIDE, YOLOX_SIDE])).data as Float32Array, r, w, h, min);
export const yoloxDetectLetterboxed = (
  rt: OcrRuntime,
  s: OcrSession,
  rgba: ArrayLike<number>,
  r: number,
  width: number,
  height: number,
  min = 0.3,
) => runYolox(rt, s, { data: yoloxTensor(rgba), r }, width, height, min);
export const yoloxDetect = (rt: OcrRuntime, s: OcrSession, img: OcrImage, min = 0.3) =>
  runYolox(rt, s, yoloxInput(img), img.width, img.height, min);

const presented = new WeakMap<object, number>();
export function pictureTime(source: unknown, now = Date.now()): number {
  const v = source as {
    requestVideoFrameCallback?: (cb: (now: number, meta: { presentationTime?: number }) => void) => number;
  } | null;
  if (typeof v?.requestVideoFrameCallback !== 'function') return now;
  if (presented.has(v)) return presented.get(v) || now;
  presented.set(v, 0);
  const next = () =>
    v.requestVideoFrameCallback!((t, m) => {
      presented.set(
        v,
        Date.now() - Math.max(0, performance.now() - (typeof m.presentationTime === 'number' ? m.presentationTime : t)),
      );
      next();
    });
  next();
  return now;
}
