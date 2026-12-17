// Scan: locate stops via GPS/compass, PP-OCR sign reading, and DINOv2 reference photo fingerprints.
import { pictureTime } from './pictime.ts';
import { developerMode, lateMark, mk as $, serviceUnavailable } from './dom.ts';
import { hfFile, hfOldKey, modelBytes as checkedModel, ortDist, platformKey } from './util.ts';
import type { OcrLimits, OcrRuntime, OcrWord } from './ppocr.ts';
import { openOcrReader, type OcrReader } from './ppocr-reader.ts';
import { bearingDeg, boxAround, distM, localFrame, M_PER_DEG } from './geo.ts';
import type { KANTE_BOARD, BoardDeparture } from './engine-departures.ts';
import type { SIGNLOC } from './signloc.ts';
import type { LineLike } from './app/journey-steps.ts';
import type { KanteAsk, KanteError, KanteFailure } from './engine.ts';
import { DueState, wordOf, type DueRequestSchema, type DueResponse } from './kante-api.ts';
import { swissHm } from './swiss-time.ts';
import { cameraNow, onCompass } from './compass.ts';

export type StopVisionMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
export interface StopVisionEdge { ref: string; key: string; ll: LngLat; bearing?: number | null }
export interface StopVisionStop { name: string; mode: StopVisionMode; edges: StopVisionEdge[] }
export interface StopVisionPosition { ll: LngLat; acc: number; age: number }
export interface StopVisionHooks {
  PLATFORMS: { get(uic: string): StopVisionStop | undefined; [Symbol.iterator](): Iterator<[string, StopVisionStop]> };
  position(): StopVisionPosition | null; openStop(uic: string, edge: number | null): void; toast(text: string): void;
  badge?(line: LineLike): HTMLElement; opener?: HTMLElement | null; onClose?(): void; route?(): StopVisionRoute | null;
  due?(req: KanteAsk<typeof DueRequestSchema>): Promise<DueResponse | null>; board?: typeof KANTE_BOARD; signs?(): typeof SIGNLOC | null;
  ar?: boolean; camera?(): Promise<MediaStream>; reader?(): Promise<OcrReader | null>;
}
export interface StopVisionRoute { uic: string; name: string; edge: number | null; exact: boolean; line: string; to?: string; time?: string; live?: StopVisionRouteLive }
export interface StopVisionRouteLive {
  key: string; at: number; found: boolean; edge?: number | null; exact?: boolean;
  state?: 'approaching' | 'at-stop' | 'departed'; etaS?: number | null; delayS?: number | null;
}
export interface ScanBox { x0: number; y0: number; x1: number; y1: number }
export interface ScanWord { text: string; n: string; toks: string[]; box: ScanBox; h: number; block: number; line: number; conf: number }
export interface ScanWordsDetail { words: Array<{ text: string; box: ScanBox; conf: number }>; width: number; height: number; tap: boolean; capturedAt: number }
export interface ScanLayout { words: ScanWord[]; lines: ScanWord[][]; medianH: number; maxH: number; confident: number }
export interface ScanNameHit { c: StopVisionCandidate; best: number; what: string; box?: ScanBox; h: number }
export interface ScanHighlight { box: ScanBox; name?: ScanBox | null; label: string; at: number; h0: number | null; ok?: boolean; warn?: boolean; uic?: string }
export interface ScanConflict { c: StopVisionCandidate; what: string; dist: number; at: number }
export interface ScanSide { mine: number; other: number; conf: number; across: number; near: number }
export interface ScanStand { i: number | null; other?: number | null; why?: string; maybe?: boolean; unsure?: boolean; pair?: [number, number] }
export interface StopVisionCandidate {
  uic: string; st: StopVisionStop; dist: number; nearEdge: number; variants: string[];
  ahead?: boolean | null; aheadEdge?: number; geo?: number; geoTop?: boolean; score?: number;
}
export interface StopVisionPhoto {
  src: StopImagesSource; prov: StopImagesProvenance; edge: number | null; head: number | null;
  ref: string; credit: string; licence: string; thumb: string | null; page: string; emb: { v: Int8Array; n: number };
}
export interface StopVisionDeparture { time: number; delay: number; line: string; cat: string; to: string; edge: number | null; edges: number[]; raw: BoardDeparture }
export interface StopVisionEvidence {
  ocr?: number; ocrAt?: number; ocrWhat?: string; ocrUnique?: boolean; ocrStrong?: boolean;
  edgeOcr?: number; edgeOcrAt?: number; edgeDest?: number | null; edgeDestAt?: number; destWhat?: string; edgeDestWeak?: boolean;
  lines?: number; linesAt?: number; signBox?: ScanBox | null; nameBox?: ScanBox | null;
  vis?: number; visRef?: StopVisionPhoto; visRel?: number; visAt?: number; visStreak?: number;
  departures?: StopVisionDeparture[] | null; depBusy?: boolean; depFailed?: boolean; depWhy?: KanteFailure | null; depAt?: number; depOkAt?: number;
}
export interface StopVisionEdgeGuess { i: number; why: string; maybe?: boolean }
export interface StopVisionTile { s: Record<string, StopImagesPhoto[]>; d: Record<string, StopImagesLines[]>; refs: Map<string, StopVisionPhoto[]>; at: number; pack?: string }
export interface StopVisionBenchResult {
  ocrLoadMs: number; modelLoadMs: number; engine: '-' | 'worker' | 'page'; ocrEngine: '-' | 'worker' | 'page';
  text?: string; photoMs: { p50: number; p95: number }; ocrMs: { p50: number; p95: number };
}
export interface StopVisionDebug {
  evidence: Map<string, StopVisionEvidence>; candidates(): StopVisionCandidate[]; tiles: Map<string, StopVisionTile>;
  matchIn(tokens: string[], variant: string): number; nameVariants(name: string): string[]; norm(s: string | null | undefined): string; distinctive(variant: string): boolean;
  useText(text: string, wasTap: boolean): Promise<void>; setApp(hooks: StopVisionHooks): void; recognised(c: StopVisionCandidate): 'sign' | 'photo' | null;
  findCandidates(): void; score(): void; edgeOf(c: StopVisionCandidate): StopVisionEdgeGuess | null;
}
export interface Region { x: number; y: number; w: number; h: number }
export const SIGN_LIMITS: Partial<OcrLimits> = { DET_SIDE: 1280, MAX_LINES: 30, REC_PAD_Y: 0 };

const READ_MAX = 1920, INPUT = 224, MEAN = [0.485, 0.456, 0.406], STD = [0.229, 0.224, 0.225];
const IDENTITY: Partial<Record<StopImagesProvenance, number>> = { wd: 1, cat: 1, osm: 1 };
const VIS_MIN = 0.6, VIS_MARGIN = 0.05, VIS_FRAMES = 3, TO_RAD = Math.PI / 180;
type LoadState = 'idle' | 'loading' | 'ready' | 'failed';
type Frame = (HTMLVideoElement | HTMLImageElement) & { videoWidth?: number; videoHeight?: number; naturalWidth?: number; naturalHeight?: number };
type ScanUI = {
  root: HTMLElement; video: HTMLVideoElement; still: HTMLImageElement; ar: HTMLDivElement;
  ring: HTMLDivElement; status: HTMLDivElement; sheet: HTMLDivElement; debug: HTMLPreElement;
  tags: Map<string, HTMLDivElement>; shownKey: string; hl: SVGSVGElement; hlLabel: HTMLDivElement;
};
type ScanPca = { k: number; mean: Float32Array; w: Int8Array; scale: Float32Array };
type EmbedReply = { type: 'emb'; id: number; v: Float32Array; ms: number };
type ModelReply = { type: 'ready' } | EmbedReply | { type: 'error'; id?: number; message: string };

const freshState = () => ({
  candidates: [] as StopVisionCandidate[], candidatesBy: '', prevTop: null as StopVisionCandidate | null,
  highlight: null as ScanHighlight | null, conflict: null as ScanConflict | null, routeLive: null as StopVisionRouteLive | null, routeLiveBusy: false,
  stillImage: null as string | null, stillFrames: 0, stillReads: 0, noCamera: false, camAsking: false,
  camState: 'starting' as 'starting' | 'live' | 'paused' | 'failed', tapRead: null as { x: number; y: number } | null, nameIndex: null as StopVisionCandidate[] | null,
});
let S = freshState(), app: StopVisionHooks | null = null, ui: ScanUI | null = null, stream: MediaStream | null = null, running = false;
let heading: number | null = null, headingAcc = 30, headingAt = 0, compassFrom = 0, stopCompass: (() => void) | null = null;
let modelState: LoadState = 'idle', ocr: OcrReader | null = null, ocrOwn = false, ocrState: LoadState = 'idle', ocrFailedAt = 0;
let lastOcr = 0, lastVis = 0, lastCand = 0, lastStatus = 0, sourceGen = 0, session = 0, embedId = 0;
let camWatch: ReturnType<typeof setInterval> | null = null, ocrAbort = new AbortController(), workCanvas: HTMLCanvasElement | null = null;
let index: StopImagesIndex | null = null, packs = new Set<string>(), worker: Worker | null = null, workerUrl: string | null = null;
let mainSession: OrtSession | null = null, pcaData: ScanPca | null = null, scanOpener: HTMLElement | null = null, scanMadeInert: HTMLElement[] = [];
const evidence = new Map<string, StopVisionEvidence>(), tiles = new Map<string, StopVisionTile>(), tileBytes = new Map<string, number>();
const pending = new Map<number, (err: Error | null, res?: EmbedReply) => void>();
const stats = {
  frames: [] as number[], ocr: [] as number[], photo: [] as number[],
  engine: '-' as StopVisionBenchResult['engine'], modelLoadMs: 0, ocrLoadMs: 0,
  ocrWhere: '-' as OcrReader['where'] | '-', longFrames: 0,
};

// ---------------------------------------------------------------- helpers
const angleDiff = (a: number, b: number) => Math.abs(((a - b + 540) % 360) - 180);
const fresh = (at: number | undefined, ms: number) => !!at && (!!S.stillImage || Date.now() - at < ms);
const norm = (s: string | null | undefined) => String(s || '').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
const shortName = (s: string | null | undefined) => String(s || '').split(',').pop()!.trim();
const evOf = (uic: string) => evidence.get(uic) || {};
const setEv = (uic: string, patch: Partial<StopVisionEvidence>) => evidence.set(uic, Object.assign(evOf(uic), patch)).get(uic)!;
const arRoute = () => (app?.ar ? (app.route?.() ?? null) : undefined);
const routeKey = (r: StopVisionRoute) => `${r.uic}|${r.line}|${r.time}`;
const hasConflict = () => !!(S.conflict && fresh(S.conflict.at, 15000));
const candRadius = (acc: number) => Math.min(600, Math.max(150, 3 * acc + 60));
const depDue = (ev: StopVisionEvidence) => !ev.depBusy && (!ev.depAt || Date.now() - ev.depAt > 60000);
const cap = (t: string) => t.charAt(0).toUpperCase() + t.slice(1);
const headingOk = () => heading != null && Date.now() - headingAt < 3000;
const b64buf = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0)).buffer;
function lev(a: string, b: string) {
  if (a === b) return 0;
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    for (let j = 1; j <= b.length; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + Number(a[i - 1] !== b[j - 1]));
    prev = cur;
  }
  return prev[b.length];
}
const ratio = (a: string, b: string) => 1 - lev(a, b) / Math.max(a.length, b.length, 1);
const loadScript = (src: string) => new Promise<Event>((resolve, reject) =>
  document.head.appendChild(Object.assign(document.createElement('script'), { src, async: true, onload: resolve, onerror: () => reject(new Error('could not load ' + src)) })));
async function ensureOrt(threads?: number) {
  if (!window.ort) await loadScript(ortDist() + 'ort.wasm.min.js');
  window.ort!.env.wasm.wasmPaths = ortDist();
  if (threads != null) window.ort!.env.wasm.numThreads = threads;
  return window.ort!;
}
const GENERIC = new Set(['bahnhof', 'station', 'gare', 'stazione', 'post', 'dorf', 'zentrum', 'centre', 'centro', 'nord', 'sud', 'ost', 'west', 'bhf', 'sbb', 'cff', 'ffs']);
const nameVariants = (name: string) => {
  const p = String(name).split(',').map(norm).filter(Boolean);
  return [...new Set([p.join(' '), ...(p.length > 1 ? [p[p.length - 1]] : [])])].filter((v) => v.replace(/ /g, '').length >= 4);
};
const distinctive = (v: string) => v.split(' ').some((t) => t.length >= 4 && !GENERIC.has(t));
function bestRun<T>(items: T[], variant: string, textOf: (t: T) => string): { score: number; run: T[] } {
  const want = variant.replace(/ /g, ''), k = variant.split(' ').length;
  let score = 0, best: T[] = [];
  for (let n = Math.max(1, k - 1); n <= k + 1; n++) for (let i = 0; i + n <= items.length; i++) {
    const run = items.slice(i, i + n), got = run.map(textOf).join('');
    if (Math.abs(got.length - want.length) > want.length * 0.4) continue;
    const sc = ratio(got, want);
    if (sc > score) [score, best] = [sc, run];
    if (score === 1) return { score, run: best };
  }
  return { score, run: best };
}
const matchIn = (tokens: string[], variant: string) => bestRun(tokens, variant, (t) => t).score;

// ---------------------------------------------------------------- styles + screen
const CSS = `
  .sv {
    position: fixed; inset: 0; z-index: 100; background: #000; color: #fff;
    overflow: hidden; touch-action: manipulation;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Arial, sans-serif;
  }
  .sv video, .sv .sv-still, .sv-ar, .sv-hl { position: absolute; inset: 0; }
  .sv video, .sv .sv-still, .sv-hl { width: 100%; height: 100%; }
  .sv video, .sv .sv-still { object-fit: cover; }
  .sv .sv-still, .sv-file, .sv-status:empty, .sv-debug { display: none; }
  .sv.still .sv-still, .sv.debug .sv-debug { display: block; }
  .sv.still video { visibility: hidden; }
  .sv-top {
    position: absolute; left: 0; right: 0; top: 0; z-index: 4;
    padding: calc(env(safe-area-inset-top) + 12px) 12px 28px;
    display: flex; gap: 10px; align-items: flex-start;
    background: linear-gradient(rgba(0,0,0,.55), transparent);
  }
  .sv-btn, .sv-ic, .sv-ref { flex: none; display: grid; place-items: center; }
  .sv-btn, .sv-close::before, .sv-ic { border-radius: 50%; }
  .sv-btn, .sv-retry, .sv-actions button, .sv-alt button { border: 0; cursor: pointer; }
  .sv-btn {
    width: 44px; height: 44px; background: rgba(28,28,30,.72); color: #fff;
    backdrop-filter: blur(14px); -webkit-backdrop-filter: blur(14px);
  }
  .sv-btn svg { width: 22px; height: 22px; }
  .sv-ic svg { width: 15px; height: 15px; }
  .sv-main .sv-ic svg { width: 24px; height: 24px; }
  .sv-close { position: relative; }
  .sv-close::before { content: ""; position: absolute; inset: -8px; }
  .sv-status {
    flex: 1; min-width: 0; padding-top: 4px; font-size: 13px; line-height: 1.35;
    text-shadow: 0 1px 3px rgba(0,0,0,.6);
  }
  .sv-status b { display: block; font-size: 16px; font-weight: 600; }
  .sv-ar, .sv-ring, .sv-hl, .sv-hl-label, .sv-debug { pointer-events: none; }
  .sv-tag {
    position: absolute; left: 0; top: 0; transform: translate(-50%, -100%);
    display: flex; flex-direction: column; align-items: center;
    transition: opacity .25s ease; will-change: transform;
  }
  .sv-tag > span, .sv-main, .sv-deps li, .sv-photo, .sv-alt button { display: flex; align-items: center; }
  .sv-tag > span {
    gap: 6px; max-width: 44vw; padding: 6px 10px 6px 6px; border-radius: 18px;
    background: rgba(28,28,30,.78); backdrop-filter: blur(12px); -webkit-backdrop-filter: blur(12px);
    font-size: 13px; font-weight: 600; white-space: nowrap;
    box-shadow: 0 2px 10px rgba(0,0,0,.35); border: 1px dashed rgba(255,255,255,.45);
  }
  .sv-tag > span em { font-style: normal; }
  .sv-tag small { font-weight: 500; }
  .sv-tag i { width: 2px; height: 26px; background: rgba(255,255,255,.75); }
  .sv-tag > span em, .sv-main b, .sv-deps .sv-to, .sv-alt button > span:not(.sv-ic) {
    overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
  }
  .sv-tag small, .sv-hint, .sv-main small, a.sv-photo { color: #c7c7cc; }
  .sv-photo, .sv-alt button small, .sv-place li.muted { color: #aeaeb2; }
  .sv-tag.hit > span { background: var(--navy, #344D77); outline: 2px solid #fff; }
  .sv-ic { width: 24px; height: 24px; background: #fff; color: #1c1c1e; }
  .sv-main .sv-ic { width: 40px; height: 40px; }
  .sv-ref {
    min-width: 22px; height: 22px; padding: 0 5px; border-radius: 11px;
    background: #fff; color: #1c1c1e; font-size: 12px; font-weight: 700;
  }
  .sv-ring {
    position: absolute; width: 64px; height: 64px; margin: -32px 0 0 -32px;
    border: 2px solid #fff; border-radius: 12px; opacity: 0; transition: opacity .3s ease;
  }
  .sv-ring.on { opacity: 1; animation: sv-pulse 1s ease infinite; }
  @keyframes sv-pulse { 50% { transform: scale(1.12); } }
  .sv-sheet {
    position: absolute; left: 0; right: 0; bottom: 0;
    padding: 14px 16px calc(env(safe-area-inset-bottom) + 14px);
    max-height: 58vh; overflow-y: auto; border-radius: 22px 22px 0 0;
    background: rgba(28,28,30,.86); backdrop-filter: blur(20px); -webkit-backdrop-filter: blur(20px);
  }
  .sv-hint { margin: 0; font-size: 14px; }
  .sv-retry {
    margin-top: 8px; min-height: 44px; padding: 8px 14px; border-radius: 12px;
    background: rgba(255,255,255,.14); color: inherit; font-size: 14px; font-weight: 600;
  }
  .sv-main { gap: 12px; }
  .sv-main div, .sv-deps .sv-to, .sv-alt button > span:not(.sv-ic) { min-width: 0; flex: 1; }
  .sv-main b { display: block; font-size: 19px; font-weight: 700; }
  .sv-main small { display: block; font-size: 13px; }
  .sv-state {
    display: inline-block; margin-bottom: 8px; padding: 3px 9px; border-radius: 10px;
    font-size: 12px; font-weight: 700; letter-spacing: .02em; text-transform: uppercase;
    background: rgba(255,255,255,.14);
  }
  .sv-state.ok { background: #2f9e5b; }
  .sv-state.warn { background: #b26a00; }
  .sv-why, .sv-deps, .sv-alt, .sv-place { list-style: none; margin: 10px 0 0; padding: 0; }
  .sv-why { display: flex; flex-wrap: wrap; gap: 6px; }
  .sv-why li { padding: 4px 9px; border-radius: 10px; background: rgba(255,255,255,.1); font-size: 12px; color: #e5e5ea; }
  .sv-why li.on { background: rgba(47,158,91,.35); color: #fff; }
  .sv-deps li, .sv-alt li { border-top: 1px solid rgba(255,255,255,.1); }
  .sv-deps li { gap: 8px; padding: 7px 0; font-size: 15px; }
  .sv-deps time {
    flex: none; min-width: calc(44px * var(--tz, 1)); font-weight: 600;
    font-variant-numeric: tabular-nums; white-space: nowrap;
  }
  .sv-deps .sv-line {
    flex: none; min-width: 30px; padding: 2px 6px; border-radius: 6px;
    background: #fff; color: #1c1c1e; font-size: 13px; font-weight: 700; text-align: center;
  }
  .sv-deps .sv-late { color: #ff9fbf; font-size: 13px; font-weight: 600; }
  .sv-actions { display: flex; gap: 8px; margin-top: 12px; }
  .sv-actions button {
    flex: 1; height: 44px; border-radius: 12px; font-size: 15px; font-weight: 600;
    background: var(--navy, #344D77); color: #fff;
  }
  .sv-photo { gap: 10px; margin-top: 12px; font-size: 12px; }
  .sv-photo img { flex: none; width: 56px; height: 42px; object-fit: cover; border-radius: 6px; background: #333; }
  a.sv-photo { min-height: 44px; text-decoration: none; }
  a.sv-photo span { text-decoration: underline; }
  .sv-alt { margin-top: 12px; }
  .sv-alt button {
    gap: 10px; width: 100%; min-height: 48px; padding: 8px 0;
    background: none; color: inherit; font: inherit; font-size: 14px; text-align: left;
  }
  .sv-hl-box { fill: none; stroke: #fff; stroke-width: 3; filter: drop-shadow(0 0 6px rgba(255,255,255,.8)); }
  .sv-hl-box.ok { stroke: #34c759; filter: drop-shadow(0 0 8px rgba(52,199,89,.9)); }
  .sv-hl-box.warn { stroke: #ff9f0a; filter: drop-shadow(0 0 8px rgba(255,159,10,.9)); }
  .sv-hl-label {
    position: absolute; padding: 4px 10px; border-radius: 10px; background: #fff; color: #1c1c1e;
    font-size: 13px; font-weight: 700; white-space: nowrap; box-shadow: 0 2px 8px rgba(0,0,0,.35);
  }
  .sv-hl-label.ok { background: #34c759; color: #fff; }
  .sv-hl-label.warn { background: #ff9f0a; color: #1c1c1e; }
  .sv-place li {
    padding: 8px 10px; margin-top: 6px; border-radius: 10px;
    background: rgba(255,255,255,.08); font-size: 14px; line-height: 1.35;
  }
  .sv-place li.route { background: rgba(74,106,163,.45); }
  .sv-place li.ok { background: rgba(47,158,91,.45); }
  .sv-place li.warn { background: rgba(255,159,10,.32); }
  .sv-debug {
    position: absolute; left: 12px; right: 12px; top: calc(env(safe-area-inset-top) + 64px);
    margin: 0; padding: 8px 10px; border-radius: 10px; background: rgba(0,0,0,.66); color: #9f9;
    font: 11px/1.45 ui-monospace, Menlo, Consolas, monospace; white-space: pre-wrap; overflow-wrap: anywhere;
  }
  @media (prefers-reduced-motion: reduce) {
    .sv-ring.on { animation: none; }
    .sv-ring, .sv-tag { transition: none; }
  }`;

const ICONS: Record<StopVisionMode, string> = {
  train: '<path d="M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4M8.5 13.5h.01M15.5 13.5h.01"/>',
  tram: '<path d="M8 2h8M12 2v3M7 5h10a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2zM5 12h14M9 18l-2 4M15 18l2 4"/>',
  bus: '<path d="M6 3h12a2 2 0 0 1 2 2v11a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zM4 11h16M7 18v3M17 18v3M8 14.5h.01M16 14.5h.01"/>',
  boat: '<path d="M3 17l2 4h14l2-4zM6 17V9h12v8M12 3v6M9 6h6"/>',
  cable: '<path d="M2 4l20 4M12 6v4M7 10h10a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-6a2 2 0 0 1 2-2zM5 15h14"/>',
};
const MODE_WORD = { train: 'Train station', tram: 'Tram stop', bus: 'Bus stop', boat: 'Boat pier', cable: 'Cable car' };
const EDGE_WORD = (mode: StopVisionMode) => (mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay');
const svgMarkup = (d: string, sw = 2.2) =>
  `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="${sw}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
const icon = (mode: StopVisionMode) => Object.assign($('span', 'sv-ic'), { innerHTML: svgMarkup(ICONS[mode] || ICONS.bus) });
function attr<T extends Element>(e: T, map: Record<string, string>) {
  for (const [k, v] of Object.entries(map)) e.setAttribute(k, v);
  return e;
}
function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, ...kids: (Node | string)[]) {
  const n = $(tag, cls);
  n.append(...kids);
  return n;
}
function mkBtn(cls: string | null, onClick: (e: MouseEvent) => void, aria: string | null, ...kids: (Node | string)[]) {
  const b = el('button', cls, ...kids);
  b.type = 'button';
  if (aria) b.setAttribute('aria-label', aria);
  b.addEventListener('click', onClick);
  return b;
}

function buildUI(): ScanUI {
  if (!document.getElementById('sv-css')) document.head.appendChild(Object.assign(document.createElement('style'), { id: 'sv-css', textContent: CSS }));
  const root = attr($('section', 'sv'), { role: 'dialog', 'aria-modal': 'true', 'aria-label': app!.ar ? 'AR camera' : 'Scan for stops' });
  const video = attr(Object.assign($('video'), { muted: true, autoplay: true }), { playsinline: '' });
  const still = Object.assign($('img', 'sv-still'), { alt: '' }), ar = $('div', 'sv-ar'), ring = $('div', 'sv-ring');
  const status = attr($('div', 'sv-status'), { role: 'status' }), sheet = attr($('div', 'sv-sheet'), { 'aria-live': 'polite' });
  const debug = $('pre', 'sv-debug'), hlLabel = $('div', 'sv-hl-label');
  const file = attr(Object.assign($('input', 'sv-file'), { type: 'file', accept: 'image/*' }), { capture: 'environment' });
  const close = Object.assign(
    mkBtn('sv-btn sv-close', closeScan, app!.ar ? 'Close AR camera' : 'Close scan'),
    { innerHTML: svgMarkup('<path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/>', 2.8) },
  );
  const shoot = Object.assign(
    mkBtn('sv-btn', () => file.click(), 'Use a photo instead'),
    { innerHTML: svgMarkup('<path d="M4 8h3l2-3h6l2 3h3v11H4z"/><circle cx="12" cy="13" r="3.5"/>') },
  );
  const hl = attr(document.createElementNS('http://www.w3.org/2000/svg', 'svg'), { class: 'sv-hl', 'aria-hidden': 'true' });
  hl.style.display = hlLabel.style.display = 'none';
  root.append(video, still, hl, ar, hlLabel, ring, el('div', 'sv-top', close, status, ...(app!.ar ? [] : [shoot])), sheet, file, debug);
  if (developerMode()) root.classList.add('debug');
  document.body.appendChild(root);
  file.addEventListener('change', () => {
    if (file.files![0]) useStill(file.files![0]);
    file.value = '';
  });
  root.addEventListener('click', (e) => {
    const over = e.target instanceof Element && !!e.target.closest('.sv-ar, .ar-layer');
    if (e.target !== video && e.target !== still && !over) return;
    if (!S.stillImage && S.camState === 'paused') return void playCamera(session);
    if (!S.stillImage && S.camState === 'failed') return void askCamera(session);
    const p = toSourcePx(S.stillImage ? still : video, e.clientX, e.clientY);
    if (!p) return;
    S.tapRead = p;
    Object.assign(ring.style, { left: `${e.clientX}px`, top: `${e.clientY}px` });
    ring.classList.add('on');
    lastOcr = 0;
  });
  document.addEventListener('keydown', onKey);
  return { root, video, still, ar, ring, status, sheet, debug, hl, hlLabel, tags: new Map(), shownKey: '' };
}
const onKey = (e: KeyboardEvent) => e.key === 'Escape' && closeScan();
function coverBox(el0: Frame, rect?: { left: number; top: number; width: number; height: number }) {
  const vw = el0.videoWidth || el0.naturalWidth || 0, vh = el0.videoHeight || el0.naturalHeight || 0;
  if (!vw || !vh) return null;
  const r = rect || { left: 0, top: 0, width: ui!.root.clientWidth, height: ui!.root.clientHeight }, sc = Math.max(r.width / vw, r.height / vh);
  return { sc, ox: (r.width - vw * sc) / 2, oy: (r.height - vh * sc) / 2, W: r.width, H: r.height, left: r.left, top: r.top };
}
const toSourcePx = (el0: Frame, cx: number, cy: number) => {
  const c = coverBox(el0, el0.getBoundingClientRect());
  return c ? { x: (cx - c.left - c.ox) / c.sc, y: (cy - c.top - c.oy) / c.sc } : null;
};
const setStatus = (title: string, detail: string) => ui!.status.replaceChildren($('b', null, title), document.createTextNode(detail || ''));

// ---------------------------------------------------------------- compass + geometry
function onCompassReading() {
  const c = cameraNow(true);
  if (c && c.at >= compassFrom) [heading, headingAcc, headingAt] = [c.deg, c.acc, c.at];
}
function screenFov() {
  const el0 = source(), w = el0.videoWidth || el0.naturalWidth || 3, h = el0.videoHeight || el0.naturalHeight || 4;
  const full = 2 * Math.atan(Math.tan(37.5 * TO_RAD) * w / Math.hypot(w, h)) / TO_RAD;
  return 2 * Math.atan(Math.tan(full / 2 * TO_RAD) * Math.min(1, (ui!.root.clientWidth / ui!.root.clientHeight) / (w / h))) / TO_RAD;
}
const position = () => {
  const p = app!.position();
  return p?.ll && p.age < 120000 && p.acc < 500 ? p : null;
};
function findCandidates() {
  const pos = position();
  if (!pos) return void (S.candidatesBy === 'gps' && Object.assign(S, { candidates: [], candidatesBy: '' }));
  const radius = candRadius(pos.acc), out: StopVisionCandidate[] = [], dLat = (radius + 1) / M_PER_DEG;
  const lat0 = pos.ll[1] - dLat, lat1 = pos.ll[1] + dLat;
  for (const [uic, st] of app!.PLATFORMS) {
    let best = Infinity, bestI = 0;
    st.edges.forEach((e, i) => {
      if (e.ll[1] < lat0 || e.ll[1] > lat1) return;
      const d = distM(pos.ll, e.ll);
      if (d < best) [best, bestI] = [d, i];
    });
    if (best <= radius) out.push({ uic, st, dist: best, nearEdge: bestI, variants: nameVariants(st.name) });
  }
  S.candidates = out.sort((a, b) => a.dist - b.dist).slice(0, 40);
  S.candidatesBy = 'gps';
  loadTilesAround(pos.ll);
}
function score() {
  const pos = position(), fov = screenFov(), useHeading = headingOk() && pos && !S.stillImage;
  for (const c of S.candidates) {
    const ev = evOf(c.uic);
    let s = -c.dist / (40 + (pos ? pos.acc : 50));
    c.ahead = null;
    if (useHeading) {
      const slack = fov / 2 + Math.min(40, headingAcc);
      let bestOff = 180;
      c.st.edges.forEach((e, i) => {
        const off = angleDiff(bearingDeg(pos.ll, e.ll), heading!);
        if (off < bestOff) [bestOff, c.aheadEdge] = [off, i];
      });
      c.ahead = bestOff <= slack;
      s += c.ahead ? 0.8 : -Math.min(1.5, (bestOff - slack) / 40);
    }
    c.geo = s;
    if (fresh(ev.ocrAt, 12000) && ev.ocr! >= 0.72) s += (ev.ocrUnique ? 6 : 1.5) * (ev.ocr! - 0.6) / 0.4;
    if (ev.lines && fresh(ev.linesAt, 12000)) s += Math.min(1, 0.4 * ev.lines);
    if (ev.vis != null && ev.visRel != null) s += Math.max(-0.5, Math.min(1.5, ev.visRel * 12));
    c.score = s;
  }
  const byGeo = S.candidates.slice().sort((a, b) => b.geo! - a.geo!);
  S.candidates.forEach((c) => { c.geoTop = c === byGeo[0] && (byGeo.length < 2 || byGeo[0].geo! - byGeo[1].geo! > 0.15); });
  S.candidates.sort((a, b) => b.score! - a.score!);
  if (S.prevTop && S.candidates.includes(S.prevTop) && S.candidates[0] !== S.prevTop && S.candidates[0].score! - S.prevTop.score! < 0.3) {
    S.candidates.splice(0, 0, ...S.candidates.splice(S.candidates.indexOf(S.prevTop), 1));
  }
  S.prevTop = S.candidates[0] || null;
}

// ---------------------------------------------------------------- reading signs
const source = (): Frame => (S.stillImage ? ui!.still : ui!.video);
const sourceSize = (): [number, number] => [source().videoWidth || source().naturalWidth || 0, source().videoHeight || source().naturalHeight || 0];
function grabFrame(w: number, h: number, sx: number, sy: number, sw: number, sh: number, hq = true) {
  workCanvas ||= document.createElement('canvas');
  workCanvas.width = w;
  workCanvas.height = h;
  const ctx = workCanvas.getContext('2d', { willReadFrequently: true })!;
  ctx.imageSmoothingEnabled = hq;
  if (hq) ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(source(), sx, sy, sw, sh, 0, 0, w, h);
  return ctx.getImageData(0, 0, w, h);
}
function releaseOcr() {
  if (ocr && ocrOwn) ocr.release();
  ocr = null;
  ocrOwn = false;
  ocrState = 'idle';
}
async function ensureOcr() {
  if (ocr?.broken) releaseOcr();
  if (ocr) return ocr;
  if (ocrState === 'loading' || (ocrState === 'failed' && Date.now() - ocrFailedAt < 30000)) return null;
  ocrState = 'loading';
  const t0 = performance.now(), mine = session;
  try {
    const own = !app?.reader, m = app?.reader ? await app.reader() : await openOcrReader(() => ensureOrt() as unknown as Promise<OcrRuntime>);
    if (!m) throw new Error('no reader');
    if (mine !== session || !running) {
      if (own) m.release();
      ocrState = 'idle';
      return null;
    }
    [ocr, ocrOwn, ocrState] = [m, own, 'ready'];
    stats.ocrLoadMs = Math.round(performance.now() - t0);
    stats.ocrWhere = m.where;
    return ocr;
  } catch (err) {
    ocrState = 'failed';
    ocrFailedAt = Date.now();
    console.warn('Scan: OCR unavailable', err);
    return null;
  }
}
function sharpness(d: Uint8ClampedArray, w: number, h: number) {
  const lum = (i: number) => d[i * 4] * 0.3 + d[i * 4 + 1] * 0.59 + d[i * 4 + 2] * 0.11;
  let sum = 0, sum2 = 0, n = 0;
  for (let y = 1; y < h - 1; y += 2) for (let x = 1; x < w - 1; x += 2) {
    const i = y * w + x, l = 4 * lum(i) - lum(i - 1) - lum(i + 1) - lum(i - w) - lum(i + w);
    sum += l;
    sum2 += l * l;
    n++;
  }
  return sum2 / n - (sum / n) ** 2;
}
function ocrImage(region: Region | null) {
  const [w, h] = sourceSize(), r = region || { x: 0, y: 0, w, h }, sc = Math.min(1, READ_MAX / Math.max(r.w, r.h));
  return { img: grabFrame(Math.max(1, Math.round(r.w * sc)), Math.max(1, Math.round(r.h * sc)), r.x, r.y, r.w, r.h), r };
}
async function readSigns() {
  const mine = session, reader = await ensureOcr(), [w, h] = sourceSize();
  if (!reader || !running || !ui || mine !== session || !w) return;
  const gh = Math.round(160 * h / w);
  if (!S.tapRead && !S.stillImage && sharpness(grabFrame(160, gh, 0, 0, w, h, false).data, 160, gh) < 30) return;
  const tap = S.tapRead;
  if (!tap && S.stillImage && S.stillReads >= 1) return;
  if (S.stillImage && !tap) S.stillReads++;
  const region = tap ? { x: Math.max(0, Math.min(w * 0.3, tap.x - w * 0.35)), y: Math.max(0, Math.min(h * 0.72, tap.y - h * 0.14)), w: w * 0.7, h: h * 0.28 } : null;
  const gen = sourceGen, capturedAt = pictureTime(source()), shot = ocrImage(region), shotHeading = headingOk() ? heading : null;
  const t0 = performance.now(), signal = ocrAbort.signal;
  const lines = await reader.read(shot.img, undefined, SIGN_LIMITS, signal).catch((e) => {
    if (signal.aborted) return null;
    throw e;
  });
  if (!lines) return;
  stats.ocr.push(performance.now() - t0);
  if (!running || mine !== session || gen !== sourceGen) return;
  if (tap && S.tapRead === tap) {
    S.tapRead = null;
    ui.ring.classList.remove('on');
  }
  const { layout, text } = layoutOf(lines, shot.r);
  try {
    const [fw, fh] = sourceSize();
    const detail: ScanWordsDetail = { words: layout.words.map((x) => ({ text: x.text, box: x.box, conf: x.conf })), width: fw || 0, height: fh || 0, tap: !!tap, capturedAt };
    window.dispatchEvent(new CustomEvent('scan:words', { detail }));
  } catch {}
  await useText(text, !!tap, layout, shotHeading);
}
export function layoutOf(found: OcrWord[], r: Region): { layout: ScanLayout; text: string } {
  const words: ScanWord[] = [];
  const lines = found.slice().sort((a, b) => (Math.abs(a.box[1] - b.box[1]) < Math.min(a.box[3], b.box[3]) / 2 ? a.box[0] - b.box[0] : a.box[1] - b.box[1]));
  lines.forEach((l, li) => {
    const len = l.text.length, x0 = r.x + l.box[0] * r.w, y0 = r.y + l.box[1] * r.h, lw = l.box[2] * r.w, h = l.box[3] * r.h;
    for (const m of l.text.matchAll(/\S+/g)) {
      const toks = norm(m[0]).split(' ').filter(Boolean), n = toks.join('');
      if (n) {
        words.push({
          text: m[0], n, toks,
          box: { x0: x0 + lw * m.index / len, y0, x1: x0 + lw * (m.index + m[0].length) / len, y1: y0 + h },
          h, block: li, line: li + 1, conf: l.score * 100,
        });
      }
    }
  });
  const hs = words.filter((w) => w.n.length >= 3 && w.conf >= 50).map((w) => w.h).sort((x, y) => x - y), byLine = new Map<number, ScanWord[]>();
  for (const w of words) byLine.set(w.line, (byLine.get(w.line) || []).concat(w));
  const layout: ScanLayout = { words, lines: [...byLine.values()], medianH: hs[hs.length >> 1] || 0, maxH: hs[hs.length - 1] || 0, confident: hs.length };
  return { layout, text: lines.map((l) => l.text).join('\n') };
}
const union = (u: ScanBox | null, v: ScanBox): ScanBox =>
  (u ? { x0: Math.min(u.x0, v.x0), y0: Math.min(u.y0, v.y0), x1: Math.max(u.x1, v.x1), y1: Math.max(u.y1, v.y1) } : { ...v });
const within = (bx: ScanBox, r: ScanBox) => bx.x0 >= r.x0 && bx.x1 <= r.x1 && bx.y0 >= r.y0 && bx.y1 <= r.y1;
function locateName(layout: ScanLayout, variant: string): { score: number; box?: ScanBox; h?: number } {
  let best: { score: number; box?: ScanBox; h?: number } = { score: 0 };
  for (const ws of layout.lines) {
    const m = bestRun(ws, variant, (w) => w.n);
    if (m.score > best.score) best = { score: m.score, box: m.run.reduce((u: ScanBox | null, w) => union(u, w.box), null)!, h: m.run.reduce((t, w) => t + w.h, 0) / m.run.length };
    if (best.score === 1) break;
  }
  return best;
}
function signRegion(layout: ScanLayout, hit: { box: ScanBox; h: number }): ScanBox {
  const h = hit.h || 20, wName = hit.box.x1 - hit.box.x0;
  let box = { ...hit.box };
  for (const w of layout.words) {
    if (w.h <= h * 0.9 && w.box.y0 > hit.box.y1 - h * 0.2 && w.box.y1 < hit.box.y1 + 3 * h
      && w.box.x1 > hit.box.x0 - 0.3 * wName && w.box.x0 < hit.box.x1 + 0.6 * wName) box = union(box, w.box);
  }
  return { x0: box.x0 - h * 0.35, y0: box.y0 - h * 0.3, x1: box.x1 + h * 0.35, y1: box.y1 + h * 0.3 };
}
async function nameHits(pool: StopVisionCandidate[], tokens: string[], layout: ScanLayout | null | undefined, located: boolean, mine: number): Promise<ScanNameHit[] | null> {
  const hits: ScanNameHit[] = [];
  let sliceAt = performance.now();
  for (const c of pool) {
    if (pool.length > 200 && performance.now() - sliceAt > 8) {
      await new Promise((r) => setTimeout(r, 0));
      sliceAt = performance.now();
      if (mine !== session) return null;
    }
    let best = 0, what = '', where: { score: number; box?: ScanBox; h?: number } | null = null;
    for (const v of c.variants) {
      const loc = layout?.words.length ? locateName(layout, v) : { score: matchIn(tokens, v) };
      let m = loc.score * (distinctive(v) ? 1 : 0.85);
      if (!located && v !== c.variants[0]) m = m * 0.8 + 0.2 * matchIn(tokens, c.variants[0].slice(0, c.variants[0].length - v.length).trim() || v);
      if (m > best) [best, what, where] = [m, v, loc];
    }
    if (best >= 0.72) hits.push({ c, best, what, box: where?.box, h: where?.h || 0 });
  }
  return hits;
}
async function useText(text: string, wasTap: boolean, layout?: ScanLayout | null, shotHeading?: number | null) {
  try { window.dispatchEvent(new CustomEvent('scan:text', { detail: { text, tap: !!wasTap } })); } catch {}
  const all = norm(text).split(' ').filter(Boolean), tokens = all.filter((t) => t.length >= 2 || /^\d$/.test(t));
  if (!tokens.length) return void (wasTap && app!.toast('No text found there. Move closer to the sign.'));
  const now = Date.now(), located = !!position(), mine = session;
  const hits = await nameHits(located ? S.candidates : allStopsMatching(tokens), tokens, layout, located, mine);
  if (!hits) return;
  for (const h of hits) {
    const ev = evOf(h.c.uic);
    if (!ev.ocrAt || now - ev.ocrAt > 12000 || h.best >= (ev.ocr || 0)) {
      setEv(h.c.uic, { ocr: h.best, ocrAt: now, ocrWhat: h.what, ocrUnique: true, ocrStrong: distinctive(h.what) });
    }
  }
  const bySize = hits.filter((h) => h.h).sort((x, y) => y.h - x.h);
  const sizeWin = bySize.length > 1 && bySize[0].h >= 1.25 * bySize[1].h ? bySize[0] : null;
  let name: ScanNameHit | null = hits.length === 1 ? hits[0] : sizeWin;
  if (!name && hits.length > 1) {
    name = located
      ? hits.reduce((x, y) => (y.c.dist < x.c.dist ? y : x))
      : hits.sort((x, y) => y.best - x.best)[0].best - hits[1].best >= 0.1 ? hits[0] : null;
  }
  for (const h of hits) if (h !== name) setEv(h.c.uic, { ocrUnique: false });
  if (name) setEv(name.c.uic, layout && layout.confident >= 4 && name.h && name.h < 1.15 * layout.medianH && !sizeWin ? { ocrUnique: false } : { ocrUnique: true, ocrAt: now });
  if (!located && hits.length) {
    hits.sort((x, y) => Number(y === name) - Number(x === name) || y.best - x.best);
    const earlier = S.candidatesBy === 'sign' ? S.candidates.filter((c) => fresh(evOf(c.uic).ocrAt, 12000) && !hits.some((h) => h.c === c)) : [];
    S.candidates = hits.slice(0, 8).map((h) => h.c).concat(earlier).slice(0, 12);
    S.candidatesBy = 'sign';
    if (!name) app!.toast('Several stop names fit what was read (signs also list destinations). Turn on location to know which one is here.');
  }
  const region = name?.box && layout ? signRegion(layout, { box: name.box, h: name.h }) : null;
  const signWords = region && layout ? layout.words.filter((w) => within(w.box, region)).sort((x, y) => x.line - y.line || x.box.x0 - y.box.x0).flatMap((w) => w.toks) : all;
  const target = name ? name.c : (located && S.candidates[0] && !hits.length ? S.candidates[0] : null);
  if (target) edgeFromSign(target, signWords, region ? signWords : tokens, now, !name || !region);
  if (name) setEv(name.c.uic, { signBox: region || name.box || null, nameBox: name.box || null });

  const strongLocal = !!(name && name.best >= 0.8 && distinctive(name.what));
  const header = (h: number) => !layout?.medianH || h >= 1.25 * layout.medianH || h >= 0.85 * layout.maxH;
  const prominent = layout?.words.length ? layout.words.filter((w) => w.n.length >= 4 && (name?.h ? w.h >= 1.25 * name.h : header(w.h))).map((w) => w.n) : [];
  if (strongLocal && !prominent.length) S.conflict = null;
  if (located && (!strongLocal || prominent.length)) {
    const look = prominent.length || layout ? prominent : tokens;
    const far = look.length ? await nameHits(allStopsMatching(look), tokens, layout, false, mine) : [];
    if (far === null) return;
    const pos = position();
    const elsewhere = far.filter((h) => h.best >= 0.88 && distinctive(h.what) && (!h.h || header(h.h)) && !!pos && distM(pos.ll, h.c.st.edges[0].ll) > 1500)
      .sort((x, y) => y.best - x.best || y.h - x.h);
    if (elsewhere.length && (elsewhere.length === 1 || elsewhere[0].best - elsewhere[1].best >= 0.05 || elsewhere[0].h >= 1.25 * elsewhere[1].h)
      && (!name?.h || elsewhere[0].h >= 1.25 * name.h || !strongLocal)) {
      const h = elsewhere[0];
      if (name) {
        if (evidence.has(name.c.uic)) evidence.get(name.c.uic)!.ocrUnique = false;
        name = null;
      }
      S.conflict = { c: h.c, what: h.what, dist: distM(pos!.ll, h.c.st.edges[0].ll), at: now };
      if (h.box && layout) {
        S.highlight = {
          box: signRegion(layout, { box: h.box, h: h.h }), name: h.box,
          label: `${shortName(h.c.st.name)} · not here`, at: now, h0: shotHeading ?? null, warn: true, uic: h.c.uic,
        };
      }
    }
  }
  if (name && region && !S.conflict) {
    const e = edgeOf(name.c), ref = e && name.c.st.edges[e.i]?.ref, ev = evOf(name.c.uic);
    S.highlight = { box: region, name: name.box, label: shortName(name.c.st.name) + (ref ? ` · ${EDGE_WORD(name.c.st.mode)} ${ref}` : ''),
      at: now, h0: shotHeading ?? null, ok: !!(ev.ocrUnique && ev.ocrStrong && name.best >= 0.8), uic: name.c.uic };
  }
  if (wasTap && !hits.length && !S.conflict) app!.toast(`Read: “${text.replace(/\s+/g, ' ').trim().slice(0, 60)}” – no stop nearby has that name.`);
}
function edgeFromSign(c: StopVisionCandidate, words: string[], tokens: string[], now: number, weak: boolean) {
  const ev = evOf(c.uic), signloc = app?.signs?.();
  const parsed = typeof signloc?.parse === 'function' ? signloc.parse(words.join(' ')) : undefined;
  const refs = typeof signloc?.parse === 'function'
    ? (parsed?.platformWord ? (parsed.platforms || []).map((x) => String(x).toUpperCase()) : [])
    : words.flatMap((w, i) => (
      /^(kante|gleis|gl|steig|quai|voie|binario|perron|bay|platform)$/.test(w) && /^[a-z0-9]{1,3}$/.test(words[i + 1] || '')
        ? [words[i + 1].toUpperCase()] : []
    ));
  if (refs.length && !weak) {
    const ei = c.st.edges.findIndex((e) => e.key && refs.includes(e.key));
    if (ei >= 0) Object.assign(ev, { edgeOcr: ei, edgeOcrAt: now });
  }
  const lines = new Set<string>(), dests = new Map<string, Set<number | null>>(), votes = new Map<number, string[]>();
  const addDest = (to: string, edge: number | null) => {
    const k = norm(shortName(to));
    dests.set(k, (dests.get(k) || new Set()).add(edge));
  };
  for (const l of linesOf(c.uic) || []) {
    l.lines.forEach((x) => lines.add(x));
    l.dests.forEach((to) => addDest(to, l.edge));
  }
  for (const d of ev.departures || []) {
    if (d.line) lines.add(norm(d.line));
    if (d.to) addDest(d.to, d.edge);
  }
  if (lines.size || dests.size) {
    const hit = new Set(tokens.filter((t) => /^\d{1,3}[a-z]?$/.test(t) && lines.has(t)));
    Object.assign(ev, { lines: hit.size >= 2 ? hit.size : 0, linesAt: now });
    for (const [dest, edges] of dests) {
      if (edges.size !== 1 || edges.has(null)) continue;
      const ws = dest.split(' ').filter((t) => t.length >= 4 && !GENERIC.has(t));
      if (ws.length && ws.every((wd) => tokens.some((t) => ratio(t, wd) >= 0.85))) votes.set([...edges][0]!, (votes.get([...edges][0]!) || []).concat(dest));
    }
    const ranked = [...votes].sort((x, y) => y[1].length - x[1].length);
    if (ranked.length && (ranked.length === 1 || ranked[0][1].length > ranked[1][1].length) && (!weak || ranked[0][1].length >= 2)) {
      Object.assign(ev, { edgeDest: ranked[0][0], edgeDestAt: now, destWhat: ranked[0][1][0], edgeDestWeak: weak });
    }
  }
  evidence.set(c.uic, ev);
}
function allStopsMatching(tokens: string[]) {
  S.nameIndex ||= [...app!.PLATFORMS].map(([uic, st]) => ({ uic, st, dist: 0, nearEdge: 0, variants: nameVariants(st.name) }));
  const starts = new Set(tokens.filter((t) => t.length >= 4).map((t) => t.slice(0, 3)));
  return starts.size ? S.nameIndex.filter((c) => c.variants.some((v) => v.split(' ').some((t) => starts.has(t.slice(0, 3))))) : [];
}

// ---------------------------------------------------------------- live departures + photo tiles
async function departures(c: StopVisionCandidate) {
  const ev = evOf(c.uic);
  if (!depDue(ev)) return ev.departures;
  setEv(c.uic, { depBusy: true });
  try {
    if (!app?.board) throw Object.assign(new Error('no departure boards on this page'), { reason: 'off' });
    const deps = (await app.board.load(c.uic, c.st)).filter((d) => !d.cancelled).map((d) => ({
      time: d.time, delay: d.late, line: (d.shown.number || d.shown.name || '').replace(/^\D+\s/, ''),
      cat: d.shown.category || '', to: d.headsign || d.towards || '', edge: d.edges.length ? d.edges[0] : null, edges: d.edges, raw: d,
    }));
    setEv(c.uic, { departures: deps, depFailed: false, depWhy: null, depAt: Date.now(), depOkAt: Date.now(), depBusy: false });
  } catch (e) {
    const why = e && typeof e === 'object' && 'reason' in e ? (e as KanteError).reason : null;
    setEv(c.uic, { departures: ev.departures || null, depFailed: true, depWhy: why === 'off' || why === 'down' ? why : null, depAt: Date.now() - 45000, depBusy: false });
  }
  if (ui) ui.shownKey = '';
  return evOf(c.uic).departures;
}
function loadIndex() {
  const got = () => {
    index = window.STOP_IMAGES_INDEX || null;
    packs = new Set(index?.packs);
    return index;
  };
  return window.STOP_IMAGES_INDEX ? Promise.resolve(got()) : loadScript('stop-images/index.js').then(got).catch(() => null);
}
function packOf(key: string) {
  const [a, b] = key.split('_').map(Number);
  for (let l = 0; l <= 8; l++) if (packs.has(`${l}_${a >> l}_${b >> l}`)) return `${l}_${a >> l}_${b >> l}`;
  return null;
}
const decodeEmb = (b64: string) => {
  const v = new Int8Array(b64buf(b64));
  return { v, n: Math.sqrt(v.reduce((a, x) => a + x * x, 0)) || 1 };
};
function refLinks(ref: string): { thumb: string | null; page: string } {
  const own = /^t:([0-9a-f]{16}):/.exec(ref);
  if (own) return { thumb: `stop-images/thumbs/${own[1]}.webp`, page: refLinks(ref.slice(own[0].length)).page };
  const kind = ref.slice(0, 2), rest = ref.slice(2);
  if (kind === 'c:') return { thumb: 'https://upload.wikimedia.org/wikipedia/commons/thumb/' + rest, page: 'https://commons.wikimedia.org/wiki/File:' + rest.split('/')[2] };
  if (kind === 'p:') {
    const m = /\/derivat\w*\/(\w\w)\/(\w\w)\/(\w\w)\/(\w\w)\/([\w-]+)\//.exec(rest);
    return { thumb: rest, page: m ? `https://api.panoramax.xyz/#focus=pic&pic=${m[1]}${m[2]}${m[3]}${m[4]}-${m[5]}` : '' };
  }
  return kind === 'm:' ? { thumb: null, page: 'https://www.mapillary.com/app/?pKey=' + rest } : { thumb: rest, page: rest };
}
window.STOP_IMAGES_TILE = (key, t) => tiles.set(key, { s: t.s || {}, d: t.d || {}, refs: new Map(), at: Date.now() });

async function loadTilesAround(ll: LngLat) {
  if (!(await loadIndex())) return;
  const size = index!.tile || 0.1, [west, south, east, north] = boxAround(ll, candRadius(position()?.acc ?? 50) + 300), want = new Set<string>();
  const dropPack = (pack: string) => tiles.forEach((t, k) => t.pack === pack && tiles.delete(k));
  for (let la = Math.floor(south / size); la <= Math.floor(north / size); la++) for (let lo = Math.floor(west / size); lo <= Math.floor(east / size); lo++) {
    const key = `${la}_${lo}`;
    if (!Object.prototype.hasOwnProperty.call(index!.tiles, key)) continue;
    want.add(key);
    if (tiles.has(key)) {
      tiles.get(key)!.at = Date.now();
      continue;
    }
    const pack = packOf(key);
    if (!pack) continue;
    const loading = [...tiles.values()].some((t) => t.pack === pack);
    tiles.set(key, { s: {}, d: {}, refs: new Map(), at: Date.now(), pack });
    if (loading) continue;
    const src = `stop-images/p/${pack}.js`;
    loadScript(src).then(() => {
      [...document.querySelectorAll('script')].find((e) => e.src.endsWith(src))?.remove();
      const entry = performance.getEntriesByName(new URL(src, location.href).href).pop() as PerformanceResourceTiming | undefined;
      if (entry) tileBytes.set(pack, entry.transferSize || entry.encodedBodySize || 0);
      dropPack(pack);
    }).catch(() => dropPack(pack));
  }
  if (tiles.size > 24) [...tiles].filter(([k]) => !want.has(k)).sort((a, b) => a[1].at - b[1].at).slice(0, tiles.size - 24).forEach(([k]) => tiles.delete(k));
}
function refsOf(uic: string): StopVisionPhoto[] | null {
  for (const t of tiles.values()) if (t.s[uic]) {
    if (!t.refs.has(uic)) {
      t.refs.set(uic, t.s[uic].map(([src, prov, edge, head, ref, credit, licence, emb]) => ({
        src, prov, edge, head, ref, credit, licence, ...refLinks(ref), emb: decodeEmb(emb),
      })));
    }
    return t.refs.get(uic)!;
  }
  return null;
}
function linesOf(uic: string) {
  for (const t of tiles.values()) if (t.d[uic]) {
    return t.d[uic].map(([edge, lines, dests]) => ({
      edge, lines: new Set(lines.split(' ').filter(Boolean).map(norm)), dests: dests ? dests.split('|') : [],
    }));
  }
  return null;
}

// Self-contained functions serialized into the photo model's inline worker.
function describe(hs: Float32Array, dim: number, pca: ScanPca | null) {
  const unit = (v: Float32Array) => {
    const s = Math.sqrt(v.reduce((a, x) => a + x * x, 0)) || 1;
    return v.map((x) => x / s);
  };
  const mean = new Float32Array(dim);
  for (let t = dim; t < hs.length; t++) mean[t % dim] += hs[t];
  const cls = unit(hs.slice(0, dim)), mn = unit(mean), v = new Float32Array(2 * dim);
  for (let i = 0; i < dim; i++) [v[i], v[dim + i]] = [cls[i] / Math.SQRT2, mn[i] / Math.SQRT2];
  if (!pca) return v;
  const k = pca.k, y = new Float32Array(k);
  for (let i = 0; i < v.length; i++) for (let j = 0; j < k; j++) y[j] += (v[i] - pca.mean[i]) * pca.w[i * k + j];
  return unit(y.map((val, j) => val * pca.scale[j]));
}
function toTensor(rgba: Uint8ClampedArray, n: number, mean: readonly number[], std: readonly number[]) {
  const x = new Float32Array(3 * n);
  for (let i = 0; i < n; i++) for (let ch = 0; ch < 3; ch++) x[ch * n + i] = (rgba[i * 4 + ch] / 255 - mean[ch]) / std[ch];
  return x;
}
const WORKER_SRC = `
const MEAN = ${JSON.stringify(MEAN)}, STD = ${JSON.stringify(STD)}, describe = ${describe.toString()}, toTensor = ${toTensor.toString()};
let session = null, pca = null;
onmessage = async ({ data: m }) => {
  try {
    if (m.type === 'init') {
      importScripts(m.ortDist + 'ort.wasm.min.js');
      Object.assign(ort.env.wasm, { wasmPaths: m.ortDist, numThreads: m.threads });
      session = await ort.InferenceSession.create(new Uint8Array(m.model), { executionProviders: ['wasm'], graphOptimizationLevel: 'all' });
      pca = m.pca;
      postMessage({ type: 'ready' });
    } else if (m.type === 'embed') {
      const t0 = performance.now(), s = m.size;
      const out = await session.run({ pixel_values: new ort.Tensor('float32', toTensor(new Uint8ClampedArray(m.rgba), s * s, MEAN, STD), [1, 3, s, s]) });
      const v = describe(out.last_hidden_state.data, 384, pca);
      postMessage({ type: 'emb', id: m.id, v, ms: performance.now() - t0 }, [v.buffer]);
    }
  } catch (err) { postMessage({ type: 'error', id: m.id, message: String(err && err.message || err) }); }
};`;

async function ensureModel() {
  if (app?.ar || modelState === 'loading' || modelState === 'failed') return false;
  if (modelState === 'ready') return true;
  if (!(await loadIndex())) {
    modelState = 'failed';
    return false;
  }
  modelState = 'loading';
  const t0 = performance.now(), mine = session, mSpec = index!.model;
  const fetchBytes = async () => checkedModel({ url: new URL(hfFile(mSpec), document.baseURI).href, sha256: mSpec.sha256, old: hfOldKey(mSpec) },
    typeof caches !== 'undefined' ? await caches.open('stopvision-model').catch(() => null) : null);
  try {
    const buf = await fetchBytes();
    if (mine !== session || !running) {
      modelState = 'idle';
      return false;
    }
    const p = index?.pca, threads = self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1;
    pcaData = p ? { k: p.k, mean: new Float32Array(b64buf(p.mean)), w: new Int8Array(b64buf(p.w)), scale: new Float32Array(b64buf(p.scale)) } : null;
    try {
      workerUrl = URL.createObjectURL(new Blob([WORKER_SRC], { type: 'text/javascript' }));
      worker = new Worker(workerUrl);
      await new Promise<void>((resolve, reject) => {
        worker!.onmessage = ({ data: m }: MessageEvent<ModelReply>) => {
          if (m.type === 'ready') return resolve();
          if (m.type === 'error' && m.id == null) return reject(new Error(m.message));
          const done = pending.get(m.id!);
          pending.delete(m.id!);
          done?.(m.type === 'error' ? new Error(m.message) : null, m.type === 'emb' ? m : undefined);
        };
        worker!.onerror = (e) => reject(new Error(e.message || 'worker failed'));
        worker!.postMessage({ type: 'init', ortDist: ortDist(), threads, model: buf, pca: pcaData }, [buf]);
      });
      worker.onerror = () => {
        releaseModel();
        modelState = 'failed';
      };
      stats.engine = 'worker';
    } catch (err) {
      console.warn('Scan: model worker unavailable, using the page', err);
      worker?.terminate();
      worker = null;
      mainSession = await (await ensureOrt(threads)).InferenceSession.create(new Uint8Array(await fetchBytes()), { executionProviders: ['wasm'] });
      stats.engine = 'page';
    }
    if (mine !== session || !running) {
      releaseModel();
      return false;
    }
    stats.modelLoadMs = Math.round(performance.now() - t0);
    modelState = 'ready';
    return true;
  } catch (err) {
    modelState = 'failed';
    console.warn('Scan: image model unavailable', err);
    return false;
  }
}
async function embedFrame() {
  const [w, h] = sourceSize();
  if (!w) return null;
  const side = Math.min(w, h), rgba = grabFrame(INPUT, INPUT, (w - side) / 2, (h - side) / 2, side, side).data;
  if (worker) {
    const id = ++embedId;
    const res = await new Promise<EmbedReply>((resolve, reject) => {
      const timer = setTimeout(() => pending.delete(id) && reject(new Error('photo model timed out')), 15000);
      pending.set(id, (err, r) => {
        clearTimeout(timer);
        err ? reject(err) : resolve(r!);
      });
      worker!.postMessage({ type: 'embed', id, size: INPUT, rgba: rgba.buffer }, [rgba.buffer]);
    });
    stats.photo.push(res.ms);
    return res.v;
  }
  const t0 = performance.now();
  const out = await mainSession!.run({ pixel_values: new window.ort!.Tensor('float32', toTensor(rgba, INPUT * INPUT, MEAN, STD), [1, 3, INPUT, INPUT]) });
  stats.photo.push(performance.now() - t0);
  return describe(out.last_hidden_state.data, 384, pcaData);
}
function releaseModel() {
  worker?.terminate();
  pending.forEach((done) => done(new Error('closed')));
  pending.clear();
  if (workerUrl) URL.revokeObjectURL(workerUrl);
  mainSession?.release?.().catch(() => {});
  worker = workerUrl = mainSession = null;
  modelState = 'idle';
}
async function comparePhotos() {
  const withRefs = S.candidates.filter((c) => refsOf(c.uic)), mine = session, gen = sourceGen;
  if (!withRefs.length || (S.stillImage && S.stillFrames > 0) || !(await ensureModel()) || !running || !ui || mine !== session) return;
  if (S.stillImage) S.stillFrames++;
  const shared = new Map<string, number>();
  for (const c of withRefs) for (const r of refsOf(c.uic)!) shared.set(r.ref, (shared.get(r.ref) || 0) + 1);
  const q = await embedFrame();
  if (!q || !running || mine !== session || gen !== sourceGen) return;
  const best: { c: StopVisionCandidate; sim: number; ref: StopVisionPhoto }[] = [];
  for (const c of withRefs) {
    let top = -1, topRef: StopVisionPhoto | null = null;
    for (const r of refsOf(c.uic)!) {
      if (shared.get(r.ref)! > 1 || r.emb.v.length !== q.length) continue;
      let dot = 0;
      for (let i = 0; i < q.length; i++) dot += q[i] * r.emb.v[i];
      const sim = dot / r.emb.n
        - (!IDENTITY[r.prov] && r.prov === 'geo' ? 0.02 : 0)
        + (r.head != null && headingOk() && !S.stillImage && angleDiff(r.head, heading!) < 45 ? 0.02 : 0);
      if (sim > top) [top, topRef] = [sim, r];
    }
    if (topRef) best.push({ c, sim: top, ref: topRef });
  }
  if (!best.length) return;
  best.sort((a, b) => b.sim - a.sim);
  const median = best[Math.floor(best.length / 2)].sim;
  best.forEach((b, i) => {
    const ev = evOf(b.c.uic), margin = i === 0 && best.length > 1 ? b.sim - best[1].sim : 0;
    const visStreak = !S.stillImage && i === 0 && b.sim >= VIS_MIN && best.length > 1 && margin >= VIS_MARGIN ? (ev.visStreak || 0) + 1 : 0;
    setEv(b.c.uic, { vis: b.sim, visRef: b.ref, visRel: b.sim >= VIS_MIN && best.length > 1 ? b.sim - median : 0, visAt: Date.now(), visStreak });
  });
}

// ---------------------------------------------------------------- diagnostics + decisions
const pctl = (a: number[], p: number) => {
  if (!a.length) return 0;
  const s = a.slice(-30).sort((x, y) => x - y);
  return Math.round(s[Math.min(s.length - 1, Math.floor(p * s.length))]);
};
function diagnostics() {
  const f = stats.frames.slice(-60), pos = position(), fps = f.length > 1 ? Math.round(1000 * (f.length - 1) / (f[f.length - 1] - f[0])) : 0;
  const kb = [...tileBytes.values()].reduce((a, b) => a + b, 0) / 1024;
  return [`${fps} fps · frames >50 ms: ${stats.longFrames}`,
    `signs: ${pctl(stats.ocr, 0.5)} ms (p95 ${pctl(stats.ocr, 0.95)}) · loaded in ${stats.ocrLoadMs} ms · PP-OCR${ocr ? ` (${ocr.where}${ocrOwn ? '' : ', shared'})` : ' -'}`,
    `photos: ${pctl(stats.photo, 0.5)} ms (p95 ${pctl(stats.photo, 0.95)}) · ${stats.engine} · loaded in ${stats.modelLoadMs} ms`,
    `tiles: ${tiles.size} (${Math.round(kb)} KB) · stops near: ${S.candidates.length}`,
    `GPS ±${pos ? Math.round(pos.acc) : '-'} m · compass ${headingOk() ? `${Math.round(heading!)}° ±${Math.round(headingAcc)}` : 'off'}`].join('\n');
}
function edgeOf(c: StopVisionCandidate): StopVisionEdgeGuess | null {
  const ev = evOf(c.uic), pos = position();
  if (ev.edgeOcr != null && fresh(ev.edgeOcrAt, 20000)) return { i: ev.edgeOcr, why: 'Platform sign read' };
  if (ev.edgeDest != null && fresh(ev.edgeDestAt, 20000)) return { i: ev.edgeDest, why: 'Destination read', maybe: !!ev.edgeDestWeak };
  if (c.st.edges.length === 1) return { i: 0, why: '' };
  if (headingOk() && pos && headingAcc <= 30) {
    const half = screenFov() / 2, offs = c.st.edges.map((e) => angleDiff(bearingDeg(pos.ll, e.ll), heading!));
    const inView = offs.map((o, i) => [o, i]).filter(([o]) => o <= half);
    if (inView.length === 1 && offs.every((o, i) => i === inView[0][1] || o > half + 25)) return { i: inView[0][1], why: 'Only side in view', maybe: true };
  }
  return null;
}
function recognised(c: StopVisionCandidate) {
  const ev = evOf(c.uic);
  if (fresh(ev.ocrAt, 12000) && ev.ocr! >= 0.8 && ev.ocrUnique && ev.ocrStrong) return 'sign';
  return ev.visStreak! >= VIS_FRAMES && Date.now() - ev.visAt! < 6000 && c.geoTop && c.ahead !== false && position() ? 'photo' : null;
}
async function checkRoute(route: StopVisionRoute) {
  const key = routeKey(route);
  if (!app?.due || S.routeLiveBusy || (S.routeLive?.key === key && Date.now() - S.routeLive.at < 45000)) return;
  S.routeLiveBusy = true;
  const mine = session;
  try {
    const t = route.time ? Math.round(Date.parse(route.time) / 1000) : null;
    const res = await app.due({ at: { case: 'station', value: route.uic }, t: t || undefined, before: 600, after: 900, limit: 40 });
    if (mine !== session) return;
    const st = app.PLATFORMS.get(route.uic), want = norm(route.line), to = norm(shortName(route.to));
    const d = res?.due?.find((x) => x.line && norm(x.line.name) === want && !x.cancelled && (!to || ratio(norm(shortName(x.headsign)), to) >= 0.8));
    let edge: number | null = null, exact = false;
    if (d && st) {
      const k = platformKey(d.quayLabel), byLabel = k ? st.edges.findIndex((e) => e.key === k) : -1;
      if (byLabel >= 0) [edge, exact] = [byLabel, true];
      else if (d.departBearing != null) {
        const fit = st.edges.map((e, i): [number, number] => [e.bearing == null ? 180 : angleDiff(e.bearing, d.departBearing!), i]).sort((x, y) => x[0] - y[0]);
        if (fit.length && fit[0][0] <= 35 && (fit.length < 2 || fit[1][0] > 60)) [edge, exact] = [fit[0][1], true];
      }
    }
    S.routeLive = {
      key, at: Date.now(), found: !!d, edge, exact,
      state: d ? (wordOf(DueState, d.state) || undefined) as StopVisionRouteLive['state'] : undefined,
      etaS: d ? d.etaS : null,
      delayS: d ? d.delayS ?? null : null,
    };
  } catch { S.routeLive = { key, at: Date.now(), found: false }; } finally {
    S.routeLiveBusy = false;
    if (ui) ui.shownKey = '';
  }
}
function sideOf(c: StopVisionCandidate): ScanSide | null {
  const pos = position();
  if (!pos || (c.st.mode !== 'bus' && c.st.mode !== 'tram')) return null;
  const xy = localFrame(pos.ll).toXY, edges = c.st.edges, pairs: ScanSide[] = [];
  for (let i = 0; i < edges.length; i++) for (let j = 0; j < edges.length; j++) {
    const E = edges[i], F = edges[j];
    if (i === j || E.bearing == null || F.bearing == null || angleDiff(E.bearing, F.bearing) < 150) continue;
    const b = E.bearing * TO_RAD, t = [Math.sin(b), Math.cos(b)], r = [Math.cos(b), -Math.sin(b)], pe = xy(E.ll), pf = xy(F.ll);
    const across = (pe[0] - pf[0]) * r[0] + (pe[1] - pf[1]) * r[1], along = Math.abs((pe[0] - pf[0]) * t[0] + (pe[1] - pf[1]) * t[1]);
    const mid = [(pe[0] + pf[0]) / 2, (pe[1] + pf[1]) / 2], u = -(mid[0] * r[0] + mid[1] * r[1]), near = Math.hypot(mid[0], mid[1]);
    if (across >= 3 && across <= 40 && along <= 80 && near <= 35 + pos.acc) {
      pairs.push({ mine: u > 0 ? i : j, other: u > 0 ? j : i, conf: Math.abs(u) / Math.max(3, pos.acc), across, near });
    }
  }
  const best = pairs.sort((x, y) => x.near - y.near)[0];
  const ambig = best && pairs.some((q) =>
    q.near <= best.near + 10 && (q.mine !== best.mine || q.other !== best.other) && !(q.mine === best.other && q.other === best.mine));
  return !best || ambig ? null : best;
}
function standing(c: StopVisionCandidate, seen: StopVisionEdgeGuess | null): ScanStand | null {
  const sd = sideOf(c);
  if (!sd) return c.st.edges.length === 1 ? { i: 0, why: '' } : null;
  if (sd.conf >= 1.5) return { i: sd.mine, other: sd.other, why: 'GPS' };
  if (seen && !seen.maybe && (seen.i === sd.mine || seen.i === sd.other) && headingOk() && !S.stillImage) {
    const O = c.st.edges[seen.i], pos = position()!;
    if (O.bearing != null && angleDiff(heading!, (O.bearing + 90) % 360) < 40 && distM(pos.ll, O.ll) > Math.max(sd.across * 0.6, pos.acc)) {
      return { i: seen.i === sd.mine ? sd.other : sd.mine, other: seen.i, why: 'You look across the road at its sign', maybe: true };
    }
  }
  return sd.conf >= 0.8 ? { i: sd.mine, other: sd.other, why: 'GPS', maybe: true } : { i: null, other: null, unsure: true, pair: [sd.mine, sd.other] };
}
function edgeName(c: StopVisionCandidate, i: number) {
  let t = '';
  for (const l of linesOf(c.uic) || []) {
    if (l.edge === i && l.dests.length) {
      t = 'towards ' + l.dests.slice(0, 2).map(shortName).join(', ');
      break;
    }
  }
  if (!t) {
    const d = (evOf(c.uic).departures || []).find((x) => x.edge === i);
    if (d) t = 'towards ' + shortName(d.to);
  }
  const e = c.st.edges[i];
  return e?.ref ? `${EDGE_WORD(c.st.mode)} ${e.ref}${t ? ` (${t})` : ''}` : t ? `the stop ${t}` : 'one side of the stop';
}

// ---------------------------------------------------------------- overlays + sheet
function drawHighlight() {
  const svg = ui!.hl, label = ui!.hlLabel, want = arRoute();
  const hl = want === undefined || (S.highlight && want && S.highlight.uic === want.uic) ? S.highlight : null;
  const show = !!hl && (!!S.stillImage || (Date.now() - hl.at < 5000 && (hl.h0 == null || !headingOk() || angleDiff(heading!, hl.h0) < 5)));
  if (!show || !hl) return void (svg.style.display !== 'none' && (svg.style.display = label.style.display = 'none'));
  const cv = coverBox(source());
  if (!cv) return;
  const onScreen = (b: ScanBox): [number, number, number, number] => {
    const x0 = Math.max(4, cv.ox + b.x0 * cv.sc), y0 = Math.max(4, cv.oy + b.y0 * cv.sc);
    return [x0, y0, Math.min(cv.W - 4, cv.ox + b.x1 * cv.sc) - x0, Math.min(cv.H - 4, cv.oy + b.y1 * cv.sc) - y0];
  };
  let [x, y, w, h] = onScreen(hl.box);
  if (w * h > 0.6 * cv.W * cv.H && hl.name) [x, y, w, h] = onScreen({ x0: hl.name.x0 - 8, y0: hl.name.y0 - 8, x1: hl.name.x1 + 8, y1: hl.name.y1 + 8 });
  if (w < 8 || h < 8) return void (svg.style.display = label.style.display = 'none');
  const key = [Math.round(x), Math.round(y), Math.round(w), Math.round(h), cv.W, cv.H, hl.label, hl.ok, hl.warn].join(',');
  if (svg.dataset.key !== key) {
    svg.dataset.key = key;
    svg.setAttribute('viewBox', `0 0 ${cv.W} ${cv.H}`);
    const cls = hl.warn ? 'warn' : hl.ok ? 'ok' : '';
    svg.innerHTML = `<defs><mask id="sv-hl-mask"><rect width="${cv.W}" height="${cv.H}" fill="#fff"/>`
      + `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="10" fill="#000"/></mask></defs>`
      + (app?.ar ? '' : `<rect width="${cv.W}" height="${cv.H}" fill="rgba(0,0,0,.42)" mask="url(#sv-hl-mask)"/>`)
      + `<rect class="sv-hl-box ${cls}" x="${x}" y="${y}" width="${w}" height="${h}" rx="10"/>`;
    label.textContent = hl.label;
    label.className = 'sv-hl-label ' + cls;
    Object.assign(label.style, { top: `${y - 34 >= 76 ? y - 34 : Math.min(y + 8, cv.H - 40)}px`, left: `${Math.min(Math.max(8, x), cv.W - 160)}px` });
  }
  svg.style.display = label.style.display = '';
}
function placeTags() {
  const pos = position(), seen = new Set<string>();
  if (pos && headingOk() && !S.stillImage) {
    const fov = screenFov(), W = ui!.root.clientWidth, H = ui!.root.clientHeight, top = S.candidates[0], want = arRoute();
    const shown = want === undefined ? S.candidates.slice(0, 12) : want ? S.candidates.filter((c) => c.uic === want.uic).slice(0, 1) : [];
    shown.forEach((c, n) => {
      const mineEdge = want?.edge != null && c.st.edges[want.edge] ? want.edge : null;
      const e = c.st.edges[mineEdge ?? c.aheadEdge ?? c.nearEdge], ref = want === undefined || (mineEdge != null && want!.exact) ? e.ref : '';
      const off = ((bearingDeg(pos.ll, e.ll) - heading! + 540) % 360) - 180;
      if (Math.abs(off) > fov / 2 + 4) return;
      const d = distM(pos.ll, e.ll), x = W / 2 + Math.tan(off * TO_RAD) / Math.tan(fov / 2 * TO_RAD) * W / 2, y = H * (0.42 - Math.min(0.2, d / 1000)) - (n % 3) * 30;
      let tag = ui!.tags.get(c.uic);
      if (!tag) {
        tag = el('div', 'sv-tag', $('span'), $('i'));
        ui!.ar.appendChild(tag);
        ui!.tags.set(c.uic, tag);
      }
      const label = shortName(c.st.name), key = label + ref + Math.round(d / 5);
      if (tag.dataset.key !== key) {
        tag.dataset.key = key;
        (tag.firstChild as HTMLSpanElement).replaceChildren(
          icon(c.st.mode), $('em', null, label), ...(ref ? [$('span', 'sv-ref', ref)] : []), $('small', null, `${Math.round(d)} m`),
        );
      }
      tag.classList.toggle('hit', c === top && !!recognised(c));
      Object.assign(tag.style, { transform: `translate(${x}px, ${y}px) translate(-50%, -100%)`, opacity: '1' });
      seen.add(c.uic);
    });
  }
  ui!.tags.forEach((tag, uic) => {
    if (seen.has(uic)) return;
    tag.remove();
    ui!.tags.delete(uic);
  });
  drawHighlight();
}
function renderSheet() {
  const pos = position(), c = S.candidates[0], confOn = hasConflict();
  const confMsg = confOn ? `Sign and location disagree: the sign says “${S.conflict!.c.st.name}”, ${(S.conflict!.dist / 1000).toFixed(1)} km from your GPS position.` : '';
  if (!c) {
    const msg = confMsg || (pos
      ? 'No stops within a few hundred metres.'
      : app!.position()
        ? 'Waiting for a precise location…'
        : 'Location is off: point the camera at a stop sign and tap it to read the name.');
    if (ui!.shownKey !== msg) {
      ui!.shownKey = msg;
      ui!.sheet.replaceChildren(...(confOn ? [$('span', 'sv-state warn', 'Check location')] : []), $('p', 'sv-hint', msg));
    }
    return;
  }
  const ev = evOf(c.uic), how = confOn ? null : recognised(c), edge = edgeOf(c), stand = pos ? standing(c, edge) : null;
  let route = app!.route?.() ?? null;
  if (route) {
    checkRoute(route);
    const rl = S.routeLive?.key === routeKey(route) && S.routeLive.found ? S.routeLive : null;
    if (rl) route = { ...route, ...(rl.edge != null ? { edge: rl.edge, exact: !!rl.exact } : {}), live: rl };
  }
  const routeHere = !!route && route.uic === c.uic, focus = routeHere && route!.edge != null ? route!.edge : stand?.i ?? edge?.i ?? null;
  const e = edge ? c.st.edges[edge.i] : null;
  const deps = ev.departures
    ? ev.departures.filter((d) => focus == null || (d.edges ? d.edges.includes(focus) : d.edge === focus) || (d.edge == null && c.st.edges.length === 1))
    : null;
  const key = [
    c.uic, how, edge?.i, edge?.why, edge?.maybe, stand?.i, stand?.why, stand?.maybe, stand?.unsure,
    route && route.uic + route.edge + route.exact, S.routeLive?.at, confOn && S.conflict!.at,
    fresh(ev.ocrAt, 12000), ev.depAt, ev.departures?.length, ev.depFailed, ev.visRef?.page, ev.ocrAt, c.ahead,
    S.candidates.slice(1, 4).map((x) => x.uic).join(),
  ].join('|');
  if (key === ui!.shownKey) return;
  ui!.shownKey = key;

  const sub = [
    MODE_WORD[c.st.mode] || 'Stop',
    ...(e?.ref && stand?.i == null ? [`${EDGE_WORD(c.st.mode)} ${e.ref}${edge!.maybe ? ' (probably)' : ''}`] : []),
    ...(pos ? [`${Math.round(c.dist)} m`] : []),
  ];
  const chips: HTMLElement[] = [], places: HTMLElement[] = [];
  const addChip = (t: string, on: boolean) => chips.push($('li', on ? 'on' : null, t));
  const row = (cls: string, t: string) => places.push($('li', cls, t));
  if (fresh(ev.ocrAt, 12000) && ev.ocr! >= 0.72) addChip(`Sign read “${ev.ocrWhat}”`, true);
  if (edge?.why) addChip(edge.why + (ev.destWhat && edge.why === 'Destination read' ? ` “${ev.destWhat}”` : ''), !edge.maybe);
  if (ev.visStreak! >= VIS_FRAMES) addChip('Looks like its photos', how === 'photo');
  else if (ev.vis != null && ev.visRel! > 0.02) addChip('Similar to its photos', false);
  if (c.ahead) addChip('In front of the camera', false);
  if (!refsOf(c.uic)) addChip('No reference photos yet', false);

  if (confOn) row('warn', confMsg);
  if (edge && c.st.edges.length > 1 && edge.why) row('', `You're looking at ${edgeName(c, edge.i)}${edge.maybe ? ' (probably)' : ''}.`);
  if (stand?.i != null && c.st.edges.length > 1) {
    const across = stand.other != null ? ` ${cap(edgeName(c, stand.other))} is across the road.` : '';
    row('', `You're at ${edgeName(c, stand.i)}${stand.maybe ? ' (probably)' : ''}.${across}`);
  } else if (stand?.unsure) {
    row('muted', `Which side of the road you're on is not clear from GPS (±${Math.round(pos!.acc)} m). Point the camera at the sign.`);
  }
  if (routeHere && route) {
    const t = route.time ? swissHm(Date.parse(route.time)) : '';
    const soon = route.live?.state === 'approaching' && route.live.etaS != null && route.live.etaS < 900
      ? ` (arriving in ${Math.max(1, Math.round(route.live.etaS / 60))} min)` : route.live?.state === 'at-stop' ? ' (at the stop now)' : '';
    const bus = `Your ${route.line || 'ride'}${route.to ? ' to ' + shortName(route.to) : ''}${t ? ' at ' + t : ''}${soon}`;
    const sure = !!(how && route.exact && stand && !stand.maybe && !confOn);
    if (route.edge == null || (stand?.i === route.edge && stand.other == null)) row('route', `${bus} leaves from this stop.`);
    else if (stand?.i === route.edge) row(sure ? 'route ok' : 'route', `${bus} leaves from this side of the road${sure ? '' : ' (probably)'}: ${edgeName(c, route.edge)}.`);
    else if (stand?.i != null && stand.other === route.edge) {
      const msg = sure
        ? `${bus} leaves from the other side of the road: ${edgeName(c, route.edge)}. Cross over.`
        : `${bus} leaves from ${edgeName(c, route.edge)}, probably on the other side of the road.`;
      row(sure ? 'route warn' : 'route', msg);
    } else row('route', `${bus} leaves from ${edgeName(c, route.edge)}${edge?.i === route.edge ? ', the one you are looking at' : ''}.`);
  } else if (route?.name) row('route', `Your ${route.line || 'ride'} leaves from ${route.name}, not from this stop.`);

  const stateCls = 'sv-state' + (how ? ' ok' : confOn ? ' warn' : '');
  const stateLabel = how ? 'Recognised' : confOn ? 'Check location' : !pos ? 'Possible match' : c.ahead ? 'Nearby · ahead' : 'Nearby';
  const nodes: HTMLElement[] = [
    $( 'span', stateCls, stateLabel),
    el('div', 'sv-main', icon(c.st.mode), el('div', null, $('b', null, c.st.name), $('small', null, sub.join(' · ')))),
    el('ul', 'sv-why', ...chips),
    ...(places.length ? [el('ul', 'sv-place', ...places)] : []),
  ];
  const addFailed = (stale: boolean) => {
    const why = ev.depWhy, reason = why === 'off' || why === 'down' ? serviceUnavailable('Departures', why) : 'Departures could not be loaded.';
    const since = ev.depOkAt ? swissHm(ev.depOkAt) : '';
    nodes.push($('p', 'sv-hint', stale && since ? `Not updated since ${since}. ${reason}` : reason));
    if (why !== 'off') {
      nodes.push(mkBtn('sv-retry', () => {
        ev.depAt = 0;
        departures(c).catch(() => {});
        if (ui) ui.shownKey = '';
      }, null, 'Try again'));
    }
  };
  if (deps?.length) {
    nodes.push(el('ul', 'sv-deps', ...deps.slice(0, 4).map((d) => el(
      'li', null,
      $('time', null, swissHm(d.time)),
      app!.badge ? app!.badge(d.raw.shown) : $('span', 'sv-line', d.line || d.cat),
      $('span', 'sv-to', d.to),
      ...(d.delay > 0 ? [lateMark(d.delay, 'sv-late')] : []),
    ))));
    if (ev.depFailed) addFailed(true);
  } else if (deps && !ev.depFailed) nodes.push($('p', 'sv-hint', 'No departures in the next hours.'));
  else {
    if (depDue(ev)) departures(c).catch(() => {});
    ev.depFailed ? addFailed(!!deps) : nodes.push($('p', 'sv-hint', 'Loading departures…'));
  }
  nodes.push(el('div', 'sv-actions', mkBtn(null, () => {
    const uic = c.uic, i = edge?.i ?? null;
    closeScan();
    app!.openStop(uic, i);
  }, null, 'Show on map')));
  const ref = ev.visRef && ev.vis! >= VIS_MIN ? ev.visRef : null;
  if (ref) {
    const p: HTMLElement = ref.page ? Object.assign($('a', 'sv-photo'), { href: ref.page, target: '_blank', rel: 'noopener noreferrer' }) : $('div', 'sv-photo');
    if (ref.thumb) p.append(Object.assign($('img'), { src: ref.thumb, alt: 'Reference photo', loading: 'lazy' }));
    p.append($('span', null, `Closest reference photo: ${ref.credit}${ref.licence ? ', ' + ref.licence : ''}`));
    nodes.push(p);
  }
  const alts = S.candidates.slice(1, 4);
  if (alts.length) {
    nodes.push(el('ul', 'sv-alt', ...alts.map((a) => el('li', null, mkBtn(null, () => {
      closeScan();
      app!.openStop(a.uic, null);
    }, null, icon(a.st.mode), $('span', null, a.st.name), $('small', null, pos ? `${Math.round(a.dist)} m` : ''))))));
  }
  ui!.sheet.replaceChildren(...nodes);
}
function renderStatus() {
  if (S.noCamera && !S.stillImage) return;
  if (!S.stillImage && S.camState === 'starting') return setStatus('Starting the camera…', 'Allow camera access if you are asked.');
  if (!S.stillImage && S.camState === 'paused') return setStatus('Tap the screen to start the camera', '');
  if (app?.ar && !S.stillImage) return ui!.status.replaceChildren();
  const pos = position(), base = ocrState === 'loading' || modelState === 'loading' ? 'Loading…' : 'Tap a sign to read it.';
  const title = S.stillImage ? 'Photo' : !pos ? 'Point at a stop sign' : headingOk() ? 'Look around' : 'Point at a stop';
  setStatus(title, pos && pos.acc > 60 ? `Location ±${Math.round(pos.acc)} m. ${base}` : base);
}

// ---------------------------------------------------------------- loop + camera + open/close
function loop(mine: number) {
  let busy = false, lastFrame = 0, lastWork = 0;
  const run = (job: () => Promise<void>, done: (t: number) => void) => {
    busy = true;
    job().catch((e) => console.warn(e)).finally(() => {
      busy = false;
      done(Date.now());
    });
  };
  const frame = (t: number) => {
    if (!running || mine !== session) return;
    if (lastFrame && t - lastFrame > 50) stats.longFrames++;
    lastFrame = t;
    stats.frames.push(t);
    if (stats.frames.length > 120) stats.frames.splice(0, 60);
    if (t - lastWork < 50) return void requestAnimationFrame(frame);
    lastWork = t;
    const now = Date.now();
    if (now - lastCand > 3000 && position()) {
      lastCand = now;
      findCandidates();
    } else if (!position() && S.candidatesBy === 'gps') Object.assign(S, { candidates: [], candidatesBy: '' });
    score();
    placeTags();
    renderSheet();
    const arWant = arRoute();
    if (arWant !== null && !busy && (S.stillImage || ui!.video.videoWidth > 0)) {
      const ocrDue = S.tapRead ? Infinity : now - lastOcr - 1500;
      const settled = S.candidates[0] && recognised(S.candidates[0]) === 'sign';
      const photoStops = S.candidates.reduce((n, c) => n + (refsOf(c.uic) ? 1 : 0), 0);
      const visDue = !settled && (photoStops >= 2 || S.stillImage) && modelState !== 'failed' ? now - lastVis - 1200 : -Infinity;
      if (ocrDue >= 0 && ocrDue >= visDue) run(readSigns, (t2) => { lastOcr = t2; });
      else if (visDue >= 0) run(comparePhotos, (t2) => { lastVis = t2; });
    }
    const top = S.candidates[0];
    if (top && (arWant === undefined || (arWant && top.uic === arWant.uic)) && depDue(evOf(top.uic))) departures(top).catch(() => {});
    if (now - lastStatus > 1000) {
      lastStatus = now;
      renderStatus();
      if (developerMode()) ui!.debug.textContent = diagnostics();
    }
    requestAnimationFrame(frame);
  };
  renderStatus();
  requestAnimationFrame(frame);
}
function useStill(file: File) {
  if (S.stillImage) URL.revokeObjectURL(S.stillImage);
  evidence.clear();
  sourceGen++;
  Object.assign(S, { highlight: null, conflict: null, stillFrames: 0, stillReads: 0, ...(position() ? {} : { candidates: [] }), stillImage: URL.createObjectURL(file) });
  ui!.still.src = S.stillImage!;
  ui!.root.classList.add('still');
  ui!.still.onload = () => {
    if (!ui) return;
    lastOcr = lastVis = 0;
    renderStatus();
  };
}
const stopStream = (st: MediaStream | null) => st?.getTracks().forEach((t) => t.stop());
async function attachCamera(mine: number, promise: Promise<MediaStream>) {
  try {
    const got = await promise;
    if (mine !== session || !running || !ui) {
      stopStream(got);
      return false;
    }
    if (stream && stream !== got) stopStream(stream);
    stream = got;
    Object.assign(S, { noCamera: false, camState: 'starting' as const });
    ui.video.srcObject = got;
    await playCamera(mine);
    return true;
  } catch (err) {
    if (mine === session && running) cameraFailed(err);
    return false;
  }
}
function playCamera(mine: number) {
  if (!ui) return Promise.resolve();
  const played = ui.video.play().then(
    () => { if (mine === session && S.camState !== 'failed') S.camState = 'live'; },
    () => { if (mine === session && S.camState !== 'failed') S.camState = 'paused'; },
  );
  return Promise.race([played, new Promise<void>((ok) => setTimeout(ok, 3000))]).then(() => {
    if (mine === session && ui) renderStatus();
  });
}
function askCamera(mine: number) {
  if (S.camAsking || mine !== session || !running) return;
  Object.assign(S, { camAsking: true, camState: 'starting' as const, noCamera: false });
  renderStatus();
  const ask = app?.camera ? app.camera()
    : navigator.mediaDevices?.getUserMedia?.({ video: { facingMode: { ideal: 'environment' } }, audio: false })
    ?? Promise.reject(Object.assign(new Error('no camera API'), { name: 'NoApiError' }));
  attachCamera(mine, ask).then((ok) => { if (ok) ensureOcr(); }).finally(() => { S.camAsking = false; });
}
function cameraFailed(err: unknown) {
  console.warn('Scan: no camera', err);
  Object.assign(S, { noCamera: true, camState: 'failed' as const });
  const name = (err as { name?: string } | null)?.name || '', ar = !!app?.ar, again = ar ? 'then tap the screen.' : 'or take a photo with the camera button.';
  if (name === 'NotReadableError' || name === 'AbortError' || name === 'TrackStartError') return setStatus('The camera is busy', `Close other apps that use it, ${again}`);
  if (name === 'NotFoundError' || name === 'OverconstrainedError') {
    return setStatus('No camera found', ar ? 'Tap the screen to try again.' : 'Take a photo with the camera button.');
  }
  if (name === 'NoApiError' || !window.isSecureContext) return setStatus('No camera', 'This browser does not give this page the camera (it needs https).');
  const capBridge = (window as unknown as { Capacitor?: { isNativePlatform?(): boolean; Plugins?: { AppBridge?: { openSettings?: () => Promise<void> } } } }).Capacitor;
  const isApp = !!capBridge?.isNativePlatform?.();
  setStatus(
    'Camera access is off',
    isApp ? `Allow the camera for this app in Android’s settings, ${again}` : `Allow the camera for this site in your browser settings, ${again}`,
  );
  if (isApp && ui && capBridge?.Plugins?.AppBridge?.openSettings) {
    ui.status.append(document.createElement('br'), mkBtn('sv-retry', (e) => {
      e.stopPropagation();
      void capBridge.Plugins!.AppBridge!.openSettings!().catch(() => {});
    }, null, 'Open Settings'));
  }
}
function watchCamera(mine: number) {
  if (camWatch) clearInterval(camWatch);
  let mutedFor = 0;
  camWatch = setInterval(() => {
    if (mine !== session || !running || !ui) {
      if (camWatch) clearInterval(camWatch);
      camWatch = null;
      return;
    }
    if (S.stillImage || S.camState === 'failed' || S.camAsking || document.visibilityState !== 'visible') return;
    const track = stream?.getVideoTracks()[0];
    mutedFor = track?.muted ? mutedFor + 1 : 0;
    if (!track || track.readyState === 'ended' || mutedFor > 3) {
      mutedFor = 0;
      askCamera(mine);
      return;
    }
    if (ui.video.paused) {
      if (S.camState !== 'paused') playCamera(mine);
      return;
    }
    if (ui.video.videoWidth > 0 && S.camState !== 'live') {
      S.camState = 'live';
      renderStatus();
    }
  }, 1000);
}
async function openScan(hooks: StopVisionHooks, cameraPromise: Promise<MediaStream>, orientationPromise?: Promise<unknown>) {
  if (running) return void cameraPromise.then(stopStream, () => {});
  const mine = ++session;
  app = hooks;
  scanOpener = hooks.opener ?? (document.activeElement instanceof HTMLElement && document.activeElement !== document.body ? document.activeElement : null);
  ui = buildUI();
  scanMadeInert = ([...document.body.children] as HTMLElement[]).filter((el0) =>
    el0 !== ui!.root && el0.id !== 'srSay' && el0.id !== 'toast' && el0.tagName !== 'SCRIPT' && !el0.inert);
  ui.root.querySelector<HTMLButtonElement>('.sv-btn')?.focus({ preventScroll: true });
  scanMadeInert.forEach((el0) => { el0.inert = true; });
  running = true;
  Object.assign(S, { noCamera: false, camState: 'starting' as const });
  evidence.clear();
  findCandidates();
  renderStatus();
  stopCompass?.();
  compassFrom = Date.now();
  stopCompass = onCompass((_e, _read, camera) => { if (camera) onCompassReading(); });
  orientationPromise?.catch(() => {});
  loop(mine);
  const ok = await attachCamera(mine, cameraPromise);
  if (mine !== session || !running) return;
  watchCamera(mine);
  if (!ok || S.noCamera) return;
  ensureOcr();
  loadIndex().then((idx) => { if (idx) setTimeout(() => { if (running && mine === session) ensureModel(); }, 1500); });
}
function closeScan() {
  if (!running) return;
  running = false;
  session++;
  if (camWatch) clearInterval(camWatch);
  stopStream(stream);
  stopCompass?.();
  camWatch = stream = stopCompass = null;
  document.removeEventListener('keydown', onKey);
  if (S.stillImage) URL.revokeObjectURL(S.stillImage);
  releaseModel();
  ocrAbort.abort();
  ocrAbort = new AbortController();
  releaseOcr();
  tiles.clear();
  tileBytes.clear();
  S = freshState();
  ui!.root.remove();
  ui = null;
  scanMadeInert.forEach((el0) => { el0.inert = false; });
  scanMadeInert = [];
  app?.onClose?.();
  const back = scanOpener;
  scanOpener = null;
  if (back?.isConnected && back.getClientRects().length) back.focus({ preventScroll: true });
}
async function bench(img: HTMLImageElement, runs = 8, log: (text: string, sofar?: Partial<StopVisionBenchResult>) => void = () => {}) {
  ui = {
    still: img,
    video: { videoWidth: 0, naturalWidth: img.naturalWidth, naturalHeight: img.naturalHeight },
    ring: { classList: { remove() {} } },
    root: { clientWidth: 390, clientHeight: 844 },
  } as unknown as ScanUI;
  S.stillImage = 'bench';
  running = true;
  app ||= { position: () => null, PLATFORMS: new Map(), toast() {} } as Partial<StopVisionHooks> as StopVisionHooks;
  const time = async <T>(fn: () => Promise<T>): Promise<[number, T]> => {
    const t0 = performance.now();
    return [performance.now() - t0, await fn()];
  };
  const out = {} as StopVisionBenchResult;
  out.ocrLoadMs = Math.round((await time(ensureOcr))[0]);
  out.ocrEngine = stats.ocrWhere;
  log('sign reader ready', out);
  out.modelLoadMs = Math.round((await time(ensureModel))[0]);
  out.engine = stats.engine;
  log('image model ready', out);
  for (let i = 0; i < runs; i++) {
    await embedFrame();
    log(`photo ${i + 1}/${runs}`);
  }
  for (let i = 0; i < Math.min(3, runs); i++) {
    const shot = ocrImage(null), [ms, lines] = await time(() => ocr!.read(shot.img, undefined, SIGN_LIMITS));
    stats.ocr.push(ms);
    out.text = layoutOf(lines, shot.r).text.replace(/\s+/g, ' ').trim().slice(0, 80);
    log(`signs ${i + 1}/3`);
  }
  Object.assign(out, { photoMs: { p50: pctl(stats.photo, 0.5), p95: pctl(stats.photo, 0.95) }, ocrMs: { p50: pctl(stats.ocr, 0.5), p95: pctl(stats.ocr, 0.95) } });
  running = false;
  S.stillImage = null;
  ui = null;
  return out;
}

export const STOPVISION = {
  open: openScan,
  close: closeScan,
  bench,
  _debug: {
    evidence, candidates: () => S.candidates, tiles, matchIn, nameVariants, norm, distinctive,
    useText, setApp: (a: StopVisionHooks) => { app = a; }, checkRoute, routeLive: () => S.routeLive,
    recognised, findCandidates, score, edgeOf,
  },
};
