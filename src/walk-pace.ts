// Automatic walking-pace measurement from GPS fixes, speed-change notice, and dev path simulator.
import { SETTINGS } from './settings.ts';
import type { Fix } from './gps-filter.ts';
import { defineKey, jsonKey } from './store.ts';
import { distM } from './geo.ts';

interface SimulatedPosition {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: undefined; heading?: undefined };
  timestamp: number;
  simulated: true;
}
interface WalkPaceHooks {
  map: maplibregl.Map;
  position(pos: SimulatedPosition): void;
  restore(): void;
  onFix(fn: (f: Fix) => void): unknown;
}
interface Stretch { s: number; m: number }
interface Walk extends Stretch { d: number }
interface Reading { t: number; ll: LngLat; speeds: number[] }
interface Bout extends Stretch { a: LngLat; b: LngLat }
interface PaceNotice { from: number; to: number; sample?: boolean }
interface PaceData { walks: Walk[]; notice: PaceNotice | null; dev: boolean }
type CheckResult =
  | { changed: true; kmh: number; why?: undefined }
  | { changed?: undefined; why: 'off' | 'few'; kmh?: undefined }
  | { changed?: undefined; why: 'same'; kmh: number };

const STOPS = SETTINGS.speedPresets;
const READ_S = 12;
const GAP_S = 45;
const MAX_ACC = 25;
const WALK_MIN = 0.5;
const WALK_MAX = 2.3;
const MIN_S = 45;
const MIN_M = 50;
const STRAIGHT = 0.5;
const MAX_S = 180;
const KEEP = 40;
const KEEP_DAYS = 60;
const NEED_WALKS = 3;
const NEED_S = 480;
const MARGIN = 0.15;

function makeTracker(commit: (w: Stretch) => void) {
  let from: Reading | null = null;
  let bout: Bout | null = null;
  let riding = false;
  function end() {
    const w = bout;
    bout = null;
    if (w && w.s >= MIN_S && w.m >= MIN_M && distM(w.a, w.b) >= STRAIGHT * w.m) commit({ s: w.s, m: w.m });
  }
  return {
    fix({ ll, acc, speed, t }: Fix) {
      if (!(acc <= MAX_ACC)) { end(); from = null; return; }
      if (!from || t < from.t || t - from.t > GAP_S * 1000) {
        end();
        riding = false;
        from = { t, ll, speeds: [] };
        return;
      }
      if (typeof speed === 'number' && speed >= 0) from.speeds.push(speed);
      const dt = (t - from.t) / 1000;
      if (dt < READ_S) return;
      const v = from.speeds.length >= 3 ? from.speeds.reduce((a, b) => a + b) / from.speeds.length : distM(from.ll, ll) / dt;
      const a = from.ll;
      from = { t, ll, speeds: [] };
      if (v > WALK_MAX) { bout = null; riding = true; return; }
      if (v < WALK_MIN) { end(); riding = false; return; }
      if (riding) return;
      if (!bout) bout = { s: 0, m: 0, a, b: ll };
      bout.s += dt;
      bout.m += v * dt;
      bout.b = ll;
      if (bout.s >= MAX_S) end();
    },
    stop() { end(); from = null; riding = false; },
    drop() { from = bout = null; riding = false; },
  };
}

const isStop = (kmh: number) => STOPS.some((p) => p.kmh === kmh);
const PACE_KEY = jsonKey<PaceData>('walk-pace', {
  clean(v) {
    const data: PaceData = { walks: [], notice: null, dev: false };
    const saved = v as Partial<PaceData> | null;
    if (saved && Array.isArray(saved.walks)) data.walks = saved.walks.filter((w) => w && w.s > 0 && w.m > 0 && Number.isFinite(w.d));
    if (saved?.notice && isStop(saved.notice.from) && isStop(saved.notice.to)) data.notice = saved.notice;
    if (saved?.dev === true && data.walks.length) data.dev = true;
    return data;
  },
  default: () => ({ walks: [], notice: null, dev: false }),
  empty: (d) => !d.walks.length && !d.notice,
});

const data = PACE_KEY.get();
let seen = JSON.stringify(data);
const save = () => { if (PACE_KEY.set(data)) seen = JSON.stringify(data); };
const on = () => SETTINGS.prefs().autoSpeed;
const today = () => Math.floor(Date.now() / 864e5);

function takeOver() {
  const now = PACE_KEY.get();
  const kept = JSON.stringify(now);
  if (kept === seen) return false;
  Object.assign(data, now);
  seen = kept;
  return true;
}

function keep(w: Stretch) {
  takeOver();
  data.dev = false;
  data.walks.push({ d: today(), s: Math.round(w.s), m: Math.round(w.m) });
  data.walks = data.walks.filter((x) => x.d > today() - KEEP_DAYS).slice(-KEEP);
  save();
}

function usualKmh(walks: Walk[]) {
  const total = walks.reduce((n, w) => n + w.s, 0);
  if (!total || (!data.dev && (walks.length < NEED_WALKS || total < NEED_S))) return null;
  const byPace = walks.map((w) => ({ kmh: (w.m / w.s) * 3.6, s: w.s })).sort((a, b) => a.kmh - b.kmh);
  let acc = 0;
  for (const w of byPace) {
    acc += w.s;
    if (acc >= total / 2) return w.kmh;
  }
  return null;
}

const stopIndex = (kmh: number) => STOPS.reduce((best, p, i) => (Math.abs(p.kmh - kmh) < Math.abs(STOPS[best].kmh - kmh) ? i : best), 0);
const labelOf = (kmh: number) => STOPS[stopIndex(kmh)].label;

function stopFor(kmh: number, cur: number) {
  let i = cur;
  while (i < STOPS.length - 1 && kmh > (STOPS[i].kmh + STOPS[i + 1].kmh) / 2 + MARGIN) i++;
  while (i > 0 && kmh < (STOPS[i].kmh + STOPS[i - 1].kmh) / 2 - MARGIN) i--;
  return i;
}

const note = document.getElementById('paceNote')!;
function showNotice() {
  const n = data.notice;
  if (!n) return;
  note.hidden = false;
  document.getElementById('paceNoteTitle')!.textContent = `Walking speed set to ${labelOf(n.to)}`;
  document.getElementById('paceNoteBody')!.textContent = `Was ${labelOf(n.from)}. Based on how you walk.`;
  document.body.style.setProperty('--pace-note-h', `${note.offsetHeight}px`);
  document.body.classList.add('pace-note-on');
}
function hideNotice() {
  note.hidden = true;
  document.body.classList.remove('pace-note-on');
}
function closeNotice() {
  hideNotice();
  if (!data.notice) return;
  takeOver();
  data.notice = null;
  save();
}
document.getElementById('paceNoteClose')!.addEventListener('click', closeNotice);
document.getElementById('paceNoteGo')!.addEventListener('click', () => { closeNotice(); SETTINGS.open('setSpeedHead'); });

function check(): CheckResult {
  if (!on()) return { why: 'off' };
  const kmh = usualKmh(data.walks);
  if (kmh == null) return { why: 'few' };
  const cur = stopIndex(SETTINGS.prefs().walkKmh);
  const to = stopFor(kmh, cur);
  if (to === cur) return { why: 'same', kmh };
  data.notice = { from: STOPS[cur].kmh, to: STOPS[to].kmh };
  save();
  SETTINGS.set({ walkKmh: STOPS[to].kmh }, 'auto');
  showNotice();
  return { changed: true, kmh };
}

const live = makeTracker((w) => {
  if (!on()) return;
  keep(w);
  renderDev();
});

function forget() {
  data.walks = [];
  data.dev = false;
  data.notice = null;
  live.drop();
  hideNotice();
  save();
}

SETTINGS.onChange((patch, by, before) => {
  if (patch.devOptions === false && drawOpen) closeDraw();
  if (!by && before) {
    if ((before.autoSpeed && !on()) || SETTINGS.prefs().walkKmh !== before.walkKmh) forget();
  } else if (by === 'tab' && before && ((before.autoSpeed && !on()) || SETTINGS.prefs().walkKmh !== before.walkKmh)) {
    live.drop();
  }
  renderDev();
});

PACE_KEY.onChange((elsewhere) => {
  if (!elsewhere || !takeOver()) return;
  if (!data.walks.length) live.drop();
  if (!data.notice) hideNotice();
});
document.addEventListener('visibilitychange', () => { if (document.hidden) live.stop(); });
window.addEventListener('pagehide', () => live.stop());

const devTools = document.getElementById('devTools')!;
const devState = document.getElementById('devPaceState')!;
const devResult = document.getElementById('devPaceResult')!;
const many = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : word.endsWith('ch') ? 'es' : 's'}`;
const span = (s: number) => {
  s = Math.round(s);
  return s < 60 ? `${s} s` : `${Math.floor(s / 60)} min${s % 60 ? ` ${s % 60} s` : ''}`;
};
const NEEDS = `at least ${span(NEED_S)} of walking in ${many(NEED_WALKS, 'stretch')}`;

function stateText() {
  if (!on()) return 'Off. Turn on “Adjust to how I walk”, or log a walk below (that turns it on).';
  if (!data.walks.length) return 'Nothing recorded yet.';
  const head = `${span(data.walks.reduce((n, w) => n + w.s, 0))} of walking in ${many(data.walks.length, 'stretch')}${data.dev ? ' (logged here)' : ''}`;
  const kmh = usualKmh(data.walks);
  if (kmh == null) return `${head}. A change needs ${NEEDS}.`;
  const cur = stopIndex(SETTINGS.prefs().walkKmh);
  const to = stopFor(kmh, cur);
  return `${head}, usual pace ${kmh.toFixed(1)} km/h. ` + (to === cur
    ? `That fits ${STOPS[cur].label}, the speed in use.`
    : `At the next start the speed changes from ${STOPS[cur].label} to ${STOPS[to].label}.`);
}

function renderDev() {
  devTools.hidden = !SETTINGS.prefs().devOptions;
  devState.textContent = stateText();
}

const DEV_KEY = defineKey<number>('walk-pace-dev', {
  parse(raw) {
    const v: { kmh: number } | null = JSON.parse(raw);
    return v && v.kmh >= 2 && v.kmh <= 8 ? v.kmh : undefined;
  },
  serialize: (kmh) => JSON.stringify({ kmh }),
  default: () => 5,
});

const speedInputs = [document.getElementById('devSpeed') as HTMLInputElement, document.getElementById('simSpeed') as HTMLInputElement];
const speedLabels = [document.getElementById('devSpeedVal')!, document.getElementById('simSpeedVal')!];
let simKmh = DEV_KEY.get();

function setSimKmh(v: number, store: boolean) {
  simKmh = Math.round(v * 10) / 10;
  speedInputs.forEach((el) => { el.value = String(simKmh); });
  speedLabels.forEach((el) => { el.textContent = `${simKmh.toFixed(1)} km/h`; });
  if (store) DEV_KEY.set(simKmh);
  drawPath();
}
speedInputs.forEach((el) => el.addEventListener('input', () => { lastResult = ''; setSimKmh(+el.value, true); }));

function logWalk(metres: number) {
  if (!(metres > 0)) return 'Nothing logged: the walk has no length.';
  const s = metres / (simKmh / 3.6);
  const turnedOn = !on();
  if (turnedOn) SETTINGS.set({ autoSpeed: true });
  const parts = Math.ceil(s / MAX_S);
  const d = today();
  const r1 = (x: number) => Math.max(0.1, Math.round(x * 10) / 10);
  live.drop();
  data.walks = Array.from({ length: parts }, () => ({ d, s: r1(s / parts), m: r1(metres / parts) }));
  data.dev = true;
  save();
  renderDev();
  const avg = usualKmh(data.walks)!;
  const cur = stopIndex(SETTINGS.prefs().walkKmh);
  const to = stopFor(avg, cur);
  return `Logged ${Math.round(metres)} m in ${span(s)}: average ${avg.toFixed(1)} km/h. `
    + (turnedOn ? 'Turned on “Adjust to how I walk”. ' : '')
    + (to === cur ? `That fits ${STOPS[cur].label}, the speed in use, so nothing changes.`
      : `Reload the app and the speed changes from ${STOPS[cur].label} to ${STOPS[to].label}.`);
}

devTools.addEventListener('click', (e) => {
  const b = (e.target as HTMLElement).closest<HTMLElement>('[data-dev]');
  if (!b) return;
  const say = (text: string) => { devResult.textContent = text; };
  switch (b.dataset.dev) {
    case 'draw':
      if (!hooks) return;
      SETTINGS.close();
      openDraw();
      break;
    case 'walk':
      say(logWalk((simKmh / 3.6) * 600));
      break;
    case 'check': {
      const r = check();
      say(r.changed ? `Changed from ${labelOf(data.notice!.from)} to ${labelOf(data.notice!.to)} (usual pace ${r.kmh.toFixed(1)} km/h). The notice is showing.`
        : r.why === 'off' ? 'Nothing to do: “Adjust to how I walk” is off.'
        : r.why === 'few' ? `No change: too little walking recorded. It needs ${NEEDS}, or a walk logged here.`
        : `No change: the usual pace of ${r.kmh!.toFixed(1)} km/h fits ${labelOf(SETTINGS.prefs().walkKmh)}, the speed in use.`);
      break;
    }
    case 'notice': {
      const cur = stopIndex(SETTINGS.prefs().walkKmh);
      data.notice = { from: STOPS[cur].kmh, to: STOPS[cur < STOPS.length - 1 ? cur + 1 : cur - 1].kmh, sample: true };
      save();
      showNotice();
      say('The notice is showing with sample text; the speed itself was not changed. It stays until it is closed, also after a reload.');
      break;
    }
    case 'clear':
      if (!window.confirm('Delete the recorded walks? This can’t be undone.')) break;
      data.walks = [];
      data.dev = false;
      live.drop();
      save();
      renderDev();
      say('Recorded walks deleted.');
      break;
  }
});

const panel = document.getElementById('simPanel')!;
const simStatus = document.getElementById('simStatus')!;
const simUndo = document.getElementById('simUndo') as HTMLButtonElement;
const simClear = document.getElementById('simClear') as HTMLButtonElement;
const simGo = document.getElementById('simGo') as HTMLButtonElement;

let hooks: WalkPaceHooks | null = null;
let svg: SVGSVGElement | null = null;
let svgLine: SVGPolylineElement | null = null;
let svgDots: SVGGElement | null = null;
let drawOpen = false;
let pts: LngLat[] = [];
let lastResult = '';
let simOpener: HTMLElement | null = null;

const pathMetres = () => pts.reduce((n, p, i) => (i ? n + distM(pts[i - 1], p) : 0), 0);

function drawPath() {
  if (!svg) return;
  const px = pts.map((p) => hooks!.map.project(p));
  svgLine!.setAttribute('points', px.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' '));
  svgDots!.innerHTML = px.map((p, i) => `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="${i === 0 || i === px.length - 1 ? 7 : 4.5}" />`).join('');
  simUndo.disabled = simClear.disabled = !pts.length;
  simGo.disabled = pts.length < 2;
  const m = pathMetres();
  simStatus.textContent = lastResult
    || (pts.length === 0 ? 'Tap the map where the walk starts.'
      : pts.length === 1 ? 'Tap again for the next point. Add as many as you like.'
      : `${many(pts.length, 'point')}, ${Math.round(m)} m: ${span(m / (simKmh / 3.6))} at ${simKmh.toFixed(1)} km/h.`);
}

const onSimKey = (e: KeyboardEvent) => { if (drawOpen && !panel.inert && e.key === 'Escape') { e.preventDefault(); closeDraw(); } };

function openDraw() {
  drawOpen = true;
  lastResult = '';
  simOpener = document.activeElement instanceof HTMLElement && document.activeElement !== document.body ? document.activeElement : null;
  panel.hidden = false;
  panel.inert = false;
  document.body.classList.add('sim-mode');
  document.addEventListener('keydown', onSimKey);
  drawPath();
  const focusClose = () => { if (drawOpen && !panel.inert) document.getElementById('simClose')?.focus({ preventScroll: true }); };
  focusClose();
  setTimeout(() => { if (drawOpen && !panel.contains(document.activeElement)) { panel.inert = false; focusClose(); } }, 60);
}

function closeDraw() {
  drawOpen = false;
  pts = [];
  panel.hidden = true;
  document.body.classList.remove('sim-mode');
  document.removeEventListener('keydown', onSimKey);
  drawPath();
  hooks!.restore();
  const back = simOpener;
  simOpener = null;
  if (back?.isConnected && back.getClientRects().length) back.focus({ preventScroll: true });
}

simGo.addEventListener('click', () => {
  if (pts.length < 2) return;
  const [lng, lat] = pts.at(-1)!;
  hooks!.position({ coords: { longitude: lng, latitude: lat, accuracy: 8 }, timestamp: Date.now(), simulated: true });
  lastResult = 'Arrived. ' + logWalk(pathMetres());
  drawPath();
});
simUndo.addEventListener('click', () => { pts.pop(); lastResult = ''; drawPath(); });
simClear.addEventListener('click', () => { pts = []; lastResult = ''; drawPath(); });
document.getElementById('simClose')!.addEventListener('click', closeDraw);

export const WALK_PACE = {
  attach(h: WalkPaceHooks): void {
    hooks = h;
    h.onFix((f) => { if (!f.simulated && on()) live.fix(f); });
    const NS = 'http://www.w3.org/2000/svg';
    svg = document.createElementNS(NS, 'svg');
    svg.setAttribute('class', 'sim-svg');
    svg.setAttribute('aria-hidden', 'true');
    svgLine = svg.appendChild(document.createElementNS(NS, 'polyline'));
    svgDots = svg.appendChild(document.createElementNS(NS, 'g'));
    h.map.getCanvasContainer().appendChild(svg);
    const follow = () => { if (pts.length) drawPath(); };
    h.map.on('move', follow);
    h.map.on('resize', follow);
    h.map.on('click', (e) => {
      if (!drawOpen) return;
      pts.push([e.lngLat.lng, e.lngLat.lat]);
      lastResult = '';
      drawPath();
    });
  },
  drawing: (): boolean => drawOpen,
};

if (data.notice && !data.notice.sample && (!on() || SETTINGS.prefs().walkKmh !== data.notice.to)) { data.notice = null; save(); }
check();
showNotice();
setSimKmh(simKmh, false);
renderDev();
