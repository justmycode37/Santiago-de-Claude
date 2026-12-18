import { developerMode } from './dom.ts';
// The 3D view of a station inside the app: the continuous model of station3d-solid.ts (one building at true heights,
// with the route as a tube and the floors above it cut open) in an overlay over the map, with the walk step by step.
// Loaded the first time a station is opened (the stand-in Station3D in station3d.ts sends its open() here), together
// with the station's model (stations3d/<key>.js), its continuous companion (stations3d/<key>.solid.js), the router
// (station-route.ts), station-view.css and three.js (the import map in index.html). docs/station3d-solid.md
//
//   StationView.open({ key, from, to, prefs, title, returnFocus })   as Station3D.open
//   StationView.close() · isOpen() · setUser(u) · on(name, fn) / off · preload(key) · has(key) after ready()
//
// Events as Station3D's (Station3DEventMap in station3d.ts): 'opening', 'open', 'close', 'step', 'done', 'error'.
// indoornav.ts hears them through the stand-in, and feeds the position back with setUser (with the floor
// probabilities of the indoor filter).
/** The renderer (station3d-solid.ts) as this view uses it: a renderer with the indoor position also has the optional parts. */
interface SolidUserState {
  visible: boolean; outside?: boolean; far?: number; x?: number; y?: number;
  /** null: no floor observed (GPS alone, or the filter not sure enough to say one). */
  level?: number | null; levelProb?: number | null; levelProbs?: Record<string, number> | null; sure?: boolean;
  acc?: number; mode?: 'route' | 'free'; step?: number; offRouteSec?: number; follow: boolean;
}
interface SolidChange { route: StationRouteResult | null; step: number; focusLevel: number | null; playing?: boolean; pov?: boolean }
interface SolidLevel { id: number; z: number; name: string }
interface SolidView {
  model: StationModel;
  levels: SolidLevel[];
  readonly route: StationRouteResult | null;
  /** Only a renderer with the indoor position has these. */
  readonly user?: SolidUserState;
  readonly stretch: number;
  plan(from: StationRouteEndpoint | null, to: StationRouteEndpoint | null, prefs?: StationRoutePrefs | null): StationRouteResult | null;
  /** As plan, keeping the step you are at, first person and the play-through. */
  reaim?(from: StationRouteEndpoint | null, to: StationRouteEndpoint | null, prefs?: StationRoutePrefs | null): StationRouteResult | null;
  step(i: number): void;
  whole(): void;
  floor(id: number | null): void;
  next(): void;
  prev(): void;
  setStretch(s: number): void;
  /** px of the canvas the overlay covers at the top and the bottom (the camera centres on the rest). */
  setInsets?(o: { top?: number; bottom?: number }): void;
  /** true: the whole station; false: only the part the route uses (the default). */
  showAll?(on: boolean): void;
  /** Only the part of the station the route uses is drawn (false: the whole station). */
  readonly focused?: boolean;
  setUser?(u: (Station3DUser & { levelProbs?: Record<string, number>; levelProb?: number }) | null): void;
  /** The train at the platform (station3d-solid.ts). */
  setTrain?(t: SolidTrainInput): TrainLayout | null;
  clearTrain?(role?: SolidTrainInput['role']): void;
  follow?(on: boolean): void;
  locate?(): void;
  /** The play-through (a walker going the way, the camera behind it). */
  play?(): void;
  pause?(): void;
  readonly playing?: boolean;
  /** First person: the play-through at eye height. */
  pov?(on: boolean): void;
  readonly povOn?: boolean;
  reset(): void;
  dispose(): void;
  _debug(): Record<string, unknown>;
}
interface SolidOpenOptions {
  mount: HTMLElement; key: string;
  from?: StationRouteEndpoint | null; to?: StationRouteEndpoint | null; prefs?: StationRoutePrefs | null;
  /** Names for the two ends of the route, where the router has none ("Platform 7" it knows). */
  fromLabel?: string; toLabel?: string; platformRef?: string; journeyRoute?: StationRouteResult | null;
  onChange?(c: SolidChange): void;
  onUser?(u: SolidUserState): void;
}
interface SolidModule { open(o: SolidOpenOptions): Promise<SolidView> }

import { StationRoute, type StationRouteEndpoint, type StationRouteResult, type StationRouteStep, type StationRouteStopRef, type StationRoutePrefs } from './station-route.ts';
import { load, reloadNote } from './lazy.ts';
import { Station3D, type Station3DEndpoint, type Station3DErrorCode, type Station3DEventMap, type Station3DOpenOptions, type Station3DUser } from './station3d.ts';
import type { SolidTrainInput } from './station3d-solid.ts';
import type { TrainCar, TrainLayout } from './train-layout.ts';
import { endOf, loadTrain, sectorList, type Station3DTrain, type TrainCoach, type TrainCrowd, type TrainShown } from './train-formation.ts';
import { planCoach, planNearestDoor, type CoachPlan, type CoachPlanContext } from './coach-plan.ts';
import { ready, has as hasSolid, loadScript, loadSolid } from './station-solid-data.ts';
import { isRailLayout, loadRailLayout } from './station-layout.ts';
import { stationJourneyRoute } from './station-journey-route.ts';
import { KANTE } from './engine.ts';
import { LAYERS } from './layers.ts';
import { defineKey } from './store.ts';
import { swissHm } from './swiss-time.ts';
import { placeWords } from './place-words.ts';
const RECENT_MS = 60e3;   // a remembered GPS fix older than this is not shown when the view opens

// ------------------------------------------------------------------ loading
let cssP: Promise<void> | null = null;
function loadCss(): Promise<void> {
  if (!cssP) cssP = new Promise<void>((resolve, reject) => {
    const l = document.createElement('link');
    l.rel = 'stylesheet';
    l.href = 'station-view.css';
    l.onload = () => resolve();
    l.onerror = () => { cssP = null; l.remove(); reject(new Error('Could not load station-view.css')); };
    document.head.appendChild(l);
  });
  return cssP;
}
const has = (key: string) => isRailLayout(key) ? !!window.STATION_LAYOUT_IDS?.includes(key.slice(5)) : hasSolid(key);
let rendererP: Promise<SolidModule> | null = null;
function loadRenderer(): Promise<SolidModule> {
  // three.js and its addons through the import map in index.html (the renderer imports 'three')
  if (!rendererP) rendererP = (load(import.meta.url, () => import('./station3d-solid.ts')) as Promise<SolidModule>)
    .catch((e) => { rendererP = null; throw e; });
  return rendererP;
}
function loadStation(key: string): Promise<void> {
  if (isRailLayout(key)) return loadRailLayout(key);
  const need: Promise<unknown>[] = [loadSolid(key)];
  if (!(window.STATION3D && window.STATION3D[key])) need.push(loadScript('stations3d/' + key + '.js'));
  return Promise.all(need).then(() => {
    if (!(window.STATION3D && window.STATION3D[key]) || !(window.STATION3D_SOLID && window.STATION3D_SOLID[key])) throw new Error('No 3D model for ' + key);
  });
}
// asked once it is yes (a no is asked again: a browser can refuse a context while it has too many); the context made to
// ask is let go at once, not left for the garbage collector (browsers cap live contexts, iOS Safari drops the oldest)
let canDraw = false;
function webgl(): boolean {
  if (canDraw) return true;
  try {
    const c = document.createElement('canvas'), gl = c.getContext('webgl2') || c.getContext('webgl');
    if (gl) gl.getExtension('WEBGL_lose_context')?.loseContext();
    return canDraw = !!gl;
  } catch (e) { return false; }
}

// ------------------------------------------------------------------ events
type Fn = (d: unknown) => void;
const listeners = new Map<string, Set<Fn>>();
function on(name: string, fn: Fn) {
  if (!listeners.has(name)) listeners.set(name, new Set());
  listeners.get(name)!.add(fn);
  return () => off(name, fn);
}
function off(name: string, fn: Fn) { const s = listeners.get(name); if (s) s.delete(fn); }
function emit(name: string, detail?: unknown) {
  for (const fn of [...(listeners.get(name) || [])]) { try { fn(detail); } catch (e) { console.error(e); } }
}

// ------------------------------------------------------------------ small DOM helpers
function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, ...kids: (Node | string | null | false | undefined)[]): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  for (const k of kids) if (k != null && k !== false) e.append(k);
  return e;
}
function btn(cls: string, label: string | null, onClick: (e: MouseEvent) => void, ...kids: (Node | string | null)[]) {
  const b = el('button', cls, ...kids);
  b.type = 'button';
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
}
/** A name as written on the signs (a station, a stop, an entrance, where a train goes): never sent to the page's
 *  translation (translate.ts), so in no aria-label either. */
function asWritten(name: string) {
  const e = el('span', null, name);
  e.translate = false;
  return e;
}
/** A way out's or a place's name: its names as written, our words in it ("(south underpass)") translated (placeWords()). */
function asPlace(text: string) {
  return el('span', null, ...placeWords(text).map((p) => (typeof p === 'string' ? p : asWritten(p.name))));
}
/** "Find your way"'s "From" option `k` (e:<name>: a way out), `name`: a way out's name with a name off the map in it
 *  as written, all of it (an option is one text); all our words ("Station forecourt (parking)"): translated. */
export function fromOption(k: string, name: string) {
  const o = el('option', null, name);
  o.value = k;
  if (k.startsWith('e:') && placeWords(name).some((p) => typeof p !== 'string')) o.translate = false;
  return o;
}
/** What a tram or bus stop's tile in "Find your way" says ("Bus 12", "Bus · Bahnhof (towards west)" where its number
 *  is another stop's too, `same`): its name without the place's shown, all of it said; our words in it ("(towards
 *  west)", "(across the road)") translated, the names as written (asPlace()). */
export function stopTile(s: Pick<StationStop, 'mode' | 'ref' | 'name'>, same: boolean): (Node | string)[] {
  const word = (MODE_WORD[s.mode] || 'Stop') + (s.ref ? ' ' + s.ref : '');
  const short = s.name.replace(/^[^,]+,\s*/, ''), seen = asPlace(short);
  if (short !== s.name) seen.setAttribute('aria-hidden', 'true');
  return same || !s.ref ? [`${word} · `, seen, ...(short !== s.name ? [el('span', 'stv-sr', asPlace(s.name))] : [])]
    : [word, el('span', 'stv-sr', ', ', asPlace(s.name))];
}
// "Start ›", "Next ›": the chevron is drawn, not said (TalkBack would name the sign)
function onward(text: string) {
  const c = el('span', null, ' ›');
  c.setAttribute('aria-hidden', 'true');
  return [text, c] as const;
}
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
function icon(name: string, size = 18): SVGSVGElement {
  const t = document.createElement('template');
  t.innerHTML = `<svg class="stv-ic" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICON[name] || ''}</svg>`;
  return t.content.firstChild as SVGSVGElement;
}
// a level as it is, to a tenth: +1, 0, −0.5 (a layout's mezzanine), −2. (Rounded to whole, −0.5 read as a second "0".)
const levelTag = (l: number) => { const r = Math.round(l * 10) / 10; return (r > 0 ? '+' : r < 0 ? '−' : '') + Math.abs(r); };
const kindName = (k: string) => ({ escalator: 'Escalator', stairs: 'Stairs', elevator: 'Lift', ramp: 'Ramp', walk: 'Walk', arrive: 'Arrive' } as Record<string, string>)[k] || k;

// ------------------------------------------------------------------ the overlay
interface Ui {
  root: HTMLElement; mount: HTMLElement; title: HTMLElement; sub: HTMLElement; you: HTMLElement; floors: HTMLElement;
  notice: HTMLElement; train: HTMLElement; trainLive: HTMLElement; guide: HTMLElement; state: HTMLElement; close: HTMLButtonElement;
  head: HTMLElement; sheet: HTMLElement; grip: HTMLButtonElement;
  /** The view's name ("3D view of <the station>"), hidden: its aria-labelledby (the station's name as written, in no
   *  aria-label, which goes to the page's translation). */
  named: HTMLElement;
}
let ui: Ui | null = null;
let view: SolidView | null = null;
let cur: { key: string; opts: Station3DOpenOptions; returnFocus: HTMLElement | null } | null = null;
let seq = 0;                     // the latest open(): an older one that finishes loading later is dropped
let user: Station3DUser | null = null, userAt = 0;
let listOpen = false;
/** When Done (the last step's button, where Next was) appeared, and for which route: taps on it are ignored at first. */
let doneFor: StationRouteResult | null = null, doneAt = 0;
const DONE_GRACE_MS = 500;
let lastChange: SolidChange = { route: null, step: -1, focusLevel: null };
/** The view is a layer of the Back stack (src/layers.ts): Back closes it, and closing it goes back past its entry. */
const layer = LAYERS.kind('station3d', { close: () => close3d() });
/** The sources of the model (OpenStreetMap, the cantons' cadastral survey, …): their terms ask for the credit. Shown
 *  at the foot of the card, where it wraps. */
let sources = '';

function shell(): Ui {
  const close = btn('stv-close', 'Close the 3D view', () => close3d(), icon('close', 20)) as HTMLButtonElement;
  const title = el('b', 'stv-title'), sub = el('small', 'stv-sub'), you = el('div', 'stv-you');
  you.setAttribute('aria-live', 'polite');
  const head = el('header', 'stv-top', close, el('div', 'stv-head', title, sub, you));
  const floors = el('nav', 'stv-floors');
  floors.setAttribute('aria-label', 'Floors');
  const notice = el('div', 'stv-notice');
  notice.setAttribute('role', 'note');
  notice.hidden = true;
  const guide = el('section', 'stv-guide');
  guide.setAttribute('aria-live', 'polite');
  const train = el('section', 'stv-train');
  train.setAttribute('aria-label', 'Your train');
  train.hidden = true;
  const trainLive = el('div', 'stv-sr');
  trainLive.setAttribute('aria-live', 'polite');
  const state = el('div', 'stv-state');
  state.hidden = true;
  const mount = el('div', 'stv-canvas');
  mount.setAttribute('aria-hidden', 'true');
  // the cards at the bottom are one sheet: dragged (or its grip tapped) down to a single line, up to all of it
  const grip = btn('stv-grip', 'Show more of the card', () => { if (!dragMoved) setSnap(nextSnap()); }, el('span', 'stv-grip-bar')) as HTMLButtonElement;
  const sheet = el('div', 'stv-bottom stv-sheet', grip, el('div', 'stv-sheet-body', notice, train, guide));
  const named = el('span', null);
  named.id = 'stvNamed';
  named.hidden = true;
  const root = el('div', 'stv', mount, head, floors, sheet, state, trainLive, named);
  root.setAttribute('role', 'dialog');
  root.setAttribute('aria-modal', 'true');
  root.setAttribute('aria-labelledby', named.id);
  return { root, mount, title, sub, you, floors, notice, train, trainLive, guide, state, close, head, sheet, grip, named };
}

// ------------------------------------------------------------------ the sheet
// peek: the step at hand in two lines at most and its buttons; half: the card as it was (the train's coaches, the legend);
// full: all of it with the list of steps. Remembered between openings. Dragged by its grip (or by any part of it that
// is not a button, while it does not scroll), tapped on the grip it goes one size up (from full, back to peek). While the way plays or in first
// person it drops to peek by itself (and back after, unless you moved it meanwhile).
type Snap = 'peek' | 'half' | 'full';
const SNAPS: Snap[] = ['peek', 'half', 'full'];
const SNAP_KEY = defineKey<Snap>('stv-sheet', {
  parse: (raw) => (SNAPS.includes(raw as Snap) ? raw as Snap : undefined),
  serialize: (s) => s,
  default: () => 'peek',
});
let snap: Snap = 'half', snapAuto: Snap | null = null, dragMoved = false, wasBusy = false;
const savedSnap = (): Snap => SNAP_KEY.get();
const nextSnap = (): Snap => (snap === 'peek' ? 'half' : snap === 'half' ? 'full' : 'peek');
function setSnap(s: Snap, auto = false) {
  if (!ui) return;
  if (!auto) { snapAuto = null; SNAP_KEY.set(s); } // (blocked: this opening only)
  snap = s;
  ui.sheet.dataset.snap = s;
  ui.grip.setAttribute('aria-label', s === 'full' ? 'Show less of the card' : 'Show more of the card');
  ui.grip.setAttribute('aria-expanded', s === 'peek' ? 'false' : 'true');
  if (s === 'full' && !listOpen && view && view.route) { listOpen = true; render(); }
  else if (s !== 'full' && listOpen) { listOpen = false; render(); }
  insetsSoon();
}
/** First person and the play-through: the sheet to a line (the view is what matters); back to where it was after. */
function autoPeek(on: boolean) {
  if (on && snap !== 'peek' && !snapAuto) { snapAuto = snap; setSnap('peek', true); }
  else if (!on && snapAuto) { const back = snapAuto; snapAuto = null; setSnap(back, true); }
}
function dragSheet(e: PointerEvent) {
  if (!ui || e.button !== 0) return;
  const t = e.target as HTMLElement;
  // a button, a link or a list that scrolls keeps its own gestures; the grip and the card's bare surface drag
  const onGrip = t === ui.grip || ui.grip.contains(t);
  if (!onGrip && t.closest('button, a, input, select, .stv-cars, .stv-list')) return;
  // a card that scrolls (its content is longer than the sheet) scrolls; it is dragged by its grip
  const body = ui.sheet.querySelector<HTMLElement>('.stv-sheet-body');
  if (!onGrip && body && body.scrollHeight > body.clientHeight + 2) return;
  const sh = ui.sheet, y0 = e.clientY, h0 = sh.getBoundingClientRect().height, t0 = performance.now();
  const top = Math.ceil(ui.close.getBoundingClientRect().bottom) + 6;
  const max = Math.max(64, Math.min(window.innerHeight - top, Math.max(window.innerHeight * 0.86, 260))), min = 64;
  let moved = false, last = y0, lastT = t0, v = 0, want = h0;
  dragMoved = false;
  const move = (ev: PointerEvent) => {
    if (ev.pointerId !== e.pointerId) return;   // another finger
    const dy = ev.clientY - y0;
    if (!moved && Math.abs(dy) < 6) return;
    if (!moved) {
      moved = true; dragMoved = true; sh.classList.add('dragging');
      // pulled up: all of the card while it is dragged (at its smallest most of it is hidden, and it could not grow),
      // as high as it was to begin with
      sh.style.maxHeight = h0 + 'px';
      if (dy < 0) sh.dataset.snap = 'full';
      try { sh.setPointerCapture(e.pointerId); } catch (x) { /* fine */ }
    }
    const now = performance.now();
    v = (ev.clientY - last) / Math.max(1, now - lastT); last = ev.clientY; lastT = now;
    want = Math.max(min, Math.min(max, h0 - dy));
    sh.style.maxHeight = want + 'px';
    ev.preventDefault();
  };
  const up = (ev: PointerEvent) => {
    if (ev.pointerId !== e.pointerId) return;
    window.removeEventListener('pointermove', move);
    window.removeEventListener('pointerup', up);
    window.removeEventListener('pointercancel', up);
    if (!moved) return;
    if (ev.type === 'pointercancel') {
      // the browser took the gesture: back as it was, nothing remembered
      sh.style.maxHeight = ''; sh.classList.remove('dragging'); sh.dataset.snap = snap;
      setTimeout(() => { dragMoved = false; }, 0);
      return;
    }
    const h = want;   // as high as it was pulled (the card may be shorter than that)
    sh.style.maxHeight = '';
    sh.classList.remove('dragging');
    // a flick goes one size on; else the nearest size, by the height it was let go at
    let to: Snap;
    if (v > 0.6) to = snap === 'full' && h > window.innerHeight * 0.45 ? 'half' : 'peek';
    else if (v < -0.6) to = snap === 'peek' && h < window.innerHeight * 0.4 ? 'half' : 'full';
    else to = h < window.innerHeight * 0.2 ? 'peek' : h < window.innerHeight * 0.58 ? 'half' : 'full';
    setSnap(to);
    setTimeout(() => { dragMoved = false; }, 0);   // the click that ends a drag on the grip does not also toggle
  };
  window.addEventListener('pointermove', move, { passive: false });
  window.addEventListener('pointerup', up);
  window.addEventListener('pointercancel', up);
}
/** Tells the renderer what the overlay covers (the header at the top, the sheet at the bottom), once things settle. */
let insetTimer = 0;
function insetsSoon() {
  clearTimeout(insetTimer);
  insetTimer = window.setTimeout(insets, 30);
}
function insets() {
  if (!ui || !view || !view.setInsets || ui.sheet.classList.contains('dragging')) return;
  const R = ui.root.getBoundingClientRect(), hb = ui.head.getBoundingClientRect(), sb = ui.sheet.getBoundingClientRect();
  // a card that does not scroll is all for dragging (a touch on it would otherwise be taken by the browser as a scroll)
  const body = ui.sheet.querySelector<HTMLElement>('.stv-sheet-body');
  if (body) body.style.touchAction = body.scrollHeight > body.clientHeight + 2 ? 'pan-y' : 'none';
  const bottom = Math.max(0, R.bottom - sb.top), top = Math.max(0, hb.bottom - R.top);
  ui.root.style.setProperty('--stv-sheet-h', Math.round(bottom) + 'px');
  // the floors' rail above the sheet (a phone: wider, it has a column of its own) where at least two floors fit, or
  // all of them if fewer; else none, rather than a sliver
  const room = R.height - bottom - 30 - (parseFloat(getComputedStyle(ui.floors).top) || 10);
  const need = Math.min(100, ui.floors.children.length * 46 + 8);
  const tight = R.width < 740 && room < need;
  const wasTight = ui.root.classList.contains('stv-floors-tight');
  const inFloors = !!document.activeElement && ui.floors.contains(document.activeElement);
  ui.root.classList.toggle('stv-floors-tight', tight);
  if (tight && !wasTight && inFloors) ui.grip.focus({ preventScroll: true });
  // the view centres on what is left; a sheet raised high (full) is read, not looked past: the view stays as at half
  view.setInsets({ top, bottom: Math.min(bottom, R.height * 0.5) });
}
let sheetRO: ResizeObserver | null = null;
// While it is up, the rest of the page is inert, as under Settings (settings.ts): a screen reader stays in the view.
// aria-modal alone is not enough: Android's WebView lets TalkBack read on past it, into the search and the stop's
// card behind. What a screen reader is told, #srSay and the toast, is still said.
// What the page adds while it is up (a note of the trip you follow, a vehicle's card) goes behind it as well: inert too.
let madeInert: HTMLElement[] = [];
let inertWatch: MutationObserver | null = null;
const behind = (el: Element): el is HTMLElement => el instanceof HTMLElement && el !== ui?.root && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert;
function inertBehind(on: boolean) {
  if (inertWatch) { inertWatch.disconnect(); inertWatch = null; }
  madeInert.forEach((el) => { el.inert = false; });
  madeInert = on && ui ? [...document.body.children].filter(behind) : [];
  madeInert.forEach((el) => { el.inert = true; });
  if (!on || !ui || typeof MutationObserver !== 'function') return;
  // (only while it is on top: with Settings over it, what Settings opens, a dialog or the introduction, is in front)
  inertWatch = new MutationObserver((records) => {
    if (!onTop()) return;
    for (const r of records) for (const n of r.addedNodes) if (behind(n as Element) && !(n as Element).matches('dialog, [aria-modal="true"]')) { (n as HTMLElement).inert = true; madeInert.push(n as HTMLElement); }
  });
  inertWatch.observe(document.body, { childList: true });
}
/** The view is the top layer (a way picked in it is the view's too). */
function onTop() { const t = LAYERS.top(); return t === 'station3d' || t === 'station3d-way'; }
function onKey(e: KeyboardEvent) {
  if (!onTop()) return; // (Settings over it: its keys are Settings')
  // (Escape as Back: a picked way goes back to the choice, else the view closes)
  if (e.key === 'Escape') { e.preventDefault(); if (LAYERS.top() === 'station3d-way') wayLayer.close(); else close3d(); return; }
  if (!view || e.altKey || e.ctrlKey || e.metaKey) return;
  const t = e.target as HTMLElement;
  if (t && /^(INPUT|SELECT|TEXTAREA)$/.test(t.tagName)) return;
  if (e.key === 'ArrowRight' && view.route) { e.preventDefault(); goStep(lastChange.step + 1); }
  else if (e.key === 'ArrowLeft' && view.route) { e.preventDefault(); goStep(lastChange.step - 1); }
  else if (e.key === 'Tab') trapTab(e);
}
function trapTab(e: KeyboardEvent) {
  if (!ui) return;
  const f = [...ui.root.querySelectorAll<HTMLElement>('button:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])')].filter((x) => x.offsetParent !== null);
  if (!f.length) return;
  const first = f[0], last = f[f.length - 1];
  if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
  else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
}

function showState(kind: 'loading' | 'error', message?: string, retry?: () => void) {
  if (!ui) return;
  ui.state.textContent = '';
  ui.state.hidden = false;
  ui.state.className = 'stv-state stv-' + kind;
  if (kind === 'loading') { ui.state.append(el('span', 'stv-spin'), el('span', null, 'Loading the station…')); return; }
  ui.state.append(icon('alert', 28), el('b', null, 'The 3D view could not be shown'), el('span', null, message || ''),
    el('div', 'stv-state-bar', retry ? btn('stv-btn stv-primary', null, retry, 'Try again') : null, btn('stv-btn', null, () => close3d(), 'Close')));
}

// ------------------------------------------------------------------ open / close
function open(opts: Station3DOpenOptions) {
  const id = ++seq;
  if (wayLayer.isOpen()) wayLayer.closed();
  const replaces = cur ? cur.key : null;
  emit('opening', { key: opts.key, replaces });
  if (view) { view.dispose(); view = null; }
  const returnFocus = (cur && cur.returnFocus) || opts.returnFocus || (document.activeElement as HTMLElement | null);
  cur = { key: opts.key, opts, returnFocus };
  if (!ui) {
    ui = shell();
    ui.sheet.addEventListener('pointerdown', dragSheet);
    sheetRO = new ResizeObserver(insetsSoon);
    sheetRO.observe(ui.sheet); sheetRO.observe(ui.head); sheetRO.observe(ui.root);
  }
  snapAuto = null; wasBusy = false;
  ui.root.classList.remove('stv-busy', 'stv-stepping', 'stv-floors-tight'); // (the overlay is kept between openings)
  snap = savedSnap();
  ui.sheet.dataset.snap = snap;
  ui.sheet.style.maxHeight = '';
  if (!ui.root.isConnected) {
    document.body.appendChild(ui.root);
    inertBehind(true); // (the opener is known: returnFocus, above)
    layer.open();
    document.addEventListener('keydown', onKey);   // on the page: a button that re-renders takes the focus with it
  }
  document.documentElement.classList.add('stv-open');
  const model0 = window.STATION3D && window.STATION3D[opts.key];
  const title0 = opts.title || (model0 && model0.name);
  ui.title.replaceChildren(title0 ? asWritten(title0) : 'Station');
  ui.named.replaceChildren(...(title0 ? ['3D view of ', asWritten(title0)] : ['3D view of the station']));
  sources = '';
  ui.sub.textContent = '';
  ui.you.textContent = '';
  ui.floors.textContent = '';
  ui.guide.textContent = '';
  ui.notice.hidden = true;
  ui.train.textContent = '';
  ui.train.hidden = true;
  ui.trainLive.textContent = '';
  trainStates = [];
  listOpen = false;
  picked = null; pickNote = []; pickFrom = ''; pickChosen = false; pickYou = false; exploring = false;
  showState('loading');
  requestAnimationFrame(() => { if (ui && cur && cur.opts === opts) ui.close.focus({ preventScroll: true }); });

  const fail = (code: Station3DErrorCode, message: string) => {
    if (id !== seq) return;
    showState('error', message, () => open(opts));
    emit('error', { code, message });
  };
  if (!webgl()) { fail('nowebgl', 'This browser or device cannot draw 3D graphics (WebGL is off or missing).'); return; }
  Promise.all([loadCss(), loadStation(opts.key), loadRenderer()]).then(async ([, , mod]) => {
    if (id !== seq || !ui) return;
    const model = window.STATION3D![opts.key];
    ui.title.replaceChildren(asWritten(opts.title || model.name));
    ui.named.replaceChildren('3D view of ', asWritten(opts.title || model.name));
    const solid = window.STATION3D_SOLID && window.STATION3D_SOLID[opts.key];
    sources = [...new Set([...(model.attribution || []), ...((solid && solid.attribution) || [])])].join(' · ');
    const from = opts.from || null, to = opts.to || null;
    const platformRef = model.layoutNote && to?.stop ? String(to.stop.ref || '') : undefined;
    const platform = platformRef && solid?.labels.find(l => l.kind === 'platform' && l.text === platformRef);
    const platformLevel = platform ? model.levels.find(l => l.z === platform.z)?.id : undefined;
    const walk = model.layoutNote && opts.journeyWalk ? await opts.journeyWalk() : null;
    if (id !== seq || !ui) return;
    const v = await mod.open({
      mount: ui.mount, key: opts.key, from: from && to ? from : null, to: from && to ? to : null, prefs: opts.prefs || null,
      fromLabel: from && from.label ? from.label : undefined, toLabel: to && to.label ? to.label : undefined,
      journeyRoute: walk ? stationJourneyRoute(model, walk, platformLevel) : null,
      platformRef,
      // (another way, or none: the rail lists that way's floors, or all of them)
      onChange: (c) => { const other = c.route !== lastChange.route; lastChange = c; if (other) floorsRail(); render(); },
      onUser: (u) => renderYou(u),
    });
    if (id !== seq) { v.dispose(); return; }
    view = v;
    ui.state.hidden = true;
    floorsRail();
    insets();
    // one end only (a platform from the map): that floor, framed
    if (!v.route && (from || to)) { const lv = levelOf(model, (to || from)!); if (lv != null) v.floor(lv); }
    if ((!model.layoutNote || v.route) && v.setUser && user && (user.at == null || Date.now() - user.at < RECENT_MS) && performance.now() - userAt < 10 * RECENT_MS) v.setUser(user);
    if ((opts.board || opts.alight) && v.setTrain) startTrains(v, opts, id);
    render();
    // the sheet as remembered, now that there are steps (the list at full), then the way framed in what it leaves free
    setSnap(snap, true);
    insets();
    if (v.route && lastChange.step < 0 && lastChange.focusLevel == null) v.whole();
    if (v.user) renderYou(v.user);
    emit('open', { key: opts.key, route: v.route, focus: null });
  }).catch((e: Error) => {
    console.warn(e);
    const reload = reloadNote(e, 'to open the 3D view');
    if (reload) { fail('updated', reload); return; }
    const msg = String(e && (e.message || e));
    // three.js could not make a context (a browser that has too many alive, or one that turned WebGL off since): asked
    // again at the next opening
    if (/WebGL context/i.test(msg)) { canDraw = false; fail('nowebgl', 'This browser or device cannot draw 3D graphics (WebGL is off or missing).'); return; }
    const three = /three|import|module|station3d-solid/i.test(msg);
    fail(three ? 'three' : 'model', three ? 'Check your connection, then try again.' : 'This station\'s 3D model could not be loaded. Check your connection, then try again.');
  });
}
function close3d() {
  if (!cur && !view) return;
  layer.closed();
  seq++;
  if (view) { view.dispose(); view = null; }
  trainStates = [];
  if (ui) ui.root.classList.remove('stv-busy', 'stv-stepping', 'stv-floors-tight');
  const back = cur && cur.returnFocus;
  cur = null;
  if (ui) ui.root.remove();
  inertBehind(false); // (before the focus goes back to what opened it)
  document.documentElement.classList.remove('stv-open');
  document.removeEventListener('keydown', onKey);
  emit('close');
  if (back && back.isConnected) { try { back.focus({ preventScroll: true }); } catch (e) {} }
}
// the floor of a route end given alone: its level, its stop's level, or none
function levelOf(model: StationModel, e: StationRouteEndpoint): number | null {
  const any = e as { level?: number | null; stop?: StationRouteStopRef };
  if (any.level != null) return Math.round(any.level);
  if (any.stop) {
    const s = (model.stops || []).find((x) => String(x.uic) === String(any.stop!.uic) && (!any.stop!.ref || x.ref === any.stop!.ref));
    if (s && s.level != null) return Math.round(s.level);
  }
  return null;
}

// ------------------------------------------------------------------ floors
function floorsRail() {
  if (!ui || !view) return;
  const v = view;
  const used = new Set((v.route ? v.route.points : []).map((p) => Math.round(p[2])));
  // with a route: its floors (the others are one tap away under ⌂); without: all of them
  const shown = v.levels.slice().reverse().filter((l) => !v.route || used.has(l.id));
  ui.floors.textContent = '';
  for (const l of shown) {
    const b = btn('stv-floor' + (used.has(l.id) ? ' used' : ''), `Level ${levelTag(l.id)}${l.name ? ', ' + l.name : ''}`, () => {
      if (lastChange.focusLevel === l.id) v.whole(); else v.floor(l.id);
    }, el('span', 'stv-pb'), levelTag(l.id));
    b.dataset.l = String(l.id);
    b.title = l.name || '';
    ui.floors.append(b);
  }
  ui.floors.append(btn('stv-floor stv-all', v.route ? 'The whole way' : 'The whole station', () => v.whole(), icon('whole', 18)));
  // only the part of the station the route uses is drawn; this shows (or hides again) the rest of it
  if (v.route && v.showAll) {
    const all = btn('stv-floor stv-station', 'Show the whole station', () => {
      const on = all.getAttribute('aria-pressed') !== 'true';
      all.setAttribute('aria-pressed', on ? 'true' : 'false');
      all.classList.toggle('on', on);
      v.showAll!(on);
    }, 'All');
    // as the renderer has it (a new way drawn while the whole station shows keeps showing it)
    const whole = v.focused === false;
    all.setAttribute('aria-pressed', whole ? 'true' : 'false');
    all.classList.toggle('on', whole);
    all.title = 'The whole station';
    ui.floors.append(all);
  }
  ringFloors(v.user); // (the rail drawn afresh, Back from a way: the floor you are on keeps its ring and bar)
}
function syncFloors() {
  if (!ui) return;
  for (const b of ui.floors.querySelectorAll<HTMLButtonElement>('.stv-floor:not(.stv-station)')) {
    const on = b.classList.contains('stv-all') ? (lastChange.step < 0 && lastChange.focusLevel == null) : lastChange.focusLevel === +b.dataset.l!;
    b.classList.toggle('on', on);
    b.setAttribute('aria-pressed', on ? 'true' : 'false');
  }
}

// ------------------------------------------------------------------ guidance
function goStep(i: number) {
  if (!view || !view.route) return;
  const n = view.route.steps.length;
  if (i < 0) { view.whole(); return; }
  view.step(Math.min(n - 1, i));
}
function stepMeta(s: StationRouteStep, i: number, n: number) {
  const parts = [`Step ${i + 1} of ${n}`];
  if (Math.round(s.toLevel) !== Math.round(s.level)) parts.push(`level ${levelTag(s.level)} → ${levelTag(s.toLevel)}`);
  else parts.push(`level ${levelTag(s.level)}`);
  if (s.len) parts.push(`${s.len} m`);
  return parts.join(' · ');
}
function stepIcon(s: StationRouteStep) {
  const k = s.kind === 'walk' || s.kind === 'arrive' ? s.kind : s.kind;
  const wrap = el('span', 'stv-kind stv-k-' + k, icon(ICON[k] ? k : 'walk', 20));
  if (s.dir) wrap.append(el('span', 'stv-dir', icon(s.dir, 12)));
  return wrap;
}
function render() {
  if (!ui || !view) return;
  const v = view, r = v.route, { step, focusLevel } = lastChange;
  syncFloors();
  emit('step', { index: step, step: r && step >= 0 ? r.steps[step] : null });
  // the notice: preferences the route could not keep, closures, a route that stops short
  const notes: string[] = [];
  if (r && r.notice) notes.push(r.notice);
  if (r && r.incomplete && !r.notice) notes.push('The way there is closed: this route ends as near as it can get.');
  ui.notice.textContent = '';
  if (notes.length) ui.notice.append(icon('alert', 16), el('span', null, notes.join(' ')));
  ui.notice.hidden = !notes.length;

  const g = ui.guide;
  // the card is drawn again: the focus goes back to the same control (or where a pick sends it), if it was in it
  const was = document.activeElement as HTMLElement | null;
  const had = !!was && (g.contains(was) || was === document.body);
  const fk = was && g.contains(was) ? (was.closest('[data-k]') as HTMLElement | null)?.dataset.k : undefined;
  g.textContent = '';
  try { renderGuide(v, r, step, focusLevel, g); } finally { if (sources) g.append(el('div', 'stv-src', sources)); }
  const want = focusNext || fk;
  focusNext = null;
  if (want && had) g.querySelector<HTMLElement>(`[data-k="${CSS.escape(want)}"]`)?.focus({ preventScroll: true });
  // (the choice is a list to go through, not news: not read out again at each change)
  g.setAttribute('aria-live', g.querySelector('.stv-find') ? 'off' : 'polite');
  // on entering first person or the play-through (and on leaving it), not at every render: a size you pick meanwhile stays
  const busy = !!(lastChange.playing || lastChange.pov);
  if (busy !== wasBusy) { wasBusy = busy; autoPeek(busy); }
  // less on screen while the way plays or in first person (the title, the floors, the train's card step aside), and
  // in the steps (the floors fade until touched): the view is what matters then (station-view.css)
  ui.root.classList.toggle('stv-busy', busy);
  ui.root.classList.toggle('stv-stepping', !busy && step >= 0);
  insetsSoon();
}
function renderGuide(v: SolidView, r: StationRouteResult | null, step: number, focusLevel: number | null, g: HTMLElement) {
  if (!ui) return;
  const ui0 = ui;
  if (!r && v.model.layoutNote) {
    ui0.sub.textContent = focusLevel == null ? 'Station layout · Drag to turn, pinch to zoom' : 'Level ' + levelTag(focusLevel);
    if (cur?.opts.journeyWalk) g.append(el('div', 'stv-text', 'No mapped walking path is available for this part of the journey.'));
    g.append(el('div', 'stv-text', v.model.layoutNote));
    return;
  }
  if (!r) {
    const lv = focusLevel != null ? v.levels.find((l) => l.id === focusLevel) : null;
    ui0.sub.textContent = lv ? `Level ${levelTag(lv.id)}${lv.name ? ' · ' + lv.name : ''}` : 'Drag to turn, pinch to zoom';
    if (cur && cur.opts.from && cur.opts.to && !exploring) {
      g.append(el('div', 'stv-text', 'No way found inside the station for this walk.'), el('div', 'stv-meta', 'Its steps are in the journey.'));
    } else {
      const oneEnd = !!(cur && (cur.opts.from || cur.opts.to)) && !exploring;
      const find = cur?.opts.explore ? wayPicker(v) : null;
      // (the station's name is the card's at the top: with the choice, "Find your way" heads the sheet)
      if (!find || (oneEnd && lv)) g.append(el('div', 'stv-text', oneEnd && lv ? `Level ${levelTag(lv.id)}${lv.name ? ', ' + lv.name : ''}` : asWritten(v.model.name)));
      if (find) g.append(find);
    }
    return;
  }
  const changes = r.steps.filter((s) => s.kind !== 'walk' && s.kind !== 'arrive' && Math.round(s.toLevel) !== Math.round(s.level));
  const floors = changes.length ? changes.length + ' change' + (changes.length === 1 ? '' : 's') + ' of floor'
    : v.model.layoutNote ? 'station walk' : 'all on one floor';
  ui0.sub.textContent = `${Math.round(r.length)} m · ${Math.max(1, Math.round(r.seconds / 60))} min · ${floors}`;
  const n = r.steps.length;
  const bar = el('div', 'stv-bar');
  if (focusLevel != null) {
    const lv = v.levels.find((l) => l.id === focusLevel);
    g.append(el('div', 'stv-text', `Level ${levelTag(focusLevel)}${lv && lv.name ? ', ' + lv.name : ''}`),
      el('div', 'stv-meta', 'The floors above are lifted away.'));
    const start = btn('stv-btn stv-primary', null, () => goStep(0), ...onward('Start'));
    start.dataset.k = 'start';
    const whole = btn('stv-btn', null, () => { focusNext = 'start'; v.whole(); }, 'Whole way');
    whole.dataset.k = 'whole';
    bar.append(start, whole);
  } else if (step < 0) {
    const chips = el('div', 'stv-chips'), end = endName(r); // (a name as written: a node; else one text to translate)
    for (const s of changes) chips.append(el('span', 'stv-chip stv-k-' + s.kind, stepIcon(s), `${kindName(s.kind)} ${s.dir === 'down' ? 'down' : 'up'} to ${levelTag(s.toLevel)}`));
    g.append(el('div', 'stv-text', ...(r.same ? ['You are already there.'] : v.model.layoutNote ? ['Your walk through ', asWritten(v.model.name)] : typeof end === 'string' ? [`The way to ${end}`] : ['The way to ', end])), chips);
    if (v.model.layoutNote) g.append(el('div', 'stv-meta', v.model.layoutNote));
    // what the colours in the model mean (escalators run the way their arrows point)
    g.append(el('div', 'stv-legend', ...([['stv-lg-up', 'Escalator up'], ['stv-lg-down', 'Escalator down'], ['stv-lg-stairs', 'Stairs'], ['stv-lg-lift', 'Lift'], ['stv-lg-route', 'Your way']] as const)
      .map(([c, t]) => el('span', null, el('i', c), t))));
    const start = btn('stv-btn stv-primary', null, () => goStep(0), ...onward('Start'));
    start.dataset.k = 'start';
    bar.append(start);
    if (!r.same) bar.append(playBtn(v, false), povBtn(v, false));
  } else {
    const s = r.steps[step];
    const row = el('div', 'stv-step' + (s.warn ? ' warn' : ''), stepIcon(s), el('div', 'stv-step-main', el('div', 'stv-text', s.text), el('div', 'stv-meta', stepMeta(s, step, n))));
    g.append(row);
    const nx = r.steps[step + 1];
    if (nx) g.append(el('div', 'stv-then', 'Then: ', el('span', null, nx.text)));
    bar.append(btn('stv-btn', 'Previous step', () => goStep(step - 1), '‹'));
    // Done takes Next's place on the last step: a tap in the first moment after it appears is the second tap of a
    // quick double tap on Next, not a choice to leave the view
    if (step < n - 1) doneFor = null;
    else if (doneFor !== r) { doneFor = r; doneAt = performance.now(); }
    bar.append(step < n - 1 ? btn('stv-btn stv-primary', null, () => goStep(step + 1), ...onward('Next'))
      : btn('stv-btn stv-primary', null, () => { if (performance.now() - doneAt >= DONE_GRACE_MS) { if (picked) wayLayer.close(); else emit('done', { route: r }); } }, 'Done'));
    if (step < n - 1 || lastChange.playing) bar.append(playBtn(v, !!lastChange.playing));
    if (!r.same) bar.append(povBtn(v, !!lastChange.pov));
    if (lastChange.pov) g.append(el('div', 'stv-pov-note', 'First person, at true heights. The walls are drawn from the edges of the floors: schematic.'));
  }
  // where you are + All steps: kept together at the right end of their line even when the bar wraps at large text
  const end = el('span', 'stv-end');
  if (v.locate && v.follow) {
    const me = btn('stv-btn stv-icon stv-me', 'Follow my position', () => {
      const on = !(v.user && v.user.follow);
      v.follow!(on);
      if (on) v.locate!();
    }, icon('me', 18));
    me.hidden = !(v.user && v.user.visible);
    me.setAttribute('aria-pressed', v.user && v.user.follow ? 'true' : 'false');
    me.classList.toggle('on', !!(v.user && v.user.follow));
    end.append(me);
  }
  const lb = btn('stv-btn stv-icon stv-listb', listOpen ? 'Hide all steps' : 'All steps', () => { listOpen = !listOpen; if (listOpen && snap !== 'full') setSnap('full'); render(); }, icon('list', 18));
  lb.setAttribute('aria-expanded', listOpen ? 'true' : 'false');
  end.append(lb);
  bar.append(end);
  g.append(bar);
  // a way picked on the card (Find your way): another one on its own row below (keeps DOM and visual order aligned)
  // (also on the way the view opened with, where it is not a journey's: the board's "3D view" near the station)
  const own = !!cur && !!cur.opts.explore && !v.model.layoutNote;
  if ((picked || (own && !exploring)) && step < 0 && !lastChange.playing && !lastChange.pov) {
    const other = btn('stv-btn', null, () => {
      if (picked) { wayLayer.close(); return; }
      exploring = true;
      focusNext = 'from';
      v.plan(null, null, cur?.opts.prefs || null);
    }, 'Other way');
    other.dataset.k = 'other';
    g.append(el('div', 'stv-bar-sub', other));
  }
  if (listOpen) {
    const ol = el('ol', 'stv-list');
    r.steps.forEach((s, i) => {
      const b = btn('stv-li' + (i === step ? ' on' : '') + (s.warn ? ' warn' : ''), null, () => goStep(i), stepIcon(s), el('span', null, s.text));
      if (i === step) b.setAttribute('aria-current', 'step');
      ol.append(el('li', null, b));
    });
    g.append(ol);
  }
}
// ▶ plays the way through (a walker, the camera behind it, the steps as it reaches them); ❚❚ stops it where it is
function playBtn(v: SolidView, on: boolean) {
  const b = btn('stv-btn stv-icon stv-play', on ? 'Pause the play-through' : 'Play the way through', () => { if (v.playing) v.pause!(); else v.play!(); }, icon(on ? 'pause' : 'play', 18));
  b.setAttribute('aria-pressed', on ? 'true' : 'false');
  if (!v.play) b.hidden = true;
  return b;
}
// 👁 first person: the walk at eye height (▶ plays it, ‹ › go from step to step); again to go back to the model
function povBtn(v: SolidView, on: boolean) {
  const b = btn('stv-btn stv-icon stv-pov', on ? 'Leave first person' : 'Walk it in first person', () => {
    if (v.povOn) v.pov!(false);
    else { v.pov!(true); v.play!(); }
  }, icon('eye', 18));
  b.setAttribute('aria-pressed', on ? 'true' : 'false');
  // only where Settings › "First-person walk-through" is on (the app passes it; it stays while you are in it)
  if (!v.pov || (!on && !(cur && cur.opts.firstPerson !== false))) b.hidden = true;
  return b;
}
// (the journey's end of the walk: a place's name, as written, never sent to the page's translation: a via or a
// destination can be an address or a place of your own)
function endName(r: StationRouteResult): string | HTMLElement {
  const s = r.toStop, to = cur && cur.opts.to;
  if (s && s.mode === 'train' && s.ref) return `platform ${s.ref}${r.toSectors && r.toSectors.length ? ', sector ' + r.toSectors.join('–') : ''}`;
  if (cur?.opts.journeyWalk) return 'the end of the station walk';
  if (picked) return picked.name ? asPlace(picked.label) : picked.label;
  if (to && to.label) return asWritten(to.label);
  if (s) return `the ${s.mode === 'tram' ? 'tram' : s.mode === 'bus' ? 'bus' : ''} stop`.replace('the  stop', 'the stop');
  return 'the destination';
}

// ------------------------------------------------------------------ finding your way (the station without a journey)
// The card of the whole station offers its places: from an entrance, a platform or where you are, to a platform, a tram
// or bus stop, the nearest ticket machine, toilet… or a way out. A pick draws that way as a journey's walk is drawn
// (Start, ▶, the steps); Back, or "Other way", goes back to the choice.
/** The way picked on the card: its destination as the card names it ("platform 7", "the toilets"). */
let picked: { label: string; name: boolean } | null = null;
/** Where the ways start: 'you', 'e:' + an entrance's name or 'p:' + uic + ':' + a platform. */
let pickFrom = '';
/** The start was chosen in the list (else it is where you are, once that is known). */
let pickChosen = false;
/** Where you are was known when the card was drawn (the choice is drawn again when that changes). */
let pickYou = false;
let pickNote: (Node | string)[] = [];
/** The way the view opened with left for the choice ("Other way"). */
let exploring = false;
/** The control the next render focuses (data-k): after a pick its Start, after going back the list. */
let focusNext: string | null = null;
const wayLayer = LAYERS.kind('station3d-way', { within: ['station3d'], close: () => unpick() });
function unpick() {
  if (!picked) return; // (Forward onto a way's entry: nothing to undo)
  picked = null;
  pickNote = [];
  focusNext = 'from';
  if (view) view.plan(null, null, cur?.opts.prefs || null);
}
const MODE_WORD: Record<string, string> = { tram: 'Tram', bus: 'Bus', metro: 'Metro', funicular: 'Funicular', ship: 'Boat', cablecar: 'Cable car' };
const POI_NAME: Record<string, string> = { tickets: 'Tickets', toilets: 'Toilets', info: 'Information', 'meeting-point': 'Meeting point', lockers: 'Lockers' };
const POI_LABEL: Record<string, string> = { tickets: 'the ticket machines', toilets: 'the toilets', info: 'the information desk', 'meeting-point': 'the meeting point', lockers: 'the lockers' };
const byText = (a: string, b: string) => a.localeCompare(b, undefined, { numeric: true });
/** Where you are in the station now, as a start (the floor: the one seen, else the likeliest), or null. */
function youStart(): { end: StationRouteEndpoint; xy: XY } | null {
  const u = view && view.user;
  if (!u || !u.visible || u.outside || u.x == null || u.y == null) return null;
  let level = u.level ?? null;
  if (level == null && u.levelProbs) {
    const top = Object.entries(u.levelProbs).sort((a, b) => b[1] - a[1])[0];
    if (top) level = +top[0];
  }
  return { end: { xy: [u.x, u.y], level }, xy: [u.x, u.y] };
}
function wayPicker(v: SolidView): HTMLElement | null {
  const m = v.model;
  const prefs = cur?.opts.prefs || null;
  const open = <T extends { closed?: StationClosure }>(x: T) => !StationRoute.isClosed(x, prefs?.date);
  const ents = [...new Map(m.entrances.filter((e) => e.name && open(e)).map((e) => [e.name, e])).values()];
  const plats = [...new Map(m.stops.filter((s) => s.mode === 'train' && s.ref && open(s)).map((s) => [String(s.ref), s])).values()]
    .sort((a, b) => byText(String(a.ref), String(b.ref)));
  const you = youStart();
  pickYou = !!you;
  // the start: what was chosen in the list, else where you are, else the first entrance (or platform). Each is
  // worked out at the tap (where you are then)
  const froms: [string, string, () => { end: StationRouteEndpoint; xy: XY } | null][] = [];
  if (you) froms.push(['you', 'Where you are', youStart]);
  for (const e of ents) froms.push(['e:' + e.name, e.name, () => ({ end: { entrance: e.name }, xy: e.xy })]);
  for (const s of plats) froms.push(['p:' + s.uic + ':' + s.ref, 'Platform ' + s.ref, () => ({ end: { stop: { uic: s.uic, ref: s.ref } }, xy: s.xy })]);
  if (!froms.length) return null;
  if (!pickChosen && you) pickFrom = 'you';
  if (!froms.some((f) => f[0] === pickFrom)) pickFrom = froms[0][0];
  const from = froms.find((f) => f[0] === pickFrom)!;
  // (an entrance's name: its names as written, `name`)
  const fromName = from[0].startsWith('e:'), said = (s: string, name: boolean) => (name ? asPlace(s) : s);
  const go = (to: StationRouteEndpoint | ((xy: XY) => StationRouteEndpoint), label: string, name = false) => {
    const start = from[2]();
    if (!view || !start) { render(); return; }
    picked = { label, name }; // (before: the card drawn as the way comes names it)
    const r = v.plan(start.end, typeof to === 'function' ? to(start.xy) : to, prefs);
    if (!r) {
      picked = null;
      pickNote = fromName || name ? ['No way found from ', said(from[1], fromName), ' to ', said(label, name), '.']
        : [`No way found from ${from[0] === 'you' ? 'where you are' : from[1]} to ${label}.`];
      render();
      return;
    }
    pickNote = [];
    focusNext = 'start';
    wayLayer.open();
    render();
  };
  const box = el('div', 'stv-find');
  box.append(el('h3', 'stv-find-h', 'Find your way'));
  const sel = el('select', 'stv-from');
  sel.setAttribute('aria-label', 'From');
  sel.dataset.k = 'from';
  for (const [k, name] of froms) sel.append(fromOption(k, name));
  sel.value = pickFrom;
  sel.addEventListener('change', () => { pickFrom = sel.value; pickChosen = true; pickNote = []; render(); });
  box.append(el('label', 'stv-from-row', el('span', 'stv-from-l', 'From'), sel));
  if (pickNote.length) box.append(el('p', 'stv-find-note', ...pickNote));
  const group = (title: string, chips: HTMLElement[], cls = '') => {
    if (!chips.length) return;
    box.append(el('div', 'stv-find-g', title), el('div', 'stv-tiles' + cls, ...chips));
  };
  // (aria: null where the tile holds a name: its words are said as they are shown, the name as written)
  const tile = (k: string, text: (Node | string)[], label: string, aria: string | null, to: StationRouteEndpoint | ((xy: XY) => StationRouteEndpoint), name = false) => {
    const b = btn('stv-tile', aria, () => go(to, label, name), ...text);
    b.dataset.k = k;
    return b;
  };
  // to a platform (one tile each: "7"), a tram or bus stop, the nearest of each service, a way out
  group('Platforms', plats.filter((s) => from[0] !== 'p:' + s.uic + ':' + s.ref)
    .map((s) => tile('p:' + s.uic + ':' + s.ref, [String(s.ref)], 'platform ' + s.ref, 'Platform ' + s.ref, { stop: { uic: s.uic, ref: s.ref } })), ' stv-plat');
  // a stop's poles (Bahnhofplatz/HB has nine): one tile, to the pole nearest where the way starts, found at the tap
  const poles = new Map<string, StationStop[]>();
  for (const s of m.stops) {
    if (s.mode === 'train' || !open(s)) continue;
    const k = s.mode + '|' + (s.ref || '') + '|' + s.name;
    poles.set(k, [...(poles.get(k) || []), s]);
  }
  const others = [...poles.values()].map((g) => g[0]);
  const word = (s: StationStop) => (MODE_WORD[s.mode] || 'Stop') + (s.ref ? ' ' + s.ref : '');
  group('Trams and buses', others.sort((a, b) => byText(word(a), word(b)) || byText(a.name, b.name)).map((s) => {
    const text = stopTile(s, others.filter((o) => word(o) === word(s)).length > 1);
    const all = poles.get(s.mode + '|' + (s.ref || '') + '|' + s.name)!;
    // (to that very stop: where it is, as several stops of a station may share its number and even its letter)
    const to = ([fx, fy]: XY): StationRouteEndpoint => {
      const near = all.slice().sort((a, b) => Math.hypot((a.at || a.xy)[0] - fx, (a.at || a.xy)[1] - fy) - Math.hypot((b.at || b.xy)[0] - fx, (b.at || b.xy)[1] - fy))[0];
      return near.at ? { xy: near.at, level: near.level } : { stop: { uic: near.uic, ref: near.ref || '' } };
    };
    return tile('s:' + s.mode + '|' + (s.ref || '') + '|' + s.name, text, 'the ' + (MODE_WORD[s.mode] || 'stop').toLowerCase() + ' stop', null, to);
  }));
  const kinds = [...new Set(m.pois.map((p) => p.kind))].filter((k) => POI_NAME[k]);
  group('In the station', kinds.map((k) => tile('i:' + k, [POI_NAME[k]], POI_LABEL[k] || POI_NAME[k], 'The nearest: ' + POI_NAME[k], ([fx, fy]: XY) => {
    // the nearest to where the way starts, at the tap
    const near = m.pois.filter((p) => p.kind === k).sort((a, b) => Math.hypot(a.xy[0] - fx, a.xy[1] - fy) - Math.hypot(b.xy[0] - fx, b.xy[1] - fy))[0];
    return { xy: near.xy, level: near.level };
  })));
  group('Ways out', ents.filter((e) => from[0] !== 'e:' + e.name).map((e) => tile('e:' + e.name, [el('span', 'stv-sr', 'Way out: '), asPlace(e.name)], e.name, null, { entrance: e.name }, true)));
  return box;
}

// ------------------------------------------------------------------ the vehicles
// The vehicle the walk leads to (board) and the one it starts from (alight; at a change, both). At once: a train
// where the timetable says it stops (its sectors), a tram or bus of a typical shape at its stop. Then a train's
// coaches from the formation data, and the coach chosen for the whole ride (coach-plan.ts): the walk leads through its
// door into it, or out of it. train-formation.ts loads the data, the renderer draws it; docs/train-formation.md.
interface TrainState {
  train: Station3DTrain; shown: TrainShown | null; layout: TrainLayout | null; target: number[];
  /** The coach chosen for the ride (null: none, or not a train); `planned`: the choice has been made. */
  plan: CoachPlan | null; planned: boolean;
  /** With the nearest door (plan.nearest): why no coach of your class was chosen (null: the coaches are not known). */
  nearestWhy?: CoachPlan['missing'];
  /** Not drawn now: the vehicle you arrive in and the one you take use the same track or stop (one at a time). */
  hidden: boolean;
}
let trainStates: TrainState[] = [];
/** The ends the way was last aimed at (a coach door), so that it is planned again only when they change. */
let aimedKey = '';
const CLASS_KEY = defineKey<1 | 2>('stv-class', { parse: (raw) => (raw === '1' ? 1 : 2), serialize: String, default: () => 2 });
const myClass = (): 1 | 2 => CLASS_KEY.get();
const setClass = (c: 1 | 2) => { CLASS_KEY.set(c); }; // (blocked: kept for this opening only)
let classNow: 1 | 2 = 2;
/** Counts the choices of coach asked for (opening, each change of class): an answer to an older one is dropped. */
let classSeq = 0;
/** Where the way first reached the platform (before it was aimed at a door): a train whose stopping place is not known
 *  stands round it, the same however often the coach is chosen again. */
let arrivalAt: XY | null = null;
const planCtx = (): CoachPlanContext => ({
  engine: KANTE, cls: classNow, prefs: (cur && cur.opts.prefs) || null,
  loadModel: (key) => (view && view.model.key === key ? Promise.resolve(view.model) : Station3D.loadData(key)),
  router: () => StationRoute,
});
const vehicleTitle = (t: Station3DTrain) => `${t.mode === 'tram' ? 'Tram' : t.mode === 'bus' ? 'Bus' : ''} ${t.line || t.category}`.trim();
function startTrains(v: SolidView, opts: Station3DOpenOptions, id: number) {
  classNow = myClass();
  classSeq++;
  const r0 = v.route;
  arrivalAt = r0 && r0.points.length ? [r0.points[r0.points.length - 1][0], r0.points[r0.points.length - 1][1]] : null;
  aimedKey = '';
  trainStates = [opts.alight, opts.board].filter((t): t is Station3DTrain => !!t).map((t) => ({ train: t, shown: null, layout: null, target: [], plan: null, planned: t.mode !== 'train', hidden: false }));
  // the same track or stop for both (they are there one after the other): the one you take, until asked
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
/** No coach of your class could be chosen (the order of the coaches is not known: the engine has no key for the
 *  formation service, or the train has none; or none suits): the nearest door of the train instead, so the way still
 *  leads into it. Once both the train and the choice are in. True when it took over (it applies the trains itself). */
function nearestDoor(v: SolidView, st: TrainState, id: number): boolean {
  const t = st.train, p = st.plan;
  if (t.mode !== 'train' || t.role !== 'board' || !st.shown || !st.planned) return false;
  if (p && p.board && p.board.door && !p.nearest) return false;
  const ask = classSeq;
  planNearestDoor(t, planCtx(), st.shown.sectors, arrivalAt, st.shown.coaches, p ? p.missing : null).then((np) => {
    if (id !== seq || view !== v || !trainStates.includes(st) || ask !== classSeq) return;
    if (np) { st.nearestWhy = p ? p.missing : null; st.plan = np; }
    applyTrains();
  });
  return true;
}
// the coach for this ride (once per ride and class: the same at every station of it)
function choose(v: SolidView, st: TrainState, id: number) {
  const ask = classSeq;
  planCoach(st.train, planCtx()).then((plan) => {
    if (id !== seq || view !== v || !trainStates.includes(st) || ask !== classSeq) return;
    st.plan = plan; st.planned = true; st.nearestWhy = undefined;
    if (!nearestDoor(v, st, id)) applyTrains();
  });
}
function draw(v: SolidView, st: TrainState) {
  const t = st.train, end = endOf(t), s = st.shown, p = st.plan;
  const mine = p && (t.role === 'board' ? p.board : p.alight);
  st.target = mine ? [mine.idx] : [];
  const door = mine && mine.door;
  const lay = p && p.nearest ? p.lay : null;
  st.layout = v.setTrain!({
    role: t.role, kind: t.mode === 'train' ? 'train' : t.mode === 'tram' ? 'tram' : 'bus', ref: t.ref,
    coaches: lay ? null : s ? s.coaches : null, sectors: lay ? lay.sectors : s ? s.sectors : sectorList(t.sectors),
    around: lay ? lay.around : null, maxLen: lay ? lay.maxLen : undefined, nearest: !!(p && p.nearest),
    target: st.target, sector: door ? door.sector : null,
    crowd: s ? s.crowd : null, cls: classNow, door: door ? { xy: door.xy, inside: door.inside } : null,
    pose: t.mode === 'train' ? null : { uic: end.uic, ref: end.ref, ll: end.ll, heading: end.heading }, title: vehicleTitle(t),
    heading: end.heading,
  });
  // laid out for the card, not drawn
  if (st.hidden && v.clearTrain) v.clearTrain(t.role);
}
/** The vehicle you arrive in and the one you take stop at the same track (or tram or bus stop): drawn together, they
 *  would stand in each other. */
function sameBerth(): boolean {
  const a = trainStates.find((x) => x.train.role === 'alight'), b = trainStates.find((x) => x.train.role === 'board');
  if (!a || !b || a.train.mode !== b.train.mode) return false;
  const ea = a.train.alight, eb = b.train.board, pk = StationRoute.platformKey;
  if (a.train.mode === 'train') return !!ea.key && ea.key === eb.key && !!ea.ref && pk(ea.ref) === pk(eb.ref);
  return ea.uic === eb.uic && pk(ea.ref) === pk(eb.ref);
}
// draws every vehicle as it now is, and aims the way at the chosen doors: while you look at the whole way (not a
// floor you picked, and not in the middle of the steps unless you changed your class)
function applyTrains() {
  const v = view;
  if (!v || !cur) return;
  for (const st of trainStates) draw(v, st);
  const at = (role: 'board' | 'alight') => {
    const st = trainStates.find((x) => x.train.role === role), p = st && st.plan;
    const mine = p && (role === 'board' ? p.board : p.alight), door = mine && mine.door;
    return st && door ? { stop: { uic: st.train.uic, ref: st.train.ref, at: door.xy, sector: door.sector } } : null;
  };
  const toDoor = at('board'), fromDoor = at('alight');
  const key = (toDoor || fromDoor) ? JSON.stringify([fromDoor, toDoor]) : '';
  const from = cur.opts.from, to = cur.opts.to;
  // aimed at the doors whenever they change (also back at the platform when a class has no coach any more): on the
  // overview the way is framed anew; in the steps, in first person or playing, you stay where you are on it
  if (key !== aimedKey && from && to) {
    aimedKey = key;
    // the ends keep their positions (a fallback for the router), the stop gains the door
    const aim = (e: Station3DEndpoint, door: { stop: StationRouteStopRef } | null) => (door ? ({ ...(e as object), ...door } as StationRouteEndpoint) : e);
    const busy = lastChange.step >= 0 || lastChange.focusLevel != null || lastChange.pov || lastChange.playing;
    if (busy && v.reaim) v.reaim(aim(from, fromDoor), aim(to, toDoor), cur.opts.prefs || null);
    else v.plan(aim(from, fromDoor), aim(to, toDoor), cur.opts.prefs || null);
    floorsRail();
    syncFloors();
    if (!busy) overviewAgain(v);
  } else overviewAgain(v);
  renderTrain();
}
// the whole way framed again with the vehicles in it (the view framed the way alone when it opened)
function overviewAgain(v: SolidView) {
  if (trainStates.some((s) => s.layout && s.layout.cars.length) && v.route && lastChange.step < 0 && lastChange.focusLevel == null) v.whole();
}
const CROWD_TEXT: Record<TrainCrowd, string> = { 1: 'few people', 2: 'some people', 3: 'many people' };
function crowdPips(level: TrainCrowd, label: string) {
  const i = el('i', 'stv-crowd stv-crowd-' + level, el('s'), el('s'), el('s'));
  i.title = label;
  i.setAttribute('aria-hidden', 'true');
  return i;
}
function coachName(c: TrainCoach) {
  if (c.kind === 'loco') return 'Locomotive';
  if (c.kind === 'restaurant') return 'Restaurant';
  if (c.kind === 'sleeper') return 'Sleeping car';
  if (c.kind === 'luggage' || c.kind === 'other') return 'No seats';
  return c.cls === 12 ? '1st and 2nd class' : c.cls === 1 ? '1st class' : '2nd class';
}
const mins = (s: number) => (s < 45 ? 'under a minute' : `${Math.round(s / 60)} min`);
function classSwitch() {
  const seg = el('div', 'stv-seg');
  seg.setAttribute('role', 'group');
  seg.setAttribute('aria-label', 'Your class');
  for (const c of [1, 2] as const) {
    const b = btn('stv-seg-b' + (classNow === c ? ' on' : ''), c === 1 ? '1st class' : '2nd class', () => {
      if (classNow === c || !view) return;
      classNow = c; setClass(c); classSeq++;
      // the coaches are chosen again for this class (each ride once); the walk follows
      for (const st of trainStates) if (st.train.mode === 'train') { st.planned = false; choose(view, st, seq); }
      renderTrain();
      // the card was drawn anew: the focus goes back to this button
      if (ui) { const again = ui.train.querySelector<HTMLButtonElement>(`.stv-seg-b[data-c="${c}"]`); if (again) again.focus({ preventScroll: true }); }
    }, c === 1 ? '1st' : '2nd');
    b.dataset.c = String(c);
    b.setAttribute('aria-pressed', classNow === c ? 'true' : 'false');
    seg.append(b);
  }
  return seg;
}
function renderTrain() {
  if (!ui) return;
  const box = ui.train;
  box.textContent = '';
  const cards = trainStates.map((st, i) => trainCard(st, i === trainStates.findIndex((x) => x.train.mode === 'train'))).filter(Boolean) as { el: HTMLElement; said: (Node | string)[] }[];
  box.hidden = !cards.length;
  for (const c of cards) box.append(c.el);
  // for screen readers: what the cards now say (they are drawn anew each time; names as written: nodes)
  const said = cards.flatMap((c, i) => (i ? [' ', ...c.said] : c.said));
  const text = said.map((x) => (typeof x === 'string' ? x : x.textContent)).join('');
  if (ui.trainLive.textContent !== text) ui.trainLive.replaceChildren(...said);
}
function trainCard(st: TrainState, withClass: boolean): { el: HTMLElement; said: (Node | string)[] } | null {
  const t = st.train, s = st.shown, L = st.layout, p = st.plan, end = endOf(t), board = t.role === 'board';
  const card = el('div', 'stv-vehicle' + (board ? '' : ' alight'));
  const when = t.dep != null && board ? swissHm((t.dep + (t.delayS || 0)) * 1000) : '';
  const where = t.mode === 'train' ? `platform ${t.ref}` : t.ref ? `stop ${t.ref}` : asWritten(end.name);
  card.append(el('div', 'stv-train-head', el('span', 'stv-kind stv-k-train', icon(t.mode === 'bus' ? 'bus' : t.mode === 'tram' ? 'tram' : 'train', 18)),
    el('div', 'stv-train-name', el('b', null, `${board ? '' : 'Arriving: '}${t.mode === 'train' ? (t.line || t.category) + (t.number ? ' · ' + t.number : '') : vehicleTitle(t)}`),
      el('small', null, ...(t.headsign ? ['to ', asWritten(t.headsign), ' · '] : []), where, when ? ' · ' + when : '')),
    withClass ? classSwitch() : null));
  // one at a time on a shared track: this one is shown, or a button shows it instead of the other
  if (trainStates.length > 1 && trainStates.some((x) => x.hidden)) {
    const other = board ? 'the train you arrive in' : 'the one you take';
    const row = el('div', 'stv-berth', el('span', null, st.hidden ? `Same ${t.mode === 'train' ? 'track' : 'stop'} as ${other}: not drawn now.` : `Shown here; ${other} uses the same ${t.mode === 'train' ? 'track' : 'stop'}.`));
    if (st.hidden) row.append(btn('stv-btn stv-berth-b', `Show ${board ? 'the vehicle you take' : 'the vehicle you arrive in'} here`, () => {
      for (const x of trainStates) x.hidden = x !== st;
      applyTrains();
    }, 'Show it'));
    card.append(row);
  }
  const lines: (Node | string)[] = [];
  if (t.mode !== 'train') {
    if (!developerMode()) lines.push(L && L.cars.length ? 'Approximate stopping position.' : 'Stopping position unavailable.');
    else lines.push(L && L.cars.length ? `A typical ${t.mode} is drawn at its stop: its shape and the exact place it stops are approximate.`
      : `Where the ${t.mode} stops is not known here (no direction of travel, or the stop is not in this station’s model).`);
    card.append(el('div', 'stv-train-text', ...lines));
    return { el: card, said: lines };
  }
  // the coaches as they stand, sector A on the left (coaches the model cannot place: in the formation's order)
  let cars: TrainCar[] = L && !L.approx ? L.cars.slice() : [];   // laid out without sectors (approx): drawn, not placed
  const unplaced = !cars.length && !!(s && s.coaches);
  if (unplaced) cars = s!.coaches!.map((c, idx) => ({ coach: c, idx, s0: 0, s1: 0, a: [0, 0], b: [0, 0], noseA: false, noseB: false }));
  const names = L ? L.sectors.map((x) => x.name) : [];
  if (names.length > 1 && names[0] > names[names.length - 1]) cars.reverse();
  const secOf = (s0: number, s1: number) => {
    const m = (s0 + s1) / 2, x = L && L.sectors.find((q) => m >= Math.min(q.s0, q.s1) && m <= Math.max(q.s0, q.s1));
    return x ? x.name : '';
  };
  const strip = el('div', 'stv-cars');
  strip.setAttribute('role', 'list');
  const tg = new Set(st.target);
  let lastSec = '';
  for (const car of cars) {
    const c = car.coach, on = tg.has(car.idx);
    const sec = c && c.sectors.length ? c.sectors[0] : secOf(car.s0, car.s1);
    const kids: (Node | string)[] = [];
    if (c && c.kind === 'coach') kids.push(c.cls === 12 ? '1|2' : String(c.cls));
    else if (c && c.kind === 'restaurant') kids.push(icon('food', 13));
    if (c && !c.closed && c.wheelchair) kids.push(icon('wheelchair', 11));
    else if (c && !c.closed && c.bike) kids.push(icon('bike', 11));
    else if (c && !c.closed && c.family) kids.push(icon('family', 11));
    const cls = 'stv-car' + (c ? ' k-' + c.kind + (c.cls ? ' c' + c.cls : '') + (c.closed ? ' closed' : '') : ' k-unknown')
      + (on ? ' on' : '') + (cars.indexOf(car) === 0 ? ' end-l' : '') + (cars.indexOf(car) === cars.length - 1 ? ' end-r' : '');
    // (said in words of its own, not an aria-label: where it goes is a name, as written)
    const drawn = [el('span', cls, ...kids), el('small', 'stv-car-sec', sec !== lastSec ? sec : '')];
    for (const d of drawn) d.setAttribute('aria-hidden', 'true');
    const said = c ? [coachName(c), c.number ? 'coach ' + c.number : '', c.closed ? 'closed' : '', c.declassed && !c.closed ? 'open to all classes today' : '',
      c.wheelchair ? 'wheelchair spaces' : '', c.bike ? 'bikes' : '', c.family ? 'family zone' : '', c.goesTo ? el('span', null, 'goes to ', asWritten(c.goesTo)) : '',
      c.sectors.length ? 'sector ' + c.sectors.join(' and ') : '', on ? (board ? 'get on here' : 'you arrive in this coach') : '']
      : ['Coach', sec ? 'sector ' + sec : ''];
    const item = el('span', 'stv-car-w', ...drawn, el('span', 'stv-sr', ...said.filter(Boolean).flatMap((x, n) => (n ? [', ', x] : [x]))));
    item.setAttribute('role', 'listitem');
    lastSec = sec;
    strip.append(item);
  }
  if (cars.length) card.append(strip);
  // what it means
  const mine = p && (board ? p.board : p.alight);
  const coach = mine && s && s.coaches ? s.coaches[mine.idx] : null;
  const k = classNow === 1 ? '1st' : '2nd';
  if (!s || !st.planned) lines.push('Looking up the order of the coaches…');
  else if (p && p.nearest && mine && board) {
    // no coach of your class could be chosen: the nearest door of the train, and why
    const sector = mine.door && mine.door.sector ? ` · sector ${mine.door.sector}` : '';
    lines.push(el('b', null, `Get on at the nearest door${sector}`), mine.seconds != null ? ` (${mins(mine.seconds)} on foot).` : '.');
    const w = st.nearestWhy;
    const also = p.nearest === 'arrival' ? ' Where on the platform it stops isn’t known either: check the display.' : '';
    if (w === 'portion') lines.push(' The train splits on the way and its data does not say which part stops at ', asWritten(t.alight.name), ': check the signs on the platform.' + also);
    else lines.push(' ' + (w === 'class' ? `No open ${k} class coach is listed for this train: the way leads to its nearest open coach.`
      : w === 'wheelchair' ? `No ${k} class coach with wheelchair spaces is listed for this train: the way leads to its nearest open coach; ask the staff on the platform.`
        : w === 'unreachable' ? `None of its ${k} class coaches can be walked to from here: the way leads to its nearest open coach.`
          : `Where its ${k} class coaches are isn’t published for this train, so the way leads to its nearest door. ${k === '1st' ? 'First class coaches have a yellow band and a 1 by the doors.' : 'Second class coaches have a 2 by the doors.'}`)
      + also);
  } else if (coach && mine) {
    const sector = mine.door && mine.door.sector ? `sector ${mine.door.sector}` : coach.sectors.length ? `sector ${coach.sectors.join('–')}` : '';
    const name = coach.number ? `coach ${coach.number}` : 'this coach';
    if (board) {
      lines.push(el('b', null, `Get on ${name}${sector ? ' · ' + sector : ''}`), `: ${k} class${p!.board && coach.wheelchair && cur && cur.opts.prefs && cur.opts.prefs.wheelchair ? ', with wheelchair spaces' : ''}.`);
      const toDoor = p!.board && p!.board.seconds != null ? `${mins(p!.board.seconds)} to its door here` : '';
      const fromIt = p!.alight && p!.alight.seconds != null ? `${mins(p!.alight.seconds)} from it at ` : '';
      if (toDoor || fromIt) lines.push(` The shortest walk: ${[toDoor, fromIt].filter(Boolean).join(' and ')}`, fromIt ? asWritten(t.alight.name) : '', '.');
      if (coach.goesTo) lines.push(' The train splits on the way: this coach goes to ', asWritten(coach.goesTo), '.');
    } else {
      lines.push(el('b', null, `You arrive in ${name}${sector ? ' · ' + sector : ''}`), ', the coach suggested where you got on' + (p!.alight && p!.alight.seconds != null ? `: ${mins(p!.alight.seconds)} from its door to where you go next.` : '.'));
    }
  } else if (p && p.missing && board) {
    const parts = [...new Set((s.coaches || []).map((c) => c.goesTo).filter(Boolean))];
    lines.push(el('b', null, 'No coach to suggest'), '. ', ...(
      p.missing === 'portion' ? ['The train splits on the way (to ', asWritten(parts.join(' and ')), ') and its data does not say which part stops at ', asWritten(t.alight.name), ': check the signs on the platform.']
        : p.missing === 'class' ? [`No open ${k} class coach is listed for this train.`]
          : p.missing === 'wheelchair' ? [`No ${k} class coach with wheelchair spaces is listed for this train: ask the staff on the platform.`]
            : p.missing === 'unmatched' ? [`None of its ${k} class coaches is listed both here and at `, asWritten(t.alight.name), '.']
              : ['There is no way here to the doors of its coaches.']), ' The way leads to the platform.');
  } else if (unplaced) {
    lines.push(developerMode() ? 'This station’s model does not have the sectors of this platform, so the coaches cannot be shown where they stop.' : 'Coach positions unavailable for this platform.');
  } else if (s.sectors.length) {
    const r = s.sectors.length > 1 ? `sectors ${s.sectors[0]}–${s.sectors[s.sectors.length - 1]}` : `sector ${s.sectors[0]}`;
    lines.push(el('b', null, `${board ? 'Stops' : 'Arrives'} in ${r}`), '. ' + (s.missing === 'nokey' ? 'The order of its coaches isn’t available right now.'
      : s.missing === 'failed' ? 'The order of its coaches could not be loaded.'
        : s.missing === 'unplaced' ? 'Its coaches are listed, but not where they stop at this platform.'
          : s.missing === 'pending' ? 'The order of its coaches is published about three hours before it starts.'
          : !board && s.coaches ? 'Which coach you are in is known only for a ride on one train from where you got on.' : 'No order of its coaches is published for this train.'));
  } else if (!cars.length) lines.push('Where on the platform it stops is not known.');
  if (lines.length) {
    // the sheet at its smallest shows one line: the first sentence (where to get on)
    const first = lines[0];
    card.append(el('div', 'stv-train-sum', typeof first === 'string' ? first : first.textContent || ''));
    card.append(el('div', 'stv-train-text', ...lines));
  }
  if (s && s.crowd) {
    const row = el('div', 'stv-train-crowd');
    for (const [kk, v] of [[1, s.crowd.first], [2, s.crowd.second]] as const) {
      if (!v) continue;
      row.append(el('span', 'stv-crowd-item' + (kk === classNow ? ' mine' : ''), crowdPips(v, CROWD_TEXT[v]), `${kk === 1 ? '1st' : '2nd'}: ${CROWD_TEXT[v]}`));
    }
    // one figure per class for the whole train: it cannot tell coaches apart, so the choice is by the walk alone
    row.append(el('small', null, board ? 'expected from here, for the whole train' : 'expected on this ride'));
    card.append(row);
  }
  card.append(el('div', 'stv-train-src', [s && s.coaches ? 'Coaches: Train Formation Service, opentransportdata.swiss' : 'Sectors: timetable',
    s && s.crowd ? 'occupancy forecast: opentransportdata.swiss' + (s.crowdVia ? ' via ' + s.crowdVia : '') : ''].filter(Boolean).join(' · ')));
  return { el: card, said: lines.map((x) => (typeof x === 'string' ? x : x.cloneNode(true))) };
}

// ------------------------------------------------------------------ you
// The floor you are on, ringed, and each floor's probability as a bar
function ringFloors(u: SolidUserState | null | undefined) {
  if (!ui) return;
  const probs = (u && u.visible && u.levelProbs) || {};
  for (const b of ui.floors.querySelectorAll<HTMLButtonElement>('.stv-floor[data-l]')) {
    const id = +b.dataset.l!, p = (probs as Record<string, number>)[id] || 0;
    b.style.setProperty('--p', p.toFixed(3));
    b.classList.toggle('here', !!(u && u.visible && u.level != null && Math.round(u.level) === id));
  }
}
function renderYou(u: SolidUserState) {
  if (!ui || !view) return;
  const here = !!(u && u.visible && !u.outside && u.x != null && u.y != null);
  if (here !== pickYou && ui.guide.querySelector('.stv-find')) render();
  const me = ui.guide.querySelector<HTMLButtonElement>('.stv-me');
  if (me) { me.hidden = !(u && u.visible); me.setAttribute('aria-pressed', u && u.follow ? 'true' : 'false'); me.classList.toggle('on', !!(u && u.follow)); }
  ringFloors(u);
  const t = ui.you;
  t.className = 'stv-you';
  if (!u || (!u.visible && !u.outside)) { t.textContent = ''; return; }
  if (u.outside) {
    t.className = 'stv-you off';
    t.textContent = `You’re about ${u.far! > 1500 ? (u.far! / 1000).toFixed(1) + ' km' : Math.round(u.far! / 50) * 50 + ' m'} from this station.`;
    return;
  }
  const acc = `±${Math.round(u.acc || 0)} m`;
  const probs: Record<string, number> = (u.visible && u.levelProbs) || {};
  const top = Object.entries(probs).sort((a, b) => b[1] - a[1]).slice(0, 2).filter(([, p]) => p >= 0.05);
  if (u.level == null) {
    t.className = 'stv-you unsure';
    t.textContent = top.length > 1 ? `Floor unsure: ${top.map(([id, p]) => `${levelTag(+id)} ${Math.round(p * 100)} %`).join(' or ')} · ${acc}` : `Floor unknown · ${acc}`;
  } else if (u.levelProb != null && u.levelProb <= 0.6) {
    t.className = 'stv-you unsure';
    t.textContent = `Probably level ${levelTag(u.level)} (${Math.round(u.levelProb * 100)} %) · ${acc}`;
  } else t.textContent = `You: level ${levelTag(u.level)} · ${acc}${u.mode === 'route' ? ' · on the way' : ''}`;
}

export const StationView = {
  /** Is there a continuous model for this station key? (after `ready()`; false before) */
  has, ready,
  open,
  close: (): void => close3d(),
  isOpen: (): boolean => !!cur,
  setUser: (u: Station3DUser | null | undefined): void => {
    user = u || null; userAt = performance.now();
    if (view && (!view.model.layoutNote || view.route) && view.setUser) view.setUser(user);
  },
  /** fn(detail) at every 'opening', 'open', 'close', 'step', 'done', 'error' of the view; returns what takes it off. */
  on: on as <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void) => () => void,
  off: off as <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void) => void,
  /** The model, its continuous companion, the router, the styles and three.js, ahead of an open. */
  preload: (key: string): Promise<boolean> => Promise.all([loadCss(), loadStation(key), loadRenderer()]).then(() => true, () => false),
  /** Tests: the open view. */
  _view: (): SolidView | null => view,
};
