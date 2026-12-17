// Journey bottom sheet primitives, icons, badges, detents, and drag gestures.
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

type HChild = Node | string | number | false | null | undefined | HChild[];
type HLeaf = Exclude<HChild, HChild[]>;
type SheetDetent = 'low' | 'mid' | 'full';
interface SheetPositions { full: number; mid: number; low: number; h: number }
export interface JourneyFocus { step: number; dir: number }
type QuayRide = Pick<JourneyRideStep, 's'> & Partial<Pick<JourneyRideStep, 'depAt' | 'arrAt'>>;

export interface Quay {
  label: string;
  sectors: string;
  word: 'Platform' | 'Bay' | 'Pier';
  short: 'Pl.' | 'Bay' | 'Pier';
  edge: JourneyEdge | null;
  travel: number | null | undefined;
  planned: string | null;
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

export type KIconName = keyof typeof KICON;
export const MODE_K: Record<LineMode, KIconName> = { train: 'rail', tram: 'tram', bus: 'bus', boat: 'boat', cable: 'cable' };
export const MODE_NAME = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
export const STEP_K: Record<JourneyDirection['kind'], KIconName> = { depart: 'nav', walk: 'walk', 'stairs-up': 'stairs-up', 'stairs-down': 'stairs-down', arrive: 'flag' };

const kTpl = document.createElement('template');
export function kIcon(name: KIconName, size = 20, cls?: string) {
  kTpl.innerHTML = `<svg class="icon${cls ? ' ' + cls : ''}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${KICON[name] || KICON.dot}</svg>`;
  return kTpl.content.firstChild as SVGSVGElement;
}

export function h<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, ...kids: HChild[]): HTMLElementTagNameMap[K] {
  const e = mk(tag, cls);
  ((kids as unknown[]).flat(Infinity) as HLeaf[]).forEach((k) => {
    if (k != null && k !== false && k !== '') e.append(typeof k === 'object' ? k : String(k));
  });
  return e;
}

export function kBtn(cls: string, label: string | null, onClick: (e: MouseEvent) => void, ...kids: HChild[]) {
  const b = h('button', cls, ...kids);
  b.type = 'button';
  if (label) b.setAttribute('aria-label', label);
  b.addEventListener('click', onClick);
  return b;
}

export const kSaid = (text: string) => h('span', 'sr-only', text);

export function kSeen(...kids: HChild[]) {
  const e = h('span', null, ...kids);
  e.setAttribute('aria-hidden', 'true');
  return e;
}

export function kDelay(min: number) {
  if (!min) return null;
  const abs = Math.abs(min);
  return h('span', 'delay ' + (min > 0 ? 'late' : 'early'),
    kSeen(`${min > 0 ? '+' : '−'}${abs} min`),
    kSaid(` ${abs} ${abs === 1 ? 'minute' : 'minutes'} ${min > 0 ? 'late' : 'early'}`));
}

export function kBadge(j: LineLike, size?: 'lg' | null, withIcon?: boolean) {
  const label = lineLabel(j);
  const mode = modeOf(j.category);
  const b = h('span', 'badge' + (size ? ' ' + size : ''), withIcon || !label ? kIcon(MODE_K[mode] || 'bus', size === 'lg' ? 16 : 13) : null, label);
  b.setAttribute('role', 'img');
  b.setAttribute('aria-label', mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`);
  return lineVars(b, j);
}

export const chainIcon = (j: LineLike) => !(modeOf(j.category) === 'train' && /[A-Za-z]/.test(lineLabel(j)));

export function quayOf(r: QuayRide, end: 'dep' | 'arr'): Quay {
  const s = r.s;
  const stop = end === 'dep' ? s.from : s.to;
  const at = ((end === 'dep' ? r.depAt : r.arrAt) || {}) as Partial<JourneyPlatformAt>;
  const now = platformOf(stop);
  const plan = stop.plannedLabel;
  const parsed = splitPlatform(now === '–' ? '' : now);
  const sectors = parsed.sectors || stop.quay?.sectors || '';
  const num = stop.quay?.sectors && !parsed.sectors ? stop.quay.label : parsed.num;
  const edge = at.edge || null;
  const label = num || edge?.ref || '';
  const word = platformWord(s.line);
  return {
    label,
    sectors,
    word,
    short: word === 'Platform' ? 'Pl.' : word,
    edge,
    travel: at.travel,
    planned: plan && splitPlatform(plan).num !== num ? splitPlatform(plan).num : null,
    station: stopName(stop),
  };
}

export function kPlat(q: Quay | null | undefined, long?: boolean) {
  if (!q || !q.label) return null;
  const noun = h('span', 'plat-noun', long ? q.word : q.short);
  const label = h('b', null, q.label);
  noun.setAttribute('aria-hidden', 'true');
  label.setAttribute('aria-hidden', 'true');
  return h('span', 'plat' + (q.planned ? ' changed' : ''), noun, label,
    kSaid(`${q.word} ${q.label}${q.planned ? `, changed from ${q.planned}` : ''}`));
}

export let sheetDetent: SheetDetent = 'low';
const SHEET_GRIP = 26;

export const overSearch = () => window.innerHeight < 520
  && !document.body.classList.contains('following')
  && !document.body.classList.contains('searching')
  && !!wrap.offsetHeight;

function sheetPositions(): SheetPositions {
  const hgt = window.innerHeight;
  const menuBottom = document.body.classList.contains('map-bar') ? 0 : menu.getBoundingClientRect().bottom;
  const below = Math.round(Math.max(topUiBottom(), menuBottom, 0) + 8);
  const over = overSearch();
  const full = over ? wrap.offsetTop : below;
  const footH = jFoot.offsetHeight || 0;
  const headH = jHead.offsetHeight || 60;
  const low = Math.max(over ? below : below + 40, hgt - SHEET_GRIP - headH - footH);
  let mid = Math.min(low, Math.max(below, Math.round(hgt * 0.5)));
  if (low - mid < 60) mid = low;
  return { full, mid, low, h: hgt };
}

export function sheetOverSearch(on: boolean) {
  if (on === document.body.classList.contains('sheet-over-search')) return;
  document.body.classList.toggle('sheet-over-search', on);
  for (const el of wrap.children as HTMLCollectionOf<HTMLElement>) el.inert = on;
}

let dragging = false;
let remeasure = false;
let resetDrag = () => {
  dragging = false;
  remeasure = false;
  document.body.classList.remove('sheet-high');
};

export function cancelSheetDrag() { resetDrag(); }

export function uncoverSearch() {
  if (document.body.classList.contains('sheet-over-search')) placeSheet('mid', true);
}

function syncSheetLayout(pos: SheetPositions, d: SheetDetent) {
  const footH = jFoot.offsetHeight || 0;
  const headH = jHead.offsetHeight || 60;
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

export function setDetent(d: SheetDetent, refit?: boolean) {
  if (dragging) { remeasure = true; return; }
  const prev = sheetDetent;
  placeSheet(d, true);
  if (sheetDetent === prev) return;
  if (refit && sheetDetent !== 'full' && journey.conn) {
    setTimeout(() => {
      if (!sheet.focus && !followCamOn() && !vehicleFollowing()) {
        if (journey.overview) fitJourney();
        else fitStep(journey.step);
      }
    }, 320);
  }
}

export function openSheet() {
  cancelSheetDrag();
  journeyEl.style.transition = 'none';
  journeyEl.style.transform = `translate3d(0,${window.innerHeight}px,0)`;
  void journeyEl.offsetHeight;
  placeSheet('low', true);
}

export const openDirs = new Set<number>();
export const openStops = new Set<number | string>();
export const openWays = new Set<string>();

export function start() {
  const el = journeyEl;
  let startY = 0;
  let startX = 0;
  let base = 0;
  let mode = '';
  let samples: { t: number; y: number }[] = [];
  let cancelMouse: (() => void) | null = null;
  let pos: SheetPositions = { full: 0, mid: 0, low: 0, h: 0 };
  let hideAt = 176;
  const inJourney = () => document.body.classList.contains('journey-mode');

  resetDrag = () => {
    if (cancelMouse) { const fn = cancelMouse; cancelMouse = null; fn(); }
    mode = 'cancel';
    dragging = false;
    remeasure = false;
    document.body.classList.remove('sheet-high');
  };

  const begin = (cx: number, cy: number) => {
    startX = cx;
    startY = cy;
    base = sheet.y;
    mode = '';
    dragging = false;
    samples = [{ t: performance.now(), y: cy }];
  };

  const move = (cx: number, cy: number, target: EventTarget | null, ev: TouchEvent | PointerEvent) => {
    const dy = cy - startY;
    const scrollAll = el.classList.contains('sheet-scroll-all');
    const sc = scrollAll ? el : jBody;
    if (mode === '') {
      const dx = cx - startX;
      if (Math.abs(dy) < 10 && Math.abs(dx) < 10) return;
      if (Math.abs(dx) > Math.abs(dy)) mode = 'native';
      else if (sheetDetent === 'full' && target && (scrollAll ? !jHandle.contains(target as Node) : jBody.contains(target as Node))) {
        mode = sc.scrollTop > 0 || dy < 0 ? 'native' : 'drag';
      } else {
        mode = 'drag';
      }
      if (mode === 'drag') {
        el.style.transition = 'none';
        pos = sheetPositions();
        hideAt = Math.max(176, topUiBottom() + 56);
        dragging = true;
        remeasure = false;
      }
    }
    if (mode !== 'drag') return;
    if (remeasure) { remeasure = false; pos = sheetPositions(); }
    if (ev.cancelable) ev.preventDefault();
    let ny = base + dy;
    if (ny < pos.full) ny = pos.full - Math.sqrt(pos.full - ny) * 2;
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
    const a = samples[0];
    const b = samples[samples.length - 1];
    const v = b.t > a.t ? (b.y - a.y) / (b.t - a.t) : 0;
    const p = sheetPositions();
    const order: SheetDetent[] = p.mid < p.low ? ['full', 'mid', 'low'] : ['full', 'low'];
    let best = order[0];
    for (const d of order) if (Math.abs(p[d] - sheet.y) < Math.abs(p[best] - sheet.y)) best = d;
    const cur = sheetDetent;
    if (Math.abs(v) > 0.5) {
      const i = order.indexOf(cur) + (v > 0 ? 1 : -1);
      if (order[i] && (best === cur || order.indexOf(best) === i)) best = order[i];
    }
    if (best === cur) placeSheet(cur, true);
    else setDetent(best, true);
  };

  el.addEventListener('touchstart', (e) => { if (inJourney() && window.innerWidth < 700 && e.touches.length === 1) begin(e.touches[0].clientX, e.touches[0].clientY); }, { passive: true });
  el.addEventListener('touchmove', (e) => { if (inJourney() && window.innerWidth < 700 && e.touches.length === 1) move(e.touches[0].clientX, e.touches[0].clientY, e.target, e); }, { passive: false });
  el.addEventListener('touchend', end);
  el.addEventListener('touchcancel', end);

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
    const sc = el.classList.contains('sheet-scroll-all') ? el : jBody;
    const next: SheetDetent | null = sheetDetent !== 'full' && e.deltaY > 0 ? 'full'
      : sheetDetent === 'full' && e.deltaY < -30 && sc.scrollTop <= 0 ? 'mid' : null;
    if (next) setDetent(next, true);
  }, { passive: true });

  jHandle.addEventListener('click', () => {
    const p = sheetPositions();
    const next: SheetDetent = sheetDetent === 'low' ? (p.mid < p.low ? 'mid' : 'full') : sheetDetent === 'mid' ? 'full' : 'low';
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
    ro.observe(menu);
  }
}
