import { map } from '../../app/map.ts';
import { showToast } from '../../toast.ts';
import { load, reloadNote } from '../../lazy.ts';
import { menuBtn } from '../../app/menu.ts';
import { fixAge, userAccuracy, userLngLat, gpsOn } from '../../app/location.ts';
import { PLATFORMS, openPlatform, platformKey, platformsReady, startPlatforms } from '../../app/platforms.ts';
import { lineLabel, liveMs, stopName, stopUic, fmtTime, modeOf, type JourneyRideStep, type JourneyStep, type LineMode } from '../../app/journey-steps.ts';
import { badge, platformOf } from '../../app/live-vehicles.ts';
import { ortDist } from '../../util.ts';
import { bearingDeg, distKm } from '../../geo.ts';
import { journey, tracking } from '../../app/state.ts';
import { pauseFollowCam } from '../../app/follow-cam.ts';
import { KANTE } from '../../engine.ts';
import { KANTE_BOARD } from '../../engine-departures.ts';
import { indoor } from '../../station3d.ts';
import type { STOPVISION, StopVisionHooks, StopVisionRoute, ScanWordsDetail } from '../../stopvision.ts';
import { MODE_NAME, h, kBtn, kIcon, quayOf } from '../../app/sheet.ts';
import { pictureTime } from '../../pictime.ts';
import { developerMode } from '../../dom.ts';
import { journeyProgress, stopKms, vehicleState, type TimedPlace } from '../../app/tracking.ts';
import { createArSession, boardOf, type ArBox, type ArDet, type ArRide, type ArSession, type ArShift, type ArText } from '../../artrack.ts';
import type { OcrRuntime } from '../../ppocr.ts';
import type { OcrReader } from '../../ppocr-reader.ts';
import { attrs, type ExtensionContext } from '../host.ts';
import type { Layer } from '../../layers.ts';
import { nowMs, toNow } from '../../now.ts';
import { flagKey, textKey } from '../../store.ts';
import { askSensor, cameraNow } from '../../compass.ts';

let scan: typeof STOPVISION | null = null, generation = 0, opening: (() => void) | null = null, scanLayer: Layer | null = null;
const pending = new Set<Promise<MediaStream>>();
const stopCamera = (camera: Promise<MediaStream>) => camera.then((st) => st.getTracks().forEach((t) => t.stop()), () => {});
const fetchDue = (params: Parameters<typeof KANTE.due>[0]) =>
  KANTE?.base ? KANTE.ready().then((m) => (m && KANTE.has('due') ? KANTE.due(params).catch(() => null) : null)) : Promise.resolve(null);

function openScanWith(hooks: StopVisionHooks, camera: Promise<MediaStream>, orientation: Promise<unknown>, then?: () => void) {
  startPlatforms();
  const L = scanLayer, onClose = hooks.onClose;
  hooks.onClose = () => { L?.closed(); onClose?.(); };
  L?.open(); opening = onClose || null;
  const mine = generation;
  if (!hooks.opener && document.activeElement instanceof HTMLElement && document.activeElement !== document.body) hooks.opener = document.activeElement;
  pending.add(camera);
  const go = () => platformsReady.then(() => {
    if (mine !== generation) { stopCamera(camera); return; }
    pending.delete(camera); opening = null;
    const opened = scan!.open(hooks, camera, orientation);
    then?.();
    return opened;
  });
  if (scan) go();
  else {
    load(import.meta.url, () => import('../../stopvision.ts')).then((m) => { scan = m.STOPVISION; }).then(go, (e) => {
      showToast(reloadNote(e, 'to use Scan') || 'Scan could not be loaded.');
      if (mine === generation) { opening = null; hooks.onClose!(); }
      pending.delete(camera); stopCamera(camera);
    });
  }
}

function scanRouteOf(r: JourneyRideStep): StopVisionRoute {
  const id = stopUic(r.s.from), pst = PLATFORMS.get(id), e = r.depAt?.edge;
  let i = -1;
  if (pst && e?.ll) {
    const k = platformKey(e.ref);
    const near = pst.edges.map((x, n): [number, number] => [distKm(x.ll, e.ll), n])
      .filter(([d, n]) => d < 0.012 && (!k || pst.edges[n].key === k)).sort((x, y) => x[0] - y[0]);
    if (near.length) i = near[0][1];
  }
  const key = platformKey(platformOf(r.s.from)), t = liveMs(r.s.from, 'dep');
  return {
    uic: id, name: stopName(r.s.from), edge: i >= 0 ? i : null,
    exact: !!pst && i >= 0 && ((!!key && pst.edges[i].key === key) || !!(e?.ref && platformKey(e.ref) === pst.edges[i].key)),
    line: lineLabel(r.s.line), to: r.s.headsign || undefined, time: t != null ? new Date(t).toISOString() : undefined,
  };
}

function scanHooks(): StopVisionHooks {
  return {
    PLATFORMS, badge, board: KANTE_BOARD, toast: (t) => showToast(t), signs: () => indoor.sign,
    reader: () => arDisplayReader(), onClose: () => { releaseReaderLater(); menuBtn.focus(); }, due: fetchDue,
    position: () => (userLngLat ? { ll: userLngLat, acc: userAccuracy, age: fixAge() } : null),
    openStop(id, i) {
      const st = PLATFORMS.get(String(id));
      if (!st) return;
      pauseFollowCam();
      map.flyTo({ center: (i != null && st.edges[i] ? st.edges[i] : st.edges[0]).ll, zoom: Math.max(map.getZoom(), 18), bearing: 0, pitch: 0 });
      openPlatform({ properties: { id: String(id), i } });
    },
    route() {
      const r = journey.steps?.find((st) => st.type === 'ride' && (st.t0 || 0) > nowMs() - 60000);
      return r?.type === 'ride' ? scanRouteOf(r) : null;
    },
  };
}

function closeScan() {
  generation++;
  for (const camera of pending) stopCamera(camera);
  pending.clear();
  const o = opening; opening = null;
  o?.(); scan?.close();
}

const query = (name: string) => new URLSearchParams(location.search).get(name);
const flagOpt = (param: string, key: string, invert = false) => {
  const k = flagKey(key), q = query(param);
  if (q === '0' || q === '1') k.set(invert ? q === '0' : q === '1');
  return invert ? !k.get() : k.get();
};
const textOpt = (param: string, key: string, allowed: string[]) => {
  const k = textKey(key), q = query(param);
  if (q && allowed.includes(q)) k.set(q); else if (q === '0') k.remove();
  return k.get();
};
const AR_ON = flagOpt('ar', 'arOff', true), AR_DEBUG = flagOpt('ardebug', 'arDebug');
const AR_RESOLUTION = textOpt('arres', 'arRes', ['max']) === 'max' ? { width: { ideal: 3840 }, height: { ideal: 2160 } } : { width: { ideal: 1920 }, height: { ideal: 1080 } };
const AR_DET = textOpt('ardet', 'arDet', ['nano', 'tiny']) || 'auto';
const DET_SLOW_MS = 220, DET_PROBE = 8, READER_IDLE_MS = 2 * 60_000;

type ArPhase =
  | { kind: 'board'; key: string; ride: JourneyRideStep; ll: LngLat; label: string; line: string; to: string }
  | { kind: 'ride'; key: string; ride: JourneyRideStep }
  | { kind: 'walk'; key: string; ll: LngLat; label: string }
  | { kind: 'arrived'; key: string; label: string };

const rideId = (r: JourneyRideStep) => [r.s.legs[0]?.tripId, r.s.legs[0]?.serviceDate, stopUic(r.s.from), stopUic(r.s.to)].join('|');
function boardPhase(r: JourneyRideStep | null | undefined): ArPhase | null {
  if (!r?.depLL) return null;
  const q = quayOf(r, 'dep'), label = q.label ? `${q.word} ${q.label}` : (stopName(r.s.from) || 'the stop');
  return { kind: 'board', key: `board|${rideId(r)}|${r.s.from.quay?.id || ''}|${label}`, ride: r, ll: r.depLL, label, line: lineLabel(r.s.line), to: r.s.headsign || '' };
}
const destLL = (st: JourneyStep): LngLat | null => journey.dest?.lngLat ?? st.lines?.at(-1)?.at(-1) ?? null;
const destTitle = () => journey.dest?.title || 'your destination';
const gpsTrack = () => (tracking.track && !tracking.track.off && gpsOn() ? tracking.track : null);

function arPhase(now = nowMs()): ArPhase | null {
  const steps = journey.steps;
  if (!steps.length) return null;
  const t = gpsTrack();
  if (t?.arrived || tracking.arrivedAt === steps) return { kind: 'arrived', key: 'arrived', label: destTitle() };
  const p = journeyProgress() as TimedPlace | null;
  let i = p ? p.i : 0;
  if (p?.ended && !t) {
    const fin = steps.findIndex((st) => st.type === 'walk' && st.final);
    if (fin < 0) return { kind: 'arrived', key: 'arrived', label: destTitle() };
    i = fin;
  }
  if (t?.missed) return boardPhase(t.missed);
  const st = steps[Math.min(i, steps.length - 1)];
  if (st.type === 'arrive') return { kind: 'arrived', key: 'arrived', label: destTitle() };
  if (st.type === 'walk' && st.final) {
    const ll = destLL(st);
    return ll ? { kind: 'walk', key: 'walk', ll, label: st.toName || destTitle() } : { kind: 'arrived', key: 'arrived', label: destTitle() };
  }
  if (st.type !== 'ride') return boardPhase(st.nextRide);
  const onBoard = t ? t.i === i && !t.missed && t.kmIn > 0.1 : st.t0 != null && now > st.t0 + 120000;
  return onBoard ? { kind: 'ride', key: `ride|${rideId(st)}`, ride: st } : boardPhase(st);
}

const modeWord = (r: JourneyRideStep) => ({ train: 'train', tram: 'tram', bus: 'bus', boat: 'boat', cable: 'cable car' } as Record<LineMode, string>)[modeOf(r.s.line.category)];
function arRideOf(t: Extract<ArPhase, { kind: 'board' }>): ArRide {
  const s = t.ride.s, leg = s.legs[0];
  return {
    line: t.line, destination: t.to, mode: modeWord(t.ride), tripId: leg?.tripId, serviceDate: leg?.serviceDate,
    quayId: s.from.quay?.id, quayLabel: s.from.quay?.label,
    stopsBefore: s.stops.slice(1, -1).map((c) => stopName(c)).filter(Boolean), dep: s.from.dep ?? undefined,
  };
}

function rideText(st: JourneyRideStep, now: number): [string, string] {
  const off = stopName(st.s.to) || 'your stop', at = liveMs(st.s.to, 'arr'), t = gpsTrack();
  const km = t && journey.steps[t.i] === st ? t.kmIn : vehicleState(st, now)?.km ?? null;
  const kms = km != null ? stopKms(st) : [], left = kms.length ? kms.filter((k) => k > km! + 0.05).length : null;
  const mode = modeOf(st.s.line.category);
  return [
    `On ${mode === 'train' ? '' : (MODE_NAME[mode] || 'Bus') + ' '}${lineLabel(st.s.line)} → ${st.s.headsign || ''}`.trim(),
    [`Get off at ${off}`, left != null && left > 1 ? `${left} stops` : left === 1 ? 'next stop' : '', at ? fmtTime(at) : ''].filter(Boolean).join(' · '),
  ];
}

export function arTripButton(): HTMLElement | null {
  if (!AR_ON || !journey.steps.some((st) => (st.type === 'ride' && st.depLL) || (st.type === 'walk' && st.final && !!destLL(st)))) return null;
  return kBtn('round-btn ar-trip', 'AR camera for the whole trip: your stop, your vehicle and the way, step by step', () => arOpen(), h('b', null, 'AR'));
}
export function closeAr(): void { arSession++; closeScan(); document.body.classList.remove('ar-open'); releaseReaderLater(); }

const loadScript = (src: string) => new Promise<void>((ok, fail) => {
  const s = Object.assign(document.createElement('script'), { src, onload: () => ok(), onerror: () => { s.remove(); fail(new Error(src)); } });
  document.head.appendChild(s);
});

let arOrtLoad: Promise<OcrRuntime> | null = null;
const arOrt = (): Promise<OcrRuntime> => (arOrtLoad ||= (async () => {
  const dist = ortDist();
  if (!window.ort) {
    for (const f of ['ort-wasm-simd-threaded.mjs', 'ort-wasm-simd-threaded.wasm']) fetch(dist + f, { mode: 'cors', credentials: 'same-origin' }).catch(() => {});
    await loadScript(dist + 'ort.wasm.min.js');
  }
  const rt = window.ort!;
  rt.env.wasm.wasmPaths = dist;
  rt.env.wasm.numThreads = self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1;
  return rt as unknown as OcrRuntime;
})().catch((e) => { arOrtLoad = null; throw e; }));

type ArDetector = { name: string; detect(video: HTMLVideoElement): Promise<{ box: ArBox; score: number; cls: string }[]> };
let arModel: Promise<ArDetector | null> | null = null, detFetched: Promise<void> = Promise.resolve(), detBroken = false;

function arDetector(which: 'nano' | 'tiny_int8' = AR_DET === 'tiny' ? 'tiny_int8' : AR_DET === 'nano' || detBroken ? 'nano' : 'tiny_int8'): Promise<ArDetector | null> {
  if (!arModel) {
    let fetched = () => {};
    detFetched = new Promise<void>((r) => { fetched = r; });
    arModel = (async () => {
      const rtLoad = arOrt(), stop = new AbortController();
      rtLoad.catch(() => stop.abort());
      const yx = await load(import.meta.url, () => import('../../yolox.ts'));
      const r = await fetch(new URL(yx.YOLOX_MODELS[which].file, document.baseURI).href, { signal: stop.signal });
      if (!r.ok) throw new Error(`yolox_${which}.onnx: HTTP ${r.status}`);
      const bytes = await r.arrayBuffer(); fetched();
      const rt = await rtLoad, session = await yx.loadYolox(rt, bytes, which), side = yx.YOLOX_SIDE;
      const ctx = Object.assign(document.createElement('canvas'), { width: side, height: side }).getContext('2d', { willReadFrequently: true })!;
      ctx.imageSmoothingEnabled = true; ctx.imageSmoothingQuality = 'high';
      const took: number[] = [];
      return {
        name: which === 'nano' ? 'nano' : 'tiny',
        async detect(video: HTMLVideoElement) {
          const t0 = performance.now(), opening0 = readerOpening, opened0 = readerOpened;
          const vw = video.videoWidth, vh = video.videoHeight, s = Math.min(side / vw, side / vh);
          ctx.fillStyle = 'rgb(114,114,114)'; ctx.fillRect(0, 0, side, side);
          ctx.drawImage(video, 0, 0, Math.round(vw * s), Math.round(vh * s));
          const found = (await yx.yoloxDetectLetterboxed(rt, session, ctx.getImageData(0, 0, side, side).data, s, vw, vh, 0.3)).map((b) => ({ box: b.box as ArBox, score: b.score, cls: b.cls }));
          if (which !== 'nano' && AR_DET === 'auto' && took.length < DET_PROBE && !(opening0 > 0 || readerOpening > 0 || readerOpened !== opened0)) {
            took.push(performance.now() - t0);
            if (took.length === DET_PROBE && took.slice(2).reduce((a, b) => a + b, 0) / (DET_PROBE - 2) > DET_SLOW_MS) {
              console.info('AR: YOLOX-tiny too slow here, switching to nano');
              detBroken = true; arModel = null; arDetector('nano');
              (session as { release?: () => Promise<void> }).release?.().catch(() => {});
            }
          }
          return found;
        },
      };
    })().catch((e) => {
      fetched(); console.warn(`AR: no vehicle detector (${which})`, e); arModel = null;
      if (which === 'nano') return null;
      detBroken = true; return arDetector('nano');
    });
  }
  return arModel;
}

let arReader: Promise<OcrReader | null> | null = null, arReaderNow: OcrReader | null = null;
let readerOpening = 0, readerOpened = 0, arReaderRetry = 0, arReaderWait = 60_000, readerGen = 0;
let readerIdle: ReturnType<typeof setTimeout> | null = null;

function releaseReaderLater(): void {
  if (readerIdle) clearTimeout(readerIdle);
  readerIdle = setTimeout(() => {
    readerIdle = null;
    if (document.querySelector('.sv')) return;
    readerGen++;
    const r = arReaderNow; arReaderNow = arReader = null; r?.release();
  }, READER_IDLE_MS);
}

function arDisplayReader(): Promise<OcrReader | null> {
  if (readerIdle) { clearTimeout(readerIdle); readerIdle = null; }
  if (arReaderNow?.broken) { arReaderNow.release(); arReaderNow = arReader = null; }
  if (!arReader && Date.now() >= arReaderRetry) {
    const gen = readerGen;
    const req: Promise<OcrReader | null> = arReader = (async () => {
      const mod = await load(import.meta.url, () => import('../../ppocr-reader.ts'));
      await Promise.race([detFetched, new Promise((r) => setTimeout(r, 15_000))]);
      const r = await mod.openOcrReader(arOrt, (on) => { if (on) readerOpening++; else { readerOpening--; readerOpened++; } });
      arReaderWait = 60_000;
      if (gen !== readerGen) { r.release(); return null; }
      return arReaderNow = r;
    })().catch((e) => {
      console.warn('AR: no display reader', e);
      arReaderRetry = Date.now() + arReaderWait; arReaderWait = Math.min(arReaderWait * 2, 30 * 60_000);
      if (arReader === req) arReader = null;
      return null;
    });
  }
  return arReader ?? Promise.resolve(null);
}

let arSession = 0, arMotion = 'unknown', arNow: ArPhase | null = null;

function arOpen() {
  arNow = arPhase();
  if (!arNow || document.querySelector('.sv')) return;
  const askCamera = () => (navigator.mediaDevices?.getUserMedia
    ? navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' }, ...AR_RESOLUTION }, audio: false })
    : Promise.reject(Object.assign(new Error('no camera API'), { name: 'NoApiError' })));
  const camera = askCamera(), orientation = askSensor('orientation'), motion = askSensor('motion');
  camera.catch(() => {}); orientation.catch(() => {});
  motion.then((r) => { arMotion = r; }, () => { arMotion = 'denied'; });
  const mine = ++arSession, hooks = scanHooks();
  hooks.ar = true; hooks.camera = askCamera;
  hooks.route = () => (arNow?.kind === 'board' ? scanRouteOf(arNow.ride) : null);
  hooks.opener = document.activeElement instanceof HTMLElement && document.activeElement !== document.body ? document.activeElement : null;
  document.body.classList.add('ar-open');
  let seen = false, waited = 0;
  const watch = setInterval(() => {
    const open = !!document.querySelector('.sv'); seen ||= open;
    if ((seen && !open) || (!seen && ++waited > 20) || arSession !== mine) {
      clearInterval(watch);
      if (arSession === mine && !document.querySelector('.sv')) document.body.classList.remove('ar-open');
    }
  }, 500);
  hooks.onClose = () => { document.body.classList.remove('ar-open'); if (arSession === mine) arSession++; releaseReaderLater(); };
  openScanWith(hooks, camera, orientation, () => { if (arSession === mine) arLayer(mine); });
  if (arNow.kind === 'board') { arDetector(); arDisplayReader(); }
}

function arLayer(mine: number) {
  const root = document.querySelector<HTMLElement>('.sv'), video = root?.querySelector('video');
  if (!root || !video || root.classList.contains('ar-mode')) return;
  root.classList.add('ar-mode');
  attrs(root, { 'aria-label': 'AR camera' });
  root.querySelector('.sv-btn')?.setAttribute('aria-label', 'Close AR camera');
  const boxes = h('div', 'ar-boxes'), arrow = h('div', 'ar-arrow', kIcon('arrow', 64));
  const infoMain = h('b', null, ''), infoSub = h('span', null, '');
  const dock = h('div', 'ar-dock', attrs(h('div', 'ar-info', infoMain, infoSub), { role: 'status' }));
  const layer = h('div', 'ar-layer', boxes, arrow, dock);
  root.append(layer);

  const nowS = () => nowMs() / 1000;
  let phase: ArPhase | null = null, gen = 0, phaseAt = 0, phaseChecked = 0, ses: ArSession | null = null, ride: ArRide | null = null, dueTimer = 0;
  const setPhase = (ph: ArPhase | null) => {
    arNow = ph;
    if (ph && phase && ph.key === phase.key) { phase = ph; return; }
    gen++; phase = ph; phaseAt = nowS(); clearInterval(dueTimer); dueTimer = 0; ses = ride = null; boxes.replaceChildren();
    if (ph?.kind !== 'board') return;
    arDetector(); arDisplayReader();
    const s = ses = createArSession(ride = arRideOf(ph)), g = gen, stopId = stopUic(ph.ride.s.from), toId = stopUic(ph.ride.s.to);
    let dueAsked = 0, dueApplied = 0;
    const loadDue = () => {
      if (!stopId || g !== gen) return;
      const n = ++dueAsked;
      fetchDue({ at: { case: 'station', value: String(stopId) }, after: 900, before: 300, to: toId ? String(toId) : undefined, limit: 80 })
        .then((d) => { if (g !== gen || n < dueApplied) return; if (d) { dueApplied = n; s.board(boardOf(d, nowS())); } else s.boardFailed(nowS()); },
          () => { if (g === gen) s.boardFailed(nowS()); });
    };
    loadDue();
    dueTimer = window.setInterval(loadDue, 15000);
  };
  setPhase(arPhase());

  const HFOV = 42, VFOV = 69;
  let turn: ArShift = { dx: 0, dy: 0 }, pan = 0, motionAt = 0;
  const onMotion = (ev: Event) => {
    const r = (ev as DeviceMotionEvent).rotationRate, t = performance.now(), dt = motionAt ? Math.min(0.1, (t - motionAt) / 1000) : 0;
    motionAt = t;
    if (!r) return;
    pan += (Math.hypot(r.alpha || 0, r.beta || 0, r.gamma || 0) * dt) / HFOV;
    if ((screen.orientation?.angle || 0) === 0) turn = { dx: turn.dx + ((r.gamma || 0) * dt) / HFOV, dy: turn.dy + ((r.beta || 0) * dt) / VFOV };
  };
  window.addEventListener('devicemotion', onMotion);

  const ocrAge: number[] = [], pushRing = (a: number[], v: number) => { a.push(v); if (a.length > 20) a.shift(); };
  const onWords = (ev: Event) => {
    const d = (ev as CustomEvent<ScanWordsDetail>).detail;
    if (!d?.width || d.tap || !ses) return;
    const at = d.capturedAt ? toNow(d.capturedAt) / 1000 : 0;
    if (!at || at < phaseAt) return;
    const texts: ArText[] = d.words.filter((w) => w.text?.trim() && w.conf >= 30).map((w) => ({
      text: w.text, score: Math.max(0.5, Math.min(1, w.conf / 100)),
      box: [w.box.x0 / d.width, w.box.y0 / d.height, (w.box.x1 - w.box.x0) / d.width, (w.box.y1 - w.box.y0) / d.height] as ArBox,
    }));
    const now = nowS();
    pushRing(ocrAge, now - at);
    ses.words(texts, at, now);
  };
  window.addEventListener('scan:words', onWords);

  const toScreen = (b: ArBox) => {
    const vw = video.videoWidth, vh = video.videoHeight, W = root.clientWidth, H = root.clientHeight;
    const s = Math.max(W / vw, H / vh), ox = (W - vw * s) / 2, oy = (H - vh * s) / 2;
    return [ox + b[0] * vw * s, oy + b[1] * vh * s, b[2] * vw * s, b[3] * vh * s];
  };

  const crops: { at: number; track: number; box: ArBox; jpeg: string }[] = [], detectMs: number[] = [], ocrMs: number[] = [];
  let detName = '', detRetry = 0, detFails = 0, dbgText: HTMLElement | null = null, saveBtn: HTMLElement | null = null;
  if (developerMode()) {
    dbgText = h('div', null, '');
    const panel = h('div', 'ar-dbg', dbgText);
    dock.prepend(panel);
    if (AR_DEBUG) {
      saveBtn = h('button', null, 'Save last 10 s');
      saveBtn.addEventListener('click', () => saveCapture());
      panel.append(saveBtn);
    }
  }
  const cropCanvas = saveBtn ? document.createElement('canvas') : null;
  const keepCrops = (now: number) => {
    if (!cropCanvas || !ses) return;
    const vw = video.videoWidth, vh = video.videoHeight;
    for (const t of ses.tracks()) {
      const [x, y, w, hh] = t.box, sw = w * vw, sh = hh * vh * 0.45;
      if (sw < 8 || sh < 8) continue;
      cropCanvas.width = Math.min(240, Math.round(sw));
      cropCanvas.height = Math.max(1, Math.round(sh * cropCanvas.width / sw));
      cropCanvas.getContext('2d')!.drawImage(video, x * vw, y * vh, sw, sh, 0, 0, cropCanvas.width, cropCanvas.height);
      crops.push({ at: now, track: t.id, box: t.box, jpeg: cropCanvas.toDataURL('image/jpeg', 0.7) });
    }
    while (crops.length && crops[0].at < now - 10) crops.shift();
  };
  const offerFile = (file: File, name: string, share: boolean) => {
    const nav = navigator as Navigator & { canShare?: (d: { files: File[] }) => boolean };
    if (share && nav.canShare?.({ files: [file] })) { navigator.share({ files: [file] }).catch(() => {}); return; }
    const a = Object.assign(document.createElement('a'), { href: URL.createObjectURL(file), download: name });
    a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 10000);
  };
  const saveCapture = () => {
    const now = nowS(), name = `ar-capture-${new Date().toISOString().replace(/[:.]/g, '-')}.json`;
    const body = JSON.stringify({
      format: 'ar-capture/1', savedAt: now, ua: navigator.userAgent, video: [video.videoWidth, video.videoHeight],
      motion: arMotion, ride, phase: phase?.kind, derotation: ses?.derotation(), labels: ses ? ses.labels(now) : [],
      banner: ses?.banner(now), detectMs: detectMs.slice(), ocrAgeS: ocrAge.slice(), ppocrMs: ocrMs.slice(),
      log: ses ? ses.log() : [], crops: crops.slice(),
    });
    const file = new File([body], name, { type: 'application/json' }), upload = window.APP_CONFIG?.arCaptureUrl;
    if (!upload) return offerFile(file, name, true);
    const said = (t: string) => { if (saveBtn) { saveBtn.textContent = t; setTimeout(() => { if (saveBtn) saveBtn.textContent = 'Save last 10 s'; }, 3000); } };
    said('Saving…');
    fetch(`${upload}?name=${encodeURIComponent(name)}`, { method: 'POST', body, headers: { 'content-type': 'application/json' } })
      .then((r) => { if (!r.ok) throw new Error(String(r.status)); said('Saved ✓'); })
      .catch(() => { said('Upload failed: downloaded'); offerFile(file, name, false); });
  };

  const ocrCanvas = document.createElement('canvas');
  let ocrBusy = false, ocrNext = 0, ocrState = 'loading';
  const readDisplays = async () => {
    if (!ses || ocrBusy || Date.now() < ocrNext || !video.videoWidth) return;
    ocrBusy = true;
    const g = gen, s = ses;
    try {
      const reader = await arDisplayReader();
      ocrState = reader ? 'ready' : 'unavailable';
      if (!reader || arSession !== mine) { ocrNext = Date.now() + 5000; return; }
      if (g !== gen) return;
      const vw = video.videoWidth, vh = video.videoHeight, target = s.readTarget(nowS());
      const r: ArBox = target === 'road' ? [0, 0.2, 1, 0.5] : [target[0] - target[2] * 0.04, target[1], target[2] * 1.08, target[3] * 0.55];
      const x0 = Math.max(0, Math.round(r[0] * vw)), y0 = Math.max(0, Math.round(r[1] * vh));
      const w = Math.min(vw - x0, Math.round(r[2] * vw)), hh = Math.min(vh - y0, Math.round(r[3] * vh));
      if (w < 24 || hh < 12) return;
      ocrCanvas.width = w; ocrCanvas.height = hh;
      const ctx = ocrCanvas.getContext('2d', { willReadFrequently: true })!, capturedAt = toNow(pictureTime(video)) / 1000;
      ctx.drawImage(video, x0, y0, w, hh, 0, 0, w, hh);
      const t0 = performance.now(), words = await reader.read({ data: ctx.getImageData(0, 0, w, hh).data, width: w, height: hh }, { width: vw, height: vh, x: x0, y: y0 });
      const ms = performance.now() - t0;
      pushRing(ocrMs, ms); ocrNext = Date.now() + Math.max(200, ms);
      if (arSession === mine && g === gen) s.words(words.map((x) => ({ text: x.text, box: x.box, score: x.score })), capturedAt, nowS());
    } catch { ocrNext = Date.now() + 1000; } finally { ocrBusy = false; }
  };

  const draw = (now: number) => {
    if (!ses) { if (boxes.childNodes.length) boxes.replaceChildren(); return; }
    boxes.replaceChildren(...ses.labels(now).filter((l) => l.kind === 'green' || l.kind === 'red' || !!l.text).map((l) => {
      const [x, y, w, hh] = toScreen(l.box);
      const el = h('div', 'ar-box' + (l.kind === 'green' ? ' ok' : l.kind === 'red' ? ' no' : ' faint'), l.text ? h('span', null, l.text) : null);
      el.style.cssText += `left:${x}px;top:${y}px;width:${w}px;height:${hh}px`;
      return el;
    }));
  };
  const say = (main: string, sub: string) => {
    if (infoMain.textContent !== main) infoMain.textContent = main;
    if (infoSub.textContent !== sub) infoSub.textContent = sub;
    infoSub.hidden = !sub;
  };

  let busy = false, lastDetect = 0;
  const frame = async () => {
    if (arSession !== mine || !root.isConnected) { cleanup(); return; }
    if (Date.now() - phaseChecked > 1000) { phaseChecked = Date.now(); setPhase(arPhase()); }
    const now = nowS(), ph = phase, to = ph && (ph.kind === 'board' || ph.kind === 'walk') ? ph : null;
    const c = cameraNow(), fresh = !!c && Date.now() - c.at < 3000;
    const fix = gpsOn() ? userLngLat : null, gpsOk = !!fix && userAccuracy != null && userAccuracy <= 30;
    const dist = to && fix ? Math.round(distKm(fix, to.ll) * 1000) : null;
    if (to && fresh && gpsOk && dist != null && dist > 8) {
      arrow.style.display = '';
      arrow.style.transform = `translateX(-50%) perspective(400px) rotateX(55deg) rotate(${((bearingDeg(fix!, to.ll) - c!.deg + 540) % 360) - 180}deg)`;
    } else arrow.style.display = 'none';
    const where = !to ? '' : dist == null ? to.label : dist <= 8 ? `You're at ${to.label}` : `${to.label} · ${dist} m`;
    if (!ph) say('No journey', 'Plan a journey to use the AR camera.');
    else if (ph.kind === 'board') say(ses ? ses.banner(now).text : `${ph.line} → ${ph.to}`, where);
    else if (ph.kind === 'ride') { const [a, b] = rideText(ph.ride, nowMs()); say(a, b); }
    else if (ph.kind === 'walk') say(`Walk to ${ph.label}`, dist == null ? 'Turn on location for the way' : where);
    else say("You're there", ph.label);
    draw(now); readDisplays();
    if (dbgText) {
      const avg = (a: number[]) => (a.length ? a.reduce((x, y) => x + y, 0) / a.length : 0), ls = ses ? ses.labels(now) : [];
      dbgText.textContent = `${ph ? ph.kind : 'none'} · video ${video.videoWidth}×${video.videoHeight} · detect ${detName} ${Math.round(avg(detectMs))} ms · signs age ${avg(ocrAge).toFixed(1)} s`
        + ` · PP-OCR ${ocrState}${ocrMs.length ? ' ' + Math.round(avg(ocrMs)) + ' ms' : ''}`
        + ` · motion ${arMotion}${!ses || ses.derotation().on ? '' : ' (gyro shift off)'}${fresh ? '' : ' · compass not ready'}\n`
        + (ls.length ? ls.map((l) => `#${l.track} ${l.kind} ${l.reason}`).join(' · ') : 'no vehicles');
    }
    if (!ses || busy || Date.now() - lastDetect < 330 || !video.videoWidth || Date.now() < detRetry) return;
    busy = true;
    const g = gen, s = ses;
    try {
      const model = await arDetector();
      if (!model) { detRetry = Date.now() + 15000; return; }
      if (arSession !== mine || g !== gen) return;
      lastDetect = Date.now();
      const t0 = performance.now(), at = nowS(), shift = turn, panned = pan, dets: ArDet[] = await model.detect(video);
      detName = model.name; turn = { dx: turn.dx - shift.dx, dy: turn.dy - shift.dy }; pan -= panned;
      pushRing(detectMs, performance.now() - t0);
      if (arSession !== mine || g !== gen) return;
      s.detections(dets, at, motionAt ? shift : null, motionAt ? panned : null);
      keepCrops(at); draw(nowS()); detFails = 0;
    } catch (e) {
      if (++detFails >= 3) {
        console.warn('AR: the vehicle detector keeps failing', e);
        detRetry = Date.now() + (detBroken ? 15000 : 2000); detFails = 0; arModel = null; detBroken = true;
      }
    } finally { busy = false; }
  };
  const tick = setInterval(frame, 100);
  const cleanup = () => {
    clearInterval(tick); clearInterval(dueTimer); gen++; ses = null;
    window.removeEventListener('scan:words', onWords); window.removeEventListener('devicemotion', onMotion);
    layer.remove();
    if (arSession !== mine) document.body.classList.remove('ar-open');
  };
}

export function activate(ctx: ExtensionContext): void {
  scanLayer = ctx.layer('scan', { close: closeScan });
  ctx.onDispose(() => { scanLayer = null; });
  ctx.contribute('journey.actions', arTripButton);
  ctx.onDispose(closeAr);
}
