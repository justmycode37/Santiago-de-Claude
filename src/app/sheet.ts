// ---- Journey sheet, as in the Kante app (branch nikitas-implementation, screens/journey.tsx): a bottom sheet with
//      three detents, the leg chain and times in its header, the trip as one timeline (time · rail · names ·
//      platform), "where to stand" at every boarding, written walking directions, and Start · share · arrival
//      in a bar below. The map and the bar at the top of the screen are this app's own. ----
import { menu } from './menu.ts';
import { wrap } from './search.ts';
import { topUiBottom } from './trip-ends.ts';
import { jBody, jFoot, jHandle, jHead, journeyEl } from './journey-map.ts';
import { lineLabel, lineVars, modeOf, stopName, type JourneyDirection, type JourneyRideStep, type LineLike, type LineMode } from './journey-steps.ts';
import { mk } from '../dom.ts';
import { platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { fitJourney, fitStep } from './pill.ts';
import { followCamOn } from './follow-cam.ts';
import { vehicleFollowing } from './vehicle-follow.ts';
import { journey, sheet } from './state.ts';
import type { JourneyEdge, JourneyPlatformAt } from '../engine-journey.ts';

/** A child of h(): an element (or any other node) or text; a number is written as text; null, undefined, false
 *  and '' are skipped; arrays are flattened, however deep. */
type HChild = Node | string | number | false | null | undefined | HChild[];
/** What is left of the children once the arrays are flattened. */
type HLeaf = Exclude<HChild, HChild[]>;
/** Where the sheet rests: fitted to its header, half the screen, or up to the top bar. */
type SheetDetent = 'low' | 'mid' | 'full';
/** The sheet's top edge (px from the top of the window) at each detent, and the window's height. */
interface SheetPositions { full: number; mid: number; low: number; h: number }
/** A walking direction picked in the sheet: the journey step and which of its directions. */
export interface JourneyFocus { step: number; dir: number }
/** What quayOf() (sheet.ts) reads of a ride's step: its ride, and where it stops once the step has been
 *  placed. A row of the list of journeys (optionRow() in sheet-content.ts) has only the ride. */
type QuayRide = Pick<JourneyRideStep, 's'> & Partial<Pick<JourneyRideStep, 'depAt' | 'arrAt'>>;
/** Where a ride stops, as quayOf() (sheet.ts) reads it of the ride's step. */
export interface Quay {
  /** The platform's or bay's name as signed ("7", "C"); '' at a stop without signed ones. */
  label: string;
  /** "A–D"; '' when the platform is given without sectors. */
  sectors: string;
  /** Its noun, and the noun as it is written in the narrow column. */
  word: 'Platform' | 'Bay' | 'Pier';
  short: 'Pl.' | 'Bay' | 'Pier';
  /** The edge on the map; null when only the stop is known. */
  edge: JourneyEdge | null;
  /** The compass direction the vehicle travels in there, when it is known. */
  travel: number | null | undefined;
  /** The timetable's platform when today's is another one, else null. */
  planned: string | null;
  /** The stop's name. */
  station: string | null | undefined;
}

const KICON = {
  back: '<path d="M19 12H5M11 6l-6 6 6 6"/>',
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  nav: '<path d="M12 3l7 17-7-4-7 4z" fill="currentColor"/>',
  clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  walk: '<circle cx="13" cy="4.5" r="1.7" fill="currentColor"/><path d="M9.5 21l2.2-6.2-2.4-2.6L10.6 8l3 3 3 .8M10.6 8L7.8 9.4 7 12.6M11.7 14.8l3.2 2.4.9 3.8"/>',
  tram: '<rect x="6" y="5.5" width="12" height="11.5" rx="3"/><path d="M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6"/><path d="M9.5 14.2h.01M14.5 14.2h.01" stroke-width="2.6"/>',
  bus: '<rect x="5" y="4" width="14" height="13" rx="3"/><path d="M5 11h14M8 17v2.5M16 17v2.5"/><path d="M8.6 14h.01M15.4 14h.01" stroke-width="2.6"/>',
  rail: '<rect x="6" y="3" width="12" height="14" rx="3.5"/><path d="M6 10.5h12M9 21l2-4M15 21l-2-4"/><path d="M9.5 13.8h.01M14.5 13.8h.01" stroke-width="2.6"/>',
  boat: '<path d="M3 18.5c1.5 1.4 3 1.4 4.5 0s3-1.4 4.5 0 3 1.4 4.5 0 3-1.4 4.5 0M5.2 15l-1-4h15.6l-1 4M8 11V6.5h8V11M12 6.5V4"/>',
  cable: '<path d="M3 5.5l18-2.5M12 4.3V8"/><rect x="7" y="8" width="10" height="10.5" rx="2.5"/><path d="M7 13h10"/>',
  'stairs-up': '<path d="M4 20h4v-4h4v-4h4V8h4M5 10l5-5M10 5H6.5M10 5v3.5"/>',
  'stairs-down': '<path d="M4 20h4v-4h4v-4h4V8h4M5 4l5 5M10 9H6.5M10 9V5.5"/>',
  flag: '<path d="M5 21V4M5 4.5h12l-2.5 4 2.5 4H5"/>',
  dot: '<circle cx="12" cy="12" r="4" fill="currentColor"/>',
  right: '<path d="M9 5l7 7-7 7"/>',
  down: '<path d="M5 9l7 7 7-7"/>',
  stay: '<path d="M12 4.5v15M6 13.5l6 6 6-6"/>',
  up: '<path d="M5 15l7-7 7 7"/>',
  map: '<path d="M9 4L3 6.2V20l6-2.2 6 2.2 6-2.2V4l-6 2.2L9 4zM9 4v13.8M15 6.2V20"/>',
  list: '<path d="M9 6.5h11M9 12h11M9 17.5h11"/><path d="M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01" stroke-width="2.8"/>',
  alert: '<path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/>',
  info: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5.5"/><path d="M12 7.7h.01" stroke-width="2.6"/>',
  share: '<path d="M12 15V3.5M12 3.5L8 7.5M12 3.5l4 4M5 12.5V20h14v-7.5"/>',
  bookmark: '<path d="M7 4h10v16l-5-3.8L7 20z"/>',
  ticket: '<path d="M4 7h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4z"/><path d="M15 7.5v1.5M15 11.25v1.5M15 15v1.5"/>',
  go: '<path d="M5 12h14M13 6l6 6-6 6"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7"/>',
  arrow: '<path d="M12 3.5l5.5 15-5.5-3.3-5.5 3.3z" fill="currentColor" stroke-linejoin="round"/>',
  refresh: '<path d="M19.5 12a7.5 7.5 0 11-2.4-5.5M19.5 4.5v4h-4"/>',
  cube: '<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9"/>',
  temp: '<path d="M10 13.8V5.5a2 2 0 0 1 4 0v8.3a4 4 0 1 1-4 0z"/><path d="M12 16.5V9"/>',
  shelter: '<path d="M3 10.5L12 4l9 6.5M6 9v11h12V9"/>',
  bell: '<path d="M6 16.5V11a6 6 0 0 1 12 0v5.5l1.5 2h-15z"/><path d="M10 20.5a2 2 0 0 0 4 0"/>',
};
/** The name of an icon of the sheet's set. */
export type KIconName = keyof typeof KICON;
export const MODE_K: Record<LineMode, KIconName> = { train: 'rail', tram: 'tram', bus: 'bus', boat: 'boat', cable: 'cable' };
export const MODE_NAME = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
export const STEP_K: Record<JourneyDirection['kind'], KIconName> = { depart: 'nav', walk: 'walk', 'stairs-up': 'stairs-up', 'stairs-down': 'stairs-down', arrive: 'flag' };
const kTpl = document.createElement('template');
export function kIcon(name: KIconName, size = 20, cls?: string) {
  kTpl.innerHTML = `<svg class="icon${cls ? ' ' + cls : ''}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${KICON[name] || KICON.dot}</svg>`;
  return kTpl.content.firstChild as SVGSVGElement;
}
// h('div', 'cls', …children): strings become text, null / false / '' are skipped, arrays are flattened
export function h<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, ...kids: HChild[]): HTMLElementTagNameMap[K] {
  const e = mk(tag, cls);
  ((kids as unknown[]).flat(Infinity) as HLeaf[]).forEach((k) => { if (k != null && k !== false && k !== '') e.append(typeof k === 'object' ? k : String(k)); });
  return e;
}
export function kBtn(cls: string, label: string | null, onClick: (e: MouseEvent) => void, ...kids: HChild[]) {
  const b = h('button', cls, ...kids);
  b.type = 'button';
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
}

// "+4 min" after a time, in the alarm colour; nothing when on time
export function kDelay(min: number) {
  if (!min) return null;
  // (a screen reader hears the words: an aria-label on a span is not read)
  return h('span', 'delay ' + (min > 0 ? 'late' : 'early'), kSeen(`${min > 0 ? '+' : '−'}${Math.abs(min)} min`),
    kSaid(` ${Math.abs(min)} ${Math.abs(min) === 1 ? 'minute' : 'minutes'} ${min > 0 ? 'late' : 'early'}`));
}
/** Words a screen reader says in place of what is drawn (.sr-only: not shown). */
export const kSaid = (text: string) => h('span', 'sr-only', text);
// A place name that may break after each "/" (Bahnhofplatz/<wbr>HB): a narrow column breaks it there, not inside
// a word (the columns' overflow-wrap: anywhere breaks a word only when nothing else fits)
export function slashBreaks(name: string): (Node | string)[] {
  return name.split(/(?<=\/)(?=.)/).flatMap((part, k) => (k ? [document.createElement('wbr'), part] : [part]));
}
/** A stop's or a place's name inside a sentence: as written on the signs, never sent to the page's translation
 *  (translate.ts; nor put in an aria-label, which goes to it: the words around it said with kSaid()). */
export function nameSpan(name: string) {
  const e = h('span', null, slashBreaks(name));
  e.setAttribute('translate', 'no');
  return e;
}
/** Words drawn for the eye only (a screen reader is told kSaid()'s instead). */
export function kSeen(...kids: HChild[]) {
  const e = h('span', null, ...kids);
  e.setAttribute('aria-hidden', 'true');
  return e;
}
// Line badge: a plain rounded rectangle in the line's colour ("IC 8", "S3"; a bare number gets its mode icon)
export function kBadge(j: LineLike, size?: 'lg' | null, withIcon?: boolean) {
  const label = lineLabel(j), mode = modeOf(j.category);
  const b = h('span', 'badge' + (size ? ' ' + size : ''), withIcon || !label ? kIcon(MODE_K[mode] || 'bus', size === 'lg' ? 16 : 13) : null, label);
  b.setAttribute('role', 'img');
  b.setAttribute('aria-label', mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`);
  return lineVars(b, j);
}
export const chainIcon = (j: LineLike) => !(modeOf(j.category) === 'train' && /[A-Za-z]/.test(lineLabel(j))); // "IC 8" says train by itself

// Where a ride stops: the label ("7", "C"), its noun, and the timetable's platform when it has changed today
export function quayOf(r: QuayRide, end: 'dep' | 'arr'): Quay {
  const s = r.s, stop = end === 'dep' ? s.from : s.to, at = ((end === 'dep' ? r.depAt : r.arrAt) || {}) as Partial<JourneyPlatformAt>;
  const now = platformOf(stop), plan = stop.plannedLabel; // plannedLabel: set when the platform has changed today
  const parsed = splitPlatform(now === '–' ? '' : now);
  // Lettered tram bays and a sector list without a platform number cannot be split from the joined label.
  const sectors = parsed.sectors || stop.quay?.sectors || '';
  const num = stop.quay?.sectors && !parsed.sectors ? stop.quay.label : parsed.num;
  const edge = at.edge || null;
  const label = num || (edge && edge.ref) || '';
  const word = platformWord(s.line); // Platform · Bay · Pier
  return { label, sectors, word, short: word === 'Platform' ? 'Pl.' : word, edge, travel: at.travel,
    planned: plan && splitPlatform(plan).num !== num ? splitPlatform(plan).num : null, station: stopName(stop) };
}
// The boarding point in its fixed slot: right-aligned, bold ("Pl. 7", "Bay C"); nothing for an unsigned stop
export function kPlat(q: Quay | null | undefined, long?: boolean) {
  if (!q || !q.label) return null;
  // "Pl. 7" for the eye, "Platform 7" for a screen reader, as one piece (an aria-label on a span is not read)
  const noun = h('span', 'plat-noun', long ? q.word : q.short), label = h('b', null, q.label);
  noun.setAttribute('aria-hidden', 'true');
  label.setAttribute('aria-hidden', 'true');
  return h('span', 'plat' + (q.planned ? ' changed' : ''), noun, label,
    kSaid(`${q.word} ${q.label}${q.planned ? `, changed from ${q.planned}` : ''}`));
}

// ---- Sheet: low (fitted to its header), middle (half the screen), expanded (stopping below the top bar) ----
export let sheetDetent: SheetDetent = 'low';
const SHEET_GRIP = 26;
// A short screen (a phone held sideways, the sheet beside the map; or the app in half of a split screen, the sheet below
// it), where under the search card the sheet had barely a row of the journeys: expanded, the sheet takes the whole
// column from the search card's top, and the card steps aside (index.html, body.sheet-over-search) until the sheet
// comes down again. Not under way (the progress pill stays), nor while you type in the card (turning the phone then
// would hide the field you are in).
export const overSearch = () => window.innerHeight < 520
  && !document.body.classList.contains('following') && !document.body.classList.contains('searching') && !!wrap.offsetHeight;
function sheetPositions(): SheetPositions {
  const hgt = window.innerHeight;
  // (low and middle stay below the card in any case: only the raised sheet covers it)
  const menuBottom = document.body.classList.contains('map-bar') ? 0 : menu.getBoundingClientRect().bottom;
  const below = Math.round(Math.max(topUiBottom(), menuBottom, 0) + 8);
  const over = overSearch(), full = over ? wrap.offsetTop : below;
  const footH = jFoot.offsetHeight || 0, headH = jHead.offsetHeight || 60;
  const low = Math.max(over ? below : below + 40, hgt - SHEET_GRIP - headH - footH);
  let mid = Math.min(low, Math.max(below, Math.round(hgt * 0.5)));
  if (low - mid < 60) mid = low; // (landscape: a 24 px sliver slices the first row in half)
  return { full, mid, low, h: hgt };
}
/** The card stepped aside for the raised sheet, or back: hidden, and out of reach of focus and TalkBack at once (its
 *  children inert: the card itself is made inert by the dialogs over the page, settings.ts and the others). */
export function sheetOverSearch(on: boolean) {
  if (on === document.body.classList.contains('sheet-over-search')) return;
  document.body.classList.toggle('sheet-over-search', on);
  for (const el of wrap.children as HTMLCollectionOf<HTMLElement>) el.inert = on;
}
// While a finger drags the sheet, placing it waits: the drag places it as it ends (placing it now would jump it away
// from under the finger), and measures the detents again on its next move (the header or footer may have changed:
// a live update, a fare).
let dragging = false, remeasure = false;
let resetDrag = () => { dragging = false; remeasure = false; document.body.classList.remove('sheet-high'); };
/** Ends any sheet drag in progress (when the journey closes, opens anew, or the screen turns wide). */
export function cancelSheetDrag() { resetDrag(); }
/** Before a search field is focused from code (a shared place, setting Home): the raised sheet, which made the
 *  search card inert sideways, steps down to its middle, so the field takes the focus. */
export function uncoverSearch() {
  if (document.body.classList.contains('sheet-over-search')) placeSheet('mid', true);
}

function syncSheetLayout(pos: SheetPositions, d: SheetDetent) {
  const footH = jFoot.offsetHeight || 0, headH = jHead.offsetHeight || 60;
  journeyEl.style.setProperty('--foot-h', `${footH}px`);
  const avail = pos.h - pos.full;
  const scrollAll = d === 'full' && avail > 0 && (SHEET_GRIP + headH + footH > avail * 0.55);
  journeyEl.classList.toggle('sheet-scroll-all', scrollAll);
  if (!scrollAll && journeyEl.scrollTop) journeyEl.scrollTop = 0;
}

export function placeSheet(d: SheetDetent, animate: boolean) {
  if (dragging) { remeasure = true; return; }
  const pos = sheetPositions();
  if (d === 'mid' && pos.mid >= pos.low) d = 'low';
  sheetDetent = d;
  document.body.classList.remove('sheet-high');
  if (d === 'full' || !sheet.focus) jBody.style.paddingBottom = '';
  sheet.y = pos[d];
  journeyEl.style.height = `${pos.h - pos.full}px`;
  journeyEl.style.transition = animate ? '' : 'none';
  journeyEl.style.transform = `translate3d(0,${sheet.y}px,0)`;
  journeyEl.dataset.detent = d;
  syncSheetLayout(pos, d);
  sheetOverSearch(d === 'full' && overSearch());
  jHandle.setAttribute('aria-label', d === 'full' ? 'Show more of the map' : 'Show more of the journey');
}
// the camera refits its subject into the free part of the map once the sheet has settled
export function setDetent(d: SheetDetent, refit?: boolean) {
  if (dragging) { remeasure = true; return; }
  const prev = sheetDetent;
  placeSheet(d, true);
  if (sheetDetent === prev) return;
  // (not while the follow camera has the map: it keeps you in the free part of it itself)
  if (refit && sheetDetent !== 'full' && journey.conn) setTimeout(() => {
    if (!sheet.focus && !followCamOn() && !vehicleFollowing()) (journey.overview ? fitJourney() : fitStep(journey.step));
  }, 320);
}
export function openSheet() {
  cancelSheetDrag();
  journeyEl.style.transition = 'none';
  journeyEl.style.transform = `translate3d(0,${window.innerHeight}px,0)`;
  void journeyEl.offsetHeight;
  placeSheet('low', true);
}

// ---- What the sheet says about the trip ----
export const openDirs = new Set<number>();     // walks and changes whose directions you opened (all start closed)
export const openStops = new Set<number | string>(); // rides with all their stops listed (a ride's later lines: "<step>.<n>")
export const openWays = new Set<string>();     // rides and changes whose other ways you opened (leeway.ts)

export function start() {
  (function sheetDrag() {
    const el = journeyEl;
    let startY = 0, startX = 0, base = 0, mode = '', samples: { t: number; y: number }[] = [];
    let cancelMouse: (() => void) | null = null;
    resetDrag = () => {
      if (cancelMouse) { const fn = cancelMouse; cancelMouse = null; fn(); }
      mode = 'cancel';
      dragging = false;
      remeasure = false;
      document.body.classList.remove('sheet-high');
    };
    // the detents, measured once as a drag begins: measuring them reads the layout (the card's and the menu's
    // places), which on every move of the finger costs a slow phone frames while the sheet follows it
    let pos: SheetPositions = { full: 0, mid: 0, low: 0, h: 0 }, hideAt = 176;
    const begin = (cx: number, cy: number) => { startX = cx; startY = cy; base = sheet.y; mode = ''; dragging = false; samples = [{ t: performance.now(), y: cy }]; };
    const move = (cx: number, cy: number, target: EventTarget | null, ev: TouchEvent | PointerEvent) => {
      const dy = cy - startY;
      const scrollAll = el.classList.contains('sheet-scroll-all');
      const sc = scrollAll ? el : jBody;
      if (mode === '') {
        const dx = cx - startX;
        if (Math.abs(dy) < 10 && Math.abs(dx) < 10) return; // a tap that drifts a little stays a tap (as the platforms' ~8–10 px)
        if (Math.abs(dx) > Math.abs(dy)) mode = 'native';
        else if (sheetDetent === 'full' && target && (scrollAll ? !jHandle.contains(target as Node) : jBody.contains(target as Node))) mode = sc.scrollTop > 0 || dy < 0 ? 'native' : 'drag';
        else mode = 'drag';
        if (mode === 'drag') { el.style.transition = 'none'; pos = sheetPositions(); hideAt = Math.max(176, topUiBottom() + 56); dragging = true; remeasure = false; }
      }
      if (mode !== 'drag') return;
      if (remeasure) { remeasure = false; pos = sheetPositions(); }
      if (ev.cancelable) ev.preventDefault();
      let ny = base + dy;
      if (ny < pos.full) ny = pos.full - Math.sqrt(pos.full - ny) * 2; // rubber band above the top
      if (ny > pos.low) ny = pos.low + (ny - pos.low) * 0.35;
      sheet.y = ny;
      el.style.transform = `translate3d(0,${ny}px,0)`;
      document.body.classList.toggle('sheet-high', ny < hideAt);
      const now = performance.now();
      samples.push({ t: now, y: cy });
      while (samples.length > 2 && now - samples[0].t > 120) samples.shift();
    };
    const end = () => {
      if (mode !== 'drag') { mode = 'cancel'; return; }
      if (!inJourney()) { resetDrag(); return; }
      mode = 'cancel';
      dragging = false;
      document.body.classList.remove('sheet-high');
      const a = samples[0], b = samples[samples.length - 1];
      const v = b.t > a.t ? (b.y - a.y) / (b.t - a.t) : 0; // px per ms
      const pos = sheetPositions(), order: SheetDetent[] = pos.mid < pos.low ? ['full', 'mid', 'low'] : ['full', 'low'];
      let best = order[0];
      for (const d of order) if (Math.abs(pos[d] - sheet.y) < Math.abs(pos[best] - sheet.y)) best = d;
      // a fling over 500 px/s moves one detent in its direction
      const cur = sheetDetent;
      if (Math.abs(v) > 0.5) {
        const i = order.indexOf(cur) + (v > 0 ? 1 : -1);
        if (order[i] && (best === cur || order.indexOf(best) === i)) best = order[i];
      }
      if (best === cur) placeSheet(cur, true);
      else setDetent(best, true);
    };
    const inJourney = () => document.body.classList.contains('journey-mode');
    el.addEventListener('touchstart', (e) => { if (inJourney() && window.innerWidth < 700 && e.touches.length === 1) begin(e.touches[0].clientX, e.touches[0].clientY); }, { passive: true });
    el.addEventListener('touchmove', (e) => { if (inJourney() && window.innerWidth < 700 && e.touches.length === 1) move(e.touches[0].clientX, e.touches[0].clientY, e.target, e); }, { passive: false });
    el.addEventListener('touchend', end);
    el.addEventListener('touchcancel', end);
    // mouse: drag by the header only
    el.querySelector<HTMLElement>('.sheet-top')!.addEventListener('pointerdown', (e) => {
      if (e.pointerType !== 'mouse' || e.button !== 0 || !inJourney() || (e.target as HTMLElement).closest('button, a, input')) return;
      begin(e.clientX, e.clientY);
      const mm = (ev: PointerEvent) => { if (ev.pointerId === e.pointerId) move(ev.clientX, ev.clientY, null, ev); };
      const detach = () => {
        removeEventListener('pointermove', mm);
        removeEventListener('pointerup', mu);
        removeEventListener('pointercancel', mu);
      };
      const mu = (ev: PointerEvent) => { if (ev.pointerId !== e.pointerId) return; cancelMouse = null; detach(); end(); };
      cancelMouse = detach;
      addEventListener('pointermove', mm);
      addEventListener('pointerup', mu);
      addEventListener('pointercancel', mu);
    });
    el.addEventListener('wheel', (e) => {
      let next: SheetDetent | null = null;
      const sc = el.classList.contains('sheet-scroll-all') ? el : jBody;
      if (sheetDetent !== 'full' && e.deltaY > 0) next = 'full';
      else if (sheetDetent === 'full' && e.deltaY < -30 && sc.scrollTop <= 0) next = 'mid';
      if (next) setDetent(next, true);
    }, { passive: true });
    jHandle.addEventListener('click', () => {
      const pos = sheetPositions();
      const hasMid = pos.mid < pos.low;
      const next: SheetDetent = sheetDetent === 'low' ? (hasMid ? 'mid' : 'full') : sheetDetent === 'mid' ? 'full' : 'low';
      setDetent(next, true);
    });
    addEventListener('resize', () => {
      if (!inJourney() || window.innerWidth >= 700) cancelSheetDrag();
      if (inJourney()) placeSheet(sheetDetent, false);
    });
    if (window.ResizeObserver) {
      const ro = new ResizeObserver(() => {
        if (!inJourney()) return;
        if (sheetDetent === 'low') placeSheet('low', false);
        else if (!dragging) syncSheetLayout(sheetPositions(), sheetDetent);
      });
      ro.observe(jHead);
      ro.observe(jFoot);
      ro.observe(menu); // the menu moved between the top of the map and the bottom
    }
  })();
}
