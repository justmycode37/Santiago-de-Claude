// Automatic walking-pace measurement from GPS fixes, speed-change notice, and dev path simulator.
import { SETTINGS } from './settings.ts';
import type { Fix } from './gps-filter.ts';
import { defineKey, jsonKey } from './store.ts';
import { distM } from './geo.ts';

interface SimulatedPosition {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: undefined; heading?: undefined };
  timestamp: number; simulated: true;
}
interface WalkPaceHooks {
  map: maplibregl.Map; position(pos: SimulatedPosition): void; restore(): void; onFix(fn: (f: Fix) => void): unknown;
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
const READ_S = 12, GAP_S = 45, MAX_ACC = 25, WALK_MIN = 0.5, WALK_MAX = 2.3;
const MIN_S = 45, MIN_M = 50, STRAIGHT = 0.5, MAX_S = 180;
const KEEP = 40, KEEP_DAYS = 60, NEED_WALKS = 3, NEED_S = 480, MARGIN = 0.15;
const $id = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;

function makeTracker(commit: (w: Stretch) => void) {
  let from: Reading | null = null, bout: Bout | null = null, riding = false;
  const end = () => {
    const w = bout;
    bout = null;
    if (w && w.s >= MIN_S && w.m >= MIN_M && distM(w.a, w.b) >= STRAIGHT * w.m) commit({ s: w.s, m: w.m });
  };
  const reset = (keepBout: boolean, clearFrom = true, clearRiding = true) => {
    if (keepBout) end();
    else bout = null;
    if (clearFrom) from = null;
    if (clearRiding) riding = false;
  };
  return {
    fix({ ll, acc, speed, t }: Fix) {
      if (!(acc <= MAX_ACC)) return reset(true, true, false);
      if (!from || t < from.t || t - from.t > GAP_S * 1000) {
        reset(true, false, true);
        return void (from = { t, ll, speeds: [] });
      }
      if (typeof speed === 'number' && speed >= 0) from.speeds.push(speed);
      const dt = (t - from.t) / 1000;
      if (dt < READ_S) return;
      const v = from.speeds.length >= 3 ? from.speeds.reduce((a, b) => a + b) / from.speeds.length : distM(from.ll, ll) / dt;
      const a = from.ll;
      from = { t, ll, speeds: [] };
      if (v > WALK_MAX) {
        bout = null;
        return void (riding = true);
      }
      if (v < WALK_MIN) return reset(true, false, true);
      if (riding) return;
      if (!bout) bout = { s: 0, m: 0, a, b: ll };
      bout.s += dt;
      bout.m += v * dt;
      bout.b = ll;
      if (bout.s >= MAX_S) end();
    },
    stop: () => reset(true),
    drop: () => reset(false),
  };
}

const isStop = (kmh: number) => STOPS.some((p) => p.kmh === kmh);
const emptyData = (): PaceData => ({ walks: [], notice: null, dev: false });
const PACE_KEY = jsonKey<PaceData>('walk-pace', {
  clean(v) {
    const d = emptyData(), saved = v as Partial<PaceData> | null;
    if (saved && Array.isArray(saved.walks)) d.walks = saved.walks.filter((w) => w && w.s > 0 && w.m > 0 && Number.isFinite(w.d));
    if (saved?.notice && isStop(saved.notice.from) && isStop(saved.notice.to)) d.notice = saved.notice;
    if (saved?.dev === true && d.walks.length) d.dev = true;
    return d;
  },
  default: emptyData,
  empty: (d) => !d.walks.length && !d.notice,
});
const data = PACE_KEY.get();
let seen = JSON.stringify(data);
const save = () => { if (PACE_KEY.set(data)) seen = JSON.stringify(data); };
const on = () => SETTINGS.prefs().autoSpeed;
const today = () => Math.floor(Date.now() / 864e5);
function takeOver() {
  const now = PACE_KEY.get(), kept = JSON.stringify(now);
  if (kept === seen) return false;
  Object.assign(data, now);
  seen = kept;
  return true;
}
function usualKmh(walks: Walk[]) {
  const total = walks.reduce((n, w) => n + w.s, 0);
  if (!total || (!data.dev && (walks.length < NEED_WALKS || total < NEED_S))) return null;
  let acc = 0;
  for (const w of walks.map((x) => ({ kmh: (x.m / x.s) * 3.6, s: x.s })).sort((a, b) => a.kmh - b.kmh)) {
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

const note = $id('paceNote');
function showNotice() {
  const n = data.notice;
  if (!n) return;
  note.hidden = false;
  $id('paceNoteTitle').textContent = `Walking speed set to ${labelOf(n.to)}`;
  $id('paceNoteBody').textContent = `Was ${labelOf(n.from)}. Based on how you walk.`;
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
$id('paceNoteClose').addEventListener('click', closeNotice);
$id('paceNoteGo').addEventListener('click', () => { closeNotice(); SETTINGS.open('setSpeedHead'); });

function check(): CheckResult {
  if (!on()) return { why: 'off' };
  const kmh = usualKmh(data.walks);
  if (kmh == null) return { why: 'few' };
  const cur = stopIndex(SETTINGS.prefs().walkKmh), to = stopFor(kmh, cur);
  if (to === cur) return { why: 'same', kmh };
  data.notice = { from: STOPS[cur].kmh, to: STOPS[to].kmh };
  save();
  SETTINGS.set({ walkKmh: STOPS[to].kmh }, 'auto');
  showNotice();
  return { changed: true, kmh };
}
const live = makeTracker((w) => {
  if (!on()) return;
  takeOver();
  data.dev = false;
  data.walks.push({ d: today(), s: Math.round(w.s), m: Math.round(w.m) });
  data.walks = data.walks.filter((x) => x.d > today() - KEEP_DAYS).slice(-KEEP);
  save();
  renderDev();
});
function clearWalks(alsoNotice: boolean) {
  Object.assign(data, alsoNotice ? emptyData() : { walks: [], dev: false });
  if (alsoNotice) hideNotice();
  live.drop();
  save();
}
SETTINGS.onChange((patch, by, before) => {
  if (patch.devOptions === false && sim.open) closeDraw();
  const changed = !!before && ((before.autoSpeed && !on()) || SETTINGS.prefs().walkKmh !== before.walkKmh);
  if (!by && changed) clearWalks(true);
  else if (by === 'tab' && changed) live.drop();
  renderDev();
});
PACE_KEY.onChange((elsewhere) => {
  if (!elsewhere || !takeOver()) return;
  if (!data.walks.length) live.drop();
  if (!data.notice) hideNotice();
});
document.addEventListener('visibilitychange', () => { if (document.hidden) live.stop(); });
window.addEventListener('pagehide', () => live.stop());

const devTools = $id('devTools'), devState = $id('devPaceState'), devResult = $id('devPaceResult');
const many = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : word.endsWith('ch') ? 'es' : 's'}`;
const span = (s: number) => {
  const sec = Math.round(s);
  return sec < 60 ? `${sec} s` : `${Math.floor(sec / 60)} min${sec % 60 ? ` ${sec % 60} s` : ''}`;
};
const NEEDS = `at least ${span(NEED_S)} of walking in ${many(NEED_WALKS, 'stretch')}`;
function stateText() {
  if (!on()) return 'Off. Turn on “Adjust to how I walk”, or log a walk below (that turns it on).';
  if (!data.walks.length) return 'Nothing recorded yet.';
  const secs = data.walks.reduce((n, w) => n + w.s, 0);
  const head = `${span(secs)} of walking in ${many(data.walks.length, 'stretch')}${data.dev ? ' (logged here)' : ''}`;
  const kmh = usualKmh(data.walks);
  if (kmh == null) return `${head}. A change needs ${NEEDS}.`;
  const cur = stopIndex(SETTINGS.prefs().walkKmh), to = stopFor(kmh, cur);
  const tail = to === cur
    ? `That fits ${STOPS[cur].label}, the speed in use.`
    : `At the next start the speed changes from ${STOPS[cur].label} to ${STOPS[to].label}.`;
  return `${head}, usual pace ${kmh.toFixed(1)} km/h. ${tail}`;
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
const speedInputs = [$id<HTMLInputElement>('devSpeed'), $id<HTMLInputElement>('simSpeed')];
const speedLabels = [$id('devSpeedVal'), $id('simSpeedVal')];
let simKmh = DEV_KEY.get();
function setSimKmh(v: number, store: boolean) {
  simKmh = Math.round(v * 10) / 10;
  speedInputs.forEach((el) => { el.value = String(simKmh); });
  speedLabels.forEach((el) => { el.textContent = `${simKmh.toFixed(1)} km/h`; });
  if (store) DEV_KEY.set(simKmh);
  drawPath();
}
speedInputs.forEach((el) => el.addEventListener('input', () => {
  sim.lastResult = '';
  setSimKmh(+el.value, true);
}));
function logWalk(metres: number) {
  if (!(metres > 0)) return 'Nothing logged: the walk has no length.';
  const s = metres / (simKmh / 3.6), turnedOn = !on();
  if (turnedOn) SETTINGS.set({ autoSpeed: true });
  const parts = Math.ceil(s / MAX_S), d = today(), r1 = (x: number) => Math.max(0.1, Math.round(x * 10) / 10);
  live.drop();
  data.walks = Array.from({ length: parts }, () => ({ d, s: r1(s / parts), m: r1(metres / parts) }));
  data.dev = true;
  save();
  renderDev();
  const avg = usualKmh(data.walks)!, cur = stopIndex(SETTINGS.prefs().walkKmh), to = stopFor(avg, cur);
  return `Logged ${Math.round(metres)} m in ${span(s)}: average ${avg.toFixed(1)} km/h. `
    + (turnedOn ? 'Turned on “Adjust to how I walk”. ' : '')
    + (to === cur ? `That fits ${STOPS[cur].label}, the speed in use, so nothing changes.`
      : `Reload the app and the speed changes from ${STOPS[cur].label} to ${STOPS[to].label}.`);
}

const DEV_ACTIONS: Record<string, () => string | void> = {
  draw: () => { if (sim.hooks) { SETTINGS.close(); openDraw(); } },
  walk: () => logWalk((simKmh / 3.6) * 600),
  check: () => {
    const r = check();
    return r.changed
      ? `Changed from ${labelOf(data.notice!.from)} to ${labelOf(data.notice!.to)} (usual pace ${r.kmh.toFixed(1)} km/h). The notice is showing.`
      : r.why === 'off' ? 'Nothing to do: “Adjust to how I walk” is off.'
      : r.why === 'few' ? `No change: too little walking recorded. It needs ${NEEDS}, or a walk logged here.`
      : `No change: the usual pace of ${r.kmh!.toFixed(1)} km/h fits ${labelOf(SETTINGS.prefs().walkKmh)}, the speed in use.`;
  },
  notice: () => {
    const cur = stopIndex(SETTINGS.prefs().walkKmh);
    data.notice = { from: STOPS[cur].kmh, to: STOPS[cur < STOPS.length - 1 ? cur + 1 : cur - 1].kmh, sample: true };
    save();
    showNotice();
    return 'The notice is showing with sample text; the speed itself was not changed. It stays until it is closed, also after a reload.';
  },
  clear: () => {
    if (!window.confirm('Delete the recorded walks? This can’t be undone.')) return;
    clearWalks(false);
    renderDev();
    return 'Recorded walks deleted.';
  },
};
devTools.addEventListener('click', (e) => {
  const key = (e.target as HTMLElement).closest<HTMLElement>('[data-dev]')?.dataset.dev;
  const text = key ? DEV_ACTIONS[key]?.() : undefined;
  if (text) devResult.textContent = text;
});

const panel = $id('simPanel'), simStatus = $id('simStatus');
const simUndo = $id<HTMLButtonElement>('simUndo'), simClear = $id<HTMLButtonElement>('simClear'), simGo = $id<HTMLButtonElement>('simGo');
const sim = {
  hooks: null as WalkPaceHooks | null, svg: null as SVGSVGElement | null, line: null as SVGPolylineElement | null,
  dots: null as SVGGElement | null, open: false, pts: [] as LngLat[], lastResult: '', opener: null as HTMLElement | null,
};
const pathMetres = () => sim.pts.reduce((n, p, i) => (i ? n + distM(sim.pts[i - 1], p) : 0), 0);
function drawPath() {
  if (!sim.svg) return;
  const px = sim.pts.map((p) => sim.hooks!.map.project(p));
  sim.line!.setAttribute('points', px.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' '));
  sim.dots!.innerHTML = px.map((p, i) =>
    `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="${i === 0 || i === px.length - 1 ? 7 : 4.5}" />`).join('');
  simUndo.disabled = simClear.disabled = !sim.pts.length;
  simGo.disabled = sim.pts.length < 2;
  const m = pathMetres();
  simStatus.textContent = sim.lastResult
    || (sim.pts.length === 0 ? 'Tap the map where the walk starts.'
      : sim.pts.length === 1 ? 'Tap again for the next point. Add as many as you like.'
      : `${many(sim.pts.length, 'point')}, ${Math.round(m)} m: ${span(m / (simKmh / 3.6))} at ${simKmh.toFixed(1)} km/h.`);
}
const onSimKey = (e: KeyboardEvent) => {
  if (!sim.open || panel.inert || e.key !== 'Escape') return;
  e.preventDefault();
  closeDraw();
};
function openDraw() {
  Object.assign(sim, {
    open: true, lastResult: '',
    opener: document.activeElement instanceof HTMLElement && document.activeElement !== document.body ? document.activeElement : null,
  });
  panel.hidden = panel.inert = false;
  document.body.classList.add('sim-mode');
  document.addEventListener('keydown', onSimKey);
  drawPath();
  const focusClose = () => { if (sim.open && !panel.inert) $id('simClose').focus({ preventScroll: true }); };
  focusClose();
  setTimeout(() => {
    if (!sim.open || panel.contains(document.activeElement)) return;
    panel.inert = false;
    focusClose();
  }, 60);
}
function closeDraw() {
  const back = sim.opener;
  Object.assign(sim, { open: false, pts: [], opener: null });
  panel.hidden = true;
  document.body.classList.remove('sim-mode');
  document.removeEventListener('keydown', onSimKey);
  drawPath();
  sim.hooks!.restore();
  if (back?.isConnected && back.getClientRects().length) back.focus({ preventScroll: true });
}
simGo.addEventListener('click', () => {
  if (sim.pts.length < 2) return;
  const [lng, lat] = sim.pts.at(-1)!;
  sim.hooks!.position({ coords: { longitude: lng, latitude: lat, accuracy: 8 }, timestamp: Date.now(), simulated: true });
  sim.lastResult = 'Arrived. ' + logWalk(pathMetres());
  drawPath();
});
const editPts = (fn: () => void) => () => { fn(); sim.lastResult = ''; drawPath(); };
simUndo.addEventListener('click', editPts(() => { sim.pts.pop(); }));
simClear.addEventListener('click', editPts(() => { sim.pts = []; }));
$id('simClose').addEventListener('click', closeDraw);

export const WALK_PACE = {
  attach(h: WalkPaceHooks): void {
    sim.hooks = h;
    h.onFix((f) => { if (!f.simulated && on()) live.fix(f); });
    const NS = 'http://www.w3.org/2000/svg';
    sim.svg = document.createElementNS(NS, 'svg');
    sim.svg.setAttribute('class', 'sim-svg');
    sim.svg.setAttribute('aria-hidden', 'true');
    sim.line = sim.svg.appendChild(document.createElementNS(NS, 'polyline'));
    sim.dots = sim.svg.appendChild(document.createElementNS(NS, 'g'));
    h.map.getCanvasContainer().appendChild(sim.svg);
    const follow = () => { if (sim.pts.length) drawPath(); };
    h.map.on('move', follow);
    h.map.on('resize', follow);
    h.map.on('click', (e) => {
      if (!sim.open) return;
      sim.pts.push([e.lngLat.lng, e.lngLat.lat]);
      sim.lastResult = '';
      drawPath();
    });
  },
  drawing: (): boolean => sim.open,
};
if (data.notice && !data.notice.sample && (!on() || SETTINGS.prefs().walkKmh !== data.notice.to)) {
  data.notice = null;
  save();
}
check();
showNotice();
setSimKmh(simKmh, false);
renderDev();
