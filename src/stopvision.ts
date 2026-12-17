import { pictureTime } from './pictime.ts';
import { developerMode, lateMark, mk as $, serviceUnavailable } from './dom.ts';
import { hfFile, hfOldKey, modelBytes as checkedModel, ortDist, platformKey } from './util.ts';
import type { OcrLimits, OcrRuntime, OcrWord } from './ppocr.ts';
import { openOcrReader, type OcrReader } from './ppocr-reader.ts';
import { bearingDeg, boxAround, distM, localFrame, M_PER_DEG } from './geo.ts';
// Scan: point the phone at your surroundings and see which stops are there.
//
// Loaded by index.html only when Scan is opened. Three kinds of evidence, used in this order:
//   1. Where you are and where the camera points (GPS + compass) against the exact position of every stop edge
//      (platforms.js). This finds the stops around you and which of them are in front of the camera, but on its
//      own it only says "nearby", never "recognised".
//   2. Reading signs (PP-OCR, ppocr.ts, in a worker: the AR camera's display reader): the stop name on the pole, and also a
//      Kante / Gleis / Quai letter or number, line numbers and destinations, which are compared with the stop's
//      live departures to tell the edges of a stop apart. A clearly read name is the strongest evidence.
//   3. Comparing the camera picture with reference photos of the stops around you (stop-images/, built by
//      tools/build_stop_images.py from Wikimedia Commons, Wikidata, SBB, OpenStreetMap, Panoramax and Mapillary).
//      Only the photos' fingerprints are stored; the phone fingerprints its own camera frame with the same model
//      (DINOv2-small) and compares. Photo similarity only breaks ties: stops without photos are not penalised.
// A stop is shown as recognised when a sign was read, or when the photo match clearly and repeatedly favours it.
import type { KANTE_BOARD, BoardDeparture } from './engine-departures.ts';
import type { SIGNLOC } from './signloc.ts';
import type { LineLike } from './app/journey-steps.ts';
import type { ToastText } from './toast.ts';
import type { KanteAsk, KanteError, KanteFailure } from './engine.ts';
import { DueState, wordOf, type DueRequestSchema, type DueResponse } from './kante-api.ts';
import { swissHm } from './swiss-time.ts';
import { cameraNow, onCompass } from './compass.ts';

// ---- what the page gives Scan (src/extensions/ar/index.ts) ----

export type StopVisionMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
/** One edge of a stop as Scan reads it: its name on the sign ("7", "H", '' = none), the comparable form, the place. */
export interface StopVisionEdge { ref: string; key: string; ll: LngLat; /** compass direction of travel of the vehicles stopping there */ bearing?: number | null }
/** A stop of the page's PLATFORMS (src/app/platforms.ts): the fields Scan reads. */
export interface StopVisionStop { name: string; mode: StopVisionMode; edges: StopVisionEdge[] }
/** Where the user is: the place, its accuracy in metres and the age of the fix in ms. */
export interface StopVisionPosition { ll: LngLat; acc: number; age: number }
/** The page's functions and data Scan works with. */
export interface StopVisionHooks {
  /** Every stop by UIC number ("8507000"): the page's PLATFORMS, or a Map. */
  PLATFORMS: { get(uic: string): StopVisionStop | undefined; [Symbol.iterator](): Iterator<[string, StopVisionStop]> };
  /** The line's badge as the page draws it; without it Scan writes the line number itself. */
  badge?(line: LineLike): HTMLElement;
  /** null = no position (yet, or location is off). */
  position(): StopVisionPosition | null;
  /** Close Scan and show the stop on the map; edge: index into the stop's edges, null = the stop as a whole. */
  openStop(uic: string, edge: number | null): void;
  toast(text: ToastText): void;
  /** The element that opened Scan/AR, captured before any async load or visibility hide blurs it. */
  opener?: HTMLElement | null;
  onClose?(): void;
  /** The next ride of the journey under way (null: no journey): where it leaves from, for "this side / across the road". */
  route?(): StopVisionRoute | null;
  /** What is about to stop at a place, from the Kante engine's Due; null without the engine or the feature. */
  due?(req: KanteAsk<typeof DueRequestSchema>): Promise<DueResponse | null>;
  /** The departure boards of the Kante engine (engine-departures.ts); without them Scan lists no departures. */
  board?: typeof KANTE_BOARD;
  /** The page's sign parser (signloc.ts), once the 3D view has loaded it; without it Scan reads platform names itself. */
  signs?(): typeof SIGNLOC | null;
  /** The AR camera runs on top: the photo model (DINOv2) stays unloaded, its CPU goes to the vehicle detector and OCR.
   *  It is a live view only: no photo button. */
  ar?: boolean;
  /** Ask for the camera again (after it stopped, or was refused and you tap to retry); default: the back camera. */
  camera?(): Promise<MediaStream>;
  /** The page's PP-OCR reader (the AR camera's display reader, src/ppocr-reader.ts), shared rather than opened twice;
   *  null: not available now. Without the hook Scan opens its own. */
  reader?(): Promise<OcrReader | null>;
}
export interface StopVisionRoute {
  uic: string;
  name: string;
  /** index into the stop's edges; null when only the stop is known */
  edge: number | null;
  /** the edge is the timetable's (named platform), not inferred from the direction of travel */
  exact: boolean;
  line: string;
  to?: string;
  /** ISO time, live where known */
  time?: string;
  /** what the Kante engine says about this ride now (Due) */
  live?: StopVisionRouteLive;
}
/** The engine's view of the ride (checkRoute): found at the stop, its edge, and how far away it is. */
export interface StopVisionRouteLive {
  key: string;
  at: number;
  found: boolean;
  edge?: number | null;
  exact?: boolean;
  state?: 'approaching' | 'at-stop' | 'departed';
  etaS?: number | null;
  delayS?: number | null;
}
/** A box in picture pixels. */
export interface ScanBox { x0: number; y0: number; x1: number; y1: number }
/** A word OCR read: normalised (n: glued, toks: its words), where, how tall, on which line, how sure (0–100). */
export interface ScanWord { /** as read */ text: string; n: string; toks: string[]; box: ScanBox; h: number; block: number; line: number; conf: number }
/** The 'scan:words' event: every word of one reading, its box in picture pixels (width × height) and its confidence (0–100). */
/** capturedAt: Date.now() when the picture the words come from was taken (OCR takes a second or more on a phone). */
export interface ScanWordsDetail { words: Array<{ text: string; box: ScanBox; conf: number }>; width: number; height: number; tap: boolean; capturedAt: number }
/** The words of one reading, by line, with the typical and the biggest text height of the confident ones. */
export interface ScanLayout { words: ScanWord[]; lines: ScanWord[][]; medianH: number; maxH: number; confident: number }
/** A stop whose name was read: how well (0–1), which of its names, where and how big. */
export interface ScanNameHit { c: StopVisionCandidate; best: number; what: string; box?: ScanBox; h: number }
/** The sign outlined in the picture. h0: the heading when it was read; ok: recognised; warn: a sign/GPS conflict. */
/** label: the stop's name (as written: never sent to the page's translation), note: words after it (" · not here"). */
export interface ScanHighlight { box: ScanBox; name?: ScanBox | null; label: string; note?: string; at: number; h0: number | null; ok?: boolean; warn?: boolean; uic?: string }
/** A stop name read clearly, far from the GPS position. */
export interface ScanConflict { c: StopVisionCandidate; what: string; dist: number; at: number }
/** Two edges facing each other across one road, and which one you are at: mine/other, how clear (|offset| / GPS accuracy). */
export interface ScanSide { mine: number; other: number; conf: number; across: number; near: number }
/** The edge you stand at (i null: not clear; pair: the two it is between). */
export interface ScanStand { i: number | null; other?: number | null; why?: string; maybe?: boolean; unsure?: boolean; pair?: [number, number] }
// ---- what Scan knows while it runs (seen from outside through STOPVISION._debug) ----

/** A stop around the user (or, without a position, one whose name was read), with how well it fits. */
export interface StopVisionCandidate {
  uic: string;
  st: StopVisionStop;
  /** Metres to its nearest edge; 0 without a position. */
  dist: number;
  /** Index of that edge. */
  nearEdge: number;
  /** The names a sign could show, normalised: "Bern, Zytglogge" → ["bern zytglogge", "zytglogge"]. */
  variants: string[];
  // set by score():
  /** Is one of its edges in front of the camera; null = no compass. */
  ahead?: boolean | null;
  /** The edge nearest to where the camera points. */
  aheadEdge?: number;
  /** Score from location and compass alone. */
  geo?: number;
  /** The best stop by location and compass, clearly. */
  geoTop?: boolean;
  score?: number;
}
/** A reference photo of a stop, decoded from a tile. */
export interface StopVisionPhoto {
  src: StopImagesSource;
  prov: StopImagesProvenance;
  /** The edge it shows, when that is known. */
  edge: number | null;
  /** Compass direction it was taken in. */
  head: number | null;
  ref: string;
  credit: string;
  licence: string;
  /** Address of a small picture (Mapillary has none) and of the photo's page. */
  thumb: string | null;
  page: string;
  /** The fingerprint and its length. */
  emb: { v: Int8Array; n: number };
}
/** One departure on the sheet. */
export interface StopVisionDeparture {
  /** When it is expected to leave, ms. */
  time: number;
  /** Minutes late. */
  delay: number;
  line: string;
  cat: string;
  to: string;
  /** The edge it leaves from (index), null = unknown. */
  edge: number | null;
  /** Every edge it leaves from ([] = the engine does not place it on one). */
  edges: number[];
  raw: BoardDeparture;
}
/** What has been found out about one stop. Every part is missing until it has been looked at. */
export interface StopVisionEvidence {
  /** How well the stop's name fits the text read (0–1), when, and which of its names. */
  ocr?: number;
  ocrAt?: number;
  ocrWhat?: string;
  /** Not just one of several names read at once (signs also list destinations). */
  ocrUnique?: boolean;
  /** The name read is more than a word like "Bahnhof". */
  ocrStrong?: boolean;
  /** Edge named on a sign ("Kante C"). */
  edgeOcr?: number;
  edgeOcrAt?: number;
  /** Edge that a destination read on a sign leaves from. */
  edgeDest?: number | null;
  edgeDestAt?: number;
  destWhat?: string;
  /** How many of the stop's line numbers were read (0 when fewer than two), and when. */
  lines?: number;
  linesAt?: number;
  /** The edge from destinations was found without the stop's name on the same sign: a guess. */
  edgeDestWeak?: boolean;
  /** Where its name and sign were read in the picture (picture pixels). */
  signBox?: ScanBox | null;
  nameBox?: ScanBox | null;
  /** Photo similarity of the best reference photo, that photo, and how far above the median of the stops around. */
  vis?: number;
  visRef?: StopVisionPhoto;
  visRel?: number;
  visAt?: number;
  /** Frames in a row in which the photos clearly favoured this stop. */
  visStreak?: number;
  /** Live departures: null = could not be loaded. */
  departures?: StopVisionDeparture[] | null;
  depBusy?: boolean;
  depFailed?: boolean;
  /** Why the departures could not be loaded: the engine is switched off for the page, or cannot be reached. */
  depWhy?: KanteFailure | null;
  /** When departures were asked last (ms), and when they last came in. */
  depAt?: number;
  depOkAt?: number;
}
/** Which edge of a stop the camera looks at and how that is known; maybe = a guess. */
export interface StopVisionEdgeGuess { i: number; why: string; maybe?: boolean }
/** A photo tile in memory: its data, the photos decoded so far, when it was last needed. */
export interface StopVisionTile {
  s: Record<string, StopImagesPhoto[]>;
  d: Record<string, StopImagesLines[]>;
  refs: Map<string, StopVisionPhoto[]>;
  at: number;
  /** Still loading: the pack file it comes in. */
  pack?: string;
}
/** What bench() measured (scan-bench.html). Times in ms. */
export interface StopVisionBenchResult {
  ocrLoadMs: number;
  modelLoadMs: number;
  /** Where the image model ran: in a worker or on the page. */
  engine: '-' | 'worker' | 'page';
  /** Where the sign reader ran (src/ppocr-reader.ts). */
  ocrEngine: '-' | 'worker' | 'page';
  /** The text read last; missing with 0 runs. */
  text?: string;
  photoMs: { p50: number; p95: number };
  ocrMs: { p50: number; p95: number };
}
export interface StopVisionDebug {
  evidence: Map<string, StopVisionEvidence>;
  candidates(): StopVisionCandidate[];
  tiles: Map<string, StopVisionTile>;
  matchIn(tokens: string[], variant: string): number;
  nameVariants(name: string): string[];
  norm(s: string | null | undefined): string;
  distinctive(variant: string): boolean;
  useText(text: string, wasTap: boolean): Promise<void>;
  setApp(hooks: StopVisionHooks): void;
  recognised(c: StopVisionCandidate): 'sign' | 'photo' | null;
  findCandidates(): void;
  score(): void;
  edgeOf(c: StopVisionCandidate): StopVisionEdgeGuess | null;
}

/** How Scan reads signs with PP-OCR (ppocr.ts; the AR camera's displays use PPOCR_LIMITS as they are): the whole picture
 *  at 1280 px on its long side, up to 30 lines, each line read as the detector boxed it. Chosen on 162 stop-sign photos
 *  (tools/scan-ocr-bench/): 960 px read fewer names; the AR's 20 % taller lines doubled letters ("Beleeveeplatz"). */
export const SIGN_LIMITS: Partial<OcrLimits> = { DET_SIDE: 1280, MAX_LINES: 30, REC_PAD_Y: 0 };
/** The longest side of the picture given to the reader (a phone photo is shrunk to this first). */
const READ_MAX = 1920;
const INPUT = 224;
const MEAN = [0.485, 0.456, 0.406];
const STD = [0.229, 0.224, 0.225];
const IDENTITY: Partial<Record<StopImagesProvenance, number>> = { wd: 1, cat: 1, osm: 1 }; // photos tied to the stop by identity, not just by place
// Photo similarity (cosine of the stored fingerprints). Measured on 1,200 photos of 313 Bern + Zürich stops
// (python3 tools/build_stop_images.py --calibrate): photos of the same stop have a median similarity of 0.48,
// photos of other stops within 600 m 0.30; picking the stop by photo alone is right only ~50–55 % of the time,
// whatever the threshold. So a photo match only counts as recognition when the location agrees with it.
const VIS_MIN = 0.6;     // below this nothing in the picture looks like any reference photo
const VIS_MARGIN = 0.05; // best stop must beat the runner-up by this much…
const VIS_FRAMES = 3;    // …in this many frames in a row

type LoadState = 'idle' | 'loading' | 'ready' | 'failed';
interface ScanUI {
  root: HTMLElement; video: HTMLVideoElement; still: HTMLImageElement; ar: HTMLDivElement; ring: HTMLDivElement;
  status: HTMLDivElement; sheet: HTMLDivElement; debug: HTMLPreElement; tags: Map<string, HTMLDivElement>; shownKey: string;
  hl: SVGSVGElement; hlLabel: HTMLDivElement;
}
// The live camera or the photo taken instead: a video has the one pair of sizes, a picture the other
interface FrameSize { videoWidth?: number; videoHeight?: number; naturalWidth?: number; naturalHeight?: number }
type Frame = (HTMLVideoElement | HTMLImageElement) & FrameSize;
/** A part of the picture, in picture pixels. */
export interface Region { x: number; y: number; w: number; h: number }
interface ServedLine { edge: number | null; line: string | null; to: string | null }
interface ScanPca { k: number; mean: Float32Array; w: Int8Array; scale: Float32Array }
// what the model worker answers
interface EmbedReply { type: 'emb'; id: number; v: Float32Array; ms: number }
type ModelReply = { type: 'ready' } | EmbedReply | { type: 'error'; id?: number; message: string };
interface PendingEmbed { resolve: (m: EmbedReply) => void; reject: (e: Error) => void }
interface PhotoMatch { c: StopVisionCandidate; sim: number; ref: StopVisionPhoto }
interface ScanStats {
  frames: number[]; ocr: number[]; photo: number[]; engine: StopVisionBenchResult['engine'];
  modelLoadMs: number; ocrLoadMs: number; ocrWhere: OcrReader['where'] | '-'; longFrames: number;
}

let app: StopVisionHooks | null = null;          // hooks from index.html
let ui: ScanUI | null = null;           // DOM
let stream: MediaStream | null = null;
let running = false;
let heading: number | null = null;      // degrees, where the camera looks; null = unknown
let headingAcc = 30;     // degrees
let headingAt = 0;
let candidates: StopVisionCandidate[] = [];     // stops around you, scored
let candidatesBy = '';   // 'gps' (around you) or 'sign' (no position: stops whose name was read)
let highlight: ScanHighlight | null = null; // the sign found in the picture (box in picture px, heading then, ok, warn)
let conflict: ScanConflict | null = null;   // a clearly read stop name that is not around you
const evidence = new Map<string, StopVisionEvidence>(); // uic → { ocr, ocrAt, ocrWhat, edgeOcr, vis, visRef, visStreak, departures }
const tiles = new Map<string, StopVisionTile>();    // photo tiles loaded: key → { uic: refs }
let modelState: LoadState = 'idle';
let ocr: OcrReader | null = null, ocrOwn = false, ocrState: LoadState = 'idle', ocrFailedAt = 0;
let lastOcr = 0, lastVis = 0;
let tapRead: { x: number; y: number } | null = null;      // { x, y } in video pixels: read the sign there next

let stillImage: string | null = null;   // a photo taken with the file input instead of the live camera
let stillFrames = 0;     // photo comparisons done on that photo (one is enough: it does not change)
let stillReads = 0;      // sign readings done on it
let noCamera = false;    // camera refused: nothing to read until a photo is taken (or, in AR, until a tap retries)
// The live camera: 'starting' (asked, no picture yet), 'live', 'paused' (the browser would not play it by itself, e.g.
// iOS in Low Power Mode: a tap starts it), 'failed' (refused or busy: a tap asks again).
let camState: 'starting' | 'live' | 'paused' | 'failed' = 'starting';
let camWatch: ReturnType<typeof setInterval> | null = null;
let camAsking = false;   // a new camera is being asked for
let sourceGen = 0;       // +1 whenever the picture source changes (a photo chosen): older readings are dropped

// ---------------------------------------------------------------- small helpers
const toRad = Math.PI / 180;
const angleDiff = (a: number, b: number) => Math.abs(((a - b + 540) % 360) - 180);
// Is a reading still current? With the live camera it fades after a while (you have moved on); a photo does not change.
const fresh = (at: number | undefined, ms: number) => !!at && (!!stillImage || Date.now() - at < ms);
const norm = (s: string | null | undefined) => String(s || '').normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
function lev(a: string, b: string) {
  if (a === b) return 0;
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    for (let j = 1; j <= b.length; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    prev = cur;
  }
  return prev[b.length];
}
const ratio = (a: string, b: string) => 1 - lev(a, b) / Math.max(a.length, b.length, 1);
function loadScript(src: string) {
  return new Promise<Event>((resolve, reject) => {
    const s = document.createElement('script');
    s.src = src; s.async = true;
    s.onload = resolve; s.onerror = () => reject(new Error('could not load ' + src));
    document.head.appendChild(s);
  });
}
const GENERIC = new Set(['bahnhof', 'station', 'gare', 'stazione', 'post', 'dorf', 'zentrum', 'centre', 'centro', 'nord', 'sud', 'ost', 'west', 'bhf', 'sbb', 'cff', 'ffs']);
// What a sign would show: "Bern, Zytglogge" → "zytglogge" (and the full name); "Muri bei Bern" → itself
function nameVariants(name: string) {
  const parts = String(name).split(',').map((p) => norm(p)).filter(Boolean);
  const out = new Set([parts.join(' ')]);
  if (parts.length > 1) out.add(parts[parts.length - 1]);
  return [...out].filter((v) => v.replace(/ /g, '').length >= 4);
}
const distinctive = (v: string) => v.split(' ').some((t) => t.length >= 4 && !GENERIC.has(t));

// Best fuzzy match of a name in OCR text: compare with every run of words of about the same length
function matchIn(tokens: string[], variant: string) {
  const want = variant.replace(/ /g, '');
  const k = variant.split(' ').length;
  let best = 0;
  for (let n = Math.max(1, k - 1); n <= k + 1; n++) {
    for (let i = 0; i + n <= tokens.length; i++) {
      const got = tokens.slice(i, i + n).join('');
      if (Math.abs(got.length - want.length) > want.length * 0.4) continue;
      best = Math.max(best, ratio(got, want));
      if (best === 1) return 1;
    }
  }
  return best;
}

// ---------------------------------------------------------------- styles + screen
const CSS = `
  .sv { position: fixed; inset: 0; z-index: 100; background: #000; color: #fff; overflow: hidden; touch-action: manipulation;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Arial, sans-serif; }
  .sv video, .sv .sv-still { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; }
  .sv .sv-still { display: none; }
  .sv.still .sv-still { display: block; }
  .sv.still video { visibility: hidden; }
  .sv-top { position: absolute; left: 0; right: 0; top: 0; z-index: 4; padding: calc(env(safe-area-inset-top) + 12px) 12px 28px;
            display: flex; gap: 10px; align-items: flex-start; background: linear-gradient(rgba(0,0,0,.55), transparent); }
  .sv-btn { flex: none; width: 44px; height: 44px; border-radius: 50%; border: 0; display: grid; place-items: center;
            background: rgba(28,28,30,.72); color: #fff; backdrop-filter: blur(14px); -webkit-backdrop-filter: blur(14px); cursor: pointer; }
  .sv-btn svg { width: 22px; height: 22px; }
  /* the only way out on screen, in the corner a right thumb reaches worst: 60 × 60 to tap, as drawn */
  .sv-close { position: relative; }
  .sv-close::before { content: ""; position: absolute; inset: -8px; border-radius: 50%; }
  .sv-status { flex: 1; min-width: 0; padding-top: 4px; font-size: 13px; line-height: 1.35; text-shadow: 0 1px 3px rgba(0,0,0,.6); }
  .sv-status b { display: block; font-size: 16px; font-weight: 600; }
  .sv-status:empty { display: none; }
  .sv-ar { position: absolute; inset: 0; pointer-events: none; }
  .sv-tag { position: absolute; left: 0; top: 0; transform: translate(-50%, -100%); display: flex; flex-direction: column; align-items: center;
            transition: opacity .25s ease; will-change: transform; }
  .sv-tag > span { display: flex; align-items: center; gap: 6px; max-width: 44vw; padding: 6px 10px 6px 6px; border-radius: 18px;
                 background: rgba(28,28,30,.78); backdrop-filter: blur(12px); -webkit-backdrop-filter: blur(12px);
                 font-size: 13px; font-weight: 600; white-space: nowrap; box-shadow: 0 2px 10px rgba(0,0,0,.35); }
  .sv-tag > span em { font-style: normal; overflow: hidden; text-overflow: ellipsis; }
  .sv-tag small { font-weight: 500; color: #c7c7cc; }
  .sv-tag i { width: 2px; height: 26px; background: rgba(255,255,255,.75); }
  .sv-tag.hit > span { background: var(--navy, #344D77); outline: 2px solid #fff; }
  .sv-ic { flex: none; width: 24px; height: 24px; border-radius: 50%; display: grid; place-items: center; background: #fff; color: #1c1c1e; }
  .sv-ic svg { width: 15px; height: 15px; }
  .sv-ref { flex: none; min-width: 22px; height: 22px; padding: 0 5px; border-radius: 11px; display: grid; place-items: center;
            background: #fff; color: #1c1c1e; font-size: 12px; font-weight: 700; }
  .sv-ring { position: absolute; width: 64px; height: 64px; margin: -32px 0 0 -32px; border: 2px solid #fff; border-radius: 12px;
             pointer-events: none; opacity: 0; transition: opacity .3s ease; }
  .sv-ring.on { opacity: 1; animation: sv-pulse 1s ease infinite; }
  @keyframes sv-pulse { 50% { transform: scale(1.12); } }
  .sv-sheet { position: absolute; left: 0; right: 0; bottom: 0; padding: 14px 16px calc(env(safe-area-inset-bottom) + 14px);
              max-height: 58vh; overflow-y: auto; border-radius: 22px 22px 0 0; background: rgba(28,28,30,.86);
              backdrop-filter: blur(20px); -webkit-backdrop-filter: blur(20px); }
  .sv-hint { margin: 0; font-size: 14px; color: #c7c7cc; }
  .sv-retry { margin-top: 8px; min-height: 44px; padding: 8px 14px; border: 0; border-radius: 12px; background: rgba(255,255,255,.14); color: inherit; font-size: 14px; font-weight: 600; cursor: pointer; }
  .sv-main { display: flex; gap: 12px; align-items: center; }
  .sv-main .sv-ic { width: 40px; height: 40px; }
  .sv-main .sv-ic svg { width: 24px; height: 24px; }
  .sv-main div { min-width: 0; flex: 1; }
  .sv-main b { display: block; font-size: 19px; font-weight: 700; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .sv-main small { display: block; font-size: 13px; color: #c7c7cc; }
  .sv-state { display: inline-block; margin-bottom: 8px; padding: 3px 9px; border-radius: 10px; font-size: 12px; font-weight: 700;
              letter-spacing: .02em; text-transform: uppercase; background: rgba(255,255,255,.14); }
  .sv-state.ok { background: #2f9e5b; }
  .sv-why { display: flex; flex-wrap: wrap; gap: 6px; margin: 10px 0 0; padding: 0; list-style: none; }
  .sv-why li { padding: 4px 9px; border-radius: 10px; background: rgba(255,255,255,.1); font-size: 12px; color: #e5e5ea; }
  .sv-why li.on { background: rgba(47,158,91,.35); color: #fff; }
  .sv-deps { list-style: none; margin: 10px 0 0; padding: 0; }
  .sv-deps li { display: flex; align-items: center; gap: 8px; padding: 7px 0; border-top: 1px solid rgba(255,255,255,.1); font-size: 15px; }
  .sv-deps time { flex: none; min-width: calc(44px * var(--tz, 1)); font-weight: 600; font-variant-numeric: tabular-nums; white-space: nowrap; }
  .sv-deps .sv-line { flex: none; min-width: 30px; padding: 2px 6px; border-radius: 6px; background: #fff; color: #1c1c1e; font-size: 13px; font-weight: 700; text-align: center; }
  .sv-deps .sv-to { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .sv-deps .sv-late { color: #ff9fbf; font-size: 13px; font-weight: 600; }
  .sv-actions { display: flex; gap: 8px; margin-top: 12px; }
  .sv-actions button { flex: 1; height: 44px; border: 0; border-radius: 12px; font-size: 15px; font-weight: 600; cursor: pointer;
                       background: var(--navy, #344D77); color: #fff; }
  .sv-actions button.sec { background: rgba(255,255,255,.14); }
  .sv-photo { display: flex; gap: 10px; align-items: center; margin-top: 12px; font-size: 12px; color: #aeaeb2; }
  .sv-photo img { flex: none; width: 56px; height: 42px; object-fit: cover; border-radius: 6px; background: #333; }
  a.sv-photo { min-height: 44px; color: #c7c7cc; text-decoration: none; }
  a.sv-photo span { text-decoration: underline; }
  .sv-alt { list-style: none; margin: 12px 0 0; padding: 0; }
  .sv-alt li { border-top: 1px solid rgba(255,255,255,.1); }
  .sv-alt button { display: flex; align-items: center; gap: 10px; width: 100%; min-height: 48px; padding: 8px 0; border: 0; background: none;
                   color: inherit; font: inherit; font-size: 14px; text-align: left; cursor: pointer; }
  .sv-alt button > span:not(.sv-ic) { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .sv-alt button small { color: #aeaeb2; }
  .sv-file { display: none; }
  .sv-hl { position: absolute; inset: 0; width: 100%; height: 100%; pointer-events: none; }
  .sv-hl-box { fill: none; stroke: #fff; stroke-width: 3; filter: drop-shadow(0 0 6px rgba(255,255,255,.8)); }
  .sv-hl-box.ok { stroke: #34c759; filter: drop-shadow(0 0 8px rgba(52,199,89,.9)); }
  .sv-hl-box.warn { stroke: #ff9f0a; filter: drop-shadow(0 0 8px rgba(255,159,10,.9)); }
  .sv-hl-label { position: absolute; padding: 4px 10px; border-radius: 10px; background: #fff; color: #1c1c1e;
                 font-size: 13px; font-weight: 700; pointer-events: none; white-space: nowrap; box-shadow: 0 2px 8px rgba(0,0,0,.35); }
  .sv-hl-label.ok { background: #34c759; color: #fff; }
  .sv-hl-label.warn { background: #ff9f0a; color: #1c1c1e; }
  .sv-tag > span { border: 1px dashed rgba(255,255,255,.45); } /* map-based pins: approximate, unlike the outlined sign */
  .sv-place { list-style: none; margin: 10px 0 0; padding: 0; }
  .sv-place li { padding: 8px 10px; margin-top: 6px; border-radius: 10px; background: rgba(255,255,255,.08); font-size: 14px; line-height: 1.35; }
  .sv-place li.muted { color: #aeaeb2; }
  .sv-place li.route { background: rgba(74,106,163,.45); }
  .sv-place li.ok { background: rgba(47,158,91,.45); }
  .sv-place li.warn { background: rgba(255,159,10,.32); }
  .sv-state.warn { background: #b26a00; }
  .sv-debug { position: absolute; left: 12px; right: 12px; top: calc(env(safe-area-inset-top) + 64px); margin: 0; padding: 8px 10px; border-radius: 10px;
              background: rgba(0,0,0,.66); color: #9f9; font: 11px/1.45 ui-monospace, Menlo, Consolas, monospace; white-space: pre-wrap; overflow-wrap: anywhere; pointer-events: none; display: none; }
  .sv.debug .sv-debug { display: block; }
  @media (prefers-reduced-motion: reduce) {
    .sv-ring.on { animation: none; }
    .sv-ring, .sv-tag { transition: none; }
  }
  `;

const ICONS = {
  train: '<path d="M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4M8.5 13.5h.01M15.5 13.5h.01"/>',
  tram: '<path d="M8 2h8M12 2v3M7 5h10a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2zM5 12h14M9 18l-2 4M15 18l2 4"/>',
  bus: '<path d="M6 3h12a2 2 0 0 1 2 2v11a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zM4 11h16M7 18v3M17 18v3M8 14.5h.01M16 14.5h.01"/>',
  boat: '<path d="M3 17l2 4h14l2-4zM6 17V9h12v8M12 3v6M9 6h6"/>',
  cable: '<path d="M2 4l20 4M12 6v4M7 10h10a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-6a2 2 0 0 1 2-2zM5 15h14"/>',
};
const icon = (mode: StopVisionMode) => {
  const s = $('span', 'sv-ic');
  s.innerHTML = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONS[mode] || ICONS.bus}</svg>`;
  return s;
};
const MODE_WORD = { train: 'Train station', tram: 'Tram stop', bus: 'Bus stop', boat: 'Boat pier', cable: 'Cable car' };
const EDGE_WORD = (mode: StopVisionMode) => (mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay');

function buildUI() {
  if (!document.getElementById('sv-css')) {
    const st = document.createElement('style');
    st.id = 'sv-css'; st.textContent = CSS;
    document.head.appendChild(st);
  }
  const root = $('section', 'sv');
  root.setAttribute('role', 'dialog');
  root.setAttribute('aria-modal', 'true');
  root.setAttribute('aria-label', app!.ar ? 'AR camera' : 'Scan for stops');
  const video = $('video');
  video.setAttribute('playsinline', ''); video.muted = true; video.autoplay = true;
  const still = $('img', 'sv-still');
  still.alt = '';
  const ar = $('div', 'sv-ar');
  const ring = $('div', 'sv-ring');
  const top = $('div', 'sv-top');
  const close = $('button', 'sv-btn sv-close');
  close.type = 'button'; close.setAttribute('aria-label', app!.ar ? 'Close AR camera' : 'Close scan');
  close.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" aria-hidden="true"><path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/></svg>';
  const status = $('div', 'sv-status');
  status.setAttribute('role', 'status');
  const shoot = $('button', 'sv-btn');
  shoot.type = 'button'; shoot.setAttribute('aria-label', 'Use a photo instead');
  shoot.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 8h3l2-3h6l2 3h3v11H4z"/><circle cx="12" cy="13" r="3.5"/></svg>';
  const file = $('input', 'sv-file');
  file.type = 'file'; file.accept = 'image/*'; file.setAttribute('capture', 'environment');
  if (app!.ar) top.append(close, status); // AR is a live view only: no photo instead
  else top.append(close, status, shoot);
  const sheet = $('div', 'sv-sheet');
  sheet.setAttribute('aria-live', 'polite');
  const debug = $('pre', 'sv-debug');
  const hl = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  hl.setAttribute('class', 'sv-hl'); hl.setAttribute('aria-hidden', 'true'); hl.style.display = 'none';
  const hlLabel = $('div', 'sv-hl-label'); hlLabel.style.display = 'none';
  root.append(video, still, hl, ar, hlLabel, ring, top, sheet, file, debug);
  // diagnostics for developer mode
  if (developerMode()) root.classList.add('debug');
  document.body.appendChild(root);
  close.addEventListener('click', closeScan);
  shoot.addEventListener('click', () => file.click());
  file.addEventListener('change', () => { if (file.files![0]) useStill(file.files![0]); file.value = ''; });
  // Tap the picture to read the sign there
  root.addEventListener('click', (e) => {
    const over = e.target instanceof Element && !!e.target.closest('.sv-ar, .ar-layer'); // the drawing on top of the picture
    if (e.target !== video && e.target !== still && !over) return;
    // no picture yet: the tap starts the camera (still paused) or asks for it again (refused, busy)
    if (!stillImage && camState === 'paused') { playCamera(session); return; }
    if (!stillImage && camState === 'failed') { askCamera(session); return; }
    const src = stillImage ? still : video;
    const p = toSourcePx(src, e.clientX, e.clientY);
    if (!p) return;
    tapRead = p;
    ring.style.left = e.clientX + 'px'; ring.style.top = e.clientY + 'px';
    ring.classList.add('on');
    lastOcr = 0;
  });
  document.addEventListener('keydown', onKey);
  return { root, video, still, ar, ring, status, sheet, debug, hl, hlLabel, tags: new Map(), shownKey: '' };
}
const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') closeScan(); };

// Screen point → pixel in the video/photo (object-fit: cover)
function toSourcePx(el: Frame, cx: number, cy: number) {
  const w = el.videoWidth || el.naturalWidth, h = el.videoHeight || el.naturalHeight;
  if (!w || !h) return null;
  const r = el.getBoundingClientRect();
  const s = Math.max(r.width / w, r.height / h);
  return { x: (cx - r.left - (r.width - w * s) / 2) / s, y: (cy - r.top - (r.height - h * s) / 2) / s };
}

function setStatus(title: string, detail: string) {
  ui!.status.replaceChildren($('b', null, title), document.createTextNode(detail || ''));
}

// ---------------------------------------------------------------- compass
// Where the back camera points: the page's compass (src/compass.ts cameraNow(): true north, smoothed, from the readings
// not looking steeply down), read since Scan opened, as sure as the newest reading says
function onCompassReading() {
  const c = cameraNow(true);
  if (!c || c.at < compassFrom) return; // gone, or none yet: what was read last goes stale (headingOk())
  heading = c.deg;
  headingAcc = c.acc;
  headingAt = c.at;
}
let stopCompass: (() => void) | null = null, compassFrom = 0;
const headingOk = () => heading != null && Date.now() - headingAt < 3000;

// Horizontal field of view of what is on screen (≈ 75° diagonal phone camera, cropped by object-fit: cover)
function screenFov() {
  const el: Frame = stillImage ? ui!.still : ui!.video;
  const w = el.videoWidth || el.naturalWidth || 3, h = el.videoHeight || el.naturalHeight || 4;
  const full = 2 * Math.atan(Math.tan(37.5 * toRad) * w / Math.hypot(w, h)) / toRad;
  const sw = ui!.root.clientWidth, sh = ui!.root.clientHeight;
  const visible = Math.min(1, (sw / sh) / (w / h));
  return 2 * Math.atan(Math.tan(full / 2 * toRad) * visible) / toRad;
}

// ---------------------------------------------------------------- candidates (geometry)
function position() {
  const p = app!.position();
  return p && p.ll && p.age < 120000 && p.acc < 500 ? p : null;
}

function findCandidates() {
  const pos = position();
  if (!pos) { if (candidatesBy === 'gps') { candidates = []; candidatesBy = ''; } return; }
  const radius = Math.min(600, Math.max(150, 3 * pos.acc + 60));
  const out: StopVisionCandidate[] = [];
  // (an edge further north or south than the radius is further away than it: not measured, of ~52,000 edges, every 3 s)
  const dLat = (radius + 1) / M_PER_DEG, lat0 = pos.ll[1] - dLat, lat1 = pos.ll[1] + dLat;
  for (const [uic, st] of app!.PLATFORMS) {
    let best = Infinity, bestI = 0;
    st.edges.forEach((e, i) => {
      if (e.ll[1] < lat0 || e.ll[1] > lat1) return;
      const d = distM(pos.ll, e.ll);
      if (d < best) { best = d; bestI = i; }
    });
    if (best <= radius) out.push({ uic, st, dist: best, nearEdge: bestI, variants: nameVariants(st.name) });
  }
  out.sort((a, b) => a.dist - b.dist);
  candidates = out.slice(0, 40);
  candidatesBy = 'gps';
  loadTilesAround(pos.ll);
}

// How well each candidate fits what the camera sees → candidates sorted by score, with the reasons
function score() {
  const pos = position();
  const fov = screenFov();
  const useHeading = headingOk() && pos && !stillImage;
  for (const c of candidates) {
    const ev = evidence.get(c.uic) || {};
    const acc = pos ? pos.acc : 50;
    let s = -c.dist / (40 + acc);              // distance prior
    c.ahead = null;
    if (useHeading) {
      // is any of its edges in front of the camera? (bearing from you to the edge, not the edge's own direction)
      const slack = fov / 2 + Math.min(40, headingAcc);
      let bestOff = 180;
      c.st.edges.forEach((e, i) => {
        const off = angleDiff(bearingDeg(pos.ll, e.ll), heading!);
        if (off < bestOff) { bestOff = off; c.aheadEdge = i; }
      });
      c.ahead = bestOff <= slack;
      s += c.ahead ? 0.8 : -Math.min(1.5, (bestOff - slack) / 40); // soft: compasses can be off by tens of degrees
    }
    c.geo = s; // location + compass only
    if (fresh(ev.ocrAt, 12000) && ev.ocr! >= 0.72) s += (ev.ocrUnique ? 6 : 1.5) * (ev.ocr! - 0.6) / 0.4; // the sign's own name dominates; names merely listed on it (destinations) count little
    if (ev.lines && fresh(ev.linesAt, 12000)) s += Math.min(1, 0.4 * ev.lines);
    if (ev.vis != null && ev.visRel != null) s += Math.max(-0.5, Math.min(1.5, ev.visRel * 12)); // tie-breaker
    c.score = s;
  }
  const byGeo = candidates.slice().sort((a, b) => b.geo! - a.geo!);
  candidates.forEach((c) => { c.geoTop = c === byGeo[0] && (byGeo.length < 2 || byGeo[0].geo! - byGeo[1].geo! > 0.15); });
  candidates.sort((a, b) => b.score! - a.score!);
  // keep the stop shown unless another one is clearly better (no flicker between two close scores)
  const keep = prevTop && candidates.includes(prevTop) && candidates[0] !== prevTop && candidates[0].score! - prevTop.score! < 0.3;
  if (keep) candidates.splice(0, 0, ...candidates.splice(candidates.indexOf(prevTop!), 1));
  prevTop = candidates[0] || null;
}

// ---------------------------------------------------------------- reading signs
// The sign reader: the AR camera's PP-OCR reader when the page gives it (app.reader), else Scan opens one itself
// (scan-bench.html), with the models kept in the same Cache Storage. Either reads in a worker (src/ppocr-reader.ts),
// so the camera view keeps moving while a picture is read. A failed load is tried again after 30 s; a reader that broke
// (its worker crashed) is replaced.
/** Scan's readings in the shared reader: given up on when Scan closes (the AR camera's carry on). */
let ocrAbort = new AbortController();
const scanOrt = async () => {
  if (!window.ort) await loadScript(ortDist() + 'ort.wasm.min.js');
  window.ort!.env.wasm.wasmPaths = ortDist();
  return window.ort as unknown as OcrRuntime;
};
async function ensureOcr() {
  if (ocr && ocr.broken) { if (ocrOwn) ocr.release(); ocr = null; ocrOwn = false; ocrState = 'idle'; }
  if (ocr) return ocr;
  if (ocrState === 'loading' || (ocrState === 'failed' && Date.now() - ocrFailedAt < 30000)) return null;
  ocrState = 'loading';
  const t0 = performance.now();
  const mine = session;
  try {
    let m: OcrReader | null, own = false;
    if (app && app.reader) m = await app.reader();
    else { m = await openOcrReader(scanOrt); own = true; }
    if (!m) throw new Error('no reader');
    if (mine !== session || !running) { if (own) m.release(); ocrState = 'idle'; return null; } // closed meanwhile
    ocr = m; ocrOwn = own;
    ocrState = 'ready';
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

// Sharpness of a grey frame (variance of the Laplacian): skip blurred frames
function sharpness(ctx: CanvasRenderingContext2D, w: number, h: number) {
  const d = ctx.getImageData(0, 0, w, h).data;
  const g = new Float32Array(w * h);
  for (let i = 0; i < w * h; i++) g[i] = d[i * 4] * 0.3 + d[i * 4 + 1] * 0.59 + d[i * 4 + 2] * 0.11;
  let sum = 0, sum2 = 0, n = 0;
  for (let y = 1; y < h - 1; y += 2) for (let x = 1; x < w - 1; x += 2) {
    const i = y * w + x;
    const l = 4 * g[i] - g[i - 1] - g[i + 1] - g[i - w] - g[i + w];
    sum += l; sum2 += l * l; n++;
  }
  return sum2 / n - (sum / n) ** 2;
}

function source(): Frame { return stillImage ? ui!.still : ui!.video; }
function sourceSize() { const s = source(); return [s.videoWidth || s.naturalWidth, s.videoHeight || s.naturalHeight] as [w: number, h: number]; }

// The frame (or the part around a tap) as RGBA pixels for PP-OCR, at most READ_MAX px on its long side. No grey, no
// inversion: PP-OCR reads light-on-dark and dark-on-light signs alike.
let ocrCanvasEl: HTMLCanvasElement | null = null;
function ocrImage(region: Region | null) {
  const [w, h] = sourceSize();
  const r = region || { x: 0, y: 0, w, h };
  const scale = Math.min(1, READ_MAX / Math.max(r.w, r.h));
  if (!ocrCanvasEl) ocrCanvasEl = document.createElement('canvas');
  const c = ocrCanvasEl;
  c.width = Math.max(1, Math.round(r.w * scale)); c.height = Math.max(1, Math.round(r.h * scale));
  const ctx = c.getContext('2d', { willReadFrequently: true })!;
  ctx.imageSmoothingEnabled = true; ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(source(), r.x, r.y, r.w, r.h, 0, 0, c.width, c.height);
  return { img: ctx.getImageData(0, 0, c.width, c.height), r }; // r: to put what was read back onto the picture
}

let gateCanvas: HTMLCanvasElement | null = null;
async function readSigns() {
  const mine = session;
  const reader = await ensureOcr();
  if (!reader || !running || !ui || mine !== session) return;
  const [w, h] = sourceSize();
  if (!w) return;
  if (!tapRead && !stillImage) {
    // cheap check on a 160 px copy first: a blurred frame (phone moving) is not worth reading
    if (!gateCanvas) gateCanvas = document.createElement('canvas');
    gateCanvas.width = 160; gateCanvas.height = Math.round(160 * h / w);
    const g = gateCanvas.getContext('2d', { willReadFrequently: true })!;
    g.drawImage(source(), 0, 0, gateCanvas.width, gateCanvas.height);
    if (sharpness(g, gateCanvas.width, gateCanvas.height) < 30) return;
  }
  let region: Region | null = null;
  const tap = tapRead;
  if (tap) {
    const rw = w * 0.7, rh = h * 0.28;
    region = { x: Math.max(0, Math.min(w - rw, tap.x - rw / 2)), y: Math.max(0, Math.min(h - rh, tap.y - rh / 2)), w: rw, h: rh };
  } else if (stillImage && stillReads >= 1) return; // a photo does not change: one reading of all of it is all it gives
  if (stillImage && !tap) stillReads++;
  const gen = sourceGen;
  const capturedAt = pictureTime(source()); // the moment this picture was shown (src/pictime.ts)
  const shot = ocrImage(region);
  const shotHeading = headingOk() ? heading : null;
  const t0 = performance.now();
  const signal = ocrAbort.signal;
  const lines = await reader.read(shot.img, undefined, SIGN_LIMITS, signal) // (waits while the AR camera reads a display)
    .catch((e) => { if (signal.aborted) return null; throw e; }); // Scan closed
  if (!lines) return;
  stats.ocr.push(performance.now() - t0);
  if (!running || mine !== session || gen !== sourceGen) return; // Scan closed, or another picture by now
  if (tap && tapRead === tap) { tapRead = null; ui.ring.classList.remove('on'); }
  const { layout, text } = layoutOf(lines, shot.r);
  // other parts of the app can use the words with their place in the picture (the AR camera: vehicle displays)
  try {
    const [fw, fh] = sourceSize();
    const detail: ScanWordsDetail = { words: layout.words.map((w) => ({ text: w.text, box: w.box, conf: w.conf })), width: fw || 0, height: fh || 0, tap: !!tap, capturedAt };
    window.dispatchEvent(new CustomEvent('scan:words', { detail }));
  } catch (e) {}
  await useText(text, !!tap, layout, shotHeading);
}

// ---- where the words are: PP-OCR's lines → words with boxes in picture pixels
/** PP-OCR's lines (boxes normalised to `r`, the part of the picture read) → Scan's words and the text in reading order
 *  (top to bottom, left to right; PP-OCR gives the biggest line first). Each line is split at its spaces, a word's box
 *  the part of the line its characters take (proportional to their count), its confidence the line's score × 100.
 *  Big lettering keeps every word for matching names (a match with a real stop name is itself the evidence); the
 *  typical text size uses confident words only. Measured with tools/scan-ocr-bench/. */
export function layoutOf(found: OcrWord[], r: Region): { layout: ScanLayout; text: string } {
  const words: ScanWord[] = [];
  const lines = found.slice().sort((a, b) => (Math.abs(a.box[1] - b.box[1]) < Math.min(a.box[3], b.box[3]) / 2 ? a.box[0] - b.box[0] : a.box[1] - b.box[1]));
  lines.forEach((l, li) => {
    const len = l.text.length, x0 = r.x + l.box[0] * r.w, y0 = r.y + l.box[1] * r.h, lw = l.box[2] * r.w, h = l.box[3] * r.h;
    for (const m of l.text.matchAll(/\S+/g)) {
      const toks = norm(m[0]).split(' ').filter(Boolean);
      const n = toks.join('');
      if (!n) continue;
      const box = { x0: x0 + lw * m.index / len, y0, x1: x0 + lw * (m.index + m[0].length) / len, y1: y0 + h };
      words.push({ text: m[0], n, toks, box, h, block: li, line: li + 1, conf: l.score * 100 });
    }
  });
  const hs = words.filter((w) => w.n.length >= 3 && w.conf >= 50).map((w) => w.h).sort((x, y) => x - y);
  const byLine = new Map<number, ScanWord[]>();
  for (const w of words) { if (!byLine.has(w.line)) byLine.set(w.line, []); byLine.get(w.line)!.push(w); }
  const layout = { words, lines: [...byLine.values()], medianH: hs.length ? hs[hs.length >> 1] : 0, maxH: hs.length ? hs[hs.length - 1] : 0, confident: hs.length };
  return { layout, text: lines.map((l) => l.text).join('\n') };
}
const union = (u: ScanBox | null, v: ScanBox): ScanBox => (u ? { x0: Math.min(u.x0, v.x0), y0: Math.min(u.y0, v.y0), x1: Math.max(u.x1, v.x1), y1: Math.max(u.y1, v.y1) } : { ...v });

// Where a stop name is written: the best run of words on one line → { score, box, h }
function locateName(layout: ScanLayout, variant: string): { score: number; box?: ScanBox; h?: number } {
  const want = variant.replace(/ /g, '');
  const k = variant.split(' ').length;
  let best: { score: number; box?: ScanBox; h?: number } = { score: 0 };
  for (const ws of layout.lines) {
    for (let n = Math.max(1, k - 1); n <= k + 1; n++) for (let i = 0; i + n <= ws.length; i++) {
      const run = ws.slice(i, i + n);
      const got = run.map((w) => w.n).join('');
      if (Math.abs(got.length - want.length) > want.length * 0.4) continue;
      const sc = ratio(got, want);
      if (sc > best.score) best = { score: sc, box: run.reduce((u: ScanBox | null, w) => union(u, w.box), null)!, h: run.reduce((t, w) => t + w.h, 0) / run.length };
    }
  }
  return best;
}

// The sign plate around a stop name: the name and the text right under it (lines, destinations, bay letter)
function signRegion(layout: ScanLayout, hit: { box: ScanBox; h: number }): ScanBox {
  const h = hit.h || 20, wName = hit.box.x1 - hit.box.x0;
  let box = { ...hit.box };
  for (const w of layout.words) {
    // smaller lines right under the name and roughly in its column: lines, destinations, bay letter
    if (w.h <= h * 0.9 && w.box.y0 > hit.box.y1 - h * 0.2 && w.box.y1 < hit.box.y1 + 3 * h
        && w.box.x1 > hit.box.x0 - 0.3 * wName && w.box.x0 < hit.box.x1 + 0.6 * wName) box = union(box, w.box);
  }
  const padX = h * 0.35, padY = h * 0.3;
  return { x0: box.x0 - padX, y0: box.y0 - padY, x1: box.x1 + padX, y1: box.y1 + padY };
}
const within = (bx: ScanBox, r: ScanBox) => bx.x0 >= r.x0 && bx.x1 <= r.x1 && bx.y0 >= r.y0 && bx.y1 <= r.y1;

// How well each stop's name fits what was read → [{ c, best, what, box, h }]
async function nameHits(pool: StopVisionCandidate[], tokens: string[], layout: ScanLayout | null | undefined, located: boolean, mine: number): Promise<ScanNameHit[] | null> {
  const hits: ScanNameHit[] = [];
  let sliceAt = performance.now();
  for (const c of pool) {
    if (pool.length > 200 && performance.now() - sliceAt > 8) { // long list: let the screen draw in between
      await new Promise((r) => setTimeout(r, 0));
      sliceAt = performance.now();
      if (mine !== session) return null; // Scan closed meanwhile
    }
    let best = 0, what = '', where: { score: number; box?: ScanBox; h?: number } | null = null;
    for (const v of c.variants) {
      const loc: { score: number; box?: ScanBox; h?: number } = layout && layout.words.length ? locateName(layout, v) : { score: matchIn(tokens, v) };
      let m = loc.score;
      if (!distinctive(v)) m *= 0.85; // "Bahnhof" alone proves little
      // without a position, "Rathaus" fits dozens of towns: the town has to be on the sign too
      if (!located && v !== c.variants[0]) m = m * 0.8 + 0.2 * matchIn(tokens, c.variants[0].slice(0, c.variants[0].length - v.length).trim() || v);
      if (m > best) { best = m; what = v; where = loc; }
    }
    if (best >= 0.72) hits.push({ c, best, what, box: (where && where.box) || undefined, h: (where && where.h) || 0 });
  }
  return hits;
}

// Compare read text with the stops around (or, without a position, all stops)
async function useText(text: string, wasTap: boolean, layout?: ScanLayout | null, shotHeading?: number | null) {
  // other parts of the app can use what was read (indoornav.ts: signs as indoor position evidence)
  try { window.dispatchEvent(new CustomEvent('scan:text', { detail: { text, tap: !!wasTap } })); } catch (e) {}
  const all = norm(text).split(' ').filter(Boolean);
  const tokens = all.filter((t) => t.length >= 2 || /^\d$/.test(t));
  if (!tokens.length) { if (wasTap) app!.toast('No text found there. Move closer to the sign.'); return; }
  const now = Date.now();
  const located = !!position();
  const mine = session;
  const pool = located ? candidates : allStopsMatching(tokens);
  const hits = await nameHits(pool, tokens, layout, located, mine);
  if (!hits) return;
  for (const h of hits) {
    const ev = evidence.get(h.c.uic) || {};
    if (!ev.ocrAt || now - ev.ocrAt > 12000 || h.best >= (ev.ocr || 0)) {
      Object.assign(ev, { ocr: h.best, ocrAt: now, ocrWhat: h.what, ocrUnique: true, ocrStrong: distinctive(h.what) });
      evidence.set(h.c.uic, ev);
    }
  }
  // Which of the names read is the stop's own? On a stop sign the name is the biggest text; the destinations
  // under it are smaller. Without sizes (no layout): the nearest stop, or (no GPS) a clear single winner.
  const bySize = hits.filter((h) => h.h).sort((x, y) => y.h - x.h);
  const sizeWinner = bySize.length > 1 && bySize[0].h >= 1.25 * bySize[1].h ? bySize[0] : null;
  let name: ScanNameHit | null = null;
  const small = (h: ScanNameHit) => layout && layout.confident >= 4 && h.h && h.h < 1.15 * layout.medianH; // as small as most text
  if (hits.length === 1) name = hits[0];
  else if (hits.length > 1) {
    if (sizeWinner) name = sizeWinner;
    else if (located) name = hits.reduce((x, y) => (y.c.dist < x.c.dist ? y : x));
    else {
      hits.sort((x, y) => y.best - x.best);
      if (hits[0].best - hits[1].best >= 0.1) name = hits[0];
    }
    for (const h of hits) if (h !== name) evidence.get(h.c.uic)!.ocrUnique = false;
  }
  if (name && small(name) && !sizeWinner) { evidence.get(name.c.uic)!.ocrUnique = false; }
  else if (name) { const evn = evidence.get(name.c.uic)!; evn.ocrUnique = true; evn.ocrAt = now; } // this pass's verdict counts
  if (!located && hits.length) {
    hits.sort((x, y) => Number(y === name) - Number(x === name) || y.best - x.best);
    // keep the stops read in the last seconds too: each reading pass catches different words
    const earlier = candidatesBy === 'sign' ? candidates.filter((c) => fresh((evidence.get(c.uic) || {}).ocrAt, 12000) && !hits.some((h) => h.c === c)) : [];
    candidates = hits.slice(0, 8).map((h) => h.c).concat(earlier).slice(0, 12);
    candidatesBy = 'sign';
    if (!name) app!.toast('Several stop names fit what was read (signs also list destinations). Turn on location to know which one is here.');
  }

  // Bay letter, line numbers and destinations count only for the sign whose name was read, and only when they are
  // on that sign (the text around the name); a destination served from just one edge picks that edge.
  const region = name && name.box && layout ? signRegion(layout, { box: name.box, h: name.h }) : null;
  const signWords = region && layout ? layout.words.filter((w) => within(w.box, region)).sort((x, y) => x.line - y.line || x.box.x0 - y.box.x0).flatMap((w) => w.toks) : all;
  const signTokens = region ? signWords : tokens;
  const target = name ? name.c : (located && candidates[0] && !hits.length ? candidates[0] : null);
  if (target) edgeFromSign(target, signWords, signTokens, now, !name || !region); // no positions: weak evidence only
  if (name) {
    const ev = evidence.get(name.c.uic)!;
    ev.signBox = region || name.box || null; ev.nameBox = name.box || null;
  }

  // A clearly written stop name that is not around you: say so instead of quietly trusting the GPS
  // Is there bigger lettering than the nearby name we found? Then that may be the sign's real name (a destination
  // near you listed on the sign of a stop elsewhere): check it against all stops too.
  // header-sized: clearly bigger than most text, or among the biggest confidently read (a sign with few words)
  const header = (h: number) => !layout || !layout.medianH || h >= 1.25 * layout.medianH || h >= 0.85 * layout.maxH;
  const prominent = layout && layout.words.length
    ? layout.words.filter((w) => w.n.length >= 4 && (name && name.h ? w.h >= 1.25 * name.h : header(w.h))).map((w) => w.n) : [];
  if (name && name.best >= 0.8 && distinctive(name.what) && !prominent.length) conflict = null; // a local stop's name was read
  if (located && (!name || name.best < 0.8 || !distinctive(name.what) || prominent.length)) {
    const look = prominent.length || layout ? prominent : tokens; // with word sizes: header-sized words only
    // which stops to check: those named in big lettering; how well they fit: all the words (the town is often smaller)
    const far = look.length ? await nameHits(allStopsMatching(look), tokens, layout, false, mine) : [];
    if (far === null) return;
    const pos = position();
    const elsewhere = (far || []).filter((h) => h.best >= 0.88 && distinctive(h.what) && (!h.h || header(h.h))
      && !!pos && distM(pos.ll, h.c.st.edges[0].ll) > 1500).sort((x, y) => y.best - x.best || y.h - x.h);
    if (elsewhere.length && (elsewhere.length === 1 || elsewhere[0].best - elsewhere[1].best >= 0.05 || elsewhere[0].h >= 1.25 * elsewhere[1].h)
        && (!name || !name.h || elsewhere[0].h >= 1.25 * name.h || name.best < 0.8 || !distinctive(name.what))) {
      const h = elsewhere[0];
      if (name) { const evn = evidence.get(name.c.uic); if (evn) evn.ocrUnique = false; name = null; } // the nearby name was a destination
      conflict = { c: h.c, what: h.what, dist: distM(pos!.ll, h.c.st.edges[0].ll), at: now };
      if (h.box && layout) highlight = { box: signRegion(layout, { box: h.box, h: h.h }), name: h.box, label: h.c.st.name.split(',').pop()!.trim(), note: ' · not here', at: now, h0: shotHeading ?? null, warn: true, uic: h.c.uic };
    }
  }
  if (name && region && !conflict) {
    const e = edgeOf(name.c);
    const ref = e && name.c.st.edges[e.i] && name.c.st.edges[e.i].ref;
    highlight = { box: region, name: name.box, label: name.c.st.name.split(',').pop()!.trim(), note: ref ? ` · ${EDGE_WORD(name.c.st.mode)} ${ref}` : '',
                  at: now, h0: shotHeading ?? null, ok: !!(evidence.get(name.c.uic)!.ocrUnique && evidence.get(name.c.uic)!.ocrStrong && name.best >= 0.8), uic: name.c.uic };
  }
  // (what was read as it is: never sent to the page's translation)
  if (wasTap && !hits.length && !conflict) app!.toast(['No stop nearby has the name read on that sign:', { asIs: '“' + text.replace(/\s+/g, ' ').trim().slice(0, 60) + '”' }]);
}

// Bay letter / destinations on a stop's sign → which of its edges the sign belongs to
function edgeFromSign(c: StopVisionCandidate, words: string[], tokens: string[], now: number, weak: boolean) {
  const ev = evidence.get(c.uic) || {};
  let refs: string[] = [];
  const signloc = app && app.signs ? app.signs() : null;
  if (signloc && typeof signloc.parse === 'function') {
    // the app's sign parser (signloc.ts): only platforms named next to a word like Gleis / Kante / Voie
    const parsed = signloc.parse(words.join(' '));
    if (parsed && parsed.platformWord) refs = (parsed.platforms || []).map((x) => String(x).toUpperCase());
  } else {
    for (let i = 0; i < words.length - 1; i++) {
      if (/^(kante|gleis|gl|steig|quai|voie|binario|perron|bay|platform)$/.test(words[i]) && /^[a-z0-9]{1,3}$/.test(words[i + 1])) refs.push(words[i + 1].toUpperCase());
    }
  }
  if (refs.length && !weak) {
    const ei = c.st.edges.findIndex((e) => e.key && refs.includes(e.key));
    if (ei >= 0) { ev.edgeOcr = ei; ev.edgeOcrAt = now; }
  }
  // line numbers and destinations: from the timetable (offline) and the live departures
  const served: ServedLine[] = []; // [{ edge, line, to }]
  for (const l of linesOf(c.uic) || []) {
    for (const line of l.lines) served.push({ edge: l.edge, line, to: null });
    for (const to of l.dests) served.push({ edge: l.edge, line: null, to });
  }
  for (const d of ev.departures || []) served.push({ edge: d.edge, line: norm(d.line), to: d.to });
  if (served.length) {
    const lines = new Set(served.filter((d) => d.line).map((d) => d.line));
    const hit = new Set(tokens.filter((t) => /^\d{1,3}[a-z]?$/.test(t) && lines.has(t)));
    ev.lines = hit.size >= 2 ? hit.size : 0;
    ev.linesAt = now;
    const dests = new Map<string, Set<number | null>>(); // destination → edges it leaves from
    for (const d of served) if (d.to) { const k = norm(d.to.split(',').pop()); dests.set(k, (dests.get(k) || new Set<number | null>()).add(d.edge)); }
    const votes = new Map<number, string[]>(); // edge → destinations read that only it serves
    for (const [dest, edges] of dests) {
      if (edges.size !== 1 || edges.has(null)) continue; // goes from several edges: says nothing about which
      const words2 = dest.split(' ').filter((t) => t.length >= 4 && !GENERIC.has(t));
      if (words2.length && words2.every((wd) => tokens.some((t) => ratio(t, wd) >= 0.85))) {
        const edge = [...edges][0]!;
        votes.set(edge, (votes.get(edge) || []).concat(dest));
      }
    }
    const ranked = [...votes].sort((x, y) => y[1].length - x[1].length);
    // one edge clearly ahead (destinations of two edges on one sign: a shared pole, say nothing)
    if (ranked.length && (ranked.length === 1 || ranked[0][1].length > ranked[1][1].length) && (!weak || ranked[0][1].length >= 2)) {
      ev.edgeDest = ranked[0][0]; ev.edgeDestAt = now; ev.destWhat = ranked[0][1][0]; ev.edgeDestWeak = weak;
    }
  }
  evidence.set(c.uic, ev);
}

let nameIndex: StopVisionCandidate[] | null = null;
function allStopsMatching(tokens: string[]) {
  if (!nameIndex) nameIndex = [...app!.PLATFORMS].map(([uic, st]) => ({ uic, st, dist: 0, nearEdge: 0, variants: nameVariants(st.name) }));
  const long = tokens.filter((t) => t.length >= 4);
  if (!long.length) return [];
  // cheap pre-filter: share a 3-letter start with a read word
  const starts = new Set(long.map((t) => t.slice(0, 3)));
  return nameIndex.filter((c) => c.variants.some((v) => v.split(' ').some((t) => starts.has(t.slice(0, 3)))));
}

// ---------------------------------------------------------------- live departures (for lines/destinations + display)
async function departures(c: StopVisionCandidate) {
  const ev = evidence.get(c.uic) || {};
  if (!depDue(ev)) return ev.departures;
  ev.depBusy = true;
  evidence.set(c.uic, ev);
  try {
    // The Kante engine knows the edge of every departure (engine-departures.ts: d.edges; the first one counts)
    const board = app && app.board;
    if (!board) throw Object.assign(new Error('no departure boards on this page'), { reason: 'off' });
    // (not a cancelled one: its line and destination are no sign of where you stand, and Scan's list says nothing of it)
    const all = (await board.load(c.uic, c.st)).filter((d) => !d.cancelled);
    ev.departures = all.map((d) => ({ time: d.time, delay: d.late,
      line: (d.shown.number || d.shown.name || '').replace(/^\D+\s/, ''), cat: d.shown.category || '', to: d.headsign || d.towards || '',
      edge: d.edges.length ? d.edges[0] : null, edges: d.edges, raw: d }));
    ev.depFailed = false;
    ev.depWhy = null;
    ev.depAt = ev.depOkAt = Date.now();
  } catch (e) {
    ev.departures = ev.departures || null;
    ev.depFailed = true;
    // the engine is switched off for the page, or cannot be reached: the sheet says so
    const why = e && typeof e === 'object' && 'reason' in e ? (e as KanteError).reason : null;
    ev.depWhy = why === 'off' || why === 'down' ? why : null;
    ev.depAt = Date.now() - 45000; // try again in 15 s
  }
  ev.depBusy = false;
  if (ui) ui.shownKey = '';
  return ev.departures;
}

// ---------------------------------------------------------------- photo fingerprints
// Database format 2 (tools/build_stop_images.py): 0.02° tiles with, per stop, its reference photos
// [src, prov, edge, heading, ref, credit, licence, fingerprint] and its timetable lines per edge [edge, lines, dests].
// Fingerprints are 128 int8 values: DINOv2 [CLS, mean patch] (768), centred and projected with index.pca.
// Neighbouring tiles come together in pack files (stop-images/p/<level>_<lat key >> level>_<lon key >> level>.js).
let index: StopImagesIndex | null = null, packs = new Set<string>();
function loadIndex() {
  const got = () => { index = window.STOP_IMAGES_INDEX || null; packs = new Set(index?.packs); return index; };
  if (window.STOP_IMAGES_INDEX) return Promise.resolve(got());
  return loadScript('stop-images/index.js').then(got).catch(() => null);
}
/** The pack file that holds a tile. */
function packOf(key: string) {
  const [a, b] = key.split('_').map(Number);
  for (let l = 0; l <= 8; l++) if (packs.has(`${l}_${a >> l}_${b >> l}`)) return `${l}_${a >> l}_${b >> l}`;
  return null;
}

function b64bytes(b64: string) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
function decodeEmb(b64: string) {
  const v = new Int8Array(b64bytes(b64).buffer);
  let n = 0;
  for (let i = 0; i < v.length; i++) n += v[i] * v[i];
  return { v, n: Math.sqrt(n) || 1 };
}
// Compact photo reference → picture + page links (see build_stop_images.py compact_ref)
function refLinks(ref: string): { thumb: string | null; page: string } {
  const kind = ref.slice(0, 2), rest = ref.slice(2);
  // a photo not on Commons: the site's own small copy of it (tools/stop_thumbs.py, 112 × 84 WebP, named by its
  // content), with the page of the photo itself
  const own = /^t:([0-9a-f]{16}):/.exec(ref);
  if (own) return { thumb: `stop-images/thumbs/${own[1]}.webp`, page: refLinks(ref.slice(own[0].length)).page };
  if (kind === 'c:') return { thumb: 'https://upload.wikimedia.org/wikipedia/commons/thumb/' + rest, page: 'https://commons.wikimedia.org/wiki/File:' + rest.split('/')[2] };
  if (kind === 'p:') {
    const m = /\/derivat\w*\/(\w\w)\/(\w\w)\/(\w\w)\/(\w\w)\/([\w-]+)\//.exec(rest);
    return { thumb: rest, page: m ? `https://api.panoramax.xyz/#focus=pic&pic=${m[1]}${m[2]}${m[3]}${m[4]}-${m[5]}` : '' };
  }
  if (kind === 'm:') return { thumb: null, page: 'https://www.mapillary.com/app/?pKey=' + rest };
  return { thumb: rest, page: rest };
}

const tileBytes = new Map<string, number>(); // pack → size of its script (diagnostics)
window.STOP_IMAGES_TILE = (key, t) => {
  tiles.set(key, { s: t.s || {}, d: t.d || {}, refs: new Map(), at: Date.now() });
};

async function loadTilesAround(ll: LngLat) {
  if (!(await loadIndex())) return;
  const size = index!.tile || 0.1;
  // every tile that can hold a stop with an edge within the candidate radius (+ a margin for spread-out stops)
  const pos = position();
  const r = Math.min(600, Math.max(150, 3 * (pos ? pos.acc : 50) + 60)) + 300;
  const [west, south, east, north] = boxAround(ll, r);
  const want = new Set<string>();
  for (let la = Math.floor(south / size); la <= Math.floor(north / size); la++) {
    for (let lo = Math.floor(west / size); lo <= Math.floor(east / size); lo++) {
      const key = `${la}_${lo}`;
      if (!Object.prototype.hasOwnProperty.call(index!.tiles, key)) continue; // 0 photos can still mean lines
      want.add(key);
      if (tiles.has(key)) { tiles.get(key)!.at = Date.now(); continue; }
      const pack = packOf(key);
      if (!pack) continue;
      // loading: one request per pack, however many of its tiles are wanted
      const loading = [...tiles.values()].some((t) => t.pack === pack);
      tiles.set(key, { s: {}, d: {}, refs: new Map(), at: Date.now(), pack });
      if (loading) continue;
      const src = `stop-images/p/${pack}.js`;
      loadScript(src).then(() => {
        const s = [...document.querySelectorAll('script')].find((e) => e.src.endsWith(src));
        if (s) s.remove(); // the data is in memory now
        const entry = performance.getEntriesByName(new URL(src, location.href).href).pop() as PerformanceResourceTiming | undefined;
        if (entry) tileBytes.set(pack, entry.transferSize || entry.encodedBodySize || 0);
        for (const [k, t] of tiles) if (t.pack === pack) tiles.delete(k); // not in it after all
      }).catch(() => { for (const [k, t] of tiles) if (t.pack === pack) tiles.delete(k); });
    }
  }
  // keep memory bounded: forget the tiles you walked away from
  if (tiles.size > 24) {
    [...tiles].filter(([k]) => !want.has(k)).sort((a, b) => a[1].at - b[1].at)
      .slice(0, tiles.size - 24).forEach(([k]) => tiles.delete(k));
  }
}

// Photos of a stop, decoded on first use
function refsOf(uic: string): StopVisionPhoto[] | null {
  for (const t of tiles.values()) {
    if (t.refs.has(uic)) return t.refs.get(uic)!;
    const raw = t.s[uic];
    if (raw) {
      const refs = raw.map(([src, prov, edge, head, ref, credit, licence, emb]) =>
        ({ src, prov, edge, head, ref, credit, licence, ...refLinks(ref), emb: decodeEmb(emb) }));
      t.refs.set(uic, refs);
      return refs;
    }
  }
  return null;
}
// Timetable lines and destinations per edge of a stop (offline): [{ edge, lines: Set, dests: [] }]
function linesOf(uic: string) {
  for (const t of tiles.values()) {
    const raw = t.d[uic];
    if (raw) return raw.map(([edge, lines, dests]) => ({ edge, lines: new Set(lines.split(' ').filter(Boolean).map(norm)), dests: dests ? dests.split('|') : [] }));
  }
  return null;
}

// ---- the image model runs in a worker, so the camera picture and the labels never wait for it
// Shared by the worker and the main-thread fallback: last_hidden_state → 128-value fingerprint
function describe(hs: Float32Array, dim: number, pca: ScanPca | null) {
  const tokens = hs.length / dim;
  const cls = hs.slice(0, dim), mean = new Float32Array(dim);
  for (let t = 1; t < tokens; t++) for (let k = 0; k < dim; k++) mean[k] += hs[t * dim + k];
  const unit = (v: Float32Array) => { let s = 0; for (let i = 0; i < v.length; i++) s += v[i] * v[i]; s = Math.sqrt(s) || 1; for (let i = 0; i < v.length; i++) v[i] /= s; return v; };
  unit(cls); unit(mean);
  const v = new Float32Array(2 * dim);
  for (let i = 0; i < dim; i++) { v[i] = cls[i] / Math.SQRT2; v[dim + i] = mean[i] / Math.SQRT2; }
  if (!pca) return v;
  const k = pca.k, y = new Float32Array(k);
  for (let i = 0; i < v.length; i++) {
    const c = v[i] - pca.mean[i];
    const row = i * k;
    for (let j = 0; j < k; j++) y[j] += c * pca.w[row + j];
  }
  for (let j = 0; j < k; j++) y[j] *= pca.scale[j];
  return unit(y);
}
function toTensor(rgba: Uint8ClampedArray, n: number, mean: readonly number[], std: readonly number[]) {
  const x = new Float32Array(3 * n);
  for (let i = 0; i < n; i++) for (let ch = 0; ch < 3; ch++) x[ch * n + i] = (rgba[i * 4 + ch] / 255 - mean[ch]) / std[ch];
  return x;
}
// The photo model's worker: describe() and toTensor() written into it as their text, under the names it calls them
// by (a release renames them, and anything of this module they named: so they name nothing outside themselves).
const WORKER_SRC = `
    const MEAN = ${JSON.stringify(MEAN)}, STD = ${JSON.stringify(STD)};
    const describe = ${describe.toString()};
    const toTensor = ${toTensor.toString()};
    let session = null, pca = null;
    onmessage = async (e) => {
      const m = e.data;
      try {
        if (m.type === 'init') {
          importScripts(m.ortDist + 'ort.wasm.min.js');
          ort.env.wasm.wasmPaths = m.ortDist;
          ort.env.wasm.numThreads = m.threads;
          session = await ort.InferenceSession.create(new Uint8Array(m.model), { executionProviders: ['wasm'], graphOptimizationLevel: 'all' });
          pca = m.pca;
          postMessage({ type: 'ready' });
        } else if (m.type === 'embed') {
          const t0 = performance.now();
          const size = m.size, x = toTensor(new Uint8ClampedArray(m.rgba), size * size, MEAN, STD);
          const out = await session.run({ pixel_values: new ort.Tensor('float32', x, [1, 3, size, size]) });
          const v = describe(out.last_hidden_state.data, 384, pca);
          postMessage({ type: 'emb', id: m.id, v, ms: performance.now() - t0 }, [v.buffer]);
        }
      } catch (err) {
        postMessage({ type: 'error', id: m.id, message: String(err && err.message || err) });
      }
    };`;

let worker: Worker | null = null, workerUrl: string | null = null, mainSession: OrtSession | null = null, pcaData: ScanPca | null = null, embedId = 0;
const pending = new Map<number, PendingEmbed>();
function pcaFromIndex(): ScanPca | null {
  const p = index && index.pca;
  if (!p) return null;
  return { k: p.k, mean: new Float32Array(b64bytes(p.mean).buffer), w: new Int8Array(b64bytes(p.w).buffer), scale: new Float32Array(b64bytes(p.scale).buffer) };
}
// The model, from the site (published with it: scripts/models.mts), checked against its SHA-256 and kept on the phone
// after the first time (24 MB); a copy kept under Hugging Face's address by a page before moves over.
async function modelBytes() {
  const m = index!.model;
  let cache: Cache | null = null;
  try { cache = await caches.open('stopvision-model'); } catch { /* no Cache Storage */ }
  return checkedModel({ url: new URL(hfFile(m), document.baseURI).href, sha256: m.sha256, old: hfOldKey(m) }, cache);
}

async function ensureModel() {
  if (app && app.ar) return false; // paused in AR (archive/docs/ar-recognition-plan.md, step 1)
  if (modelState === 'ready') return true;
  if (modelState === 'loading' || modelState === 'failed') return false;
  if (!(await loadIndex())) { modelState = 'failed'; return false; }
  modelState = 'loading';
  const t0 = performance.now();
  const mine = session;
  try {
    const buf = await modelBytes();
    if (mine !== session || !running) { modelState = 'idle'; return false; } // closed while downloading
    pcaData = pcaFromIndex();
    const threads = self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1;
    try {
      workerUrl = URL.createObjectURL(new Blob([WORKER_SRC], { type: 'text/javascript' }));
      worker = new Worker(workerUrl);
      await new Promise<void>((resolve, reject) => {
        worker!.onmessage = (e: MessageEvent<ModelReply>) => {
          const m = e.data;
          if (m.type === 'ready') resolve();
          else if (m.type === 'emb') { const p = pending.get(m.id); pending.delete(m.id); if (p) p.resolve(m); }
          else if (m.type === 'error') {
            if (m.id == null) reject(new Error(m.message));
            const p = pending.get(m.id!); pending.delete(m.id!); if (p) p.reject(new Error(m.message));
          }
        };
        worker!.onerror = (e) => reject(new Error(e.message || 'worker failed'));
        worker!.postMessage({ type: 'init', ortDist: ortDist(), threads, model: buf, pca: pcaData }, [buf]);
      });
      if (mine !== session || !running) { releaseModel(); return false; }
      // from now on a crash fails what is waiting (the scan carries on with signs) instead of hanging it
      worker.onerror = () => { const w = worker; releaseModel(); modelState = 'failed'; if (w) w.terminate(); };
      stats.engine = 'worker';
    } catch (err) {
      // no worker (old browser, blocked importScripts): run on the page, less smooth but the same results
      console.warn('Scan: model worker unavailable, using the page', err);
      if (worker) worker.terminate();
      worker = null;
      if (!window.ort) await loadScript(ortDist() + 'ort.wasm.min.js');
      window.ort!.env.wasm.wasmPaths = ortDist();
      window.ort!.env.wasm.numThreads = threads;
      mainSession = await window.ort!.InferenceSession.create(new Uint8Array(await modelBytes()), { executionProviders: ['wasm'] });
      stats.engine = 'page';
      if (mine !== session || !running) { releaseModel(); return false; }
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

// Fingerprint of the picture: same preprocessing as the database (shortest side → 224, centre crop, ImageNet norm)
let frameCanvas: HTMLCanvasElement | null = null;
async function embedFrame() {
  const [w, h] = sourceSize();
  if (!w) return null;
  const side = Math.min(w, h);
  if (!frameCanvas) { frameCanvas = document.createElement('canvas'); frameCanvas.width = frameCanvas.height = INPUT; }
  const ctx = frameCanvas.getContext('2d', { willReadFrequently: true })!;
  ctx.imageSmoothingEnabled = true; ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(source(), (w - side) / 2, (h - side) / 2, side, side, 0, 0, INPUT, INPUT);
  const rgba = ctx.getImageData(0, 0, INPUT, INPUT).data;
  if (worker) {
    const id = ++embedId;
    const res = await new Promise<EmbedReply>((resolve, reject) => {
      // never wait forever: a stuck worker would block sign reading too (one job at a time)
      const timer = setTimeout(() => { if (pending.delete(id)) reject(new Error('photo model timed out')); }, 15000);
      pending.set(id, { resolve: (v) => { clearTimeout(timer); resolve(v); }, reject: (e) => { clearTimeout(timer); reject(e); } });
      worker!.postMessage({ type: 'embed', id, size: INPUT, rgba: rgba.buffer }, [rgba.buffer]);
    });
    stats.photo.push(res.ms);
    return res.v;
  }
  const t0 = performance.now();
  const out = await mainSession!.run({ pixel_values: new window.ort!.Tensor('float32', toTensor(rgba, INPUT * INPUT, MEAN, STD), [1, 3, INPUT, INPUT]) });
  const v = describe(out.last_hidden_state.data, 384, pcaData);
  stats.photo.push(performance.now() - t0);
  return v;
}

function releaseModel() {
  if (worker) worker.terminate();
  for (const p of pending.values()) p.reject(new Error('closed'));
  pending.clear();
  if (workerUrl) URL.revokeObjectURL(workerUrl);
  if (mainSession && mainSession.release) mainSession.release().catch(() => {});
  worker = null; workerUrl = null; mainSession = null; modelState = 'idle';
}

async function comparePhotos() {
  const withRefs = candidates.filter((c) => refsOf(c.uic));
  const owner = session;
  if (!withRefs.length || (stillImage && stillFrames > 0) || !(await ensureModel())) return;
  if (!running || !ui || owner !== session) return;
  if (stillImage) stillFrames++;
  // a photo linked to several of these stops (e.g. a view of the whole square) cannot tell them apart
  const shared = new Map<string, number>();
  for (const c of withRefs) for (const r of refsOf(c.uic)!) shared.set(r.ref, (shared.get(r.ref) || 0) + 1);
  const mine = session, gen = sourceGen;
  const q = await embedFrame();
  if (!q || !running || mine !== session || gen !== sourceGen) return;
  const best: PhotoMatch[] = [];
  for (const c of withRefs) {
    let top = -1, topRef: StopVisionPhoto | null = null;
    for (const r of refsOf(c.uic)!) {
      if (shared.get(r.ref)! > 1 || r.emb.v.length !== q.length) continue;
      let dot = 0;
      for (let i = 0; i < q.length; i++) dot += q[i] * r.emb.v[i];
      let sim = dot / r.emb.n;
      if (!IDENTITY[r.prov] && r.prov === 'geo') sim -= 0.02; // photos tied only by place count a bit less
      if (r.head != null && headingOk() && !stillImage && angleDiff(r.head, heading!) < 45) sim += 0.02; // taken looking the same way
      if (sim > top) { top = sim; topRef = r; }
    }
    if (topRef) best.push({ c, sim: top, ref: topRef });
  }
  if (!best.length) return;
  best.sort((a, b) => b.sim - a.sim);
  const sims = best.map((b) => b.sim);
  const median = sims[Math.floor(sims.length / 2)];
  best.forEach((b, i) => {
    const ev = evidence.get(b.c.uic) || {};
    ev.vis = b.sim;
    ev.visRef = b.ref;
    ev.visRel = b.sim >= VIS_MIN && best.length > 1 ? b.sim - median : 0;
    const margin = i === 0 && best.length > 1 ? b.sim - best[1].sim : 0;
    ev.visAt = Date.now();
    ev.visStreak = !stillImage && i === 0 && b.sim >= VIS_MIN && best.length > 1 && margin >= VIS_MARGIN ? (ev.visStreak || 0) + 1 : 0;
    evidence.set(b.c.uic, ev);
  });
}

// ---------------------------------------------------------------- diagnostics
const stats: ScanStats = { frames: [], ocr: [], photo: [], engine: '-', modelLoadMs: 0, ocrLoadMs: 0, ocrWhere: '-', longFrames: 0 };
const pctl = (a: number[], p: number) => { if (!a.length) return 0; const s = a.slice(-30).sort((x, y) => x - y); return Math.round(s[Math.min(s.length - 1, Math.floor(p * s.length))]); };
function diagnostics() {
  const f = stats.frames.slice(-60);
  const fps = f.length > 1 ? Math.round(1000 * (f.length - 1) / (f[f.length - 1] - f[0])) : 0;
  const kb = [...tileBytes.values()].reduce((a, b) => a + b, 0) / 1024;
  const pos = position();
  return [
    `${fps} fps · frames >50 ms: ${stats.longFrames}`,
    `signs: ${pctl(stats.ocr, 0.5)} ms (p95 ${pctl(stats.ocr, 0.95)}) · loaded in ${stats.ocrLoadMs} ms · PP-OCR${ocr ? ` (${ocr.where}${ocrOwn ? '' : ', shared'})` : ' -'}`,
    `photos: ${pctl(stats.photo, 0.5)} ms (p95 ${pctl(stats.photo, 0.95)}) · ${stats.engine} · loaded in ${stats.modelLoadMs} ms`,
    `tiles: ${tiles.size} (${Math.round(kb)} KB) · stops near: ${candidates.length}`,
    `GPS ±${pos ? Math.round(pos.acc) : '-'} m · compass ${headingOk() ? Math.round(heading!) + '° ±' + Math.round(headingAcc) : 'off'}`,
  ].join('\n');
}

// ---------------------------------------------------------------- what is shown
// Which edge of a recognised stop you are looking at, and how we know (null = only the stop is known)
function edgeOf(c: StopVisionCandidate): StopVisionEdgeGuess | null {
  const ev = evidence.get(c.uic) || {};
  if (ev.edgeOcr != null && fresh(ev.edgeOcrAt, 20000)) return { i: ev.edgeOcr, why: 'Platform sign read' };
  if (ev.edgeDest != null && fresh(ev.edgeDestAt, 20000)) return { i: ev.edgeDest, why: 'Destination read', maybe: !!ev.edgeDestWeak };
  // (Photos are not used to pick the edge: 84 % of the street-level photos look along the road, like a dashcam, so
  // both sides of a stop look the same in them; only ~21 % of edges have a photo looking across at their kerb.)
  if (c.st.edges.length === 1) return { i: 0, why: '' };
  // the camera points at one edge and the others are well outside the picture
  const pos = position();
  if (headingOk() && pos && headingAcc <= 30) {
    const fov = screenFov();
    const offs = c.st.edges.map((e) => angleDiff(bearingDeg(pos.ll, e.ll), heading!));
    const inView = offs.map((o, i) => [o, i]).filter(([o]) => o <= fov / 2);
    if (inView.length === 1 && offs.every((o, i) => i === inView[0][1] || o > fov / 2 + 25)) return { i: inView[0][1], why: 'Only side in view', maybe: true };
  }
  return null;
}

function recognised(c: StopVisionCandidate) {
  const ev = evidence.get(c.uic) || {};
  if (fresh(ev.ocrAt, 12000) && ev.ocr! >= 0.8 && ev.ocrUnique && ev.ocrStrong) return 'sign';
  // photo match only together with the location: the stop that position + compass favour on their own
  if (ev.visStreak! >= VIS_FRAMES && Date.now() - ev.visAt! < 6000 && c.geoTop && c.ahead !== false && position()) return 'photo';
  return null;
}

// ---- your next ride, as the Kante engine sees it now (Due through the engine's client, KANTE; without the engine: the route)
// The engine names the boarding point (quayLabel) and the direction the vehicle leaves in (departBearing): either
// ties the ride to one edge of the stop, also where edges have no letters.
let routeLive: StopVisionRouteLive | null = null, routeLiveBusy = false;
async function checkRoute(route: StopVisionRoute) {
  const key = [route.uic, route.line, route.time].join('|');
  if (!app || !app.due || routeLiveBusy || (routeLive && routeLive.key === key && Date.now() - routeLive.at < 45000)) return;
  routeLiveBusy = true;
  const mine = session;
  try {
    const t = route.time ? Math.round(Date.parse(route.time) / 1000) : null;
    const res = await app.due!({ at: { case: 'station', value: route.uic }, t: t || undefined, before: 600, after: 900, limit: 40 });
    if (mine !== session) return;
    const st = app!.PLATFORMS.get(route.uic);
    const want = norm(route.line), to = norm(String(route.to || '').split(',').pop());
    const d = res && (res.due || []).find((x) => x.line && norm(x.line.name) === want && !x.cancelled
      && (!to || ratio(norm(String(x.headsign || '').split(',').pop()), to) >= 0.8));
    let edge: number | null = null, exact = false;
    if (d && st) {
      const k = platformKey(d.quayLabel); // as the edges' keys ("Gleis 7", "7A-D" → "7")
      const byLabel = k ? st.edges.findIndex((e) => e.key === k) : -1;
      if (byLabel >= 0) { edge = byLabel; exact = true; }
      else if (d.departBearing != null) { // no letter: the one edge whose vehicles leave in that direction
        const fit = st.edges.map((e, i): [number, number] => [e.bearing == null ? 180 : angleDiff(e.bearing, d.departBearing!), i]).sort((x, y) => x[0] - y[0]);
        if (fit.length && fit[0][0] <= 35 && (fit.length < 2 || fit[1][0] > 60)) { edge = fit[0][1]; exact = true; }
      }
    }
    routeLive = { key, at: Date.now(), found: !!d, edge, exact, state: d ? (wordOf(DueState, d.state) || undefined) as StopVisionRouteLive['state'] : undefined, etaS: d ? d.etaS : null, delayS: d ? d.delayS ?? null : null };
  } catch (e) {
    routeLive = { key, at: Date.now(), found: false };
  } finally {
    routeLiveBusy = false;
    if (ui) ui.shownKey = '';
  }
}

// ---- which side of the road you are on
// Only for two edges that face each other across one road: travel directions opposite, each on the right of its
// own traffic, 3–40 m apart across and at most 80 m apart along the road (islands, loops and far-apart edges are
// left out). Your offset from the line between them, against the GPS accuracy, says whether it is clear.
function sideOf(c: StopVisionCandidate): ScanSide | null {
  const pos = position();
  if (!pos || (c.st.mode !== 'bus' && c.st.mode !== 'tram')) return null; // platforms of a station are not "across the road"
  const xy = localFrame(pos.ll).toXY; // metres east/north of you
  const edges = c.st.edges;
  const pairs: ScanSide[] = [];
  for (let i = 0; i < edges.length; i++) for (let j = 0; j < edges.length; j++) {
    const E = edges[i], F = edges[j];
    if (i === j || E.bearing == null || F.bearing == null || angleDiff(E.bearing, F.bearing) < 150) continue;
    const b = E.bearing! * toRad, t = [Math.sin(b), Math.cos(b)], r = [Math.cos(b), -Math.sin(b)];
    const pe = xy(E.ll), pf = xy(F.ll);
    const across = (pe[0] - pf[0]) * r[0] + (pe[1] - pf[1]) * r[1];
    const along = Math.abs((pe[0] - pf[0]) * t[0] + (pe[1] - pf[1]) * t[1]);
    if (across < 3 || across > 40 || along > 80) continue;
    const mid = [(pe[0] + pf[0]) / 2, (pe[1] + pf[1]) / 2];
    const u = -(mid[0] * r[0] + mid[1] * r[1]); // you, measured from the line between them; > 0: E's side
    const near = Math.hypot(mid[0], mid[1]);    // how far the pair is from you
    if (near > 35 + pos.acc) continue;           // a pair of edges somewhere else at a big stop
    pairs.push({ mine: u > 0 ? i : j, other: u > 0 ? j : i, conf: Math.abs(u) / Math.max(3, pos.acc), across, near });
  }
  if (!pairs.length) return null;
  pairs.sort((x, y) => x.near - y.near);
  const best = pairs[0];
  // another pair about as close that says something else (e.g. a bus station with several bays): say nothing
  if (pairs.some((q) => q.near <= best.near + 10 && (q.mine !== best.mine || q.other !== best.other)
    && !(q.mine === best.other && q.other === best.mine))) return null;
  return best;
}

// The edge you stand at: GPS when it is clear; otherwise from looking across the road at the other side's sign
function standing(c: StopVisionCandidate, seen: StopVisionEdgeGuess | null): ScanStand | null {
  const sd = sideOf(c);
  if (!sd) return c.st.edges.length === 1 ? { i: 0, why: '' } : null;
  if (sd.conf >= 1.5) return { i: sd.mine, other: sd.other, why: 'GPS' };
  if (seen && !seen.maybe && (seen.i === sd.mine || seen.i === sd.other) && headingOk() && !stillImage) {
    const O = c.st.edges[seen.i];
    const crossing = O.bearing != null && angleDiff(heading!, (O.bearing + 90) % 360) < 40;
    if (crossing && distM(position()!.ll, O.ll) > Math.max(sd.across * 0.6, position()!.acc)) {
      return { i: seen.i === sd.mine ? sd.other : sd.mine, other: seen.i, why: 'You look across the road at its sign', maybe: true };
    }
  }
  if (sd.conf >= 0.8) return { i: sd.mine, other: sd.other, why: 'GPS', maybe: true };
  return { i: null, other: null, unsure: true, pair: [sd.mine, sd.other] };
}

// Where an edge's vehicles go, in a few words ("towards Wallisellen"; the names as written)
function towards(c: StopVisionCandidate, i: number): Said {
  for (const l of linesOf(c.uic) || []) if (l.edge === i && l.dests.length) return ['towards ', named(l.dests.slice(0, 2).map((d) => d.split(',').pop()!.trim()).join(', '))];
  const ev = evidence.get(c.uic) || {};
  const d = (ev.departures || []).find((x) => x.edge === i);
  return d ? ['towards ', named(d.to.split(',').pop()!.trim())] : [];
}
// An edge in words: "Bay A (towards Wallisellen)", or without a letter "the stop towards Wallisellen"
function edgeName(c: StopVisionCandidate, i: number): Said {
  const e = c.st.edges[i], t = towards(c, i);
  if (e && e.ref) return [`${EDGE_WORD(c.st.mode)} ${e.ref}`, ...(t.length ? [' (', ...t, ')'] : [])];
  return t.length ? ['the stop ', ...t] : ['one side of the stop'];
}
const cap = (t: string) => t.charAt(0).toUpperCase() + t.slice(1);
/** Words, and names as written (named()). */
type Said = (string | Node)[];
/** A stop's name, or what a sign says, as written: never sent to the page's translation (src/translate.ts). */
function named(text: string, tag: 'span' | 'b' | 'em' = 'span', cls: string | null = null) {
  const e = $(tag, cls, text);
  e.translate = false;
  return e;
}
/** An element saying `parts`: the words next to each other one text (one translation), each name a node of its own. */
function saying<K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, parts: Said) {
  const e = $(tag, cls);
  for (const p of parts) {
    const last = e.lastChild;
    if (typeof p === 'string' && last && last.nodeType === Node.TEXT_NODE) (last as Text).data += p;
    else e.append(p);
  }
  return e;
}
const disagree = (k: { c: StopVisionCandidate; dist: number }): Said =>
  ['Sign and location disagree: the sign says “', named(k.c.st.name), `”, ${(k.dist / 1000).toFixed(1)} km from your GPS position.`];

// The sign found in the picture: outlined, the rest dimmed. It is drawn where the words were read and disappears
// when the phone turns (a guessed position would be worse than none); a photo keeps it.
function drawHighlight() {
  const svg = ui!.hl, label = ui!.hlLabel;
  const now = Date.now();
  // the AR camera outlines only the sign of the stop your next ride leaves from (none on board or on the last walk)
  const want = app && app.ar ? (app.route ? app.route() : null) : undefined;
  const hl = want === undefined || (highlight && want && highlight.uic === want.uic) ? highlight : null;
  const show = !!hl && (!!stillImage || (now - hl.at < 5000 && (hl.h0 == null || !headingOk() || angleDiff(heading!, hl.h0) < 5)));
  if (!show || !hl) { if (svg.style.display !== 'none') { svg.style.display = 'none'; label.style.display = 'none'; } return; }
  const el = source();
  const vw = el.videoWidth || el.naturalWidth || 0, vh = el.videoHeight || el.naturalHeight || 0;
  const W = ui!.root.clientWidth, H = ui!.root.clientHeight;
  if (!vw || !vh) return;
  const sc = Math.max(W / vw, H / vh), ox = (W - vw * sc) / 2, oy = (H - vh * sc) / 2;
  const onScreen = (b: ScanBox): [number, number, number, number] => {
    const x0 = Math.max(4, ox + b.x0 * sc), y0 = Math.max(4, oy + b.y0 * sc);
    return [x0, y0, Math.min(W - 4, ox + b.x1 * sc) - x0, Math.min(H - 4, oy + b.y1 * sc) - y0];
  };
  let [x, y, w, h] = onScreen(hl.box);
  // a sign filling most of the screen: outline its name instead, so the highlight still points at something
  if (w * h > 0.6 * W * H && hl.name) [x, y, w, h] = onScreen({ x0: hl.name.x0 - 8, y0: hl.name.y0 - 8, x1: hl.name.x1 + 8, y1: hl.name.y1 + 8 });
  if (w < 8 || h < 8) { svg.style.display = 'none'; label.style.display = 'none'; return; }
  const key = [Math.round(x), Math.round(y), Math.round(w), Math.round(h), W, H, hl.label, hl.note, hl.ok, hl.warn].join(',');
  if (svg.dataset.key !== key) {
    svg.dataset.key = key;
    svg.setAttribute('viewBox', `0 0 ${W} ${H}`);
    const cls = hl.warn ? 'warn' : hl.ok ? 'ok' : '';
    svg.innerHTML = `<defs><mask id="sv-hl-mask"><rect width="${W}" height="${H}" fill="#fff"/><rect x="${x}" y="${y}" width="${w}" height="${h}" rx="10" fill="#000"/></mask></defs>`
      + (app && app.ar ? '' : `<rect width="${W}" height="${H}" fill="rgba(0,0,0,.42)" mask="url(#sv-hl-mask)"/>`) // AR: the picture stays bright
      + `<rect class="sv-hl-box ${cls}" x="${x}" y="${y}" width="${w}" height="${h}" rx="10"/>`;
    label.replaceChildren(named(hl.label), hl.note || '');
    label.className = 'sv-hl-label ' + cls;
    label.style.left = x + 'px';
    label.style.top = (y - 34 >= 76 ? y - 34 : Math.min(y + 8, H - 40)) + 'px'; // clear of the top bar
    label.style.left = Math.min(Math.max(8, x), W - 160) + 'px';
  }
  svg.style.display = ''; label.style.display = '';
}

function placeTags() {
  const pos = position();
  const seen = new Set<string>();
  if (pos && headingOk() && !stillImage) {
    const fov = screenFov();
    const W = ui!.root.clientWidth, H = ui!.root.clientHeight;
    const top = candidates[0];
    // the AR camera: only the stop your next ride leaves from (none on the way to the destination), not every stop round you
    const want = app && app.ar ? (app.route ? app.route() : null) : undefined;
    const shown = want === undefined ? candidates.slice(0, 12) : want ? candidates.filter((c) => c.uic === want.uic).slice(0, 1) : [];
    shown.forEach((c, n) => {
      // AR: the edge your ride leaves from when it is known (not the one you face or stand nearest); its letter only
      // when that edge is sure
      const mineEdge = want && want.edge != null && c.st.edges[want.edge] ? want.edge : null;
      const e = c.st.edges[mineEdge != null ? mineEdge : c.aheadEdge != null ? c.aheadEdge : c.nearEdge];
      const ref = want === undefined || (mineEdge != null && want!.exact) ? e.ref : '';
      const off = ((bearingDeg(pos.ll, e.ll) - heading! + 540) % 360) - 180;
      if (Math.abs(off) > fov / 2 + 4) return;
      const x = W / 2 + Math.tan(off * toRad) / Math.tan(fov / 2 * toRad) * W / 2;
      const y = H * (0.42 - Math.min(0.2, distM(pos.ll, e.ll) / 1000)) - (n % 3) * 30; // nearer = lower
      let tag = ui!.tags.get(c.uic);
      if (!tag) {
        tag = $('div', 'sv-tag');
        const pill = $('span');
        tag.append(pill, $('i'));
        ui!.ar.appendChild(tag);
        ui!.tags.set(c.uic, tag);
      }
      const pill = tag.firstChild as HTMLSpanElement;
      const label = c.st.name.split(',').pop()!.trim();
      const key = label + ref + Math.round(distM(pos.ll, e.ll) / 5);
      if (tag.dataset.key !== key) {
        tag.dataset.key = key;
        pill.replaceChildren(icon(c.st.mode), named(label, 'em'));
        if (ref) pill.append($('span', 'sv-ref', ref));
        pill.append($('small', null, Math.round(distM(pos.ll, e.ll)) + ' m'));
      }
      tag.classList.toggle('hit', c === top && !!recognised(c));
      tag.style.transform = `translate(${x}px, ${y}px) translate(-50%, -100%)`;
      tag.style.opacity = '1';
      seen.add(c.uic);
    });
  }
  for (const [uic, tag] of ui!.tags) if (!seen.has(uic)) { tag.remove(); ui!.tags.delete(uic); }
  drawHighlight();
}

function chip(text: string | Said, on: boolean) { return saying('li', on ? 'on' : null, typeof text === 'string' ? [text] : text); }

function renderSheet() {
  const pos = position();
  const c = candidates[0];
  if (!c && conflict && fresh(conflict.at, 15000)) {
    const msg = `disagree|${conflict.c.st.name}|${(conflict.dist / 1000).toFixed(1)}`;
    if (ui!.shownKey !== msg) { ui!.shownKey = msg; ui!.sheet.replaceChildren($('span', 'sv-state warn', 'Check location'), saying('p', 'sv-hint', disagree(conflict))); }
    return;
  }
  if (!c) {
    const msg = !pos
      ? (app!.position() ? 'Waiting for a precise location…' : 'Location is off: point the camera at a stop sign and tap it to read the name.')
      : 'No stops within a few hundred metres.';
    if (ui!.shownKey !== msg) { ui!.shownKey = msg; ui!.sheet.replaceChildren($('p', 'sv-hint', msg)); }
    return;
  }
  const ev = evidence.get(c.uic) || {};
  const how = conflict && fresh(conflict.at, 15000) ? null : recognised(c);
  const edge = edgeOf(c);               // the edge you are looking at (its sign, its photos, the compass)
  const stand = pos ? standing(c, edge) : null; // the edge you stand at
  let route = app!.route ? app!.route() : null; // the next ride of your journey
  if (route) {
    checkRoute(route);
    const rl = routeLive && routeLive.key === [route.uic, route.line, route.time].join('|') ? routeLive : null;
    // the engine confirmed the boarding point: that edge, for sure
    if (rl && rl.found && rl.edge != null) route = { ...route, edge: rl.edge, exact: !!rl.exact, live: rl };
    else if (rl && rl.found) route = { ...route, live: rl };
  }
  const routeHere = !!route && route.uic === c.uic;
  // departures of the edge that matters most: your bus's edge, else where you stand, else what you look at
  const focus = routeHere && route!.edge != null ? route!.edge : stand && stand.i != null ? stand.i : edge ? edge.i : null;
  const e = edge ? c.st.edges[edge.i] : null;
  const deps = ev.departures ? ev.departures.filter((d) => focus == null || (d.edges ? d.edges.includes(focus) : d.edge === focus) || d.edge == null && c.st.edges.length === 1) : null;
  const key = [c.uic, how, edge && edge.i, edge && edge.why, edge && edge.maybe, stand && stand.i, stand && stand.why, stand && stand.maybe,
    stand && stand.unsure, route && route.uic + route.edge + route.exact, routeLive && routeLive.at, conflict && fresh(conflict.at, 15000) && conflict.at, fresh(ev.ocrAt, 12000), ev.depAt, ev.departures && ev.departures.length, ev.depFailed, ev.visRef && ev.visRef.page, ev.ocrAt, c.ahead, candidates.slice(1, 4).map((x) => x.uic).join()].join('|');
  if (key === ui!.shownKey) return;
  ui!.shownKey = key;

  const state = $('span', 'sv-state' + (how ? ' ok' : conflict && fresh(conflict.at, 15000) ? ' warn' : ''),
    how ? 'Recognised' : conflict && fresh(conflict.at, 15000) ? 'Check location' : !pos ? 'Possible match' : c.ahead ? 'Nearby · ahead' : 'Nearby');
  const main = $('div', 'sv-main');
  const txt = $('div');
  const sub = [MODE_WORD[c.st.mode] || 'Stop'];
  if (e && e.ref && !(stand && stand.i != null)) sub.push(`${EDGE_WORD(c.st.mode)} ${e.ref}${edge!.maybe ? ' (probably)' : ''}`);
  if (pos) sub.push(Math.round(c.dist) + ' m');
  txt.append(named(c.st.name, 'b'), $('small', null, sub.join(' · ')));
  main.append(icon(c.st.mode), txt);

  const why = $('ul', 'sv-why');
  if (fresh(ev.ocrAt, 12000) && ev.ocr! >= 0.72) why.append(chip(['Sign read “', named(ev.ocrWhat || ''), '”'], true));
  if (edge && edge.why) why.append(chip([edge.why, ...(ev.destWhat && edge.why === 'Destination read' ? [' “', named(ev.destWhat), '”'] : [])], !edge.maybe));
  if (ev.visStreak! >= VIS_FRAMES) why.append(chip('Looks like its photos', how === 'photo'));
  else if (ev.vis != null && ev.visRel! > 0.02) why.append(chip('Similar to its photos', false));
  if (c.ahead) why.append(chip('In front of the camera', false));
  if (!refsOf(c.uic)) why.append(chip('No reference photos yet', false));

  const nodes = [state, main, why];
  // where you are, what you look at, and where your bus leaves (each said only as far as it is known)
  const place = $('ul', 'sv-place');
  const row = (cls: string, ...text: Said) => place.append(saying('li', cls, text));
  if (conflict && fresh(conflict.at, 15000)) row('warn', ...disagree(conflict));
  if (edge && c.st.edges.length > 1 && edge.why) row('', 'You\'re looking at ', ...edgeName(c, edge.i), `${edge.maybe ? ' (probably)' : ''}.`);
  if (stand && stand.i != null && c.st.edges.length > 1) {
    const other = stand.other != null ? edgeName(c, stand.other) : null;
    row('', 'You\'re at ', ...edgeName(c, stand.i), `${stand.maybe ? ' (probably)' : ''}.`,
      ...(other ? [' ', cap(other[0] as string), ...other.slice(1), ' is across the road.'] : []));
  } else if (stand && stand.unsure) {
    row('muted', `Which side of the road you're on is not clear from GPS (±${Math.round(pos!.acc)} m). Point the camera at the sign.`);
  }
  if (routeHere && route) {
    const t = route.time ? swissHm(Date.parse(route.time)) : '';
    const soon = route.live && route.live.state === 'approaching' && route.live.etaS != null && route.live.etaS < 900
      ? ` (arriving in ${Math.max(1, Math.round(route.live.etaS / 60))} min)` : route.live && route.live.state === 'at-stop' ? ' (at the stop now)' : '';
    const bus: Said = [`Your ${route.line || 'ride'}`, ...(route.to ? [' to ', named(route.to.split(',').pop()!.trim())] : []), `${t ? ' at ' + t : ''}${soon}`];
    const sure = how && route.exact && stand && !stand.maybe && !(conflict && fresh(conflict.at, 15000));
    if (route.edge == null) row('route', ...bus, ' leaves from this stop.');
    else if (stand && stand.i === route.edge && stand.other == null) row('route', ...bus, ' leaves from this stop.');
    else if (stand && stand.i === route.edge) row(sure ? 'route ok' : 'route', ...bus, ` leaves from this side of the road${sure ? '' : ' (probably)'}: `, ...edgeName(c, route.edge), '.');
    else if (stand && stand.i != null && stand.other === route.edge) {
      row(sure ? 'route warn' : 'route', ...(sure ? [...bus, ' leaves from the other side of the road: ', ...edgeName(c, route.edge), '. Cross over.']
        : [...bus, ' leaves from ', ...edgeName(c, route.edge), ', probably on the other side of the road.']));
    }
    else row('route', ...bus, ' leaves from ', ...edgeName(c, route.edge), `${edge && edge.i === route.edge ? ', the one you are looking at' : ''}.`);
  } else if (route && route.name) {
    row('route', `Your ${route.line || 'ride'} leaves from `, named(route.name), ', not from this stop.');
  }
  if (place.childNodes.length) nodes.push(place);
  // departures come from the Kante engine: when a refresh fails, say so (and, when it can come back, offer to try
  // again); rows already shown stay, marked with the time they were last brought up to date
  const failed = (stale: boolean) => {
    const why = ev.depWhy;
    const reason = why === 'off' || why === 'down' ? serviceUnavailable('Departures', why) : 'Departures could not be loaded.';
    const since = ev.depOkAt ? swissHm(ev.depOkAt) : '';
    nodes.push($('p', 'sv-hint', stale && since ? `Not updated since ${since}. ${reason}` : reason));
    if (why === 'off') return;
    const again = $('button', 'sv-retry', 'Try again');
    again.addEventListener('click', () => {
      ev.depAt = 0;
      departures(c).catch(() => {});
      if (ui) ui.shownKey = '';
    });
    nodes.push(again);
  };
  if (deps && deps.length) {
    const ul = $('ul', 'sv-deps');
    for (const d of deps.slice(0, 4)) {
      const li = $('li');
      li.append($('time', null, swissHm(d.time)),
        app!.badge ? app!.badge(d.raw.shown) : $('span', 'sv-line', d.line || d.cat), named(d.to, 'span', 'sv-to'));
      if (d.delay > 0) li.append(lateMark(d.delay, 'sv-late'));
      ul.appendChild(li);
    }
    nodes.push(ul);
    if (ev.depFailed) failed(true);
  } else if (deps && !ev.depFailed) nodes.push($('p', 'sv-hint', 'No departures in the next hours.'));
  else {
    if (depDue(ev)) departures(c).catch(() => {});
    if (ev.depFailed) failed(!!deps);
    else nodes.push($('p', 'sv-hint', 'Loading departures…'));
  }

  const actions = $('div', 'sv-actions');
  const show = $('button', null, 'Show on map');
  show.type = 'button';
  show.addEventListener('click', () => { const uic = c.uic, i = edge ? edge.i : null; closeScan(); app!.openStop(uic, i); });
  actions.append(show);
  nodes.push(actions);

  const ref = ev.visRef && ev.vis! >= VIS_MIN ? ev.visRef : null;
  if (ref) {
    // with a page to link to, the whole row (picture and credit) is the link
    let p: HTMLElement = $('div', 'sv-photo');
    if (ref.page) { const a = $('a', 'sv-photo'); a.href = ref.page; a.target = '_blank'; a.rel = 'noopener noreferrer'; p = a; }
    if (ref.thumb) { const img = $('img'); img.src = ref.thumb; img.alt = 'Reference photo'; img.loading = 'lazy'; p.append(img); }
    p.append($('span', null, `Closest reference photo: ${ref.credit}${ref.licence ? ', ' + ref.licence : ''}`));
    nodes.push(p);
  }
  const alts = candidates.slice(1, 4);
  if (alts.length) {
    const ul = $('ul', 'sv-alt');
    for (const a of alts) {
      const b = $('button');
      b.type = 'button';
      b.append(icon(a.st.mode), named(a.st.name), $('small', null, pos ? Math.round(a.dist) + ' m' : ''));
      b.addEventListener('click', () => { closeScan(); app!.openStop(a.uic, null); });
      const li = $('li');
      li.append(b);
      ul.appendChild(li);
    }
    nodes.push(ul);
  }
  ui!.sheet.replaceChildren(...nodes);
}

function renderStatus() {
  if (noCamera && !stillImage) return; // keep the "No camera" message
  if (!stillImage && camState === 'starting') { setStatus('Starting the camera…', 'Allow camera access if you are asked.'); return; }
  if (!stillImage && camState === 'paused') { setStatus('Tap the screen to start the camera', ''); return; }
  // the AR camera (src/extensions/ar/index.ts) says itself what it is doing: no "Point at a stop" over the picture once the camera runs
  if (app && app.ar && !stillImage) { ui!.status.replaceChildren(); return; }
  const busy = ocrState === 'loading' || modelState === 'loading';
  const pos = position();
  const title = stillImage ? 'Photo' : !pos ? 'Point at a stop sign' : headingOk() ? 'Look around' : 'Point at a stop';
  let detail = busy ? 'Loading…' : 'Tap a sign to read it.';
  if (pos && pos.acc > 60) detail = `Location ±${Math.round(pos.acc)} m. ` + detail;
  setStatus(title, detail);
}

// ---------------------------------------------------------------- loop
let lastCand = 0, lastStatus = 0;
let prevTop: StopVisionCandidate | null = null;
const depDue = (ev: StopVisionEvidence) => !ev.depBusy && (!ev.depAt || Date.now() - ev.depAt > 60000);

function loop(mine: number) {
  // One heavy job at a time (reading signs or comparing photos), so a phone never runs both at once:
  // a tap goes first, otherwise whichever is more overdue. Frames keep drawing while a job runs in its worker.
  let busy = false, lastFrame = 0, lastWork = 0;
  const run = (job: () => Promise<void>, done: (t: number) => void) => {
    busy = true;
    job().catch((e) => console.warn(e)).finally(() => { busy = false; done(Date.now()); });
  };
  const frame = (t: number) => {
    if (!running || mine !== session) return;
    if (lastFrame && t - lastFrame > 50) stats.longFrames++;
    lastFrame = t;
    stats.frames.push(t);
    if (stats.frames.length > 120) stats.frames.splice(0, 60);
    const now = Date.now();
    if (t - lastWork < 50) { requestAnimationFrame(frame); return; } // ~20 updates a second are plenty, and cooler
    lastWork = t;
    if (now - lastCand > 3000 && position()) { lastCand = now; findCandidates(); }
    else if (!position() && candidatesBy === 'gps') { candidates = []; candidatesBy = ''; }
    score();
    placeTags();
    renderSheet();
    // the AR camera: signs are read and departures asked only while a ride is to be boarded, and only for its stop
    // (on board, on the last walk and once there, Scan only shows the picture)
    const arWant = app && app.ar ? (app.route ? app.route() : null) : undefined;
    if (arWant !== null && !busy && (stillImage || ui!.video.videoWidth > 0)) { // nothing to read yet (no frames, or no camera): load nothing
      const ocrDue = tapRead ? Infinity : now - lastOcr - 1500;
      // comparing photos only helps while it can still change the answer: not once a sign has settled it,
      // and not when fewer than two stops around have photos
      const settled = candidates[0] && recognised(candidates[0]) === 'sign';
      const photoStops = candidates.reduce((n, c) => n + (refsOf(c.uic) ? 1 : 0), 0);
      const visDue = !settled && (photoStops >= 2 || stillImage) && modelState !== 'failed' ? now - lastVis - 1200 : -Infinity;
      if (ocrDue >= 0 && ocrDue >= visDue) run(readSigns, (t2) => { lastOcr = t2; });
      else if (visDue >= 0) run(comparePhotos, (t2) => { lastVis = t2; });
    }
    if (candidates[0] && (arWant === undefined || (arWant && candidates[0].uic === arWant.uic)) && depDue(evidence.get(candidates[0].uic) || {})) departures(candidates[0]).catch(() => {});
    if (now - lastStatus > 1000) { lastStatus = now; renderStatus(); if (developerMode()) ui!.debug.textContent = diagnostics(); }
    requestAnimationFrame(frame);
  };
  renderStatus();
  requestAnimationFrame(frame);
}

function useStill(file: File) {
  if (stillImage) URL.revokeObjectURL(stillImage);
  evidence.clear(); // what the live camera saw does not apply to this photo
  sourceGen++;
  highlight = null; conflict = null;
  stillFrames = 0;
  stillReads = 0;
  if (!position()) candidates = [];
  stillImage = URL.createObjectURL(file);
  ui!.still.src = stillImage;
  ui!.root.classList.add('still');
  ui!.still.onload = () => { if (!ui) return; lastOcr = 0; lastVis = 0; renderStatus(); };
}

// ---------------------------------------------------------------- open / close
const stopStream = (st: MediaStream | null) => { if (st) st.getTracks().forEach((t) => t.stop()); };
let session = 0;

// ---- the live camera: keep it showing. A stream can end (the app went to the background, another app took the
//      camera) and a video can stay paused (iOS Low Power Mode plays nothing by itself): either way the screen is black.
async function useStream(mine: number, got: MediaStream) {
  if (mine !== session || !running || !ui) { stopStream(got); return false; }
  if (stream && stream !== got) stopStream(stream);
  stream = got;
  noCamera = false;
  camState = 'starting';
  ui.video.srcObject = got;
  await playCamera(mine);
  return true;
}
// play() can wait for ever on some browsers: give it 3 s, after which the watch below takes over
function playCamera(mine: number) {
  if (!ui) return Promise.resolve();
  const played = ui.video.play().then(() => { if (mine === session && camState !== 'failed') camState = 'live'; },
    () => { if (mine === session && camState !== 'failed') camState = 'paused'; });
  return Promise.race([played, new Promise<void>((ok) => setTimeout(ok, 3000))]).then(() => { if (mine === session && ui) renderStatus(); });
}
function askCamera(mine: number) {
  if (camAsking || mine !== session || !running) return;
  camAsking = true;
  camState = 'starting';
  noCamera = false;
  renderStatus();
  const ask = app && app.camera ? app.camera()
    : navigator.mediaDevices && navigator.mediaDevices.getUserMedia
      ? navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } }, audio: false })
      : Promise.reject(Object.assign(new Error('no camera API'), { name: 'NoApiError' }));
  ask.then((got) => useStream(mine, got).then((ok) => { if (ok) ensureOcr(); }), (err) => { if (mine === session && running) cameraFailed(err); })
    .finally(() => { camAsking = false; });
}
function cameraFailed(err: unknown) {
  console.warn('Scan: no camera', err);
  noCamera = true;
  camState = 'failed';
  const name = (err as { name?: string } | null)?.name || '';
  const ar = !!(app && app.ar);
  const again = ar ? 'then tap the screen.' : 'or take a photo with the camera button.';
  if (name === 'NotReadableError' || name === 'AbortError' || name === 'TrackStartError') setStatus('The camera is busy', `Close other apps that use it, ${again}`);
  else if (name === 'NotFoundError' || name === 'OverconstrainedError') setStatus('No camera found', ar ? 'Tap the screen to try again.' : 'Take a photo with the camera button.');
  else if (name === 'NoApiError' || !window.isSecureContext) setStatus('No camera', 'This browser does not give this page the camera (it needs https).');
  else {
    const cap = (window as unknown as { Capacitor?: { isNativePlatform?(): boolean; Plugins?: { AppBridge?: { openSettings?: () => Promise<void> } } } }).Capacitor;
    const isApp = !!cap?.isNativePlatform?.();
    setStatus('Camera access is off', isApp ? `Allow the camera for this app in Android’s settings, ${again}` : `Allow the camera for this site in your browser settings, ${again}`);
    if (isApp && ui && cap?.Plugins?.AppBridge?.openSettings) {
      const btn = $('button', 'sv-retry', 'Open Settings') as HTMLButtonElement;
      btn.type = 'button';
      btn.addEventListener('click', (e) => { e.stopPropagation(); void cap.Plugins!.AppBridge!.openSettings!().catch(() => {}); });
      ui.status.append(document.createElement('br'), btn);
    }
  }
}
function watchCamera(mine: number) {
  if (camWatch) clearInterval(camWatch);
  let mutedFor = 0;
  camWatch = setInterval(() => {
    if (mine !== session || !running || !ui) { if (camWatch) clearInterval(camWatch); camWatch = null; return; }
    if (stillImage || camState === 'failed' || camAsking || document.visibilityState !== 'visible') return;
    const track = stream && stream.getVideoTracks()[0];
    mutedFor = track && track.muted ? mutedFor + 1 : 0; // iOS mutes it when something else takes the camera
    if (!track || track.readyState === 'ended' || mutedFor > 3) { mutedFor = 0; askCamera(mine); return; } // a new one
    if (ui.video.paused) { if (camState !== 'paused') playCamera(mine); return; } // paused waits for a tap
    if (ui.video.videoWidth > 0 && camState !== 'live') { camState = 'live'; renderStatus(); }
  }, 1000);
}

let scanOpener: HTMLElement | null = null;
let scanMadeInert: HTMLElement[] = [];

/** Open the Scan screen. camera: the answer to getUserMedia(), asked by the caller while the tap still counts
 *  as a user gesture; orientation: the same for the compass permission (iOS), only its failure is swallowed. */
async function openScan(hooks: StopVisionHooks, cameraPromise: Promise<MediaStream>, orientationPromise?: Promise<unknown>) {
  if (running) { cameraPromise.then(stopStream, () => {}); return; } // already open: drop the second camera
  const mine = ++session;
  app = hooks;
  const active = document.activeElement instanceof HTMLElement && document.activeElement !== document.body ? document.activeElement : null;
  scanOpener = hooks.opener ?? active;
  ui = buildUI();
  scanMadeInert = ([...document.body.children] as HTMLElement[]).filter((el) => el !== ui!.root && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert);
  ui.root.querySelector<HTMLButtonElement>('.sv-btn')?.focus({ preventScroll: true });
  scanMadeInert.forEach((el) => { el.inert = true; });
  running = true;
  noCamera = false;
  evidence.clear();
  findCandidates();
  renderStatus();
  if (stopCompass) stopCompass();
  compassFrom = Date.now();
  stopCompass = onCompass((e, read, camera) => { if (camera) onCompassReading(); });
  if (orientationPromise) orientationPromise.catch(() => {});
  camState = 'starting';
  loop(mine);
  try {
    const got = await cameraPromise;
    if (!(await useStream(mine, got))) return; // closed (or reopened) while asking
  } catch (err) {
    if (mine !== session) return;
    cameraFailed(err);
  }
  watchCamera(mine);
  if (mine !== session || noCamera) return; // a photo loads the readers on demand
  ensureOcr();
  loadIndex().then((idx) => { if (idx) setTimeout(() => { if (running && mine === session) ensureModel(); }, 1500); }); // after the sign reader
}

function closeScan() {
  if (!running) return;
  running = false;
  session++;
  if (camWatch) clearInterval(camWatch);
  camWatch = null;
  stopStream(stream);
  stream = null;
  if (stopCompass) stopCompass();
  stopCompass = null;
  document.removeEventListener('keydown', onKey);
  if (stillImage) URL.revokeObjectURL(stillImage);
  stillImage = null;
  tapRead = null;
  // free the memory: both engines (the model stays in the browser cache), photo tiles, decoded fingerprints
  releaseModel();
  ocrAbort.abort(); ocrAbort = new AbortController(); // Scan's readings still waiting are skipped
  if (ocr && ocrOwn) ocr.release(); // the worker ends; the AR camera's reader stays theirs
  ocr = null; ocrOwn = false; ocrState = 'idle';
  tiles.clear(); tileBytes.clear(); nameIndex = null;
  highlight = null; conflict = null; routeLive = null;
  candidates = []; candidatesBy = ''; prevTop = null;
  ui!.root.remove();
  ui = null;
  scanMadeInert.forEach((el) => { el.inert = false; });
  scanMadeInert = [];
  if (app && app.onClose) app.onClose();
  const back = scanOpener;
  scanOpener = null;
  if (back && back.isConnected && back.getClientRects().length) back.focus({ preventScroll: true });
}

/** Benchmark (scan-bench.html): load both engines, then time `runs` photo fingerprints and up to 3 sign readings on an image. */
async function bench(img: HTMLImageElement, runs = 8, log: (text: string, sofar?: Partial<StopVisionBenchResult>) => void = () => {}) {
  const fake = { videoWidth: 0, naturalWidth: img.naturalWidth, naturalHeight: img.naturalHeight };
  ui = { still: img, video: fake, ring: { classList: { remove() {} } }, root: { clientWidth: 390, clientHeight: 844 } } as unknown as ScanUI;
  stillImage = 'bench'; running = true; app = app || { position: () => null, PLATFORMS: new Map(), toast() {} } as Partial<StopVisionHooks> as StopVisionHooks;
  const out = {} as StopVisionBenchResult;
  let t = performance.now();
  await ensureOcr(); out.ocrLoadMs = Math.round(performance.now() - t); out.ocrEngine = stats.ocrWhere; log('sign reader ready', out);
  t = performance.now();
  await ensureModel(); out.modelLoadMs = Math.round(performance.now() - t); out.engine = stats.engine; log('image model ready', out);
  for (let i = 0; i < runs; i++) { await embedFrame(); log(`photo ${i + 1}/${runs}`); }
  for (let i = 0; i < Math.min(3, runs); i++) {
    const t0 = performance.now(), shot = ocrImage(null);
    const lines = await ocr!.read(shot.img, undefined, SIGN_LIMITS); stats.ocr.push(performance.now() - t0);
    out.text = layoutOf(lines, shot.r).text.replace(/\s+/g, ' ').trim().slice(0, 80); log(`signs ${i + 1}/3`);
  }
  out.photoMs = { p50: pctl(stats.photo, 0.5), p95: pctl(stats.photo, 0.95) };
  out.ocrMs = { p50: pctl(stats.ocr, 0.5), p95: pctl(stats.ocr, 0.95) };
  running = false; stillImage = null; ui = null;
  return out;
}

export const STOPVISION = { open: openScan, close: closeScan, bench, _debug: { evidence, candidates: () => candidates, tiles, matchIn, nameVariants, norm, distinctive, useText, setApp: (a: StopVisionHooks) => { app = a; }, checkRoute, routeLive: () => routeLive, recognised, findCandidates, score, edgeOf } };
