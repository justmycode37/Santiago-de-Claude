// Pure platform index, binary decompression worker, and spatial nearest-stop lookup (without the map).
import { load } from '../lazy.ts';
import { steadyFetch } from '../steady-fetch.ts';
import { PlatformIndex, unpackPlatforms, type PlatformPack } from '../platform-pack.ts';
import type { PackedPlatforms, PlatformsAnswer } from './platforms-worker.ts';
import { KANTE } from '../engine.ts';
import { serviceUnavailable } from '../dom.ts';

declare const __PLATFORMS__: string | undefined, __PLATFORMS_WORKER__: string | undefined;

export const PLATFORMS = new PlatformIndex();
const DOT_CELL = 2000;
export const NEAREST_M = 1000;
export let platformDetail: Pick<PlatformData, 'sectors' | 'tramMarks'> = {};

let dots: PlatformPack | null = null;
let dotIndex: { stopOf: Uint32Array; cells: Map<number, number[]> } | null = null;
let attempt: Promise<void> | null = null,
  failures = 0,
  retryAt = 0,
  firstOver!: () => void;
let file: ArrayBuffer | null = null; // (as it came, for the engine: read once)
const loadedListeners = new Set<(file: ArrayBuffer) => void>();

export const getPlatformFailures = () => failures;
export const onPlatformsLoaded = (fn: (file: ArrayBuffer) => void) => {
  loadedListeners.add(fn);
  if (file) fn(file);
};

const platformFile = () => (typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin');

function dotIndexOf(pack: PlatformPack) {
  if (dotIndex) return dotIndex;
  const stopOf = new Uint32Array(pack.x.length),
    cells = new Map<number, number[]>();
  for (let s = 0; s < pack.uic.length; s++) stopOf.fill(s, pack.first[s], pack.first[s + 1]);
  for (let e = 0; e < pack.x.length; e++)
    ((c) => cells.get(c)?.push(e) ?? cells.set(c, [e]))(
      Math.floor(pack.x[e] / DOT_CELL) * 100000 + Math.floor(pack.y[e] / DOT_CELL),
    );
  return (dotIndex = { stopOf, cells });
}

const eachCell = (
  cells: Map<number, number[]>,
  gx0: number,
  gy0: number,
  gx1: number,
  gy1: number,
  fn: (e: number) => void,
) => {
  for (let gx = gx0; gx <= gx1; gx++)
    for (let gy = gy0; gy <= gy1; gy++) for (const e of cells.get(gx * 100000 + gy) || []) fn(e);
};

function withDetail({ detail, ...pack }: PackedPlatforms): PlatformPack {
  let tables: Pick<PlatformPack, 'sectors' | 'tramMarks'> | null = null;
  const read = () => (tables ||= JSON.parse(detail) as Pick<PlatformPack, 'sectors' | 'tramMarks'>);
  typeof requestIdleCallback === 'function'
    ? requestIdleCallback(() => read(), { timeout: 5000 })
    : setTimeout(read, 1000);
  return Object.defineProperties(pack as PlatformPack, {
    sectors: { get: () => read().sectors, enumerable: true },
    tramMarks: { get: () => read().tramMarks, enumerable: true },
  });
}

async function readHere(zipped: ArrayBuffer): Promise<PlatformPack | null> {
  const bytes =
    typeof DecompressionStream === 'function'
      ? new Uint8Array(
          await new Response(new Response(zipped).body!.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer(),
        )
      : (await load(import.meta.url, () => import('../inflate.ts'))).gunzip(new Uint8Array(zipped));
  return (performance.mark('platforms-data'), unpackPlatforms(bytes));
}

async function loadPlatforms(): Promise<PlatformPack | null> {
  let worker: Worker | null = null,
    answer: Promise<PlatformsAnswer | null> | null = null,
    late = 0;
  try {
    if (typeof __PLATFORMS_WORKER__ === 'string' && window.Worker && typeof DecompressionStream === 'function') {
      const w = (worker = new Worker(new URL(__PLATFORMS_WORKER__, document.baseURI)));
      answer = new Promise((r) =>
        Object.assign(w, {
          onmessage: (e: MessageEvent<PlatformsAnswer>) => r(e.data),
          onerror: () => r(null),
          onmessageerror: () => r(null),
        }),
      );
    }
  } catch {
    worker = null;
  }
  try {
    const early = window.EARLY_PLATFORMS,
      fresh = () => steadyFetch((signal) => fetch(platformFile(), { signal }));
    window.EARLY_PLATFORMS = null;
    const zipped = (file = await (early ? steadyFetch(() => early).catch(fresh) : fresh()));
    if (!worker || !answer) return await readHere(zipped);
    worker.postMessage(zipped);
    const a = await Promise.race([answer, new Promise<null>((r) => (late = window.setTimeout(() => r(null), 10000)))]);
    clearTimeout(late);
    if (!a || 'error' in a) return (a && console.warn('platforms worker:', a.error), await readHere(zipped));
    return (performance.mark('platforms-data'), a.pack && withDetail(a.pack));
  } finally {
    worker?.terminate();
  }
}

export const startPlatformsIfKept = (): void =>
  void (
    navigator.serviceWorker?.controller &&
    typeof caches !== 'undefined' &&
    caches.match(new URL(platformFile(), document.baseURI).href).then(
      (kept) => void (kept && startPlatforms()),
      () => {},
    )
  );

/** The first attempt is over, whether the platforms came or not. */
export const platformsReady = new Promise<void>((resolve) => {
  firstOver = resolve;
});

/** The attempt under way, or the one that loaded them (PLATFORMS.size tells); after a failed one, the next call tries again,
 * one by itself (`auto`) only after 30 s, doubling to 10 min: a file that cannot be read is downloaded whole each time. */
export const startPlatforms = (auto = false): Promise<void> =>
  !attempt && auto && Date.now() < retryAt
    ? Promise.resolve()
    : (attempt ??=
        (performance.mark('platforms-start'),
        loadPlatforms()
          .then((pack) => {
            if (!pack) throw new Error('not readable');
            PLATFORMS.load(pack), (dots = platformDetail = pack), performance.mark('platforms-ready');
            loadedListeners.forEach((fn) => fn(file!));
          })
          .catch(
            (e: unknown) => (
              ([attempt, retryAt] = [null, Date.now() + Math.min(30000 * 2 ** failures++, 600000)]),
              console.warn('platforms:', e)
            ),
          )
          .finally(firstOver)));

export function nearestStops(ll: LngLat, n: number, reachM = NEAREST_M): string[] {
  if (!dots) return [];
  const pack = dots,
    { stopOf, cells } = dotIndexOf(pack),
    x = ll[0] * 1e5,
    y = ll[1] * 1e5,
    kx = Math.cos((ll[1] * Math.PI) / 180);
  const gx = Math.floor(x / DOT_CELL),
    gy = Math.floor(y / DOT_CELL),
    near = new Map<number, number>(),
    reach = (Math.min(reachM, NEAREST_M) / 1.113) ** 2;
  eachCell(cells, gx - 1, gy - 1, gx + 1, gy + 1, (e) =>
    ((d, s) => d < (near.get(s) ?? Infinity) && near.set(s, d))(
      ((pack.x[e] - x) * kx) ** 2 + (pack.y[e] - y) ** 2,
      stopOf[e],
    ),
  );
  return [...near]
    .filter(([, d]) => d <= reach)
    .sort((a, b) => a[1] - b[1])
    .slice(0, n)
    .map(([s]) => String(pack.uic[s]));
}

export const engineFailure = (e: unknown): 'off' | 'down' | null =>
  ((why) => (why === 'off' || why === 'down' ? why : null))(KANTE ? KANTE.failure(e) : 'off');
export const engineMessage = (why: 'off' | 'down', what: string) => serviceUnavailable(what, why);
