import { developerMode } from './dom.ts';
import { StationRoute, type StationRouteEndpoint, type StationRouteResult, type StationRouteStep, type StationRouteStopRef } from './station-route.ts';
import { load, reloadNote } from './lazy.ts';
import {
  Station3D, hasSolid, loadScript, loadSolid, readySolid as ready,
  type Station3DEndpoint, type Station3DErrorCode, type Station3DEventMap, type Station3DOpenOptions, type Station3DUser,
} from './station3d.ts';
import type { SolidChange, SolidOptions, SolidUserState, SolidView } from './station3d-solid.ts';
import type { TrainCar, TrainLayout } from './train-layout.ts';
import { endOf, loadTrain, sectorList, type Station3DTrain, type TrainCoach, type TrainCrowd, type TrainShown } from './train-formation.ts';
import { planCoach, planNearestDoor, type CoachPlan, type CoachPlanContext } from './coach-plan.ts';
import { isRailLayout, loadRailLayout } from './station-layout.ts';
import { stationJourneyRoute } from './station-journey-route.ts';
import { KANTE } from './engine.ts';
import { LAYERS } from './layers.ts';
import { defineKey } from './store.ts';
import { swissHm } from './swiss-time.ts';

type SolidModule = { open(o: SolidOptions): Promise<SolidView> };
type Snap = 'peek' | 'half' | 'full';
type Fn = (d: unknown) => void;
type Kid = Node | string | null | false | undefined;
interface Ui {
  root: HTMLElement; mount: HTMLElement; title: HTMLElement; sub: HTMLElement; you: HTMLElement; floors: HTMLElement;
  notice: HTMLElement; train: HTMLElement; trainLive: HTMLElement; guide: HTMLElement; state: HTMLElement;
  close: HTMLButtonElement; head: HTMLElement; sheet: HTMLElement; grip: HTMLButtonElement;
}
interface TrainState {
  train: Station3DTrain; shown: TrainShown | null; layout: TrainLayout | null; target: number[];
  plan: CoachPlan | null; planned: boolean; nearestWhy?: CoachPlan['missing']; hidden: boolean;
}

const RECENT_MS = 60e3, DONE_GRACE_MS = 500;
const SNAPS: Snap[] = ['peek', 'half', 'full'];
const SNAP_KEY = defineKey<Snap>('stv-sheet', { parse: (r) => (SNAPS.includes(r as Snap) ? r as Snap : undefined), serialize: (s) => s, default: () => 'peek' });
const CLASS_KEY = defineKey<1 | 2>('stv-class', { parse: (r) => (r === '1' ? 1 : 2), serialize: String, default: () => 2 });
const ICON: Record<string, string> = {
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  walk: '<circle cx="13" cy="4.5" r="1.8"/><path d="M10 21l2.2-6.5L15 17v4M12.2 14.5L13 9l-3.5 2V14M13 9l2.5 3H18"/>',
  stairs: '<path d="M3 20h5v-4h4v-4h4V8h5"/>',
  escalator: '<path d="M3 19h4l10-12h4"/><path d="M7 19l-1.5-3M11 14l-1.5-3M15 9.5L13.5 6.5"/>',
  elevator: '<rect x="5" y="3" width="14" height="18" rx="2"/><path d="M9.5 10l2.5-3 2.5 3M9.5 14l2.5 3 2.5-3"/>',
  ramp: '<path d="M3 19h18L3 11z"/>',
  arrive: '<path d="M6 21V4M6 4h11l-2.5 4L17 12H6"/>',
  up: '<path d="M12 19V5M6 11l6-6 6 6"/>',
  down: '<path d="M12 5v14M6 13l6 6 6-6"/>',
  whole: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
  play: '<path d="M8 5.5v13l10.5-6.5z" fill="currentColor"/>',
  pause: '<path d="M8 5v14M16 5v14"/>',
  eye: '<path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
  list: '<path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01"/>',
  alert: '<path d="M12 3l9.5 17H2.5z"/><path d="M12 10v4.5M12 17.5h.01"/>',
  me: '<circle cx="12" cy="12" r="3.5"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3"/><circle cx="12" cy="12" r="7.5"/>',
  train: '<rect x="5" y="3" width="14" height="14" rx="3"/><path d="M5 11h14M9 21l-2-4M15 21l2-4"/><path d="M9 14h.01M15 14h.01"/>',
  wheelchair: '<circle cx="11" cy="4" r="1.6"/><path d="M11 7v6h5l2 5"/><path d="M8 10.5a5.5 5.5 0 1 0 7.5 6.5"/>',
  bike: '<circle cx="6" cy="16" r="3.5"/><circle cx="18" cy="16" r="3.5"/><path d="M6 16l4-7h5l3 7M10 9l3 7h-7"/>',
  family: '<circle cx="8" cy="5" r="2"/><circle cx="16.5" cy="9" r="1.6"/><path d="M8 8v13M5 12h6M16.5 12v9"/>',
  food: '<path d="M7 3v8M5 3v5a2 2 0 0 0 4 0V3M7 11v10M16 3c-2 1-3 4-3 7h3v11"/>',
  tram: '<rect x="6" y="5" width="12" height="13" rx="2.5"/><path d="M6 12h12M9 2h6M12 2v3M9 21l1.5-3M15 21l-1.5-3"/>',
  bus: '<rect x="4" y="4" width="16" height="13" rx="2.5"/><path d="M4 11h16M7 20v-3M17 20v-3M8 14h.01M16 14h.01"/>',
};
const KIND_NAME: Record<string, string> = { escalator: 'Escalator', stairs: 'Stairs', elevator: 'Lift', ramp: 'Ramp', walk: 'Walk', arrive: 'Arrive' };
const MODE_WORD: Record<string, string> = { tram: 'Tram', bus: 'Bus', metro: 'Metro', funicular: 'Funicular', ship: 'Boat', cablecar: 'Cable car' };
const POI_NAME: Record<string, string> = { tickets: 'Tickets', toilets: 'Toilets', info: 'Information', 'meeting-point': 'Meeting point', lockers: 'Lockers' };
const POI_LABEL: Record<string, string> = {
  tickets: 'the ticket machines',
  toilets: 'the toilets',
  info: 'the information desk',
  'meeting-point': 'the meeting point',
  lockers: 'the lockers',
};
const COACH_KIND: Record<string, string> = { loco: 'Locomotive', restaurant: 'Restaurant', sleeper: 'Sleeping car', luggage: 'No seats', other: 'No seats' };
const CROWD_TEXT: Record<TrainCrowd, string> = { 1: 'few people', 2: 'some people', 3: 'many people' };
const LEGEND: readonly [string, string][] = [
  ['stv-lg-up', 'Escalator up'],
  ['stv-lg-down', 'Escalator down'],
  ['stv-lg-stairs', 'Stairs'],
  ['stv-lg-lift', 'Lift'],
  ['stv-lg-route', 'Your way'],
];

// ---- Loading & WebGL probe
let cssP: Promise<void> | null = null, rendererP: Promise<SolidModule> | null = null, canDraw = false;
const has = (key: string) => (isRailLayout(key) ? !!window.STATION_LAYOUT_IDS?.includes(key.slice(5)) : hasSolid(key));
const loadCss = (): Promise<void> => cssP ||= new Promise<void>((resolve, reject) => {
  const l = document.createElement('link');
  l.rel = 'stylesheet';
  l.href = 'station-view.css';
  l.onload = () => resolve();
  l.onerror = () => {
    cssP = null;
    l.remove();
    reject(new Error('Could not load station-view.css'));
  };
  document.head.appendChild(l);
});
const loadRenderer = (): Promise<SolidModule> =>
  rendererP ||= (load(import.meta.url, () => import('./station3d-solid.ts')) as Promise<SolidModule>).catch((e) => {
    rendererP = null;
    throw e;
  });
function loadStation(key: string): Promise<void> {
  if (isRailLayout(key)) return loadRailLayout(key);
  const need: Promise<unknown>[] = [loadSolid(key), ...(!window.STATION3D?.[key] ? [loadScript('stations3d/' + key + '.js')] : [])];
  return Promise.all(need).then(() => {
    if (!window.STATION3D?.[key] || !window.STATION3D_SOLID?.[key]) throw new Error('No 3D model for ' + key);
  });
}
function webgl(): boolean {
  if (canDraw) return true;
  try {
    const c = document.createElement('canvas'), gl = c.getContext('webgl2') || c.getContext('webgl');
    gl?.getExtension('WEBGL_lose_context')?.loseContext();
    return (canDraw = !!gl);
  } catch { return false; }
}

// ---- Events & DOM helpers
const listeners = new Map<string, Set<Fn>>();
function on(name: string, fn: Fn) {
  let s = listeners.get(name);
  if (!s) listeners.set(name, s = new Set());
  s.add(fn);
  return () => off(name, fn);
}
const off = (name: string, fn: Fn) => { listeners.get(name)?.delete(fn); };
function emit(name: string, detail?: unknown) {
  for (const fn of [...(listeners.get(name) || [])]) {
    try { fn(detail); } catch (e) { console.error(e); }
  }
}

function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, ...kids: Kid[]): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  for (const k of kids) if (k != null && k !== false) e.append(k);
  return e;
}
function attrs<T extends HTMLElement>(e: T, map: Record<string, string | boolean>): T {
  for (const [k, v] of Object.entries(map)) {
    if (k === 'hidden') e.hidden = !!v;
    else if (k === 'data-k') e.dataset.k = String(v);
    else e.setAttribute(k, String(v));
  }
  return e;
}
function btn(cls: string, label: string | null, onClick: (e: MouseEvent) => void, ...kids: Kid[]) {
  const b = el('button', cls, ...kids);
  b.type = 'button';
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
}
function setPressed(b: HTMLElement, onState: boolean) {
  b.setAttribute('aria-pressed', String(onState));
  b.classList.toggle('on', onState);
}
const onward = (text: string) => [text, attrs(el('span', null, ' ›'), { 'aria-hidden': 'true' })] as const;
function icon(name: string, size = 18): SVGSVGElement {
  const t = document.createElement('template');
  t.innerHTML = `<svg class="stv-ic" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor"` +
    ` stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICON[name] || ''}</svg>`;
  return t.content.firstChild as SVGSVGElement;
}
function levelTag(l: number) {
  const r = Math.round(l * 10) / 10;
  return (r > 0 ? '+' : r < 0 ? '−' : '') + Math.abs(r);
}
const byText = (a: string, b: string) => a.localeCompare(b, undefined, { numeric: true });
const mins = (s: number) => (s < 45 ? 'under a minute' : `${Math.round(s / 60)} min`);
const nearestOf = <T>(items: T[], xyOf: (x: T) => XY, [fx, fy]: XY) =>
  items.reduce((best, x) => {
    const p = xyOf(x), q = xyOf(best);
    return Math.hypot(p[0] - fx, p[1] - fy) < Math.hypot(q[0] - fx, q[1] - fy) ? x : best;
  });

// ---- Overlay state
let ui: Ui | null = null, view: SolidView | null = null;
let cur: { key: string; opts: Station3DOpenOptions; returnFocus: HTMLElement | null } | null = null;
let seq = 0, userAt = 0, doneAt = 0, insetTimer = 0, classSeq = 0;
let user: Station3DUser | null = null, doneFor: StationRouteResult | null = null;
let lastChange: SolidChange = { route: null, step: -1, focusLevel: null };
let listOpen = false, sources = '', snap: Snap = 'half', snapAuto: Snap | null = null, dragMoved = false, wasBusy = false;
let sheetRO: ResizeObserver | null = null, madeInert: HTMLElement[] = [], inertWatch: MutationObserver | null = null;
let picked: { label: string } | null = null, pickFrom = '', pickNote = '', pickChosen = false, pickYou = false, exploring = false;
let focusNext: string | null = null, trainStates: TrainState[] = [], aimedKey = '', classNow: 1 | 2 = 2, arrivalAt: XY | null = null;

const layer = LAYERS.kind('station3d', { close: () => close3d() });
const wayLayer = LAYERS.kind('station3d-way', { within: ['station3d'], close: () => unpick() });

function shell(): Ui {
  const close = btn('stv-close', 'Close the 3D view', () => close3d(), icon('close', 20));
  const title = el('b', 'stv-title'), sub = el('small', 'stv-sub'), you = attrs(el('div', 'stv-you'), { 'aria-live': 'polite' });
  const head = el('header', 'stv-top', close, el('div', 'stv-head', title, sub, you));
  const floors = attrs(el('nav', 'stv-floors'), { 'aria-label': 'Floors' });
  const notice = attrs(el('div', 'stv-notice'), { role: 'note', hidden: true });
  const guide = attrs(el('section', 'stv-guide'), { 'aria-live': 'polite' });
  const train = attrs(el('section', 'stv-train'), { 'aria-label': 'Your train', hidden: true });
  const trainLive = attrs(el('div', 'stv-sr'), { 'aria-live': 'polite' });
  const state = attrs(el('div', 'stv-state'), { hidden: true });
  const mount = attrs(el('div', 'stv-canvas'), { 'aria-hidden': 'true' });
  const grip = btn('stv-grip', 'Show more of the card', () => { if (!dragMoved) setSnap(nextSnap()); }, el('span', 'stv-grip-bar'));
  const sheet = el('div', 'stv-bottom stv-sheet', grip, el('div', 'stv-sheet-body', notice, train, guide));
  const root = attrs(el('div', 'stv', mount, head, floors, sheet, state, trainLive), { role: 'dialog', 'aria-modal': 'true' });
  return { root, mount, title, sub, you, floors, notice, train, trainLive, guide, state, close, head, sheet, grip };
}

// ---- Sheet snapping, drag & insets
const nextSnap = (): Snap => (snap === 'peek' ? 'half' : snap === 'half' ? 'full' : 'peek');
function setSnap(s: Snap, auto = false) {
  if (!ui) return;
  if (!auto) {
    snapAuto = null;
    SNAP_KEY.set(s);
  }
  snap = s;
  ui.sheet.dataset.snap = s;
  attrs(ui.grip, { 'aria-label': s === 'full' ? 'Show less of the card' : 'Show more of the card', 'aria-expanded': s !== 'peek' });
  if (s === 'full' && !listOpen && view?.route) {
    listOpen = true;
    render();
  } else if (s !== 'full' && listOpen) {
    listOpen = false;
    render();
  }
  insetsSoon();
}
function autoPeek(onState: boolean) {
  if (onState && snap !== 'peek' && !snapAuto) {
    snapAuto = snap;
    setSnap('peek', true);
  } else if (!onState && snapAuto) {
    const back = snapAuto;
    snapAuto = null;
    setSnap(back, true);
  }
}
function dragSheet(e: PointerEvent) {
  if (!ui || e.button !== 0) return;
  const t = e.target as HTMLElement, onGrip = t === ui.grip || ui.grip.contains(t);
  const body = ui.sheet.querySelector<HTMLElement>('.stv-sheet-body');
  if (!onGrip && (t.closest('button, a, input, select, .stv-cars, .stv-list') || (body && body.scrollHeight > body.clientHeight + 2))) return;
  const sh = ui.sheet, y0 = e.clientY, h0 = sh.getBoundingClientRect().height;
  const max = Math.max(64, Math.min(window.innerHeight - Math.ceil(ui.close.getBoundingClientRect().bottom) - 6, Math.max(window.innerHeight * 0.86, 260)));
  let moved = false, last = y0, lastT = performance.now(), v = 0, want = h0;
  dragMoved = false;
  const move = (ev: PointerEvent) => {
    if (ev.pointerId !== e.pointerId) return;
    const dy = ev.clientY - y0;
    if (!moved && Math.abs(dy) < 6) return;
    if (!moved) {
      moved = dragMoved = true;
      sh.classList.add('dragging');
      sh.style.maxHeight = h0 + 'px';
      if (dy < 0) sh.dataset.snap = 'full';
      try { sh.setPointerCapture(e.pointerId); } catch { /* ignore */ }
    }
    const now = performance.now();
    v = (ev.clientY - last) / Math.max(1, now - lastT);
    last = ev.clientY;
    lastT = now;
    sh.style.maxHeight = (want = Math.max(64, Math.min(max, h0 - dy))) + 'px';
    ev.preventDefault();
  };
  const up = (ev: PointerEvent) => {
    if (ev.pointerId !== e.pointerId) return;
    window.removeEventListener('pointermove', move);
    window.removeEventListener('pointerup', up);
    window.removeEventListener('pointercancel', up);
    if (!moved) return;
    sh.style.maxHeight = '';
    sh.classList.remove('dragging');
    if (ev.type === 'pointercancel') sh.dataset.snap = snap;
    else {
      const H = window.innerHeight;
      setSnap(v > 0.6 ? (snap === 'full' && want > H * 0.45 ? 'half' : 'peek')
        : v < -0.6 ? (snap === 'peek' && want < H * 0.4 ? 'half' : 'full')
        : want < H * 0.2 ? 'peek' : want < H * 0.58 ? 'half' : 'full');
    }
    setTimeout(() => { dragMoved = false; }, 0);
  };
  window.addEventListener('pointermove', move, { passive: false });
  window.addEventListener('pointerup', up);
  window.addEventListener('pointercancel', up);
}
function insetsSoon() {
  clearTimeout(insetTimer);
  insetTimer = window.setTimeout(insets, 30);
}
function insets() {
  if (!ui || !view?.setInsets || ui.sheet.classList.contains('dragging')) return;
  const R = ui.root.getBoundingClientRect(), hb = ui.head.getBoundingClientRect(), sb = ui.sheet.getBoundingClientRect();
  const body = ui.sheet.querySelector<HTMLElement>('.stv-sheet-body');
  if (body) body.style.touchAction = body.scrollHeight > body.clientHeight + 2 ? 'pan-y' : 'none';
  const bottom = Math.max(0, R.bottom - sb.top), top = Math.max(0, hb.bottom - R.top);
  ui.root.style.setProperty('--stv-sheet-h', Math.round(bottom) + 'px');
  const room = R.height - bottom - 30 - (parseFloat(getComputedStyle(ui.floors).top) || 10);
  const tight = R.width < 740 && room < Math.min(100, ui.floors.children.length * 46 + 8);
  const wasTight = ui.root.classList.contains('stv-floors-tight');
  ui.root.classList.toggle('stv-floors-tight', tight);
  if (tight && !wasTight && document.activeElement && ui.floors.contains(document.activeElement)) ui.grip.focus({ preventScroll: true });
  view.setInsets({ top, bottom: Math.min(bottom, R.height * 0.5) });
}

// ---- Accessibility & keyboard handling
const behind = (n: Element): n is HTMLElement => n instanceof HTMLElement && n !== ui?.root && n.id !== 'srSay' && n.id !== 'toast' && n.tagName !== 'SCRIPT' && !n.inert;
function onTop() {
  const t = LAYERS.top();
  return t === 'station3d' || t === 'station3d-way';
}
function inertBehind(active: boolean) {
  inertWatch?.disconnect();
  inertWatch = null;
  madeInert.forEach((n) => { n.inert = false; });
  madeInert = active && ui ? [...document.body.children].filter(behind) : [];
  madeInert.forEach((n) => { n.inert = true; });
  if (!active || !ui || typeof MutationObserver !== 'function') return;
  inertWatch = new MutationObserver((records) => {
    if (!onTop()) return;
    for (const r of records) {
      for (const n of r.addedNodes) {
        if (behind(n as Element) && !(n as Element).matches('dialog, [aria-modal="true"]')) {
          (n as HTMLElement).inert = true;
          madeInert.push(n as HTMLElement);
        }
      }
    }
  });
  inertWatch.observe(document.body, { childList: true });
}
function onKey(e: KeyboardEvent) {
  if (!onTop()) return;
  if (e.key === 'Escape') {
    e.preventDefault();
    if (LAYERS.top() === 'station3d-way') wayLayer.close();
    else close3d();
    return;
  }
  if (!view || e.altKey || e.ctrlKey || e.metaKey || (e.target instanceof HTMLElement && /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName))) return;
  if (e.key === 'ArrowRight' && view.route) {
    e.preventDefault();
    goStep(lastChange.step + 1);
  } else if (e.key === 'ArrowLeft' && view.route) {
    e.preventDefault();
    goStep(lastChange.step - 1);
  } else if (e.key === 'Tab' && ui) {
    const f = [...ui.root.querySelectorAll<HTMLElement>('button:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])')]
      .filter((x) => x.offsetParent !== null);
    if (!f.length) return;
    if (e.shiftKey && document.activeElement === f[0]) {
      e.preventDefault();
      f.at(-1)!.focus();
    } else if (!e.shiftKey && document.activeElement === f.at(-1)) {
      e.preventDefault();
      f[0].focus();
    }
  }
}
function showState(kind: 'loading' | 'error', message?: string, retry?: () => void) {
  if (!ui) return;
  ui.state.textContent = '';
  ui.state.hidden = false;
  ui.state.className = 'stv-state stv-' + kind;
  if (kind === 'loading') ui.state.append(el('span', 'stv-spin'), el('span', null, 'Loading the station…'));
  else {
    ui.state.append(
      icon('alert', 28),
      el('b', null, 'The 3D view could not be shown'),
      el('span', null, message || ''),
      el('div', 'stv-state-bar', retry ? btn('stv-btn stv-primary', null, retry, 'Try again') : null, btn('stv-btn', null, () => close3d(), 'Close')),
    );
  }
}

// ---- Open / Close
function open(opts: Station3DOpenOptions) {
  const id = ++seq;
  if (wayLayer.isOpen()) wayLayer.closed();
  emit('opening', { key: opts.key, replaces: cur ? cur.key : null });
  if (view) {
    view.dispose();
    view = null;
  }
  cur = { key: opts.key, opts, returnFocus: cur?.returnFocus || opts.returnFocus || (document.activeElement as HTMLElement | null) };
  if (!ui) {
    ui = shell();
    ui.sheet.addEventListener('pointerdown', dragSheet);
    sheetRO = new ResizeObserver(insetsSoon);
    for (const n of [ui.sheet, ui.head, ui.root]) sheetRO.observe(n);
  }
  snapAuto = null;
  wasBusy = false;
  ui.root.classList.remove('stv-busy', 'stv-stepping', 'stv-floors-tight');
  snap = SNAP_KEY.get();
  ui.sheet.dataset.snap = snap;
  ui.sheet.style.maxHeight = '';
  if (!ui.root.isConnected) {
    document.body.appendChild(ui.root);
    inertBehind(true);
    layer.open();
    document.addEventListener('keydown', onKey);
  }
  document.documentElement.classList.add('stv-open');
  ui.title.textContent = opts.title || window.STATION3D?.[opts.key]?.name || 'Station';
  sources = '';
  for (const n of [ui.sub, ui.you, ui.floors, ui.guide, ui.train, ui.trainLive]) n.textContent = '';
  ui.notice.hidden = ui.train.hidden = true;
  trainStates = [];
  ui.root.setAttribute('aria-label', '3D view of the station');
  listOpen = pickChosen = pickYou = exploring = false;
  picked = null;
  pickNote = pickFrom = '';
  showState('loading');
  requestAnimationFrame(() => { if (ui && cur?.opts === opts) ui.close.focus({ preventScroll: true }); });

  const fail = (code: Station3DErrorCode, message: string) => {
    if (id !== seq) return;
    showState('error', message, () => open(opts));
    emit('error', { code, message });
  };
  if (!webgl()) {
    fail('nowebgl', 'This browser or device cannot draw 3D graphics (WebGL is off or missing).');
    return;
  }

  Promise.all([loadCss(), loadStation(opts.key), loadRenderer()]).then(async ([, , mod]) => {
    if (id !== seq || !ui) return;
    const model = window.STATION3D![opts.key], solid = window.STATION3D_SOLID?.[opts.key];
    ui.title.textContent = opts.title || model.name;
    sources = [...new Set([...(model.attribution || []), ...(solid?.attribution || [])])].join(' · ');
    ui.root.setAttribute('aria-label', '3D view of ' + model.name);
    const from = opts.from || null, to = opts.to || null;
    const platformRef = model.layoutNote && to?.stop ? String(to.stop.ref || '') : undefined;
    const platform = platformRef && solid?.labels.find(l => l.kind === 'platform' && l.text === platformRef);
    const walk = model.layoutNote && opts.journeyWalk ? await opts.journeyWalk() : null;
    if (id !== seq || !ui) return;
    const v = await mod.open({
      mount: ui.mount, key: opts.key, from: from && to ? from : null, to: from && to ? to : null, prefs: opts.prefs || null,
      journeyRoute: walk ? stationJourneyRoute(model, walk, platform ? model.levels.find(l => l.z === platform.z)?.id : undefined) : null,
      platformRef,
      onChange: (c) => {
        const other = c.route !== lastChange.route;
        lastChange = c;
        if (other) floorsRail();
        render();
      },
      onUser: renderYou,
    });
    if (id !== seq) {
      v.dispose();
      return;
    }
    view = v;
    ui.state.hidden = true;
    floorsRail();
    insets();
    if (!v.route && (from || to)) {
      const lv = levelOf(model, (to || from)!);
      if (lv != null) v.floor(lv);
    }
    if ((!model.layoutNote || v.route) && user && (user.at == null || Date.now() - user.at < RECENT_MS) && performance.now() - userAt < 10 * RECENT_MS) {
      v.setUser(user);
    }
    if (opts.board || opts.alight) startTrains(v, opts, id);
    render();
    setSnap(snap, true);
    insets();
    if (v.route && lastChange.step < 0 && lastChange.focusLevel == null) v.whole();
    if (v.user) renderYou(v.user);
    emit('open', { key: opts.key, route: v.route, focus: null });
  }).catch((e: Error) => {
    console.warn(e);
    const reload = reloadNote(e, 'to open the 3D view');
    if (reload) {
      fail('updated', reload);
      return;
    }
    const msg = String(e?.message || e);
    if (/WebGL context/i.test(msg)) {
      canDraw = false;
      fail('nowebgl', 'This browser or device cannot draw 3D graphics (WebGL is off or missing).');
      return;
    }
    const three = /three|import|module|station3d-solid/i.test(msg);
    fail(three ? 'three' : 'model', three ? 'Check your connection, then try again.' : 'This station\'s 3D model could not be loaded. Check your connection, then try again.');
  });
}
function close3d() {
  if (!cur && !view) return;
  layer.closed();
  seq++;
  if (view) {
    view.dispose();
    view = null;
  }
  trainStates = [];
  ui?.root.classList.remove('stv-busy', 'stv-stepping', 'stv-floors-tight');
  const back = cur?.returnFocus;
  cur = null;
  ui?.root.remove();
  inertBehind(false);
  document.documentElement.classList.remove('stv-open');
  document.removeEventListener('keydown', onKey);
  emit('close');
  if (back?.isConnected) {
    try { back.focus({ preventScroll: true }); } catch { /* ignore */ }
  }
}
function levelOf(model: StationModel, e: StationRouteEndpoint): number | null {
  const any = e as { level?: number | null; stop?: StationRouteStopRef };
  if (any.level != null) return Math.round(any.level);
  const s = any.stop && (model.stops || []).find((x) => String(x.uic) === String(any.stop!.uic) && (!any.stop!.ref || x.ref === any.stop!.ref));
  return s?.level != null ? Math.round(s.level) : null;
}

// ---- Floors rail & step guidance
function floorsRail() {
  if (!ui || !view) return;
  const v = view, used = new Set((v.route ? v.route.points : []).map((p) => Math.round(p[2])));
  ui.floors.textContent = '';
  for (const l of v.levels.slice().reverse().filter((x) => !v.route || used.has(x.id))) {
    const b = btn(
      'stv-floor' + (used.has(l.id) ? ' used' : ''),
      `Level ${levelTag(l.id)}${l.name ? ', ' + l.name : ''}`,
      () => (lastChange.focusLevel === l.id ? v.whole() : v.floor(l.id)),
      el('span', 'stv-pb'),
      levelTag(l.id),
    );
    b.dataset.l = String(l.id);
    b.title = l.name || '';
    ui.floors.append(b);
  }
  ui.floors.append(btn('stv-floor stv-all', v.route ? 'The whole way' : 'The whole station', () => v.whole(), icon('whole', 18)));
  if (v.route) {
    const all = btn('stv-floor stv-station', 'Show the whole station', () => {
      const next = all.getAttribute('aria-pressed') !== 'true';
      setPressed(all, next);
      v.showAll(next);
    }, 'All');
    setPressed(all, !v.focused);
    all.title = 'The whole station';
    ui.floors.append(all);
  }
  ringFloors(v.user);
}
function syncFloors() {
  if (!ui) return;
  for (const b of ui.floors.querySelectorAll<HTMLButtonElement>('.stv-floor:not(.stv-station)')) {
    const onState = b.classList.contains('stv-all')
      ? (lastChange.step < 0 && lastChange.focusLevel == null)
      : lastChange.focusLevel === +b.dataset.l!;
    setPressed(b, onState);
  }
}
function goStep(i: number) {
  if (!view?.route) return;
  if (i < 0) view.whole();
  else view.step(Math.min(view.route.steps.length - 1, i));
}
const stepMeta = (s: StationRouteStep, i: number, n: number) => [
  `Step ${i + 1} of ${n}`,
  Math.round(s.toLevel) !== Math.round(s.level)
    ? `level ${levelTag(s.level)} → ${levelTag(s.toLevel)}`
    : `level ${levelTag(s.level)}`,
  s.len ? `${s.len} m` : '',
].filter(Boolean).join(' · ');
const stepIcon = (s: StationRouteStep) => el('span', 'stv-kind stv-k-' + s.kind, icon(ICON[s.kind] ? s.kind : 'walk', 20), s.dir ? el('span', 'stv-dir', icon(s.dir, 12)) : null);

function render() {
  if (!ui || !view) return;
  const v = view, r = v.route, { step, focusLevel } = lastChange;
  syncFloors();
  emit('step', { index: step, step: r && step >= 0 ? r.steps[step] : null });
  const notes = [r?.notice, r?.incomplete && !r.notice ? 'The way there is closed: this route ends as near as it can get.' : ''].filter(Boolean) as string[];
  ui.notice.textContent = '';
  if (notes.length) ui.notice.append(icon('alert', 16), el('span', null, notes.join(' ')));
  ui.notice.hidden = !notes.length;

  const g = ui.guide, was = document.activeElement as HTMLElement | null;
  const had = !!was && (g.contains(was) || was === document.body);
  const fk = was && g.contains(was) ? was.closest<HTMLElement>('[data-k]')?.dataset.k : undefined;
  g.textContent = '';
  try {
    renderGuide(v, r, step, focusLevel, g);
  } finally {
    if (sources) g.append(el('div', 'stv-src', sources));
  }
  const want = focusNext || fk;
  focusNext = null;
  if (want && had) g.querySelector<HTMLElement>(`[data-k="${CSS.escape(want)}"]`)?.focus({ preventScroll: true });
  g.setAttribute('aria-live', g.querySelector('.stv-find') ? 'off' : 'polite');
  const busy = !!(lastChange.playing || lastChange.pov);
  if (busy !== wasBusy) {
    wasBusy = busy;
    autoPeek(busy);
  }
  ui.root.classList.toggle('stv-busy', busy);
  ui.root.classList.toggle('stv-stepping', !busy && step >= 0);
  insetsSoon();
}

function renderGuide(v: SolidView, r: StationRouteResult | null, step: number, focusLevel: number | null, g: HTMLElement) {
  if (!ui) return;
  if (!r && v.model.layoutNote) {
    ui.sub.textContent = focusLevel == null ? 'Station layout · Drag to turn, pinch to zoom' : 'Level ' + levelTag(focusLevel);
    if (cur?.opts.journeyWalk) g.append(el('div', 'stv-text', 'No mapped walking path is available for this part of the journey.'));
    g.append(el('div', 'stv-text', v.model.layoutNote));
    return;
  }
  if (!r) {
    const lv = focusLevel != null ? v.levels.find((l) => l.id === focusLevel) : null;
    ui.sub.textContent = lv ? `Level ${levelTag(lv.id)}${lv.name ? ' · ' + lv.name : ''}` : 'Drag to turn, pinch to zoom';
    if (cur?.opts.from && cur.opts.to && !exploring) {
      g.append(el('div', 'stv-text', 'No way found inside the station for this walk.'), el('div', 'stv-meta', 'Its steps are in the journey.'));
    } else {
      const oneEnd = !!(cur && (cur.opts.from || cur.opts.to)) && !exploring, find = cur?.opts.explore ? wayPicker(v) : null;
      if (!find || (oneEnd && lv)) g.append(el('div', 'stv-text', oneEnd && lv ? `Level ${levelTag(lv.id)}${lv.name ? ', ' + lv.name : ''}` : v.model.name));
      if (find) g.append(find);
    }
    return;
  }
  const changes = r.steps.filter((s) => s.kind !== 'walk' && s.kind !== 'arrive' && Math.round(s.toLevel) !== Math.round(s.level));
  const floors = changes.length ? `${changes.length} change${changes.length === 1 ? '' : 's'} of floor` : v.model.layoutNote ? 'station walk' : 'all on one floor';
  ui.sub.textContent = `${Math.round(r.length)} m · ${Math.max(1, Math.round(r.seconds / 60))} min · ${floors}`;
  const n = r.steps.length, bar = el('div', 'stv-bar');
  const startBtn = () => attrs(btn('stv-btn stv-primary', null, () => goStep(0), ...onward('Start')), { 'data-k': 'start' });
  const playBtn = (onState: boolean) => attrs(
    btn('stv-btn stv-icon stv-play', onState ? 'Pause the play-through' : 'Play the way through', () => (v.playing ? v.pause() : v.play()), icon(onState ? 'pause' : 'play', 18)),
    { 'aria-pressed': onState },
  );
  const povBtn = (onState: boolean) => attrs(
    btn('stv-btn stv-icon stv-pov', onState ? 'Leave first person' : 'Walk it in first person', () => {
      if (v.povOn) v.pov(false);
      else {
        v.pov(true);
        v.play();
      }
    }, icon('eye', 18)),
    { 'aria-pressed': onState, hidden: !onState && !(cur && cur.opts.firstPerson !== false) },
  );
  if (focusLevel != null) {
    const lv = v.levels.find((l) => l.id === focusLevel);
    g.append(el('div', 'stv-text', `Level ${levelTag(focusLevel)}${lv?.name ? ', ' + lv.name : ''}`), el('div', 'stv-meta', 'The floors above are lifted away.'));
    bar.append(startBtn(), attrs(btn('stv-btn', null, () => {
      focusNext = 'start';
      v.whole();
    }, 'Whole way'), { 'data-k': 'whole' }));
  } else if (step < 0) {
    const chips = el('div', 'stv-chips', ...changes.map((s) => el(
      'span', 'stv-chip stv-k-' + s.kind,
      stepIcon(s), `${KIND_NAME[s.kind] || s.kind} ${s.dir === 'down' ? 'down' : 'up'} to ${levelTag(s.toLevel)}`,
    )));
    g.append(el('div', 'stv-text', r.same ? 'You are already there.' : v.model.layoutNote ? 'Your walk through ' + v.model.name : `The way to ${endName(r)}`), chips);
    if (v.model.layoutNote) g.append(el('div', 'stv-meta', v.model.layoutNote));
    g.append(el('div', 'stv-legend', ...LEGEND.map(([c, t]) => el('span', null, el('i', c), t))));
    bar.append(startBtn());
    if (!r.same) bar.append(playBtn(false), povBtn(false));
  } else {
    const s = r.steps[step], nx = r.steps[step + 1];
    g.append(el('div', 'stv-step' + (s.warn ? ' warn' : ''), stepIcon(s), el('div', 'stv-step-main', el('div', 'stv-text', s.text), el('div', 'stv-meta', stepMeta(s, step, n)))));
    if (nx) g.append(el('div', 'stv-then', 'Then: ', el('span', null, nx.text)));
    bar.append(btn('stv-btn', 'Previous step', () => goStep(step - 1), '‹'));
    if (step < n - 1) doneFor = null;
    else if (doneFor !== r) {
      doneFor = r;
      doneAt = performance.now();
    }
    bar.append(step < n - 1
      ? btn('stv-btn stv-primary', null, () => goStep(step + 1), ...onward('Next'))
      : btn('stv-btn stv-primary', null, () => {
        if (performance.now() - doneAt < DONE_GRACE_MS) return;
        if (picked) wayLayer.close();
        else emit('done', { route: r });
      }, 'Done'));
    if (step < n - 1 || lastChange.playing) bar.append(playBtn(!!lastChange.playing));
    if (!r.same) bar.append(povBtn(!!lastChange.pov));
    if (lastChange.pov) g.append(el('div', 'stv-pov-note', 'First person, at true heights. The walls are drawn from the edges of the floors: schematic.'));
  }
  const me = attrs(btn('stv-btn stv-icon stv-me', 'Follow my position', () => {
    const next = !v.user?.follow;
    v.follow(next);
    if (next) v.locate();
  }, icon('me', 18)), { hidden: !v.user?.visible });
  setPressed(me, !!v.user?.follow);
  const lb = attrs(btn('stv-btn stv-icon stv-listb', listOpen ? 'Hide all steps' : 'All steps', () => {
    listOpen = !listOpen;
    if (listOpen && snap !== 'full') setSnap('full');
    render();
  }, icon('list', 18)), { 'aria-expanded': listOpen });
  bar.append(el('span', 'stv-end', me, lb));
  g.append(bar);
  if ((picked || (cur?.opts.explore && !v.model.layoutNote && !exploring)) && step < 0 && !lastChange.playing && !lastChange.pov) {
    g.append(el('div', 'stv-bar-sub', attrs(btn('stv-btn', null, () => {
      if (picked) {
        wayLayer.close();
        return;
      }
      exploring = true;
      focusNext = 'from';
      v.plan(null, null, cur?.opts.prefs || null);
    }, 'Other way'), { 'data-k': 'other' })));
  }
  if (listOpen) {
    g.append(el('ol', 'stv-list', ...r.steps.map((s, i) => {
      const b = btn('stv-li' + (i === step ? ' on' : '') + (s.warn ? ' warn' : ''), null, () => goStep(i), stepIcon(s), el('span', null, s.text));
      if (i === step) b.setAttribute('aria-current', 'step');
      return el('li', null, b);
    })));
  }
}

function endName(r: StationRouteResult) {
  const s = r.toStop, to = cur?.opts.to;
  if (s?.mode === 'train' && s.ref) return `platform ${s.ref}${r.toSectors?.length ? ', sector ' + r.toSectors.join('–') : ''}`;
  if (cur?.opts.journeyWalk) return 'the end of the station walk';
  return picked?.label || to?.label || (s ? (s.mode === 'tram' ? 'the tram stop' : s.mode === 'bus' ? 'the bus stop' : 'the stop') : 'the destination');
}

// ---- Find your way (explore mode)
function unpick() {
  if (!picked) return;
  picked = null;
  pickNote = '';
  focusNext = 'from';
  view?.plan(null, null, cur?.opts.prefs || null);
}
function youStart(): { end: StationRouteEndpoint; xy: XY } | null {
  const u = view?.user;
  if (!u?.visible || u.outside || u.x == null || u.y == null) return null;
  const level = u.level ?? (u.levelProbs ? +(Object.entries(u.levelProbs).sort((a, b) => b[1] - a[1])[0]?.[0] ?? NaN) : null);
  return { end: { xy: [u.x, u.y], level: level != null && !Number.isNaN(level) ? level : null }, xy: [u.x, u.y] };
}
function wayPicker(v: SolidView): HTMLElement | null {
  const m = v.model, prefs = cur?.opts.prefs || null;
  const isOpen = <T extends { closed?: StationClosure }>(x: T) => !StationRoute.isClosed(x, prefs?.date);
  const ents = [...new Map(m.entrances.filter((e) => e.name && isOpen(e)).map((e) => [e.name, e])).values()];
  const plats = [...new Map(m.stops.filter((s) => s.mode === 'train' && s.ref && isOpen(s)).map((s) => [String(s.ref), s])).values()]
    .sort((a, b) => byText(String(a.ref), String(b.ref)));
  const you = youStart();
  pickYou = !!you;
  const froms: [string, string, () => { end: StationRouteEndpoint; xy: XY } | null][] = [
    ...(you ? [['you', 'Where you are', youStart] as [string, string, typeof youStart]] : []),
    ...ents.map((e): [string, string, () => { end: StationRouteEndpoint; xy: XY }] => ['e:' + e.name, e.name, () => ({ end: { entrance: e.name }, xy: e.xy })]),
    ...plats.map((s): [string, string, () => { end: StationRouteEndpoint; xy: XY }] => [
      'p:' + s.uic + ':' + s.ref, 'Platform ' + s.ref, () => ({ end: { stop: { uic: s.uic, ref: s.ref } }, xy: s.xy }),
    ]),
  ];
  if (!froms.length) return null;
  if (!pickChosen && you) pickFrom = 'you';
  if (!froms.some((f) => f[0] === pickFrom)) pickFrom = froms[0][0];
  const from = froms.find((f) => f[0] === pickFrom)!;
  const go = (to: StationRouteEndpoint | ((xy: XY) => StationRouteEndpoint), label: string) => {
    const start = from[2]();
    if (!view || !start) {
      render();
      return;
    }
    picked = { label };
    if (!v.plan(start.end, typeof to === 'function' ? to(start.xy) : to, prefs)) {
      picked = null;
      pickNote = `No way found from ${from[0] === 'you' ? 'where you are' : from[1]} to ${label}.`;
      render();
      return;
    }
    pickNote = '';
    focusNext = 'start';
    wayLayer.open();
    render();
  };
  const sel = attrs(el('select', 'stv-from', ...froms.map(([k, name]) => new Option(name, k))), { 'aria-label': 'From', 'data-k': 'from' });
  sel.value = pickFrom;
  sel.addEventListener('change', () => {
    pickFrom = sel.value;
    pickChosen = true;
    pickNote = '';
    render();
  });
  const box = el(
    'div', 'stv-find',
    el('h3', 'stv-find-h', 'Find your way'),
    el('label', 'stv-from-row', el('span', 'stv-from-l', 'From'), sel),
    pickNote ? el('p', 'stv-find-note', pickNote) : null,
  );
  const group = (title: string, chips: HTMLElement[], cls = '') => {
    if (chips.length) box.append(el('div', 'stv-find-g', title), el('div', 'stv-tiles' + cls, ...chips));
  };
  const tile = (k: string, text: string, label: string, aria: string, to: StationRouteEndpoint | ((xy: XY) => StationRouteEndpoint)) =>
    attrs(btn('stv-tile', aria, () => go(to, label), text), { 'data-k': k });

  group('Platforms', plats.filter((s) => from[0] !== 'p:' + s.uic + ':' + s.ref)
    .map((s) => tile('p:' + s.uic + ':' + s.ref, String(s.ref), 'platform ' + s.ref, 'Platform ' + s.ref, { stop: { uic: s.uic, ref: s.ref } })), ' stv-plat');
  const poles = new Map<string, StationStop[]>();
  for (const s of m.stops) {
    if (s.mode === 'train' || !isOpen(s)) continue;
    const k = `${s.mode}|${s.ref || ''}|${s.name}`;
    poles.set(k, [...(poles.get(k) || []), s]);
  }
  const others = [...poles.values()].map((g) => g[0]), word = (s: StationStop) => (MODE_WORD[s.mode] || 'Stop') + (s.ref ? ' ' + s.ref : '');
  group('Trams and buses', others.sort((a, b) => byText(word(a), word(b)) || byText(a.name, b.name)).map((s) => {
    const k = `${s.mode}|${s.ref || ''}|${s.name}`, same = others.filter((o) => word(o) === word(s)).length > 1;
    const text = same || !s.ref ? `${word(s)} · ${s.name.replace(/^[^,]+,\s*/, '')}` : word(s);
    return tile('s:' + k, text, 'the ' + (MODE_WORD[s.mode] || 'stop').toLowerCase() + ' stop', `${word(s)}, ${s.name}`, (xy: XY) => {
      const near = nearestOf(poles.get(k)!, (p) => p.at || p.xy, xy);
      return near.at ? { xy: near.at, level: near.level } : { stop: { uic: near.uic, ref: near.ref || '' } };
    });
  }));
  group('In the station', [...new Set(m.pois.map((p) => p.kind))].filter((k) => POI_NAME[k]).map((k) =>
    tile('i:' + k, POI_NAME[k], POI_LABEL[k] || POI_NAME[k], 'The nearest: ' + POI_NAME[k], (xy: XY) => {
      const near = nearestOf(m.pois.filter((p) => p.kind === k), (p) => p.xy, xy);
      return { xy: near.xy, level: near.level };
    })));
  group('Ways out', ents.filter((e) => from[0] !== 'e:' + e.name).map((e) => tile('e:' + e.name, e.name, e.name, 'Way out: ' + e.name, { entrance: e.name })));
  return box;
}

// ---- Vehicles & coach planning
const planCtx = (): CoachPlanContext => ({
  engine: KANTE, cls: classNow, prefs: cur?.opts.prefs || null,
  loadModel: (key) => (view?.model.key === key ? Promise.resolve(view.model) : Station3D.loadData(key)), router: () => StationRoute,
});
const vehicleTitle = (t: Station3DTrain) => `${t.mode === 'tram' ? 'Tram' : t.mode === 'bus' ? 'Bus' : ''} ${t.line || t.category}`.trim();

function startTrains(v: SolidView, opts: Station3DOpenOptions, id: number) {
  classNow = CLASS_KEY.get();
  classSeq++;
  aimedKey = '';
  arrivalAt = v.route?.points.length ? [v.route.points.at(-1)![0], v.route.points.at(-1)![1]] : null;
  trainStates = [opts.alight, opts.board].filter((t): t is Station3DTrain => !!t)
    .map((train) => ({ train, shown: null, layout: null, target: [], plan: null, planned: train.mode !== 'train', hidden: false }));
  if (sameBerth()) trainStates[0].hidden = true;
  for (const st of trainStates) draw(v, st);
  overviewAgain(v);
  renderTrain();
  for (const st of trainStates) {
    if (st.train.mode !== 'train') continue;
    loadTrain(st.train, KANTE).then((shown) => {
      if (id !== seq || view !== v || !trainStates.includes(st)) return;
      st.shown = shown;
      if (!nearestDoor(v, st, id)) applyTrains();
    });
    choose(v, st, id);
  }
}
function nearestDoor(v: SolidView, st: TrainState, id: number): boolean {
  const t = st.train, p = st.plan;
  if (t.mode !== 'train' || t.role !== 'board' || !st.shown || !st.planned || (p?.board?.door && !p.nearest)) return false;
  const ask = classSeq;
  planNearestDoor(t, planCtx(), st.shown.sectors, arrivalAt, st.shown.coaches, p ? p.missing : null).then((np) => {
    if (id !== seq || view !== v || !trainStates.includes(st) || ask !== classSeq) return;
    if (np) {
      st.nearestWhy = p ? p.missing : null;
      st.plan = np;
    }
    applyTrains();
  });
  return true;
}
function choose(v: SolidView, st: TrainState, id: number) {
  const ask = classSeq;
  planCoach(st.train, planCtx()).then((plan) => {
    if (id !== seq || view !== v || !trainStates.includes(st) || ask !== classSeq) return;
    st.plan = plan;
    st.planned = true;
    st.nearestWhy = undefined;
    if (!nearestDoor(v, st, id)) applyTrains();
  });
}
function draw(v: SolidView, st: TrainState) {
  const t = st.train, end = endOf(t), s = st.shown, p = st.plan, mine = p && (t.role === 'board' ? p.board : p.alight);
  st.target = mine ? [mine.idx] : [];
  const door = mine?.door, lay = p?.nearest ? p.lay : null;
  st.layout = v.setTrain({
    role: t.role, kind: t.mode === 'train' ? 'train' : t.mode === 'tram' ? 'tram' : 'bus', ref: t.ref,
    coaches: lay ? null : s?.coaches || null, sectors: lay ? lay.sectors : s ? s.sectors : sectorList(t.sectors),
    around: lay ? lay.around : null, maxLen: lay ? lay.maxLen : undefined, nearest: !!p?.nearest,
    target: st.target, sector: door?.sector || null, crowd: s?.crowd || null, cls: classNow,
    door: door ? { xy: door.xy, inside: door.inside } : null,
    pose: t.mode === 'train' ? null : { uic: end.uic, ref: end.ref, ll: end.ll, heading: end.heading },
    title: vehicleTitle(t), heading: end.heading,
  });
  if (st.hidden) v.clearTrain(t.role);
}
function sameBerth(): boolean {
  const a = trainStates.find((x) => x.train.role === 'alight'), b = trainStates.find((x) => x.train.role === 'board');
  if (!a || !b || a.train.mode !== b.train.mode) return false;
  const ea = a.train.alight, eb = b.train.board, pk = StationRoute.platformKey;
  return a.train.mode === 'train' ? !!ea.key && ea.key === eb.key && !!ea.ref && pk(ea.ref) === pk(eb.ref) : ea.uic === eb.uic && pk(ea.ref) === pk(eb.ref);
}
function applyTrains() {
  const v = view;
  if (!v || !cur) return;
  for (const st of trainStates) draw(v, st);
  const at = (role: 'board' | 'alight') => {
    const st = trainStates.find((x) => x.train.role === role), door = st?.plan && (role === 'board' ? st.plan.board : st.plan.alight)?.door;
    return st && door ? { stop: { uic: st.train.uic, ref: st.train.ref, at: door.xy, sector: door.sector } } : null;
  };
  const toDoor = at('board'), fromDoor = at('alight'), key = toDoor || fromDoor ? JSON.stringify([fromDoor, toDoor]) : '';
  const { from, to } = cur.opts;
  if (key !== aimedKey && from && to) {
    aimedKey = key;
    const aim = (e: Station3DEndpoint, d: { stop: StationRouteStopRef } | null) => (d ? ({ ...(e as object), ...d } as StationRouteEndpoint) : e);
    const busy = lastChange.step >= 0 || lastChange.focusLevel != null || lastChange.pov || lastChange.playing;
    if (busy) v.reaim(aim(from, fromDoor), aim(to, toDoor), cur.opts.prefs || null);
    else v.plan(aim(from, fromDoor), aim(to, toDoor), cur.opts.prefs || null);
    floorsRail();
    syncFloors();
    if (!busy) overviewAgain(v);
  } else overviewAgain(v);
  renderTrain();
}
function overviewAgain(v: SolidView) {
  if (trainStates.some((s) => s.layout?.cars.length) && v.route && lastChange.step < 0 && lastChange.focusLevel == null) v.whole();
}
const coachName = (c: TrainCoach) => COACH_KIND[c.kind] || (c.cls === 12 ? '1st and 2nd class' : c.cls === 1 ? '1st class' : '2nd class');

function classSwitch() {
  return attrs(el('div', 'stv-seg', ...([1, 2] as const).map((c) => {
    const b = attrs(btn('stv-seg-b' + (classNow === c ? ' on' : ''), c === 1 ? '1st class' : '2nd class', () => {
      if (classNow === c || !view) return;
      classNow = c;
      CLASS_KEY.set(c);
      classSeq++;
      for (const st of trainStates) {
        if (st.train.mode !== 'train') continue;
        st.planned = false;
        choose(view, st, seq);
      }
      renderTrain();
      ui?.train.querySelector<HTMLButtonElement>(`.stv-seg-b[data-c="${c}"]`)?.focus({ preventScroll: true });
    }, c === 1 ? '1st' : '2nd'), { 'aria-pressed': classNow === c });
    b.dataset.c = String(c);
    return b;
  })), { role: 'group', 'aria-label': 'Your class' });
}

function renderTrain() {
  if (!ui) return;
  ui.train.textContent = '';
  const firstTrain = trainStates.findIndex((x) => x.train.mode === 'train');
  const cards = trainStates.map((st, i) => trainCard(st, i === firstTrain));
  ui.train.hidden = !cards.length;
  for (const c of cards) ui.train.append(c.el);
  const said = cards.map((c) => c.said).join(' ');
  if (ui.trainLive.textContent !== said) ui.trainLive.textContent = said;
}

function coachStrip(cars: TrainCar[], target: number[], L: TrainLayout | null, board: boolean) {
  const tg = new Set(target);
  const secOf = (s0: number, s1: number) => {
    const m = (s0 + s1) / 2;
    return L?.sectors.find((q) => m >= Math.min(q.s0, q.s1) && m <= Math.max(q.s0, q.s1))?.name || '';
  };
  let lastSec = '';
  return attrs(el('div', 'stv-cars', ...cars.map((car, idx) => {
    const c = car.coach, onCar = tg.has(car.idx), sec = c?.sectors.length ? c.sectors[0] : secOf(car.s0, car.s1);
    const kids: Kid[] = [
      c?.kind === 'coach' ? (c.cls === 12 ? '1|2' : String(c.cls)) : c?.kind === 'restaurant' ? icon('food', 13) : null,
      c && !c.closed ? (c.wheelchair ? icon('wheelchair', 11) : c.bike ? icon('bike', 11) : c.family ? icon('family', 11) : null) : null,
    ];
    const cls = [
      'stv-car',
      c ? `k-${c.kind}${c.cls ? ' c' + c.cls : ''}${c.closed ? ' closed' : ''}` : 'k-unknown',
      onCar && 'on', idx === 0 && 'end-l', idx === cars.length - 1 && 'end-r',
    ].filter(Boolean).join(' ');
    const said = c ? [
      coachName(c), c.number && 'coach ' + c.number, c.closed && 'closed', c.declassed && !c.closed && 'open to all classes today',
      c.wheelchair && 'wheelchair spaces', c.bike && 'bikes', c.family && 'family zone', c.goesTo && 'goes to ' + c.goesTo,
      c.sectors.length && 'sector ' + c.sectors.join(' and '), onCar && (board ? 'get on here' : 'you arrive in this coach'),
    ] : ['Coach', sec && 'sector ' + sec];
    const item = attrs(
      el('span', 'stv-car-w', el('span', cls, ...kids), el('small', 'stv-car-sec', sec !== lastSec ? sec : '')),
      { role: 'listitem', 'aria-label': said.filter(Boolean).join(', ') },
    );
    lastSec = sec;
    return item;
  })), { role: 'list' });
}

function trainCard(st: TrainState, withClass: boolean): { el: HTMLElement; said: string } {
  const t = st.train, s = st.shown, L = st.layout, p = st.plan, end = endOf(t), board = t.role === 'board';
  const when = t.dep != null && board ? swissHm((t.dep + (t.delayS || 0)) * 1000) : '';
  const where = t.mode === 'train' ? `platform ${t.ref}` : t.ref ? `stop ${t.ref}` : end.name;
  const card = el('div', 'stv-vehicle' + (board ? '' : ' alight'), el('div', 'stv-train-head',
    el('span', 'stv-kind stv-k-train', icon(t.mode === 'bus' ? 'bus' : t.mode === 'tram' ? 'tram' : 'train', 18)),
    el('div', 'stv-train-name',
      el('b', null, `${board ? '' : 'Arriving: '}${t.mode === 'train' ? (t.line || t.category) + (t.number ? ' · ' + t.number : '') : vehicleTitle(t)}`),
      el('small', null, `${t.headsign ? 'to ' + t.headsign + ' · ' : ''}${where}${when ? ' · ' + when : ''}`)),
    withClass ? classSwitch() : null));
  if (trainStates.length > 1 && trainStates.some((x) => x.hidden)) {
    const other = board ? 'the train you arrive in' : 'the one you take', noun = t.mode === 'train' ? 'track' : 'stop';
    card.append(el('div', 'stv-berth',
      el('span', null, st.hidden ? `Same ${noun} as ${other}: not drawn now.` : `Shown here; ${other} uses the same ${noun}.`),
      st.hidden ? btn('stv-btn stv-berth-b', `Show ${board ? 'the vehicle you take' : 'the vehicle you arrive in'} here`, () => {
        for (const x of trainStates) x.hidden = x !== st;
        applyTrains();
      }, 'Show it') : null));
  }
  if (t.mode !== 'train') {
    const msg = !developerMode() ? (L?.cars.length ? 'Approximate stopping position.' : 'Stopping position unavailable.')
      : L?.cars.length ? `A typical ${t.mode} is drawn at its stop: its shape and the exact place it stops are approximate.`
      : `Where the ${t.mode} stops is not known here (no direction of travel, or the stop is not in this station’s model).`;
    card.append(el('div', 'stv-train-text', msg));
    return { el: card, said: msg };
  }
  let cars: TrainCar[] = L && !L.approx ? L.cars.slice() : [];
  const unplaced = !cars.length && !!s?.coaches;
  if (unplaced) cars = s!.coaches!.map((coach, idx) => ({ coach, idx, s0: 0, s1: 0, a: [0, 0], b: [0, 0], noseA: false, noseB: false }));
  const names = L ? L.sectors.map((x) => x.name) : [];
  if (names.length > 1 && names[0] > names.at(-1)!) cars.reverse();
  if (cars.length) card.append(coachStrip(cars, st.target, L, board));

  const lines: (Node | string)[] = [], mine = p && (board ? p.board : p.alight), coach = mine && s?.coaches ? s.coaches[mine.idx] : null, k = classNow === 1 ? '1st' : '2nd';
  if (!s || !st.planned) lines.push('Looking up the order of the coaches…');
  else if (p?.nearest && mine && board) {
    lines.push(
      el('b', null, `Get on at the nearest door${mine.door?.sector ? ' · sector ' + mine.door.sector : ''}`),
      mine.seconds != null ? ` (${mins(mine.seconds)} on foot).` : '.',
    );
    const why: Record<string, string> = {
      class: `No open ${k} class coach is listed for this train: the way leads to its nearest open coach.`,
      wheelchair: `No ${k} class coach with wheelchair spaces is listed for this train: the way leads to its nearest open coach; ask the staff on the platform.`,
      unreachable: `None of its ${k} class coaches can be walked to from here: the way leads to its nearest open coach.`,
      portion: `The train splits on the way and its data does not say which part stops at ${t.alight.name}: check the signs on the platform.`,
    };
    const band = k === '1st'
      ? 'First class coaches have a yellow band and a 1 by the doors.'
      : 'Second class coaches have a 2 by the doors.';
    const def = `Where its ${k} class coaches are isn’t published for this train, so the way leads to its nearest door. ${band}`;
    const tail = p.nearest === 'arrival' ? ' Where on the platform it stops isn’t known either: check the display.' : '';
    lines.push(' ' + ((st.nearestWhy && why[st.nearestWhy]) || def) + tail);
  } else if (coach && mine) {
    const sector = mine.door?.sector ? `sector ${mine.door.sector}` : coach.sectors.length ? `sector ${coach.sectors.join('–')}` : '';
    const name = coach.number ? `coach ${coach.number}` : 'this coach';
    if (board) {
      const wc = p!.board && coach.wheelchair && cur?.opts.prefs?.wheelchair ? ', with wheelchair spaces' : '';
      lines.push(el('b', null, `Get on ${name}${sector ? ' · ' + sector : ''}`), `: ${k} class${wc}.`);
      const walk = [
        p!.board?.seconds != null && `${mins(p!.board.seconds)} to its door here`,
        p!.alight?.seconds != null && `${mins(p!.alight.seconds)} from it at ${t.alight.name}`,
      ].filter(Boolean);
      if (walk.length) lines.push(` The shortest walk: ${walk.join(' and ')}.`);
      if (coach.goesTo) lines.push(` The train splits on the way: this coach goes to ${coach.goesTo}.`);
    } else {
      const alightWalk = p!.alight?.seconds != null ? `: ${mins(p!.alight.seconds)} from its door to where you go next.` : '.';
      lines.push(el('b', null, `You arrive in ${name}${sector ? ' · ' + sector : ''}`), ', the coach suggested where you got on' + alightWalk);
    }
  } else if (p?.missing && board) {
    const parts = [...new Set((s.coaches || []).map((c) => c.goesTo).filter(Boolean))];
    const why: Record<string, string> = {
      portion: `The train splits on the way (to ${parts.join(' and ')}) and its data does not say which part stops at ${t.alight.name}: check the signs on the platform.`,
      class: `No open ${k} class coach is listed for this train.`,
      wheelchair: `No ${k} class coach with wheelchair spaces is listed for this train: ask the staff on the platform.`,
      unmatched: `None of its ${k} class coaches is listed both here and at ${t.alight.name}.`,
    };
    lines.push(el('b', null, 'No coach to suggest'), `. ${why[p.missing] || 'There is no way here to the doors of its coaches.'} The way leads to the platform.`);
  } else if (unplaced) {
    lines.push(developerMode()
      ? 'This station’s model does not have the sectors of this platform, so the coaches cannot be shown where they stop.'
      : 'Coach positions unavailable for this platform.');
  } else if (s.sectors.length) {
    const r = s.sectors.length > 1 ? `sectors ${s.sectors[0]}–${s.sectors.at(-1)}` : `sector ${s.sectors[0]}`;
    const why: Record<string, string> = {
      nokey: 'The order of its coaches isn’t available right now.',
      failed: 'The order of its coaches could not be loaded.',
      unplaced: 'Its coaches are listed, but not where they stop at this platform.',
      pending: 'The order of its coaches is published about three hours before it starts.',
    };
    const fallback = !board && s.coaches
      ? 'Which coach you are in is known only for a ride on one train from where you got on.'
      : 'No order of its coaches is published for this train.';
    lines.push(el('b', null, `${board ? 'Stops' : 'Arrives'} in ${r}`), '. ' + ((s.missing && why[s.missing]) || fallback));
  } else if (!cars.length) lines.push('Where on the platform it stops is not known.');
  if (lines.length) card.append(el('div', 'stv-train-sum', typeof lines[0] === 'string' ? lines[0] : lines[0].textContent || ''), el('div', 'stv-train-text', ...lines));
  if (s?.crowd) {
    card.append(el('div', 'stv-train-crowd',
      ...([[1, s.crowd.first], [2, s.crowd.second]] as const).filter(([, v]) => !!v).map(([kk, v]) => {
        const pips = attrs(el('i', 'stv-crowd stv-crowd-' + v!, el('s'), el('s'), el('s')), { 'aria-hidden': 'true' });
        pips.title = CROWD_TEXT[v!];
        return el('span', 'stv-crowd-item' + (kk === classNow ? ' mine' : ''), pips, `${kk === 1 ? '1st' : '2nd'}: ${CROWD_TEXT[v!]}`);
      }),
      el('small', null, board ? 'expected from here, for the whole train' : 'expected on this ride')));
  }
  card.append(el('div', 'stv-train-src', [s?.coaches ? 'Coaches: Train Formation Service, opentransportdata.swiss' : 'Sectors: timetable',
    s?.crowd && 'occupancy forecast: opentransportdata.swiss' + (s.crowdVia ? ' via ' + s.crowdVia : '')].filter(Boolean).join(' · ')));
  return { el: card, said: lines.map((x) => (typeof x === 'string' ? x : x.textContent || '')).join('') };
}

// ---- Live user position
function ringFloors(u: SolidUserState | null | undefined) {
  if (!ui) return;
  const probs = (u?.visible && u.levelProbs) || {};
  for (const b of ui.floors.querySelectorAll<HTMLButtonElement>('.stv-floor[data-l]')) {
    const id = +b.dataset.l!;
    b.style.setProperty('--p', ((probs as Record<string, number>)[id] || 0).toFixed(3));
    b.classList.toggle('here', !!(u?.visible && u.level != null && Math.round(u.level) === id));
  }
}
function renderYou(u: SolidUserState) {
  if (!ui || !view) return;
  if (!!(u?.visible && !u.outside && u.x != null && u.y != null) !== pickYou && ui.guide.querySelector('.stv-find')) render();
  const me = ui.guide.querySelector<HTMLButtonElement>('.stv-me');
  if (me) {
    me.hidden = !u?.visible;
    setPressed(me, !!u?.follow);
  }
  ringFloors(u);
  const t = ui.you;
  t.className = 'stv-you';
  if (!u || (!u.visible && !u.outside)) {
    t.textContent = '';
    return;
  }
  if (u.outside) {
    t.className = 'stv-you off';
    const far = u.far! > 1500 ? (u.far! / 1000).toFixed(1) + ' km' : Math.round(u.far! / 50) * 50 + ' m';
    t.textContent = `You’re about ${far} from this station.`;
    return;
  }
  const acc = `±${Math.round(u.acc || 0)} m`;
  const top = Object.entries((u.visible && u.levelProbs) || {}).sort((a, b) => b[1] - a[1]).slice(0, 2).filter(([, p]) => p >= 0.05);
  if (u.level == null) {
    t.className = 'stv-you unsure';
    t.textContent = top.length > 1
      ? `Floor unsure: ${top.map(([id, p]) => `${levelTag(+id)} ${Math.round(p * 100)} %`).join(' or ')} · ${acc}`
      : `Floor unknown · ${acc}`;
  } else if (u.levelProb != null && u.levelProb <= 0.6) {
    t.className = 'stv-you unsure';
    t.textContent = `Probably level ${levelTag(u.level)} (${Math.round(u.levelProb * 100)} %) · ${acc}`;
  } else t.textContent = `You: level ${levelTag(u.level)} · ${acc}${u.mode === 'route' ? ' · on the way' : ''}`;
}

export const StationView = {
  has, ready, open,
  close: (): void => close3d(),
  isOpen: (): boolean => !!cur,
  setUser(u: Station3DUser | null | undefined): void {
    user = u || null;
    userAt = performance.now();
    if (view && (!view.model.layoutNote || view.route)) view.setUser(user);
  },
  on: on as <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void) => () => void,
  off: off as <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void) => void,
  preload: (key: string): Promise<boolean> => Promise.all([loadCss(), loadStation(key), loadRenderer()]).then(() => true, () => false),
  _view: (): SolidView | null => view,
};
