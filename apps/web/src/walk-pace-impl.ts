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
interface Stretch {
  s: number;
  m: number;
}
interface Walk extends Stretch {
  d: number;
}
interface Reading {
  t: number;
  ll: LngLat;
  speeds: number[];
}
interface Bout extends Stretch {
  a: LngLat;
  b: LngLat;
}
interface PaceData {
  walks: Walk[];
  notice: { from: number; to: number; sample?: boolean } | null;
  dev: boolean;
}
type CheckResult =
  | { changed: true; kmh: number; why?: undefined }
  | { changed?: undefined; why: 'off' | 'few'; kmh?: undefined }
  | { changed?: undefined; why: 'same'; kmh: number };
const STOPS = SETTINGS.speedPresets,
  READ_S = 12,
  GAP_S = 45,
  MAX_ACC = 25,
  WALK_MIN = 0.5,
  WALK_MAX = 2.3;
const MIN_S = 45,
  MIN_M = 50,
  STRAIGHT = 0.5,
  MAX_S = 180,
  KEEP = 40,
  KEEP_DAYS = 60,
  NEED_WALKS = 3,
  NEED_S = 480,
  MARGIN = 0.15;
const $id = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
function makeTracker(commit: (w: Stretch) => void) {
  let from: Reading | null = null,
    bout: Bout | null = null,
    riding = false;
  const end = () => {
    const w = bout;
    bout = null;
    if (w && w.s >= MIN_S && w.m >= MIN_M && distM(w.a, w.b) >= STRAIGHT * w.m) commit({ s: w.s, m: w.m });
  };
  const reset = (keepBout: boolean, clearFrom = true, clearRiding = true) => {
    keepBout ? end() : (bout = null);
    if (clearFrom) from = null;
    if (clearRiding) riding = false;
  };
  return {
    fix({ ll, acc, speed, t }: Fix) {
      if (!(acc <= MAX_ACC)) return reset(true, true, false);
      if (!from || t < from.t || t - from.t > GAP_S * 1000)
        return (reset(true, false, true), void (from = { t, ll, speeds: [] }));
      if (typeof speed === 'number' && speed >= 0) from.speeds.push(speed);
      const dt = (t - from.t) / 1000;
      if (dt < READ_S) return;
      const v =
          from.speeds.length >= 3 ? from.speeds.reduce((a, b) => a + b) / from.speeds.length : distM(from.ll, ll) / dt,
        a = from.ll;
      from = { t, ll, speeds: [] };
      if (v > WALK_MAX) return void ([bout, riding] = [null, true]);
      if (v < WALK_MIN) return reset(true, false, true);
      if (riding) return;
      bout ||= { s: 0, m: 0, a, b: ll };
      [bout.s, bout.m, bout.b] = [bout.s + dt, bout.m + v * dt, ll];
      if (bout.s >= MAX_S) end();
    },
    stop: () => reset(true),
    drop: () => reset(false),
  };
}
const isStop = (kmh: number) => STOPS.some((p) => p.kmh === kmh),
  emptyData = (): PaceData => ({ walks: [], notice: null, dev: false });
const PACE_KEY = jsonKey<PaceData>('walk-pace', {
  clean(v) {
    const d = emptyData(),
      saved = v as Partial<PaceData> | null;
    if (Array.isArray(saved?.walks))
      d.walks = saved.walks.filter((w) => w && w.s > 0 && w.m > 0 && Number.isFinite(w.d));
    if (saved?.notice && isStop(saved.notice.from) && isStop(saved.notice.to)) d.notice = saved.notice;
    if (saved?.dev === true && d.walks.length) d.dev = true;
    return d;
  },
  default: emptyData,
  empty: (d) => !d.walks.length && !d.notice,
});
const data = PACE_KEY.get(),
  on = () => SETTINGS.prefs().autoSpeed,
  today = () => Math.floor(Date.now() / 864e5);
let seen = JSON.stringify(data);
const save = () => {
  if (PACE_KEY.set(data)) seen = JSON.stringify(data);
};
const takeOver = () =>
  ((now) => ((kept) => kept !== seen && (Object.assign(data, now), (seen = kept), true))(JSON.stringify(now)))(
    PACE_KEY.get(),
  );
function usualKmh(walks: Walk[]) {
  const total = walks.reduce((n, w) => n + w.s, 0);
  if (!total || (!data.dev && (walks.length < NEED_WALKS || total < NEED_S))) return null;
  let acc = 0;
  for (const w of walks.map((x) => ({ kmh: (x.m / x.s) * 3.6, s: x.s })).sort((a, b) => a.kmh - b.kmh))
    if ((acc += w.s) >= total / 2) return w.kmh;
  return null;
}
const stopIndex = (kmh: number) =>
  STOPS.reduce((best, p, i) => (Math.abs(p.kmh - kmh) < Math.abs(STOPS[best].kmh - kmh) ? i : best), 0);
const labelOf = (kmh: number) => STOPS[stopIndex(kmh)].label;
function stopFor(kmh: number, cur: number) {
  let i = cur;
  while (i < STOPS.length - 1 && kmh > (STOPS[i].kmh + STOPS[i + 1].kmh) / 2 + MARGIN) i++;
  while (i > 0 && kmh < (STOPS[i].kmh + STOPS[i - 1].kmh) / 2 - MARGIN) i--;
  return i;
}
const [note, noteTitle, noteBody, noteClose, noteGo, devTools, devState, devResult, panel, simStatus, simClose] = [
  'paceNote',
  'paceNoteTitle',
  'paceNoteBody',
  'paceNoteClose',
  'paceNoteGo',
  'devTools',
  'devPaceState',
  'devPaceResult',
  'simPanel',
  'simStatus',
  'simClose',
].map((id) => $id(id));
const [simUndo, simClear, simGo] = ['simUndo', 'simClear', 'simGo'].map((id) => $id<HTMLButtonElement>(id));
function showNotice() {
  const n = data.notice;
  if (!n) return;
  note.hidden = false;
  [noteTitle.textContent, noteBody.textContent] = [
    `Walking speed set to ${labelOf(n.to)}`,
    `Was ${labelOf(n.from)}. Based on how you walk.`,
  ];
  document.body.style.setProperty('--pace-note-h', `${note.offsetHeight}px`);
  document.body.classList.add('pace-note-on');
}
const hideNotice = () => ((note.hidden = true), document.body.classList.remove('pace-note-on'));
const closeNotice = () => (hideNotice(), data.notice && (takeOver(), (data.notice = null), save()));
noteClose.addEventListener('click', closeNotice);
noteGo.addEventListener('click', () => (closeNotice(), SETTINGS.open('setSpeedHead')));
function check(): CheckResult {
  if (!on()) return { why: 'off' };
  const kmh = usualKmh(data.walks);
  if (kmh == null) return { why: 'few' };
  const cur = stopIndex(SETTINGS.prefs().walkKmh),
    to = stopFor(kmh, cur);
  if (to === cur) return { why: 'same', kmh };
  data.notice = { from: STOPS[cur].kmh, to: STOPS[to].kmh };
  save();
  SETTINGS.set({ walkKmh: STOPS[to].kmh }, 'auto');
  return (showNotice(), { changed: true, kmh });
}
const live = makeTracker((w) => {
  if (!on()) return;
  takeOver();
  Object.assign(data, {
    dev: false,
    walks: [...data.walks, { d: today(), s: Math.round(w.s), m: Math.round(w.m) }]
      .filter((x) => x.d > today() - KEEP_DAYS)
      .slice(-KEEP),
  });
  return (save(), renderDev());
});
function clearWalks(alsoNotice: boolean) {
  Object.assign(data, alsoNotice ? emptyData() : { walks: [], dev: false });
  if (alsoNotice) hideNotice();
  return (live.drop(), save());
}
SETTINGS.onChange((patch, by, before) => {
  if (patch.devOptions === false && sim.open) setDrawOpen(false);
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
document.addEventListener('visibilitychange', () => {
  if (document.hidden) live.stop();
});
window.addEventListener('pagehide', () => live.stop());
const many = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : word.endsWith('ch') ? 'es' : 's'}`;
const span = (s: number) =>
  ((sec) => (sec < 60 ? `${sec} s` : `${Math.floor(sec / 60)} min${sec % 60 ? ` ${sec % 60} s` : ''}`))(Math.round(s));
const NEEDS = `at least ${span(NEED_S)} of walking in ${many(NEED_WALKS, 'stretch')}`;
const fitMsg = (kmh: number, sameEnd: string, changeStart: string) => {
  const cur = stopIndex(SETTINGS.prefs().walkKmh),
    to = stopFor(kmh, cur);
  return to === cur
    ? `That fits ${STOPS[cur].label}, the speed in use${sameEnd}`
    : `${changeStart} the speed changes from ${STOPS[cur].label} to ${STOPS[to].label}.`;
};
function stateText() {
  if (!on()) return 'Off. Turn on “Adjust to how I walk”, or log a walk below (that turns it on).';
  if (!data.walks.length) return 'Nothing recorded yet.';
  const head = `${span(data.walks.reduce((n, w) => n + w.s, 0))} of walking in ${many(data.walks.length, 'stretch')}${data.dev ? ' (logged here)' : ''}`;
  const kmh = usualKmh(data.walks);
  return kmh == null
    ? `${head}. A change needs ${NEEDS}.`
    : `${head}, usual pace ${kmh.toFixed(1)} km/h. ${fitMsg(kmh, '.', 'At the next start')}`;
}
const renderDev = () =>
  Object.assign(devTools, { hidden: !SETTINGS.prefs().devOptions }) && (devState.textContent = stateText());
const DEV_KEY = defineKey<number>('walk-pace-dev', {
  parse: (raw) => ((v: { kmh: number } | null) => (v && v.kmh >= 2 && v.kmh <= 8 ? v.kmh : undefined))(JSON.parse(raw)),
  serialize: (kmh) => JSON.stringify({ kmh }),
  default: () => 5,
});
const speedInputs = ['devSpeed', 'simSpeed'].map((id) => $id<HTMLInputElement>(id)),
  speedLabels = ['devSpeedVal', 'simSpeedVal'].map((id) => $id(id));
let simKmh = DEV_KEY.get();
function setSimKmh(v: number, store: boolean) {
  simKmh = Math.round(v * 10) / 10;
  speedInputs.forEach((el) => {
    el.value = String(simKmh);
  });
  speedLabels.forEach((el) => {
    el.textContent = `${simKmh.toFixed(1)} km/h`;
  });
  if (store) DEV_KEY.set(simKmh);
  drawPath();
}
speedInputs.forEach((el) => el.addEventListener('input', () => ((sim.lastResult = ''), setSimKmh(+el.value, true))));
function logWalk(metres: number) {
  if (!(metres > 0)) return 'Nothing logged: the walk has no length.';
  const s = metres / (simKmh / 3.6),
    turnedOn = !on(),
    parts = Math.ceil(s / MAX_S),
    d = today(),
    r1 = (x: number) => Math.max(0.1, Math.round(x * 10) / 10);
  if (turnedOn) SETTINGS.set({ autoSpeed: true });
  live.drop();
  Object.assign(data, {
    walks: Array.from({ length: parts }, () => ({ d, s: r1(s / parts), m: r1(metres / parts) })),
    dev: true,
  });
  save();
  renderDev();
  const avg = usualKmh(data.walks)!;
  return (
    `Logged ${Math.round(metres)} m in ${span(s)}: average ${avg.toFixed(1)} km/h. ${turnedOn ? 'Turned on “Adjust to how I walk”. ' : ''}` +
    fitMsg(avg, ', so nothing changes.', 'Reload the app and')
  );
}
const DEV_ACTIONS: Record<string, () => string | void> = {
  draw: () => {
    if (sim.hooks) SETTINGS.close(), setDrawOpen(true);
  },
  walk: () => logWalk((simKmh / 3.6) * 600),
  check: () =>
    ((r) =>
      r.changed
        ? `Changed from ${labelOf(data.notice!.from)} to ${labelOf(data.notice!.to)} (usual pace ${r.kmh.toFixed(1)} km/h). The notice is showing.`
        : r.why === 'off'
          ? 'Nothing to do: “Adjust to how I walk” is off.'
          : r.why === 'few'
            ? `No change: too little walking recorded. It needs ${NEEDS}, or a walk logged here.`
            : `No change: the usual pace of ${r.kmh!.toFixed(1)} km/h fits ${labelOf(SETTINGS.prefs().walkKmh)}, the speed in use.`)(
      check(),
    ),
  notice: () => {
    const cur = stopIndex(SETTINGS.prefs().walkKmh);
    data.notice = { from: STOPS[cur].kmh, to: STOPS[cur < STOPS.length - 1 ? cur + 1 : cur - 1].kmh, sample: true };
    return (
      save(),
      showNotice(),
      'The notice is showing with sample text; the speed itself was not changed. It stays until it is closed, also after a reload.'
    );
  },
  clear: () =>
    window.confirm('Delete the recorded walks? This can’t be undone.')
      ? (clearWalks(false), renderDev(), 'Recorded walks deleted.')
      : undefined,
};
devTools.addEventListener('click', (e) => {
  const key = (e.target as HTMLElement).closest<HTMLElement>('[data-dev]')?.dataset.dev,
    text = key ? DEV_ACTIONS[key]?.() : undefined;
  if (text) devResult.textContent = text;
});
const sim = {
  hooks: null as WalkPaceHooks | null,
  svg: null as SVGSVGElement | null,
  line: null as SVGPolylineElement | null,
  dots: null as SVGGElement | null,
  open: false,
  pts: [] as LngLat[],
  lastResult: '',
  opener: null as HTMLElement | null,
};
const pathMetres = () => sim.pts.reduce((n, p, i) => (i ? n + distM(sim.pts[i - 1], p) : 0), 0);
function drawPath() {
  if (!sim.svg) return;
  const px = sim.pts.map((p) => sim.hooks!.map.project(p)),
    m = pathMetres();
  sim.line!.setAttribute('points', px.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' '));
  sim.dots!.innerHTML = px
    .map(
      (p, i) =>
        `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="${i === 0 || i === px.length - 1 ? 7 : 4.5}" />`,
    )
    .join('');
  simUndo.disabled = simClear.disabled = !sim.pts.length;
  simGo.disabled = sim.pts.length < 2;
  simStatus.textContent =
    sim.lastResult ||
    (!sim.pts.length
      ? 'Tap the map where the walk starts.'
      : sim.pts.length === 1
        ? 'Tap again for the next point. Add as many as you like.'
        : `${many(sim.pts.length, 'point')}, ${Math.round(m)} m: ${span(m / (simKmh / 3.6))} at ${simKmh.toFixed(1)} km/h.`);
}
const onSimKey = (e: KeyboardEvent) => {
  if (sim.open && !panel.inert && e.key === 'Escape') e.preventDefault(), setDrawOpen(false);
};
function setDrawOpen(open: boolean) {
  const back = open ? null : sim.opener;
  const opener =
    open && document.activeElement instanceof HTMLElement && document.activeElement !== document.body
      ? document.activeElement
      : null;
  Object.assign(sim, open ? { open: true, lastResult: '', opener } : { open: false, pts: [], opener: null });
  panel.hidden = !open;
  if (open) panel.inert = false;
  document.body.classList.toggle('sim-mode', open);
  open ? document.addEventListener('keydown', onSimKey) : document.removeEventListener('keydown', onSimKey);
  drawPath();
  if (open) {
    const focusClose = () => {
      if (sim.open && !panel.inert) simClose.focus({ preventScroll: true });
    };
    focusClose();
    setTimeout(() => {
      if (sim.open && !panel.contains(document.activeElement)) (panel.inert = false), focusClose();
    }, 60);
  } else {
    sim.hooks!.restore();
    if (back?.isConnected && back.getClientRects().length) back.focus({ preventScroll: true });
  }
}
simGo.addEventListener('click', () => {
  if (sim.pts.length < 2) return;
  const [lng, lat] = sim.pts.at(-1)!;
  sim.hooks!.position({
    coords: { longitude: lng, latitude: lat, accuracy: 8 },
    timestamp: Date.now(),
    simulated: true,
  });
  sim.lastResult = 'Arrived. ' + logWalk(pathMetres());
  drawPath();
});
const editPts = (fn: () => void) => () => (fn(), (sim.lastResult = ''), drawPath());
simUndo.addEventListener(
  'click',
  editPts(() => {
    sim.pts.pop();
  }),
);
simClear.addEventListener(
  'click',
  editPts(() => {
    sim.pts = [];
  }),
);
simClose.addEventListener('click', () => setDrawOpen(false));
export const WALK_PACE = {
  attach(h: WalkPaceHooks): void {
    sim.hooks = h;
    h.onFix((f) => {
      if (!f.simulated && on()) live.fix(f);
    });
    const el = <K extends keyof SVGElementTagNameMap>(t: K) =>
      document.createElementNS('http://www.w3.org/2000/svg', t);
    sim.svg = el('svg');
    sim.svg.setAttribute('class', 'sim-svg');
    sim.svg.setAttribute('aria-hidden', 'true');
    [sim.line, sim.dots] = [sim.svg.appendChild(el('polyline')), sim.svg.appendChild(el('g'))];
    h.map.getCanvasContainer().appendChild(sim.svg);
    const follow = () => {
      if (sim.pts.length) drawPath();
    };
    for (const ev of ['move', 'resize'] as const) h.map.on(ev, follow);
    h.map.on('click', (e) => {
      if (sim.open) sim.pts.push([e.lngLat.lng, e.lngLat.lat]), (sim.lastResult = ''), drawPath();
    });
  },
  drawing: (): boolean => sim.open,
};
if (data.notice && !data.notice.sample && (!on() || SETTINGS.prefs().walkKmh !== data.notice.to))
  (data.notice = null), save();
[check, showNotice, () => setSimKmh(simKmh, false), renderDev].forEach((f) => f());
