import { platformGroups, platformKey, signMatches } from './station-identity.ts';
import { developerMode } from './dom.ts';
import { soon } from './station-shape.ts';
import {
  StationRoute,
  levelTag,
  loadRailLayout,
  numberTag,
  placeWords,
  stationJourneyRoute,
  type StationRouteEndpoint,
  type StationRouteResult,
  type StationRouteStep,
  type StationRouteStopRef,
} from './station-route.ts';
import { isRailLayout } from './station-layout.ts';
import { load, reloadNote } from './lazy.ts';
import {
  Station3D,
  hasSolid,
  loadSolid,
  readySolid as ready,
  type Station3DEndpoint,
  type Station3DErrorCode,
  type Station3DEventMap,
  type Station3DOpenOptions,
  type Station3DUser,
} from './station3d.ts';
import type { SolidChange, SolidOptions, SolidUserState, SolidView } from './station3d-solid.ts';
import {
  planCoach,
  planNearestDoor,
  type CoachPlan,
  type CoachPlanContext,
  type TrainCar,
  type TrainLayout,
} from './train-layout.ts';
import {
  endOf,
  loadTrain,
  sectorList,
  type Station3DTrain,
  type TrainCoach,
  type TrainCrowd,
  type TrainShown,
} from './train-formation.ts';
import { KANTE } from './engine.ts';
import { LAYERS } from './layers.ts';
import { defineKey } from './store.ts';
import { swissHm } from './swiss-time.ts';
type SolidModule = { open(o: SolidOptions): Promise<SolidView> };
type Snap = 'peek' | 'half' | 'full';
type Fn = (d: unknown) => void;
type Kid = Node | string | null | false | undefined;
type Attrs = Record<string, string | boolean>;
type TrainState = {
  train: Station3DTrain;
  shown: TrainShown | null;
  layout: TrainLayout | null;
  target: number[];
  plan: CoachPlan | null;
  planned: boolean;
  nearestWhy?: CoachPlan['missing'];
  hidden: boolean;
};
const RECENT_MS = 60e3,
  DONE_GRACE_MS = 500,
  SNAPS: Snap[] = ['peek', 'half', 'full'];
const NO_WEBGL = 'This browser or device cannot draw 3D graphics (WebGL is off or missing).';
const SNAP_KEY = defineKey<Snap>('stv-sheet', {
  parse: (r) => (SNAPS.includes(r as Snap) ? (r as Snap) : undefined),
  serialize: (s) => s,
  default: () => 'peek',
});
const CLASS_KEY = defineKey<1 | 2>('stv-class', {
  parse: (r) => (r === '1' ? 1 : 2),
  serialize: String,
  default: () => 2,
});
const ICON: Record<string, string> = {
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  stairs: '<path d="M3 20h5v-4h4v-4h4V8h5"/>',
  ramp: '<path d="M3 19h18L3 11z"/>',
  walk: '<circle cx="13" cy="4.5" r="1.8"/><path d="M10 21l2.2-6.5L15 17v4M12.2 14.5L13 9l-3.5 2V14M13 9l2.5 3H18"/>',
  escalator: '<path d="M3 19h4l10-12h4"/><path d="M7 19l-1.5-3M11 14l-1.5-3M15 9.5L13.5 6.5"/>',
  elevator: '<rect x="5" y="3" width="14" height="18" rx="2"/><path d="M9.5 10l2.5-3 2.5 3M9.5 14l2.5 3 2.5-3"/>',
  arrive: '<path d="M6 21V4M6 4h11l-2.5 4L17 12H6"/>',
  up: '<path d="M12 19V5M6 11l6-6 6 6"/>',
  down: '<path d="M12 5v14M6 13l6 6 6-6"/>',
  whole: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
  buildings: '<path d="M4 20V5h9v15M13 10h7v10M3 20h18M7 9h3M7 13h3M16 14h1"/>',
  play: '<path d="M8 5.5v13l10.5-6.5z" fill="currentColor"/>',
  pause: '<path d="M8 5v14M16 5v14"/>',
  eye: '<path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
  list: '<path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01"/>',
  alert: '<path d="M12 3l9.5 17H2.5z"/><path d="M12 10v4.5M12 17.5h.01"/>',
  me: '<circle cx="12" cy="12" r="3.5"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3"/><circle cx="12" cy="12" r="7.5"/>',
  train:
    '<rect x="5" y="3" width="14" height="14" rx="3"/><path d="M5 11h14M9 21l-2-4M15 21l2-4"/><path d="M9 14h.01M15 14h.01"/>',
  wheelchair: '<circle cx="11" cy="4" r="1.6"/><path d="M11 7v6h5l2 5"/><path d="M8 10.5a5.5 5.5 0 1 0 7.5 6.5"/>',
  bike: '<circle cx="6" cy="16" r="3.5"/><circle cx="18" cy="16" r="3.5"/><path d="M6 16l4-7h5l3 7M10 9l3 7h-7"/>',
  family: '<circle cx="8" cy="5" r="2"/><circle cx="16.5" cy="9" r="1.6"/><path d="M8 8v13M5 12h6M16.5 12v9"/>',
  food: '<path d="M7 3v8M5 3v5a2 2 0 0 0 4 0V3M7 11v10M16 3c-2 1-3 4-3 7h3v11"/>',
  tram: '<rect x="6" y="5" width="12" height="13" rx="2.5"/><path d="M6 12h12M9 2h6M12 2v3M9 21l1.5-3M15 21l-1.5-3"/>',
  bus: '<rect x="4" y="4" width="16" height="13" rx="2.5"/><path d="M4 11h16M7 20v-3M17 20v-3M8 14h.01M16 14h.01"/>',
};
const KIND_NAME: Record<string, string> = {
  escalator: 'Escalator',
  stairs: 'Stairs',
  elevator: 'Lift',
  ramp: 'Ramp',
  walk: 'Walk',
  arrive: 'Arrive',
};
const MODE_WORD: Record<string, string> = {
  tram: 'Tram',
  bus: 'Bus',
  metro: 'Metro',
  funicular: 'Funicular',
  ship: 'Boat',
  cablecar: 'Cable car',
};
const POI_NAME: Record<string, string> = {
  tickets: 'Tickets',
  toilets: 'Toilets',
  info: 'Information',
  'meeting-point': 'Meeting point',
  lockers: 'Lockers',
};
const POI_LABEL: Record<string, string> = {
  tickets: 'the ticket machines',
  toilets: 'the toilets',
  info: 'the information desk',
  'meeting-point': 'the meeting point',
  lockers: 'the lockers',
};
const COACH_KIND: Record<string, string> = {
  loco: 'Locomotive',
  restaurant: 'Restaurant',
  sleeper: 'Sleeping car',
  luggage: 'No seats',
  other: 'No seats',
};
const CROWD_TEXT: Record<TrainCrowd, string> = { 1: 'few people', 2: 'some people', 3: 'many people' };
const LEGEND: readonly [string, string][] = [
  ['stv-lg-up', 'Escalator up'],
  ['stv-lg-down', 'Escalator down'],
  ['stv-lg-stairs', 'Stairs'],
  ['stv-lg-lift', 'Lift'],
  ['stv-lg-route', 'Your way'],
];
const SECTOR_MISSING_WHY: Record<string, string> = {
  nokey: 'The order of its coaches isn’t available right now.',
  failed: 'The order of its coaches could not be loaded.',
  unplaced: 'Its coaches are listed, but not where they stop at this platform.',
};
// ---- Loading & WebGL probe
let cssP: Promise<void> | null = null,
  rendererP: Promise<SolidModule> | null = null,
  canDraw = false;
const has = (key: string) => (isRailLayout(key) ? !!window.STATION_LAYOUT_IDS?.includes(key.slice(5)) : hasSolid(key));
const loadCss = (): Promise<void> =>
  (cssP ||= new Promise<void>((resolve, reject) => {
    const l = Object.assign(document.createElement('link'), {
      rel: 'stylesheet',
      href: 'station-view.css',
      onload: () => resolve(),
    });
    l.onerror = () => {
      cssP = null;
      l.remove();
      reject(new Error('Could not load station-view.css'));
    };
    document.head.appendChild(l);
  }));
const loadRenderer = (): Promise<SolidModule> =>
  (rendererP ||= (load(import.meta.url, () => import('./station3d-solid.ts')) as Promise<SolidModule>).catch((e) => {
    rendererP = null;
    throw e;
  }));
const loadStation = (key: string): Promise<void> =>
  isRailLayout(key)
    ? loadRailLayout(key)
    : Promise.all([loadSolid(key), Station3D.loadData(key)]).then(() => {
        if (!window.STATION3D?.[key] || !window.STATION3D_SOLID?.[key]) throw new Error('No 3D model for ' + key);
      });
const webgl = (): boolean => {
  if (canDraw) return true;
  try {
    const c = document.createElement('canvas'),
      gl = c.getContext('webgl2') || c.getContext('webgl');
    gl?.getExtension('WEBGL_lose_context')?.loseContext();
    return (canDraw = !!gl);
  } catch {
    return false;
  }
};
// ---- Events, DOM & translation-protected name helpers
const listeners = new Map<string, Set<Fn>>(),
  off = (name: string, fn: Fn) => {
    listeners.get(name)?.delete(fn);
  };
const on = (name: string, fn: Fn) => (
  (listeners.get(name) || listeners.set(name, new Set()).get(name)!).add(fn), () => off(name, fn)
);
const emit = (name: string, detail?: unknown) =>
  [...(listeners.get(name) || [])].forEach((fn) => {
    try {
      fn(detail);
    } catch (e) {
      console.error(e);
    }
  });
const attrs = <T extends HTMLElement>(e: T, map?: Attrs): T => {
  for (const [k, v] of Object.entries(map || {}))
    if (k === 'hidden') e.hidden = !!v;
    else if (k.startsWith('data-')) e.dataset[k.slice(5)] = String(v);
    else e.setAttribute(k, String(v));
  return e;
};
const el = <K extends keyof HTMLElementTagNameMap>(
  tag: K,
  cls?: string | null,
  ...kids: Kid[]
): HTMLElementTagNameMap[K] => {
  const e = Object.assign(document.createElement(tag), cls ? { className: cls } : {});
  e.append(...kids.filter((k): k is Node | string => k != null && k !== false));
  return e;
};
const div = (cls: string | null, ...kids: Kid[]) => el('div', cls, ...kids);
const elA = <K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, map: Attrs, ...kids: Kid[]) =>
  attrs(el(tag, cls, ...kids), map);
const btn = (cls: string, label: string | null, onClick: (e: MouseEvent) => void, ...kids: Kid[]) => {
  const b = Object.assign(el('button', cls, ...kids), { type: 'button' });
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
};
const btnA = (cls: string, label: string | null, map: Attrs, onClick: (e: MouseEvent) => void, ...kids: Kid[]) =>
  attrs(btn(cls, label, onClick, ...kids), map);
const focusNoScroll = (e: HTMLElement | null | undefined) => e?.focus({ preventScroll: true });
const setPressed = (b: HTMLElement, onState: boolean) =>
  b.classList.toggle('on', (b.setAttribute('aria-pressed', String(onState)), onState));
const asWritten = (name: string) => Object.assign(el('span', null, name), { translate: false });
const asPlace = (text: string) =>
  el('span', null, ...placeWords(text).map((p) => (typeof p === 'string' ? p : asWritten(p.name))));
export const fromOption = (k: string, name: string) =>
  Object.assign(el('option', null, name), {
    value: k,
    ...(k.startsWith('e:') && placeWords(name).some((p) => typeof p !== 'string') ? { translate: false } : {}),
  });
export function stopTile(s: Pick<StationStop, 'mode' | 'ref' | 'name'>, same: boolean): (Node | string)[] {
  const word = (MODE_WORD[s.mode] || 'Stop') + (s.ref ? ' ' + s.ref : ''),
    short = s.name.replace(/^[^,]+,\s*/, ''),
    seen = asPlace(short);
  if (short !== s.name) seen.setAttribute('aria-hidden', 'true');
  return same || !s.ref
    ? [`${word} · `, seen, ...(short !== s.name ? [el('span', 'stv-sr', asPlace(s.name))] : [])]
    : [word, el('span', 'stv-sr', ', ', asPlace(s.name))];
}
const onward = (text: string) => [text, elA('span', null, { 'aria-hidden': 'true' }, ' ›')] as const;
const icon = (name: string, size = 18): SVGSVGElement =>
  Object.assign(document.createElement('template'), {
    innerHTML:
      `<svg class="stv-ic" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" ` +
      `stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICON[name] || ''}</svg>`,
  }).content.firstChild as SVGSVGElement;
const levelText = (v: SolidView, id: number, sep = ', ') =>
  ((lv) => `Level ${levelTag(v.levels, id)}${lv?.name ? sep + lv.name : ''}`)(v.levels.find((l) => l.id === id));
const byText = (a: string, b: string) => a.localeCompare(b, undefined, { numeric: true });
const mins = (s: number) => (s < 45 ? 'under a minute' : `${Math.round(s / 60)} min`);
const nearestOf = <T>(items: T[], xyOf: (x: T) => XY, [fx, fy]: XY) =>
  items.reduce((best, x) =>
    Math.hypot(xyOf(x)[0] - fx, xyOf(x)[1] - fy) < Math.hypot(xyOf(best)[0] - fx, xyOf(best)[1] - fy) ? x : best,
  );
const uniqBy = <T>(items: T[], keyOf: (x: T) => string) => [...new Map(items.map((x) => [keyOf(x), x])).values()];
// ---- Overlay state
type Ui = ReturnType<typeof shell>;
let ui: Ui | null = null,
  view: SolidView | null = null,
  cur: { key: string; opts: Station3DOpenOptions; returnFocus: HTMLElement | null } | null = null;
let seq = 0,
  userAt = 0,
  doneAt = 0,
  insetTimer = 0,
  classSeq = 0,
  user: Station3DUser | null = null,
  doneFor: StationRouteResult | null = null;
let lastChange: SolidChange = { route: null, step: -1, focusLevel: null },
  listOpen = false,
  sources = '',
  snap: Snap = 'half',
  snapAuto: Snap | null = null;
let dragMoved = false,
  wasBusy = false,
  sheetRO: ResizeObserver | null = null,
  madeInert: HTMLElement[] = [],
  inertWatch: MutationObserver | null = null;
let picked: { label: string; name: boolean } | null = null,
  pickFrom = '',
  pickNote: (Node | string)[] = [],
  pickChosen = false,
  pickYou = false,
  exploring = false;
let focusNext: string | null = null,
  trainStates: TrainState[] = [],
  aimedKey = '',
  classNow: 1 | 2 = 2,
  arrivalAt: XY | null = null;
const prefs = () => cur?.opts.prefs || null,
  roleEnd = (p: CoachPlan | null, role: 'board' | 'alight') => p && (role === 'board' ? p.board : p.alight);
const clearClasses = () => ui?.root.classList.remove('stv-busy', 'stv-stepping', 'stv-floors-tight');
const setTitle = (name?: string) => {
  ui!.title.replaceChildren(name ? asWritten(name) : 'Station');
  ui!.named.replaceChildren(...(name ? ['3D view of ', asWritten(name)] : ['3D view of the station']));
};
const layer = LAYERS.kind('station3d', { close: () => close3d() });
const wayLayer = LAYERS.kind('station3d-way', { within: ['station3d'], close: () => unpick() });
function shell() {
  const close = btn('stv-close', 'Close the 3D view', () => close3d(), icon('close', 20));
  const title = el('b', 'stv-title'),
    sub = el('small', 'stv-sub'),
    you = elA('div', 'stv-you', { 'aria-live': 'polite' });
  const head = el('header', 'stv-top', close, div('stv-head', title, sub, you));
  const floors = elA('nav', 'stv-floors', { 'aria-label': 'Floors' }),
    notice = elA('div', 'stv-notice', { role: 'note', hidden: true });
  const guide = elA('section', 'stv-guide', { 'aria-live': 'polite' }),
    train = elA('section', 'stv-train', { 'aria-label': 'Your train', hidden: true });
  const trainLive = elA('div', 'stv-sr', { 'aria-live': 'polite' }),
    state = elA('div', 'stv-state', { hidden: true });
  const mount = elA('div', 'stv-canvas', { 'aria-hidden': 'true' }),
    named = elA('span', null, { id: 'stvNamed', hidden: true });
  const grip = btn(
    'stv-grip',
    'Show more of the card',
    () => {
      if (!dragMoved) setSnap(nextSnap());
    },
    el('span', 'stv-grip-bar'),
  );
  const sheet = div('stv-bottom stv-sheet', grip, div('stv-sheet-body', notice, train, guide));
  const root = elA(
    'div',
    'stv',
    { role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': named.id },
    mount,
    head,
    floors,
    sheet,
    state,
    trainLive,
    named,
  );
  return {
    root,
    mount,
    title,
    sub,
    you,
    floors,
    notice,
    train,
    trainLive,
    guide,
    state,
    close,
    head,
    sheet,
    grip,
    named,
  };
}
// ---- Sheet snapping, drag & insets
const nextSnap = (): Snap => (snap === 'peek' ? 'half' : snap === 'half' ? 'full' : 'peek');
function setSnap(s: Snap, auto = false) {
  if (!ui) return;
  if (!auto) {
    snapAuto = null;
    SNAP_KEY.set(s);
  }
  ui.sheet.dataset.snap = snap = s;
  attrs(ui.grip, {
    'aria-label': s === 'full' ? 'Show less of the card' : 'Show more of the card',
    'aria-expanded': s !== 'peek',
  });
  const wantList = s === 'full' && !!view?.route;
  if (wantList !== listOpen) {
    listOpen = wantList;
    render();
  }
  insetsSoon();
}
function dragSheet(e: PointerEvent) {
  if (!ui || e.button !== 0) return;
  const t = e.target as HTMLElement,
    onGrip = t === ui.grip || ui.grip.contains(t),
    body = ui.sheet.querySelector<HTMLElement>('.stv-sheet-body');
  if (
    !onGrip &&
    (t.closest('button, a, input, select, .stv-cars, .stv-list') || (body && body.scrollHeight > body.clientHeight + 2))
  )
    return;
  const sh = ui.sheet,
    y0 = e.clientY,
    h0 = sh.getBoundingClientRect().height;
  const max = Math.max(
    64,
    Math.min(
      window.innerHeight - Math.ceil(ui.close.getBoundingClientRect().bottom) - 6,
      Math.max(window.innerHeight * 0.86, 260),
    ),
  );
  let moved = false,
    last = y0,
    lastT = performance.now(),
    v = 0,
    want = h0;
  dragMoved = false;
  const bind = (onState: boolean) => {
    const f = (
      k: 'pointermove' | 'pointerup' | 'pointercancel',
      h: (ev: PointerEvent) => void,
      o?: AddEventListenerOptions,
    ) => (onState ? window.addEventListener(k, h, o) : window.removeEventListener(k, h));
    f('pointermove', move, { passive: false });
    (['pointerup', 'pointercancel'] as const).forEach((k) => f(k, up));
  };
  const move = (ev: PointerEvent) => {
    if (ev.pointerId !== e.pointerId) return;
    const dy = ev.clientY - y0;
    if (!moved && Math.abs(dy) < 6) return;
    if (!moved) {
      [moved, dragMoved, sh.style.maxHeight] = [true, true, h0 + 'px'];
      sh.classList.add('dragging');
      if (dy < 0) sh.dataset.snap = 'full';
      try {
        sh.setPointerCapture(e.pointerId);
      } catch {}
    }
    const now = performance.now();
    [v, last, lastT, sh.style.maxHeight] = [
      (ev.clientY - last) / Math.max(1, now - lastT),
      ev.clientY,
      now,
      (want = Math.max(64, Math.min(max, h0 - dy))) + 'px',
    ];
    ev.preventDefault();
  };
  const up = (ev: PointerEvent) => {
    if (ev.pointerId !== e.pointerId) return;
    bind(false);
    if (!moved) return;
    sh.style.maxHeight = '';
    sh.classList.remove('dragging');
    const H = window.innerHeight;
    if (ev.type === 'pointercancel') sh.dataset.snap = snap;
    else
      setSnap(
        v > 0.6
          ? snap === 'full' && want > H * 0.45
            ? 'half'
            : 'peek'
          : v < -0.6
            ? snap === 'peek' && want < H * 0.4
              ? 'half'
              : 'full'
            : want < H * 0.2
              ? 'peek'
              : want < H * 0.58
                ? 'half'
                : 'full',
      );
    setTimeout(() => {
      dragMoved = false;
    }, 0);
  };
  bind(true);
}
const insetsSoon = () => {
  clearTimeout(insetTimer);
  insetTimer = window.setTimeout(insets, 30);
};
function insets() {
  if (!ui || !view?.setInsets || ui.sheet.classList.contains('dragging')) return;
  const R = ui.root.getBoundingClientRect(),
    hb = ui.head.getBoundingClientRect(),
    sb = ui.sheet.getBoundingClientRect();
  const body = ui.sheet.querySelector<HTMLElement>('.stv-sheet-body');
  if (body) body.style.touchAction = body.scrollHeight > body.clientHeight + 2 ? 'pan-y' : 'none';
  const bottom = Math.max(0, R.bottom - sb.top),
    top = Math.max(0, hb.bottom - R.top);
  ui.root.style.setProperty('--stv-sheet-h', Math.round(bottom) + 'px');
  const room = R.height - bottom - 30 - (parseFloat(getComputedStyle(ui.floors).top) || 10);
  const tight = R.width < 740 && room < Math.min(100, ui.floors.children.length * 46 + 8),
    wasTight = ui.root.classList.contains('stv-floors-tight');
  ui.root.classList.toggle('stv-floors-tight', tight);
  if (tight && !wasTight && document.activeElement && ui.floors.contains(document.activeElement))
    focusNoScroll(ui.grip);
  view.setInsets({ top, bottom: Math.min(bottom, R.height * 0.5) });
}
// ---- Accessibility & keyboard handling
const behind = (n: Element): n is HTMLElement =>
  n instanceof HTMLElement &&
  n !== ui?.root &&
  n.id !== 'srSay' &&
  n.id !== 'toast' &&
  n.tagName !== 'SCRIPT' &&
  !n.inert;
const onTop = () => ((t) => t === 'station3d' || t === 'station3d-way')(LAYERS.top());
function inertBehind(active: boolean) {
  inertWatch?.disconnect();
  inertWatch = null;
  madeInert.forEach((n) => {
    n.inert = false;
  });
  madeInert = active && ui ? [...document.body.children].filter(behind) : [];
  madeInert.forEach((n) => {
    n.inert = true;
  });
  if (!active || !ui || typeof MutationObserver !== 'function') return;
  (inertWatch = new MutationObserver((records) => {
    if (!onTop()) return;
    for (const r of records)
      for (const n of r.addedNodes)
        if (behind(n as Element) && !(n as Element).matches('dialog, [aria-modal="true"]'))
          madeInert.push(Object.assign(n as HTMLElement, { inert: true }));
  })).observe(document.body, { childList: true });
}
function onKey(e: KeyboardEvent) {
  if (!onTop()) return;
  if (e.key === 'Escape') {
    e.preventDefault();
    return void (LAYERS.top() === 'station3d-way' ? wayLayer.close() : close3d());
  }
  if (
    !view ||
    e.altKey ||
    e.ctrlKey ||
    e.metaKey ||
    (e.target instanceof HTMLElement && /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName))
  )
    return;
  if ((e.key === 'ArrowRight' || e.key === 'ArrowLeft') && view.route) {
    e.preventDefault();
    goStep(lastChange.step + (e.key === 'ArrowRight' ? 1 : -1));
  } else if (e.key === 'Tab' && ui) {
    const f = [
      ...ui.root.querySelectorAll<HTMLElement>('button:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])'),
    ].filter((x) => x.offsetParent !== null);
    const wrap = f.length
      ? e.shiftKey && document.activeElement === f[0]
        ? f.at(-1)
        : !e.shiftKey && document.activeElement === f.at(-1)
          ? f[0]
          : null
      : null;
    if (wrap) {
      e.preventDefault();
      wrap.focus();
    }
  }
}
function showState(kind: 'loading' | 'error', message?: string, retry?: () => void) {
  if (!ui) return;
  [ui.state.hidden, ui.state.className] = [false, 'stv-state stv-' + kind];
  ui.state.replaceChildren(
    ...(kind === 'loading'
      ? [el('span', 'stv-spin'), el('span', null, 'Loading the station…')]
      : [
          icon('alert', 28),
          el('b', null, 'The 3D view could not be shown'),
          el('span', null, message || ''),
          div(
            'stv-state-bar',
            retry ? btn('stv-btn stv-primary', null, retry, 'Try again') : null,
            btn('stv-btn', null, () => close3d(), 'Close'),
          ),
        ]),
  );
}
// ---- Open / Close
function open(opts: Station3DOpenOptions) {
  const id = ++seq;
  if (wayLayer.isOpen()) wayLayer.closed();
  emit('opening', { key: opts.key, replaces: cur ? cur.key : null });
  view?.dispose();
  view = null;
  cur = {
    key: opts.key,
    opts,
    returnFocus: cur?.returnFocus || opts.returnFocus || (document.activeElement as HTMLElement | null),
  };
  if (!ui) {
    ui = shell();
    ui.sheet.addEventListener('pointerdown', dragSheet);
    sheetRO = new ResizeObserver(insetsSoon);
    [ui.sheet, ui.head, ui.root].forEach((n) => sheetRO!.observe(n));
  }
  [snapAuto, wasBusy, snap, sources, trainStates] = [null, false, SNAP_KEY.get(), '', []];
  [listOpen, pickChosen, pickYou, exploring, picked, pickNote, pickFrom] = [false, false, false, false, null, [], ''];
  clearClasses();
  [ui.sheet.dataset.snap, ui.sheet.style.maxHeight] = [snap, ''];
  if (!ui.root.isConnected) {
    document.body.appendChild(ui.root);
    inertBehind(true);
    layer.open();
    document.addEventListener('keydown', onKey);
  }
  document.documentElement.classList.add('stv-open');
  setTitle(opts.title || window.STATION3D?.[opts.key]?.name);
  [ui.sub, ui.you, ui.floors, ui.guide, ui.train, ui.trainLive].forEach((n) => {
    n.textContent = '';
  });
  ui.notice.hidden = ui.train.hidden = true;
  showState('loading');
  requestAnimationFrame(() => {
    if (ui && cur?.opts === opts) focusNoScroll(ui.close);
  });
  const fail = (code: Station3DErrorCode, message: string) => {
    if (id !== seq) return;
    showState('error', message, () => open(opts));
    emit('error', { code, message });
  };
  if (!webgl()) return fail('nowebgl', NO_WEBGL);
  Promise.all([loadCss(), loadStation(opts.key), loadRenderer()])
    .then(async ([, , mod]) => {
      if (id !== seq || !ui) return;
      const model = window.STATION3D![opts.key],
        solid = window.STATION3D_SOLID?.[opts.key];
      setTitle(opts.title || model.name);
      sources = [...new Set([...(model.attribution || []), ...(solid?.attribution || [])])].join(' · ');
      const from = opts.from || null,
        to = opts.to || null,
        platformRef = model.layoutNote && to?.stop ? String(to.stop.ref || '') : undefined;
      const platform =
        platformRef && solid?.labels.find((l) => l.kind === 'platform' && signMatches(l.text, platformRef));
      const walk = model.layoutNote && opts.journeyWalk ? await opts.journeyWalk() : null;
      if (from && to && solid && !model.layoutNote)
        await soon(StationRoute.shape(model, solid, from, to, opts.prefs || {}));
      if (id !== seq || !ui) return;
      const v = await mod.open({
        mount: ui.mount,
        key: opts.key,
        from: from && to ? from : null,
        to: from && to ? to : null,
        prefs: opts.prefs || null,
        platformRef,
        journeyRoute: walk
          ? stationJourneyRoute(model, walk, platform ? model.levels.find((l) => l.z === platform.z)?.id : undefined)
          : null,
        onChange: (c) => {
          const other = c.route !== lastChange.route;
          lastChange = c;
          if (other) floorsRail();
          render();
        },
        onUser: renderYou,
      });
      if (id !== seq) return v.dispose();
      [view, ui.state.hidden] = [v, true];
      floorsRail();
      insets();
      if (!v.route && (from || to)) {
        const ep = (to || from) as { level?: number | null; number?: number; ll?: LngLat; stop?: StationRouteStopRef };
        const lv =
          ep.level ??
          (ep.stop &&
            (model.stops || []).find(
              (x) =>
                String(x.uic) === String(ep.stop!.uic) &&
                (!ep.stop!.ref || platformKey(x.ref) === platformKey(ep.stop!.ref)),
            )?.level) ??
          (ep.number != null &&
            ep.ll &&
            StationRoute.floors(model, [{ xy: StationRoute.toLocal(model, ep.ll), number: ep.number }])[0]);
        if (typeof lv === 'number') v.floor(Math.round(lv));
      }
      if (
        (!model.layoutNote || v.route) &&
        user &&
        (user.at == null || Date.now() - user.at < RECENT_MS) &&
        performance.now() - userAt < 10 * RECENT_MS
      )
        v.setUser(user);
      if (opts.board || opts.alight) startTrains(v, opts, id);
      render();
      setSnap(snap, true);
      insets();
      if (v.route && lastChange.step < 0 && lastChange.focusLevel == null) v.whole();
      if (v.user) renderYou(v.user);
      emit('open', { key: opts.key, route: v.route, focus: null });
    })
    .catch((e: Error) => {
      console.warn(e);
      const reload = reloadNote(e, 'to open the 3D view'),
        msg = String(e?.message || e);
      if (reload) return fail('updated', reload);
      if (/WebGL context/i.test(msg)) return fail('nowebgl', ((canDraw = false), NO_WEBGL));
      const three = /three|import|module|station3d-solid/i.test(msg);
      fail(
        three ? 'three' : 'model',
        three
          ? 'Check your connection, then try again.'
          : "This station's 3D model could not be loaded. Check your connection, then try again.",
      );
    });
}
function close3d() {
  if (!cur && !view) return;
  layer.closed();
  seq++;
  view?.dispose();
  const back = cur?.returnFocus;
  [view, trainStates, cur] = [null, [], null];
  clearClasses();
  ui?.root.remove();
  inertBehind(false);
  document.documentElement.classList.remove('stv-open');
  document.removeEventListener('keydown', onKey);
  emit('close');
  if (back?.isConnected)
    try {
      focusNoScroll(back);
    } catch {}
}
// ---- Floors rail & step guidance
function floorsRail() {
  if (!ui || !view) return;
  const v = view,
    used = new Set((v.route ? v.route.points : []).map((p) => Math.round(p[2])));
  const allBtn = v.route
    ? btnA(
        'stv-floor stv-station',
        'Show the whole station',
        { title: 'The whole station' },
        () => {
          const next = allBtn!.getAttribute('aria-pressed') !== 'true';
          setPressed(allBtn!, next);
          v.showAll(next);
        },
        'All',
      )
    : null;
  if (allBtn) setPressed(allBtn, !v.focused);
  const houses = v.hasBuildings
    ? btnA(
        'stv-floor stv-station',
        'Show the buildings',
        { title: 'Buildings' },
        () => {
          v.showBuildings(!v.buildings);
          setPressed(houses!, v.buildings);
        },
        icon('buildings', 18),
      )
    : null;
  if (houses) setPressed(houses, v.buildings);
  ui.floors.replaceChildren(
    ...v.levels
      .slice()
      .reverse()
      .filter((x) => !v.route || used.has(x.id))
      .map((l) =>
        btnA(
          'stv-floor' + (used.has(l.id) ? ' used' : ''),
          `Level ${levelTag(v.levels, l.id)}${l.name ? ', ' + l.name : ''}`,
          { 'data-l': String(l.id), title: l.name || '' },
          () => (lastChange.focusLevel === l.id ? v.whole() : v.floor(l.id)),
          el('span', 'stv-pb'),
          levelTag(v.levels, l.id),
        ),
      ),
    btn('stv-floor stv-all', v.route ? 'The whole way' : 'The whole station', () => v.whole(), icon('whole', 18)),
    ...(allBtn ? [allBtn] : []),
    ...(houses ? [houses] : []),
  );
  ringFloors(v.user);
}
const syncFloors = () =>
  ui?.floors
    .querySelectorAll<HTMLButtonElement>('.stv-floor:not(.stv-station)')
    .forEach((b) =>
      setPressed(
        b,
        b.classList.contains('stv-all')
          ? lastChange.step < 0 && lastChange.focusLevel == null
          : lastChange.focusLevel === +b.dataset.l!,
      ),
    );
const goStep = (i: number) =>
  view?.route && (i < 0 ? view.whole() : view.step(Math.min(view.route.steps.length - 1, i)));
type StepMarker = ReturnType<typeof StationRoute.markers>[number];
const stepMeta = (s: StationRouteStep, i: number, n: number, m: StepMarker) =>
  [
    `Step ${i + 1} of ${n}`,
    `level ${numberTag(m.number)}` + (m.levelChange ? ` → ${numberTag(m.toNumber)}` : ''),
    s.len ? `${s.len} m` : '',
  ]
    .filter(Boolean)
    .join(' · ');
const stepIcon = (s: StationRouteStep) =>
  el(
    'span',
    'stv-kind stv-k-' + s.kind,
    icon(ICON[s.kind] ? s.kind : 'walk', 20),
    s.dir ? el('span', 'stv-dir', icon(s.dir, 12)) : null,
  );
function render() {
  if (!ui || !view) return;
  const v = view,
    r = v.route,
    { step, focusLevel } = lastChange;
  syncFloors();
  emit('step', { index: step, step: r && step >= 0 ? r.steps[step] : null });
  const notes = [
    r?.notice,
    r?.incomplete && !r.notice ? 'The way there is closed: this route ends as near as it can get.' : '',
  ].filter(Boolean) as string[];
  ui.notice.replaceChildren(...(notes.length ? [icon('alert', 16), el('span', null, notes.join(' '))] : []));
  ui.notice.hidden = !notes.length;
  const g = ui.guide,
    was = document.activeElement as HTMLElement | null;
  const had = !!was && (g.contains(was) || was === document.body),
    fk = was && g.contains(was) ? was.closest<HTMLElement>('[data-k]')?.dataset.k : undefined;
  g.textContent = '';
  try {
    renderGuide(v, r, step, focusLevel, g);
  } finally {
    if (sources) g.append(div('stv-src', sources));
  }
  const want = focusNext || fk;
  focusNext = null;
  if (want && had) focusNoScroll(g.querySelector<HTMLElement>(`[data-k="${CSS.escape(want)}"]`));
  g.setAttribute('aria-live', g.querySelector('.stv-find') ? 'off' : 'polite');
  const busy = !!(lastChange.playing || lastChange.pov);
  if (busy !== wasBusy) {
    wasBusy = busy;
    if (busy && snap !== 'peek' && !snapAuto) {
      snapAuto = snap;
      setSnap('peek', true);
    } else if (!busy && snapAuto) {
      const back = snapAuto;
      snapAuto = null;
      setSnap(back, true);
    }
  }
  ui.root.classList.toggle('stv-busy', busy);
  ui.root.classList.toggle('stv-stepping', !busy && step >= 0);
  insetsSoon();
}
function renderGuide(
  v: SolidView,
  r: StationRouteResult | null,
  step: number,
  focusLevel: number | null,
  g: HTMLElement,
) {
  if (!ui) return;
  if (!r) {
    if (v.model.layoutNote) {
      ui.sub.textContent =
        focusLevel == null ? 'Station layout · Drag to turn, pinch to zoom' : 'Level ' + levelTag(v.levels, focusLevel);
      if (cur?.opts.journeyWalk)
        g.append(div('stv-text', 'No mapped walking path is available for this part of the journey.'));
      return void g.append(div('stv-text', v.model.layoutNote));
    }
    const lv = focusLevel != null ? v.levels.find((l) => l.id === focusLevel) : null;
    ui.sub.textContent = lv ? levelText(v, lv.id, ' · ') : 'Drag to turn, pinch to zoom';
    if (cur?.opts.from && cur.opts.to && !exploring)
      return void g.append(
        div('stv-text', 'No way found inside the station for this walk.'),
        div('stv-meta', 'Its steps are in the journey.'),
      );
    const oneEnd = !!(cur && (cur.opts.from || cur.opts.to)) && !exploring,
      find = cur?.opts.explore ? wayPicker(v) : null;
    if (!find || (oneEnd && lv))
      g.append(div('stv-text', oneEnd && lv ? levelText(v, lv.id) : asWritten(v.model.name)));
    if (find) g.append(find);
    return void g.append(...announcements(v));
  }
  const markers = StationRoute.markers(v.model, r);
  const changes = r.steps.flatMap((s, i) => (markers[i].changes ? [{ ...s, number: markers[i].toNumber }] : []));
  const floors = changes.length
    ? `${changes.length} change${changes.length === 1 ? '' : 's'} of floor`
    : v.model.layoutNote
      ? 'station walk'
      : 'all on one floor';
  ui.sub.textContent = `${Math.round(r.length)} m · ${Math.max(1, Math.round(r.seconds / 60))} min · ${floors}`;
  const n = r.steps.length,
    bar = div('stv-bar');
  const startBtn = () => btnA('stv-btn stv-primary', null, { 'data-k': 'start' }, () => goStep(0), ...onward('Start'));
  const playBtn = (onState: boolean) =>
    btnA(
      'stv-btn stv-icon stv-play',
      onState ? 'Pause the play-through' : 'Play the way through',
      { 'aria-pressed': onState },
      () => (v.playing ? v.pause() : v.play()),
      icon(onState ? 'pause' : 'play', 18),
    );
  const povBtn = (onState: boolean) =>
    btnA(
      'stv-btn stv-icon stv-pov',
      onState ? 'Leave first person' : 'Walk it in first person',
      { 'aria-pressed': onState, hidden: !v.pov || (!onState && !(cur && cur.opts.firstPerson !== false)) },
      () => {
        const next = !v.povOn;
        v.pov(next);
        if (next) v.play();
      },
      icon('eye', 18),
    );
  if (focusLevel != null) {
    g.append(div('stv-text', levelText(v, focusLevel)), div('stv-meta', 'The floors above are lifted away.'));
    bar.append(
      startBtn(),
      btnA(
        'stv-btn',
        null,
        { 'data-k': 'whole' },
        () => {
          focusNext = 'start';
          v.whole();
        },
        'Whole way',
      ),
    );
  } else if (step < 0) {
    const chips = div(
      'stv-chips',
      ...changes.map((s) =>
        el(
          'span',
          'stv-chip stv-k-' + s.kind,
          stepIcon(s),
          `${KIND_NAME[s.kind] || s.kind} ${s.dir === 'down' ? 'down' : 'up'} to ${numberTag(s.number)}`,
        ),
      ),
    );
    const end = endName(r);
    g.append(
      div(
        'stv-text',
        ...(r.same
          ? ['You are already there.']
          : v.model.layoutNote
            ? ['Your walk through ', asWritten(v.model.name)]
            : typeof end === 'string'
              ? [`The way to ${end}`]
              : ['The way to ', end]),
      ),
      chips,
      ...(v.model.layoutNote ? [div('stv-meta', v.model.layoutNote)] : []),
      div('stv-legend', ...LEGEND.map(([c, t]) => el('span', null, el('i', c), t))),
      ...announcements(v),
    );
    bar.append(startBtn(), ...(!r.same ? [playBtn(false), povBtn(false)] : []));
  } else {
    const s = r.steps[step],
      nx = r.steps[step + 1];
    g.append(
      div(
        'stv-step' + (s.warn ? ' warn' : ''),
        stepIcon(s),
        div('stv-step-main', div('stv-text', s.text), div('stv-meta', stepMeta(s, step, n, markers[step]))),
      ),
      ...(nx ? [div('stv-then', 'Then: ', el('span', null, nx.text))] : []),
    );
    if (step < n - 1) doneFor = null;
    else if (doneFor !== r) [doneFor, doneAt] = [r, performance.now()];
    bar.append(
      btn('stv-btn', 'Previous step', () => goStep(step - 1), '‹'),
      step < n - 1
        ? btn('stv-btn stv-primary', null, () => goStep(step + 1), ...onward('Next'))
        : btn(
            'stv-btn stv-primary',
            null,
            () => {
              if (performance.now() - doneAt >= DONE_GRACE_MS) picked ? wayLayer.close() : emit('done', { route: r });
            },
            'Done',
          ),
      ...(step < n - 1 || lastChange.playing ? [playBtn(!!lastChange.playing)] : []),
      ...(!r.same ? [povBtn(!!lastChange.pov)] : []),
    );
    if (lastChange.pov)
      g.append(
        div(
          'stv-pov-note',
          'First person, at true heights. The walls are drawn from the edges of the floors: schematic.',
        ),
      );
  }
  const me = btnA(
    'stv-btn stv-icon stv-me',
    'Follow my position',
    { hidden: !v.user?.visible },
    () => {
      const next = !v.user?.follow;
      v.follow(next);
      if (next) v.locate();
    },
    icon('me', 18),
  );
  setPressed(me, !!v.user?.follow);
  const lb = btnA(
    'stv-btn stv-icon stv-listb',
    listOpen ? 'Hide all steps' : 'All steps',
    { 'aria-expanded': listOpen },
    () => {
      if ((listOpen = !listOpen) && snap !== 'full') setSnap('full');
      render();
    },
    icon('list', 18),
  );
  bar.append(el('span', 'stv-end', me, lb));
  g.append(bar);
  if (
    (picked || (cur?.opts.explore && !v.model.layoutNote && !exploring)) &&
    step < 0 &&
    !lastChange.playing &&
    !lastChange.pov
  ) {
    g.append(
      div(
        'stv-bar-sub',
        btnA(
          'stv-btn',
          null,
          { 'data-k': 'other' },
          () => {
            if (picked) return wayLayer.close();
            [exploring, focusNext] = [true, 'from'];
            v.plan(null, null, prefs());
          },
          'Other way',
        ),
      ),
    );
  }
  if (listOpen)
    g.append(
      el(
        'ol',
        'stv-list',
        ...r.steps.map((s, i) =>
          el(
            'li',
            null,
            btnA(
              'stv-li' + (i === step ? ' on' : '') + (s.warn ? ' warn' : ''),
              null,
              i === step ? { 'aria-current': 'step' } : {},
              () => goStep(i),
              stepIcon(s),
              el('span', null, s.text),
            ),
          ),
        ),
      ),
    );
}
/** What the station announces for the day of the way (works, closed tracks). */
const announcements = (v: SolidView) =>
  StationRoute.closures(v.model, prefs()?.date).notices.map((n) => div('stv-meta', n.text));
function endName(r: StationRouteResult): string | HTMLElement {
  const s = r.toStop,
    to = cur?.opts.to;
  if (s?.mode === 'train' && s.ref)
    return `platform ${s.ref}${r.toSectors?.length ? ', sector ' + r.toSectors.join('–') : ''}`;
  if (cur?.opts.journeyWalk) return 'the end of the station walk';
  if (picked) return picked.name ? asPlace(picked.label) : picked.label;
  if (to?.label) return asWritten(to.label);
  return s ? (s.mode === 'tram' ? 'the tram stop' : s.mode === 'bus' ? 'the bus stop' : 'the stop') : 'the destination';
}
// ---- Find your way (explore mode)
function unpick() {
  if (!picked) return;
  [picked, pickNote, focusNext] = [null, [], 'from'];
  view?.plan(null, null, prefs());
}
function wayPicker(v: SolidView): HTMLElement | null {
  const m = v.model,
    p0 = prefs(),
    closed = StationRoute.closures(m, p0?.date);
  const ents = uniqBy(
    m.entrances.filter((e, i) => e.name && !closed.entrances.includes(i)),
    (e) => e.name,
  );
  const stops = m.stops.filter((s, i) => s.mode === 'train' && s.ref && !closed.stops.includes(i));
  const plats = platformGroups(stops.map((s) => String(s.ref))).map(({ key, indices }) => ({
    ...stops[indices[0]],
    ref: key,
  }));
  const youStart = (): { end: StationRouteEndpoint; xy: XY } | null => {
    const u = view?.user;
    if (!u?.visible || u.outside || u.x == null || u.y == null) return null;
    const lv =
      u.level ?? (u.levelProbs ? +(Object.entries(u.levelProbs).sort((a, b) => b[1] - a[1])[0]?.[0] ?? NaN) : null);
    return { end: { xy: [u.x, u.y], level: lv != null && !Number.isNaN(lv) ? lv : null }, xy: [u.x, u.y] };
  };
  const you = youStart();
  pickYou = !!you;
  const froms: [string, string, () => { end: StationRouteEndpoint; xy: XY } | null][] = [
    ...(you ? [['you', 'Where you are', youStart] as [string, string, typeof youStart]] : []),
    ...ents.map((e): [string, string, () => { end: StationRouteEndpoint; xy: XY }] => [
      'e:' + e.name,
      e.name,
      () => ({ end: { entrance: e.name }, xy: e.xy }),
    ]),
    ...plats.map((s): [string, string, () => { end: StationRouteEndpoint; xy: XY }] => [
      `p:${s.uic}:${s.ref}`,
      'Platform ' + s.ref,
      () => ({ end: { stop: { uic: s.uic, ref: s.ref } }, xy: s.xy }),
    ]),
  ];
  if (!froms.length) return null;
  if (!pickChosen && you) pickFrom = 'you';
  if (!froms.some((f) => f[0] === pickFrom)) pickFrom = froms[0][0];
  const from = froms.find((f) => f[0] === pickFrom)!,
    fromName = from[0].startsWith('e:'),
    said = (s: string, name: boolean) => (name ? asPlace(s) : s);
  const go = (to: StationRouteEndpoint | ((xy: XY) => StationRouteEndpoint), label: string, name = false) => {
    const start = from[2]();
    if (!view || !start) return render();
    picked = { label, name };
    if (!v.plan(start.end, typeof to === 'function' ? to(start.xy) : to, p0)) {
      picked = null;
      pickNote =
        fromName || name
          ? ['No way found from ', said(from[1], fromName), ' to ', said(label, name), '.']
          : [`No way found from ${from[0] === 'you' ? 'where you are' : from[1]} to ${label}.`];
      return render();
    }
    [pickNote, focusNext] = [[], 'start'];
    wayLayer.open();
    render();
  };
  const sel = Object.assign(
    elA(
      'select',
      'stv-from',
      { 'aria-label': 'From', 'data-k': 'from' },
      ...froms.map(([k, name]) => fromOption(k, name)),
    ),
    { value: pickFrom },
  );
  sel.addEventListener('change', () => {
    [pickFrom, pickChosen, pickNote] = [sel.value, true, []];
    render();
  });
  const box = div(
    'stv-find',
    el('h3', 'stv-find-h', 'Find your way'),
    el('label', 'stv-from-row', el('span', 'stv-from-l', 'From'), sel),
    pickNote.length ? el('p', 'stv-find-note', ...pickNote) : null,
  );
  const group = (title: string, chips: HTMLElement[], cls = '') => {
    if (chips.length) box.append(div('stv-find-g', title), div('stv-tiles' + cls, ...chips));
  };
  const tile = (
    k: string,
    text: (Node | string)[],
    label: string,
    aria: string | null,
    to: StationRouteEndpoint | ((xy: XY) => StationRouteEndpoint),
    name = false,
  ) => btnA('stv-tile', aria, { 'data-k': k }, () => go(to, label, name), ...text);
  group(
    'Platforms',
    plats
      .filter((s) => from[0] !== `p:${s.uic}:${s.ref}`)
      .map((s) =>
        tile(`p:${s.uic}:${s.ref}`, [String(s.ref)], 'platform ' + s.ref, 'Platform ' + s.ref, {
          stop: { uic: s.uic, ref: s.ref },
        }),
      ),
    ' stv-plat',
  );
  const poles = new Map<string, StationStop[]>(),
    poleKey = (s: StationStop) => `${s.mode}|${s.ref || ''}|${s.name}`;
  for (const [i, s] of m.stops.entries())
    if (s.mode !== 'train' && !closed.stops.includes(i)) poles.set(poleKey(s), [...(poles.get(poleKey(s)) || []), s]);
  const others = [...poles.values()].map((g) => g[0]),
    word = (s: StationStop) => (MODE_WORD[s.mode] || 'Stop') + (s.ref ? ' ' + s.ref : '');
  group(
    'Trams and buses',
    others
      .sort((a, b) => byText(word(a), word(b)) || byText(a.name, b.name))
      .map((s) => {
        const k = poleKey(s),
          text = stopTile(s, others.filter((o) => word(o) === word(s)).length > 1);
        return tile('s:' + k, text, 'the ' + (MODE_WORD[s.mode] || 'stop').toLowerCase() + ' stop', null, (xy: XY) => {
          const near = nearestOf(poles.get(k)!, (p) => p.at || p.xy, xy);
          return near.at ? { xy: near.at, level: near.level } : { stop: { uic: near.uic, ref: near.ref || '' } };
        });
      }),
  );
  group(
    'In the station',
    [...new Set(m.pois.map((p) => p.kind))]
      .filter((k) => POI_NAME[k])
      .map((k) =>
        tile('i:' + k, [POI_NAME[k]], POI_LABEL[k] || POI_NAME[k], 'The nearest: ' + POI_NAME[k], (xy: XY) =>
          ((near) => ({ xy: near.xy, level: near.level }))(
            nearestOf(
              m.pois.filter((p) => p.kind === k),
              (p) => p.xy,
              xy,
            ),
          ),
        ),
      ),
  );
  group(
    'Ways out',
    ents
      .filter((e) => from[0] !== 'e:' + e.name)
      .map((e) =>
        tile(
          'e:' + e.name,
          [el('span', 'stv-sr', 'Way out: '), asPlace(e.name)],
          e.name,
          null,
          { entrance: e.name },
          true,
        ),
      ),
  );
  return box;
}
// ---- Vehicles & coach planning
const planCtx = (): CoachPlanContext => ({
  engine: KANTE,
  cls: classNow,
  prefs: prefs(),
  loadModel: (key) => (view?.model.key === key ? Promise.resolve(view.model) : Station3D.loadData(key)),
  router: () => StationRoute,
});
const vehicleTitle = (t: Station3DTrain) =>
  `${t.mode === 'tram' ? 'Tram' : t.mode === 'bus' ? 'Bus' : ''} ${t.line || t.category}`.trim();
const isStale = (id: number, v: SolidView, st: TrainState, ask?: number) =>
  id !== seq || view !== v || !trainStates.includes(st) || (ask != null && ask !== classSeq);
function startTrains(v: SolidView, opts: Station3DOpenOptions, id: number) {
  [classNow, aimedKey] = [CLASS_KEY.get(), ''];
  classSeq++;
  // (the nearest door is looked for where the walk comes to the platform, not where the train's middle is: that is further along, past doors)
  const spot = !!opts.to?.stop && !!opts.to.spot,
    way = spot
      ? StationRoute.route(v.model, opts.from!, { ...opts.to!, spot: false } as Station3DEndpoint, prefs())
      : v.route;
  arrivalAt = way?.points.length ? [way.points.at(-1)![0], way.points.at(-1)![1]] : null;
  trainStates = [opts.alight, opts.board]
    .filter((t): t is Station3DTrain => !!t)
    .map((train) => ({
      train,
      shown: null,
      layout: null,
      target: [],
      plan: null,
      planned: train.mode !== 'train',
      hidden: false,
    }));
  const al = trainStates.find((x) => x.train.role === 'alight'),
    bo = trainStates.find((x) => x.train.role === 'board'),
    pk = StationRoute.platformKey;
  if (
    al &&
    bo &&
    al.train.mode === bo.train.mode &&
    (al.train.mode === 'train'
      ? !!al.train.alight.key &&
        al.train.alight.key === bo.train.board.key &&
        !!al.train.alight.ref &&
        pk(al.train.alight.ref) === pk(bo.train.board.ref)
      : al.train.alight.uic === bo.train.board.uic && pk(al.train.alight.ref) === pk(bo.train.board.ref))
  )
    trainStates[0].hidden = true;
  for (const st of trainStates) draw(v, st);
  overviewAgain(v);
  renderTrain();
  for (const st of trainStates)
    if (st.train.mode === 'train') {
      loadTrain(st.train, KANTE).then((shown) => {
        if (isStale(id, v, st)) return;
        st.shown = shown;
        if (!nearestDoor(v, st, id)) applyTrains();
      });
      choose(v, st, id);
    }
}
function nearestDoor(v: SolidView, st: TrainState, id: number): boolean {
  const t = st.train,
    p = st.plan;
  if (t.mode !== 'train' || t.role !== 'board' || !st.shown || !st.planned || (p?.board?.door && !p.nearest))
    return false;
  const ask = classSeq;
  planNearestDoor(t, planCtx(), st.shown.sectors, arrivalAt, st.shown.coaches, p ? p.missing : null).then((np) => {
    if (isStale(id, v, st, ask)) return;
    if (np) [st.nearestWhy, st.plan] = [p ? p.missing : null, np];
    applyTrains();
  });
  return true;
}
function choose(v: SolidView, st: TrainState, id: number) {
  const ask = classSeq;
  planCoach(st.train, planCtx()).then((plan) => {
    if (isStale(id, v, st, ask)) return;
    [st.plan, st.planned, st.nearestWhy] = [plan, true, undefined];
    if (!nearestDoor(v, st, id)) applyTrains();
  });
}
function draw(v: SolidView, st: TrainState) {
  const t = st.train,
    end = endOf(t),
    s = st.shown,
    p = st.plan,
    mine = roleEnd(p, t.role),
    door = mine?.door,
    lay = p?.nearest ? p.lay : null;
  st.target = mine ? [mine.idx] : [];
  st.layout = v.setTrain({
    role: t.role,
    kind: t.mode === 'train' ? 'train' : t.mode === 'tram' ? 'tram' : 'bus',
    ref: t.ref,
    coaches: lay ? null : s?.coaches || null,
    sectors: lay ? lay.sectors : s ? s.sectors : sectorList(t.sectors),
    around: lay ? lay.around : null,
    maxLen: lay ? lay.maxLen : undefined,
    nearest: !!p?.nearest,
    target: st.target,
    sector: door?.sector || null,
    crowd: s?.crowd || null,
    cls: classNow,
    door: door ? { xy: door.xy, inside: door.inside } : null,
    pose: t.mode === 'train' ? null : { uic: end.uic, ref: end.ref, ll: end.ll, heading: end.heading },
    title: vehicleTitle(t),
    heading: end.heading,
  });
  if (st.hidden) v.clearTrain(t.role);
}
function applyTrains() {
  const v = view;
  if (!v || !cur) return;
  for (const st of trainStates) draw(v, st);
  const at = (role: 'board' | 'alight') => {
    const st = trainStates.find((x) => x.train.role === role),
      door = roleEnd(st?.plan ?? null, role)?.door;
    return st && door ? { stop: { uic: st.train.uic, ref: st.train.ref, at: door.xy, sector: door.sector } } : null;
  };
  const toDoor = at('board'),
    fromDoor = at('alight'),
    key = toDoor || fromDoor ? JSON.stringify([fromDoor, toDoor]) : '',
    { from, to } = cur.opts;
  if (key !== aimedKey && from && to) {
    aimedKey = key;
    const aim = (e: Station3DEndpoint, d: { stop: StationRouteStopRef } | null) =>
      d ? ({ ...(e as object), ...d } as StationRouteEndpoint) : e;
    const busy = lastChange.step >= 0 || lastChange.focusLevel != null || lastChange.pov || lastChange.playing;
    (busy ? v.reaim : v.plan).call(v, aim(from, fromDoor), aim(to, toDoor), prefs());
    floorsRail();
    syncFloors();
    if (!busy) overviewAgain(v);
  } else overviewAgain(v);
  renderTrain();
}
const overviewAgain = (v: SolidView) => {
  if (trainStates.some((s) => s.layout?.cars.length) && v.route && lastChange.step < 0 && lastChange.focusLevel == null)
    v.whole();
};
const coachName = (c: TrainCoach) =>
  COACH_KIND[c.kind] || (c.cls === 12 ? '1st and 2nd class' : c.cls === 1 ? '1st class' : '2nd class');
const classSwitch = () =>
  elA(
    'div',
    'stv-seg',
    { role: 'group', 'aria-label': 'Your class' },
    ...([1, 2] as const).map((c) =>
      btnA(
        'stv-seg-b' + (classNow === c ? ' on' : ''),
        c === 1 ? '1st class' : '2nd class',
        { 'aria-pressed': classNow === c, 'data-c': String(c) },
        () => {
          if (classNow === c || !view) return;
          classNow = c;
          CLASS_KEY.set(c);
          classSeq++;
          for (const st of trainStates)
            if (st.train.mode === 'train') {
              st.planned = false;
              choose(view, st, seq);
            }
          renderTrain();
          focusNoScroll(ui?.train.querySelector<HTMLButtonElement>(`.stv-seg-b[data-c="${c}"]`));
        },
        c === 1 ? '1st' : '2nd',
      ),
    ),
  );
function renderTrain() {
  if (!ui) return;
  const firstTrain = trainStates.findIndex((x) => x.train.mode === 'train'),
    cards = trainStates.map((st, i) => trainCard(st, i === firstTrain));
  ui.train.hidden = !cards.length;
  ui.train.replaceChildren(...cards.map((c) => c.el));
  const said = cards.flatMap((c, i) => (i ? [' ', ...c.said] : c.said));
  if (ui.trainLive.textContent !== said.map((x) => (typeof x === 'string' ? x : x.textContent)).join(''))
    ui.trainLive.replaceChildren(...said);
}
function coachStrip(cars: TrainCar[], target: number[], L: TrainLayout | null, board: boolean) {
  const tg = new Set(target);
  const secOf = (s0: number, s1: number) =>
    L?.sectors.find((q) => (s0 + s1) / 2 >= Math.min(q.s0, q.s1) && (s0 + s1) / 2 <= Math.max(q.s0, q.s1))?.name || '';
  let lastSec = '';
  return elA(
    'div',
    'stv-cars',
    { role: 'list' },
    ...cars.map((car, idx) => {
      const c = car.coach,
        onCar = tg.has(car.idx),
        sec = c?.sectors.length ? c.sectors[0] : secOf(car.s0, car.s1);
      const kids: Kid[] = [
        c?.kind === 'coach'
          ? c.cls === 12
            ? '1|2'
            : String(c.cls)
          : c?.kind === 'restaurant'
            ? icon('food', 13)
            : null,
        c && !c.closed
          ? c.wheelchair
            ? icon('wheelchair', 11)
            : c.bike
              ? icon('bike', 11)
              : c.family
                ? icon('family', 11)
                : null
          : null,
      ];
      const cls = [
        'stv-car',
        c ? `k-${c.kind}${c.cls ? ' c' + c.cls : ''}${c.closed ? ' closed' : ''}` : 'k-unknown',
        onCar && 'on',
        idx === 0 && 'end-l',
        idx === cars.length - 1 && 'end-r',
      ]
        .filter(Boolean)
        .join(' ');
      const said: Kid[] = c
        ? [
            coachName(c),
            c.number ? 'coach ' + c.number : null,
            c.closed && 'closed',
            c.declassed && !c.closed && 'open to all classes today',
            c.wheelchair && 'wheelchair spaces',
            c.bike && 'bikes',
            c.family && 'family zone',
            c.goesTo && el('span', null, 'goes to ', asWritten(c.goesTo)),
            c.sectors.length > 0 && 'sector ' + c.sectors.join(' and '),
            onCar && (board ? 'get on here' : 'you arrive in this coach'),
          ]
        : ['Coach', sec && 'sector ' + sec];
      const drawn = [
        elA('span', cls, { 'aria-hidden': 'true' }, ...kids),
        elA('small', 'stv-car-sec', { 'aria-hidden': 'true' }, sec !== lastSec ? sec : ''),
      ];
      lastSec = sec;
      return elA(
        'span',
        'stv-car-w',
        { role: 'listitem' },
        ...drawn,
        el('span', 'stv-sr', ...said.filter((x): x is Node | string => !!x).flatMap((x, n) => (n ? [', ', x] : [x]))),
      );
    }),
  );
}
function trainCard(st: TrainState, withClass: boolean): { el: HTMLElement; said: (Node | string)[] } {
  const t = st.train,
    s = st.shown,
    L = st.layout,
    p = st.plan,
    end = endOf(t),
    board = t.role === 'board';
  const when = t.dep != null && board ? swissHm((t.dep + (t.delayS || 0)) * 1000) : '';
  const where = t.mode === 'train' ? `platform ${t.ref}` : t.ref ? `stop ${t.ref}` : asWritten(end.name);
  const card = div(
    'stv-vehicle' + (board ? '' : ' alight'),
    div(
      'stv-train-head',
      el('span', 'stv-kind stv-k-train', icon(t.mode === 'bus' ? 'bus' : t.mode === 'tram' ? 'tram' : 'train', 18)),
      div(
        'stv-train-name',
        el(
          'b',
          null,
          `${board ? '' : 'Arriving: '}${t.mode === 'train' ? (t.line || t.category) + (t.number ? ' · ' + t.number : '') : vehicleTitle(t)}`,
        ),
        el(
          'small',
          null,
          ...(t.headsign ? ['to ', asWritten(t.headsign), ' · '] : []),
          where,
          when ? ' · ' + when : '',
        ),
      ),
      withClass ? classSwitch() : null,
    ),
  );
  if (trainStates.length > 1 && trainStates.some((x) => x.hidden)) {
    const other = board ? 'the train you arrive in' : 'the one you take',
      noun = t.mode === 'train' ? 'track' : 'stop';
    card.append(
      div(
        'stv-berth',
        el(
          'span',
          null,
          st.hidden ? `Same ${noun} as ${other}: not drawn now.` : `Shown here; ${other} uses the same ${noun}.`,
        ),
        st.hidden
          ? btn(
              'stv-btn stv-berth-b',
              `Show ${board ? 'the vehicle you take' : 'the vehicle you arrive in'} here`,
              () => {
                for (const x of trainStates) x.hidden = x !== st;
                applyTrains();
              },
              'Show it',
            )
          : null,
      ),
    );
  }
  if (t.mode !== 'train') {
    const msg = !developerMode()
      ? L?.cars.length
        ? 'Approximate stopping position.'
        : 'Stopping position unavailable.'
      : L?.cars.length
        ? `A typical ${t.mode} is drawn at its stop: its shape and the exact place it stops are approximate.`
        : `Where the ${t.mode} stops is not known here (no direction of travel, or the stop is not in this station’s model).`;
    card.append(div('stv-train-text', msg));
    return { el: card, said: [msg] };
  }
  const baseCars = L && !L.approx ? L.cars.slice() : [],
    unplaced = !baseCars.length && !!s?.coaches;
  const cars: TrainCar[] = unplaced
    ? s!.coaches!.map((coach, idx) => ({ coach, idx, s0: 0, s1: 0, a: [0, 0], b: [0, 0], noseA: false, noseB: false }))
    : baseCars;
  const names = L ? L.sectors.map((x) => x.name) : [];
  if (names.length > 1 && names[0] > names.at(-1)!) cars.reverse();
  if (cars.length) card.append(coachStrip(cars, st.target, L, board));
  const lines: (Node | string)[] = [],
    mine = roleEnd(p, t.role),
    coach = mine && s?.coaches ? s.coaches[mine.idx] : null,
    k = classNow === 1 ? '1st' : '2nd';
  const whyParts = (code: string | null | undefined, near: boolean): (Node | string)[] => {
    const lead = near ? ': the way leads to its nearest open coach' : '',
      parts = [...new Set((s?.coaches || []).map((c) => c.goesTo).filter(Boolean))];
    const map: Record<string, (Node | string)[]> = {
      class: [`No open ${k} class coach is listed for this train${lead}.`],
      wheelchair: [
        `No ${k} class coach with wheelchair spaces is listed for this train${near ? `${lead};` : ':'} ask the staff on the platform.`,
      ],
      unreachable: [`None of its ${k} class coaches can be walked to from here${lead}.`],
      unmatched: [`None of its ${k} class coaches is listed both here and at `, asWritten(t.alight.name), '.'],
      portion: t.section
        ? ['Check the coach displays.']
        : [
            'The train splits on the way',
            ...(!near ? [' (to ', asWritten(parts.join(' and ')), ')'] : []),
            ' and its data does not say which part stops at ',
            asWritten(t.alight.name),
            ': check the signs on the platform.',
          ],
    };
    return (code && map[code]) || [];
  };
  if (!s || !st.planned) lines.push('Looking up the order of the coaches…');
  else if (p?.nearest && mine && board) {
    lines.push(
      el('b', null, `Get on at the nearest door${mine.door?.sector ? ' · sector ' + mine.door.sector : ''}`),
      mine.seconds != null ? ` (${mins(mine.seconds)} on foot).` : '.',
    );
    const also =
        p.nearest === 'arrival' ? ' Where on the platform it stops isn’t known either: check the display.' : '',
      wp = whyParts(st.nearestWhy, true);
    const band =
      k === '1st'
        ? 'First class coaches have a yellow band and a 1 by the doors.'
        : 'Second class coaches have a 2 by the doors.';
    if (wp.length) lines.push(' ', ...wp, ...(also ? [also] : []));
    else
      lines.push(
        ` Where its ${k} class coaches are isn’t published for this train, so the way leads to its nearest door. ${band}${also}`,
      );
  } else if (coach && mine) {
    const sector = mine.door?.sector
      ? `sector ${mine.door.sector}`
      : coach.sectors.length
        ? `sector ${coach.sectors.join('–')}`
        : '';
    const name = coach.number ? `coach ${coach.number}` : 'this coach';
    if (board) {
      lines.push(
        el('b', null, `Get on ${name}${sector ? ' · ' + sector : ''}`),
        `: ${k} class${p!.board && coach.wheelchair && cur?.opts.prefs?.wheelchair ? ', with wheelchair spaces' : ''}.`,
      );
      const toDoor = p!.board?.seconds != null ? `${mins(p!.board.seconds)} to its door here` : '';
      const fromIt = p!.alight?.seconds != null ? `${mins(p!.alight.seconds)} from it at ` : '';
      if (toDoor || fromIt)
        lines.push(
          ` The shortest walk: ${[toDoor, fromIt].filter(Boolean).join(' and ')}`,
          fromIt ? asWritten(t.alight.name) : '',
          '.',
        );
      if (coach.goesTo) lines.push(' The train splits on the way: this coach goes to ', asWritten(coach.goesTo), '.');
    } else
      lines.push(
        el('b', null, `You arrive in ${name}${sector ? ' · ' + sector : ''}`),
        ', the coach suggested where you got on' +
          (p!.alight?.seconds != null ? `: ${mins(p!.alight.seconds)} from its door to where you go next.` : '.'),
      );
  } else if (p?.missing && board) {
    const wp = whyParts(p.missing, false);
    lines.push(
      el('b', null, 'No coach to suggest'),
      '. ',
      ...(wp.length ? wp : ['There is no way here to the doors of its coaches.']),
      ' The way leads to the platform.',
    );
  } else if (unplaced)
    lines.push(
      developerMode()
        ? 'This station’s model does not have the sectors of this platform, so the coaches cannot be shown where they stop.'
        : 'Coach positions unavailable for this platform.',
    );
  else if (s.sectors.length) {
    const r = s.sectors.length > 1 ? `sectors ${s.sectors[0]}–${s.sectors.at(-1)}` : `sector ${s.sectors[0]}`;
    const fb =
      !board && s.coaches
        ? 'Which coach you are in is known only for a ride on one train from where you got on.'
        : 'No order of its coaches is published for this train.';
    lines.push(
      el('b', null, `${board ? 'Stops' : 'Arrives'} in ${r}`),
      '. ' + ((s.missing && SECTOR_MISSING_WHY[s.missing]) || fb),
    );
  } else if (!cars.length) lines.push('Where on the platform it stops is not known.');
  if (board && t.section && !coach) lines.unshift(el('b', null, 'Board the section for ', asWritten(t.section)), '. ');
  if (lines.length)
    card.append(
      div('stv-train-sum', typeof lines[0] === 'string' ? lines[0] : lines[0].cloneNode(true)),
      div('stv-train-text', ...lines),
    );
  if (s?.crowd)
    card.append(
      div(
        'stv-train-crowd',
        ...(
          [
            [1, s.crowd.first],
            [2, s.crowd.second],
          ] as const
        )
          .filter(([, v]) => !!v)
          .map(([kk, v]) =>
            el(
              'span',
              'stv-crowd-item' + (kk === classNow ? ' mine' : ''),
              Object.assign(
                elA('i', 'stv-crowd stv-crowd-' + v!, { 'aria-hidden': 'true' }, el('s'), el('s'), el('s')),
                { title: CROWD_TEXT[v!] },
              ),
              `${kk === 1 ? '1st' : '2nd'}: ${CROWD_TEXT[v!]}`,
            ),
          ),
        el('small', null, board ? 'expected from here, for the whole train' : 'expected on this ride'),
      ),
    );
  card.append(
    div(
      'stv-train-src',
      [
        s?.coaches ? 'Coaches: Train Formation Service, opentransportdata.swiss' : 'Sectors: timetable',
        s?.crowd && 'occupancy forecast: opentransportdata.swiss',
      ]
        .filter(Boolean)
        .join(' · '),
    ),
  );
  return { el: card, said: lines.map((x) => (typeof x === 'string' ? x : x.cloneNode(true))) };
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
  if (!!(u?.visible && !u.outside && u.x != null && u.y != null) !== pickYou && ui.guide.querySelector('.stv-find'))
    render();
  const me = ui.guide.querySelector<HTMLButtonElement>('.stv-me');
  if (me) setPressed(Object.assign(me, { hidden: !u?.visible }), !!u?.follow);
  ringFloors(u);
  const t = ui.you;
  t.className = 'stv-you';
  if (!u || (!u.visible && !u.outside)) return void (t.textContent = '');
  if (u.outside)
    return void ([t.className, t.textContent] = [
      'stv-you off',
      `You’re about ${u.far! > 1500 ? (u.far! / 1000).toFixed(1) + ' km' : Math.round(u.far! / 50) * 50 + ' m'} from this station.`,
    ]);
  const acc = `±${Math.round(u.acc || 0)} m`,
    top = Object.entries((u.visible && u.levelProbs) || {})
      .sort((a, b) => b[1] - a[1])
      .slice(0, 2)
      .filter(([, p]) => p >= 0.05);
  if (u.level == null)
    [t.className, t.textContent] = [
      'stv-you unsure',
      top.length > 1
        ? `Floor unsure: ${top.map(([id, p]) => `${levelTag(view!.levels, +id)} ${Math.round(p * 100)} %`).join(' or ')} · ${acc}`
        : `Floor unknown · ${acc}`,
    ];
  else if (u.levelProb != null && u.levelProb <= 0.6)
    [t.className, t.textContent] = [
      'stv-you unsure',
      `Probably level ${levelTag(view.levels, u.level)} (${Math.round(u.levelProb * 100)} %) · ${acc}`,
    ];
  else
    t.textContent = `You: level ${levelTag(view.levels, u.level)} · ${acc}${u.mode === 'route' ? ' · on the way' : ''}`;
}
export const StationView = {
  has,
  ready,
  open,
  close: (): void => close3d(),
  isOpen: (): boolean => !!cur,
  setUser(u: Station3DUser | null | undefined): void {
    [user, userAt] = [u || null, performance.now()];
    if (view && (!view.model.layoutNote || view.route)) view.setUser(user);
  },
  on: on as <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void) => () => void,
  off: off as <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void) => void,
  preload: (key: string): Promise<boolean> =>
    Promise.all([loadCss(), loadStation(key), loadRenderer()]).then(
      () => true,
      () => false,
    ),
  _view: (): SolidView | null => view,
};
