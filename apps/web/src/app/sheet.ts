// Journey bottom sheet primitives, icons, badges, detents, and shared sheet gesture/motion helpers.
import { LAYERS } from '../layers.ts';
import { snapTo, type Detent, type Positions } from '../util.ts';
import { menu } from './overlays.ts';
import { wrap } from './search.ts';
import { topUiBottom } from './trip-ends.ts';
import { jBody, jFoot, jHandle, jHead, journeyEl } from './journey-map.ts';
import {
  lineLabel,
  lineVars,
  modeOf,
  stopName,
  type JourneyDirection,
  type JourneyRideStep,
  type LineLike,
  type LineMode,
} from './journey-steps.ts';
import { h, kBtn, type HChild } from '../dom.ts';
export { h, kBtn };
import { platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { fitJourney, fitStep } from './pill.ts';
import { followCamOn } from './follow-cam.ts';
import { vehicleFollowing } from './vehicle-follow.ts';
import { saidOf } from '../said.ts';
import { journey, sheet } from './state.ts';
import { TRIP } from '../shell/trip-seam.ts';
import type { JourneyEdge, JourneyPlatformAt } from '../engine-journey.ts';
type SheetDetent = Detent;
type SheetPositions = Positions & { h: number };
export interface JourneyFocus {
  step: number;
  dir: number;
}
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
const bodyCls = document.body.classList,
  has = (c: string) => bodyCls.contains(c);
const attr = <T extends Element>(el: T, map: Record<string, string>) => (
  Object.entries(map).forEach(([k, v]) => el.setAttribute(k, v)), el
);
const on = <E extends Event = Event>(
  el: EventTarget,
  ev: string,
  fn: (e: E) => void,
  opt?: AddEventListenerOptions | boolean,
) => el.addEventListener(ev, fn as EventListener, opt);
export function moveSheet(el: HTMLElement, offset: number, animate = true) {
  const transform = `translate3d(0px, ${offset}px, 0px)`;
  if (el.style.transform !== transform || animate)
    Object.assign(el.style, { transition: animate ? '' : 'none', transform });
}
export const enterSheet = (el: HTMLElement, offset: number) => (
  moveSheet(el, innerHeight, false), void el.offsetHeight, moveSheet(el, offset)
);
export const restoreSheet = (el: HTMLElement) =>
  void (
    el.classList.contains('sheet-leaving') &&
    (el.classList.remove('sheet-leaving'), (el.inert = false), el.getAnimations().forEach((a) => a.cancel()))
  );
export function dismissSheet(el: HTMLElement, cleanup: () => void) {
  if (!el.offsetHeight || matchMedia('(prefers-reduced-motion: reduce)').matches) return cleanup();
  el.inert = true;
  el.classList.add('sheet-leaving');
  el.animate([{ translate: '0 0' }, { translate: `0 ${innerHeight - el.getBoundingClientRect().top + 24}px` }], {
    duration: 220,
    easing: 'cubic-bezier(.4,0,.7,1)',
  }).onfinish = () => el.classList.contains('sheet-leaving') && (restoreSheet(el), cleanup());
}
type SheetBinding = {
  el: HTMLElement;
  grip: HTMLElement;
  scroll: () => HTMLElement;
  enabled: () => boolean;
  current: () => Detent;
  positions: () => Positions;
  drag: (y: number) => void;
  settle: (d: Detent) => void;
  hideAt?: () => number;
  scrolls?: (target: Node) => boolean;
};
export function bindSheet(s: SheetBinding) {
  const { el, grip } = s;
  let mode: 'idle' | 'pending' | 'drag' = 'idle',
    x0 = 0,
    y0 = 0,
    top = 0,
    y = 0,
    startAt = 0,
    hideAt = 0,
    lastWheel = -Infinity;
  let positions: Positions | undefined,
    moved = false,
    snapping = false,
    samples: { t: number; y: number }[] = [];
  const reset = () => (mode === 'drag' && bodyCls.remove('sheet-high'), void ([mode, positions] = ['idle', undefined]));
  const begin = (x: number, cy: number) =>
    s.enabled() && ([moved, mode, x0, y0, startAt] = [false, 'pending', x, cy, performance.now()]);
  const move = (x: number, cy: number, e: TouchEvent | PointerEvent) => {
    if (mode === 'idle') return;
    if (!s.enabled()) return reset();
    const dy = cy - y0;
    if (mode === 'pending') {
      const dx = x - x0,
        sc = s.scroll();
      if (Math.max(Math.abs(dx), Math.abs(dy)) < 8) return;
      if (
        Math.abs(dx) > Math.abs(dy) ||
        s.scrolls?.(e.target as Node) ||
        (s.current() === 'full' &&
          sc.contains(e.target as Node) &&
          !grip.contains(e.target as Node) &&
          (sc.scrollTop > 0 || dy < 0))
      )
        return reset();
      [mode, moved, samples, top, hideAt] = [
        'drag',
        true,
        [{ t: startAt, y: y0 }],
        el.getBoundingClientRect().top,
        s.hideAt?.() ?? 0,
      ];
    }
    if (e.cancelable) e.preventDefault();
    const pos = (positions ??= s.positions()),
      now = performance.now();
    y = top + dy;
    y =
      y < pos.full
        ? pos.full - Math.min(16, Math.sqrt(pos.full - y))
        : y > pos.low
          ? pos.low + Math.min(32, (y - pos.low) * 0.25)
          : y;
    s.drag(y);
    if (hideAt) bodyCls.toggle('sheet-high', y < hideAt);
    samples.push({ t: now, y: cy });
    while (samples.length > 2 && now - samples[0].t > 110) samples.shift();
  };
  const end = (cancel = false) => {
    const dragged = mode === 'drag';
    reset();
    if (!dragged || !s.enabled()) return;
    const a = samples[0],
      b = samples.at(-1)!;
    s.settle(
      snapTo(
        s.positions(),
        s.current(),
        y,
        !cancel && b.t > a.t && performance.now() - b.t < 100 ? (b.y - a.y) / (b.t - a.t) : 0,
      ),
    );
  };
  for (const [t, ev, fn, opt] of [
    [
      el,
      'touchstart',
      (e: TouchEvent) => (e.touches.length === 1 ? begin(e.touches[0].clientX, e.touches[0].clientY) : end(true)),
      { passive: true },
    ],
    [
      el,
      'touchmove',
      (e: TouchEvent) => e.touches.length === 1 && move(e.touches[0].clientX, e.touches[0].clientY, e),
      { passive: false },
    ],
    [el, 'touchend', () => end()],
    [el, 'touchcancel', () => end(true)],
    [
      grip,
      'pointerdown',
      (e: PointerEvent) =>
        e.pointerType === 'mouse' &&
        e.button === 0 &&
        s.enabled() &&
        (begin(e.clientX, e.clientY), grip.setPointerCapture(e.pointerId)),
    ],
    [
      grip,
      'pointermove',
      (e: PointerEvent) =>
        e.pointerType === 'mouse' && grip.hasPointerCapture(e.pointerId) && move(e.clientX, e.clientY, e),
    ],
    [grip, 'lostpointercapture', (e: PointerEvent) => e.pointerType === 'mouse' && end()],
    [grip, 'click', (e: MouseEvent) => (moved && e.detail && e.stopImmediatePropagation(), void (moved = false)), true],
  ] as [EventTarget, string, (e: never) => void, (AddEventListenerOptions | boolean)?][])
    on(t, ev, fn, opt);
  on<WheelEvent>(
    el,
    'wheel',
    (e) => {
      if (!s.enabled() || s.scrolls?.(e.target as Node) || e.ctrlKey || Math.abs(e.deltaX) >= Math.abs(e.deltaY))
        return;
      const now = performance.now(),
        first = now - lastWheel > 160;
      lastWheel = now;
      if (first) {
        const next =
          e.deltaY > 0 && s.current() !== 'full'
            ? 'full'
            : e.deltaY < 0 && s.scroll().scrollTop <= 0 && s.current() !== 'low'
              ? s.current() === 'full'
                ? 'mid'
                : 'low'
              : null;
        if ((snapping = !!next)) s.settle(next!);
      }
      if (snapping) e.preventDefault();
    },
    { passive: false },
  );
  return {
    reset,
    dragging: () => mode === 'drag',
    remeasure: () => {
      positions = undefined;
    },
  };
}
const KICON = {
  more: '<path d="M5 12h.01M12 12h.01M19 12h.01" stroke-width="4"/>',
  back: '<path d="M19 12H5M11 6l-6 6 6 6"/>',
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  nav: '<path d="M12 3l7 17-7-4-7 4z" fill="currentColor"/>',
  clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  walk: '<circle cx="13" cy="4.5" r="1.7" fill="currentColor"/><path d="M9.5 21l2.2-6.2-2.4-2.6L10.6 8l3 3 3 .8M10.6 8L7.8 9.4 7 12.6M11.7 14.8l3.2 2.4.9 3.8"/>',
  tram:
    '<rect x="6" y="5.5" width="12" height="11.5" rx="3"/><path d="M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6"/>' +
    '<path d="M9.5 14.2h.01M14.5 14.2h.01" stroke-width="2.6"/>',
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
  up: '<path d="M5 15l7-7 7 7"/>',
  stay: '<path d="M12 4.5v15M6 13.5l6 6 6-6"/>',
  go: '<path d="M5 12h14M13 6l6 6-6 6"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7"/>',
  bookmark: '<path d="M7 4h10v16l-5-3.8L7 20z"/>',
  share: '<path d="M12 15V3.5M12 3.5L8 7.5M12 3.5l4 4M5 12.5V20h14v-7.5"/>',
  map: '<path d="M9 4L3 6.2V20l6-2.2 6 2.2 6-2.2V4l-6 2.2L9 4zM9 4v13.8M15 6.2V20"/>',
  refresh: '<path d="M19.5 12a7.5 7.5 0 11-2.4-5.5M19.5 4.5v4h-4"/>',
  list: '<path d="M9 6.5h11M9 12h11M9 17.5h11"/><path d="M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01" stroke-width="2.8"/>',
  alert: '<path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/>',
  info: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5.5"/><path d="M12 7.7h.01" stroke-width="2.6"/>',
  ticket: '<path d="M4 7h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4z"/><path d="M15 7.5v1.5M15 11.25v1.5M15 15v1.5"/>',
  arrow: '<path d="M12 3.5l5.5 15-5.5-3.3-5.5 3.3z" fill="currentColor" stroke-linejoin="round"/>',
  cube: '<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9"/>',
  temp: '<path d="M10 13.8V5.5a2 2 0 0 1 4 0v8.3a4 4 0 1 1-4 0z"/><path d="M12 16.5V9"/>',
  shelter: '<path d="M3 10.5L12 4l9 6.5M6 9v11h12V9"/>',
  join: '<path d="M6 4v3c0 5 6 4 6 9v4M18 4v3c0 5-6 4-6 9"/>',
  bell: '<path d="M6 16.5V11a6 6 0 0 1 12 0v5.5l1.5 2h-15z"/><path d="M10 20.5a2 2 0 0 0 4 0"/>',
};
export type KIconName = keyof typeof KICON;
export const MODE_K: Record<LineMode, KIconName> = {
  train: 'rail',
  tram: 'tram',
  bus: 'bus',
  boat: 'boat',
  cable: 'cable',
};
export const MODE_NAME = { train: 'Train', tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
export const STEP_K: Record<JourneyDirection['kind'], KIconName> = {
  depart: 'nav',
  walk: 'walk',
  'stairs-up': 'stairs-up',
  'stairs-down': 'stairs-down',
  arrive: 'flag',
};
const kTpl = document.createElement('template');
export function kIcon(name: KIconName, size = 20, cls?: string) {
  kTpl.innerHTML =
    `<svg class="icon${cls ? ' ' + cls : ''}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none"` +
    ` stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${KICON[name] || KICON.dot}</svg>`;
  return kTpl.content.firstChild as SVGSVGElement;
}
export const kSaid = (text: string) => h('span', 'sr-only', text);
export const slashBreaks = (name: string): (Node | string)[] =>
  name.split(/(?<=\/)(?=.)/).flatMap((part, k) => (k ? [document.createElement('wbr'), part] : [part]));
export const nameSpan = (name: string) => attr(h('span', null, slashBreaks(name)), { translate: 'no' });
export const kSeen = (...kids: HChild[]) => attr(h('span', null, ...kids), { 'aria-hidden': 'true' });
export const kDelay = (min: number) =>
  min
    ? h(
        'span',
        'delay ' + (min > 0 ? 'late' : 'early'),
        kSeen(`${min > 0 ? '+' : '−'}${Math.abs(min)} min`),
        kSaid(` ${Math.abs(min)} ${Math.abs(min) === 1 ? 'minute' : 'minutes'} ${min > 0 ? 'late' : 'early'}`),
      )
    : null;
export function kBadge(j: LineLike, size?: 'lg' | null, withIcon?: boolean) {
  const label = lineLabel(j),
    mode = modeOf(j.category);
  return lineVars(
    attr(
      h(
        'span',
        'badge' + (size ? ' ' + size : ''),
        withIcon || !label ? kIcon(MODE_K[mode] || 'bus', size === 'lg' ? 16 : 13) : null,
        label,
      ),
      {
        role: 'img',
        'aria-label': mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`,
      },
    ),
    j,
  );
}
export const chainIcon = (j: LineLike) => !(modeOf(j.category) === 'train' && /[A-Za-z]/.test(lineLabel(j)));
export function quayOf(r: QuayRide, end: 'dep' | 'arr'): Quay {
  const s = r.s,
    stop = end === 'dep' ? s.from : s.to,
    at = ((end === 'dep' ? r.depAt : r.arrAt) || {}) as Partial<JourneyPlatformAt>;
  const now = platformOf(stop),
    plan = saidOf(s)?.[end === 'dep' ? 'board' : 'alight']?.movedFrom,
    parsed = splitPlatform(now === '–' ? '' : now);
  const sectors = parsed.sectors || stop.quay?.sectors || '',
    num = stop.quay?.sectors && !parsed.sectors ? stop.quay.label : parsed.num;
  const edge = at.edge || null,
    word = platformWord(s.line);
  return {
    label: num || edge?.ref || '',
    sectors,
    word,
    short: word === 'Platform' ? 'Pl.' : word,
    edge,
    travel: at.travel,
    planned: plan ? splitPlatform(plan).num : null,
    station: stopName(stop),
  };
}
export const kPlat = (q: Quay | null | undefined, long?: boolean) =>
  q?.label
    ? h(
        'span',
        'plat' + (q.planned ? ' changed' : ''),
        attr(h('span', 'plat-noun', long ? q.word : q.short), { 'aria-hidden': 'true' }),
        attr(h('b', null, q.label), { 'aria-hidden': 'true' }),
        kSaid(`${q.word} ${q.label}${q.planned ? `, changed from ${q.planned}` : ''}`),
      )
    : null;
export let sheetDetent: SheetDetent = 'low';
const SHEET_GRIP = 26;
let motion: ReturnType<typeof bindSheet> | undefined;
export const overSearch = () =>
  (window.innerHeight < 520 || (!!journey.conn && !journey.list && window.innerWidth < 700)) &&
  !has('following') &&
  !has('searching') &&
  !!wrap.offsetHeight;
function sheetPositions(): SheetPositions {
  const hgt = window.innerHeight,
    menuBottom = has('map-bar') ? 0 : menu.getBoundingClientRect().bottom;
  const below = Math.round(Math.max(topUiBottom(), menuBottom, 0) + 8),
    over = overSearch(),
    full = over ? wrap.offsetTop : below;
  const low = Math.max(
    over ? below : below + 40,
    hgt - SHEET_GRIP - (jHead.offsetHeight || 60) - (jFoot.offsetHeight || 0),
  );
  const mid0 = Math.min(low, Math.max(below + (window.innerWidth < 700 ? 155 : 0), Math.round(hgt * 0.45)));
  const at = { full, mid: low - mid0 < 60 ? low : mid0, low, h: hgt };
  return TRIP.look ? TRIP.look.heights(at) : at;
}
export const sheetOverSearch = (onFlag: boolean) =>
  void (
    onFlag !== has('sheet-over-search') &&
    (bodyCls.toggle('sheet-over-search', onFlag),
    [...(wrap.children as HTMLCollectionOf<HTMLElement>)].forEach((el) => {
      el.inert = onFlag;
    }))
  );
export const cancelSheetDrag = () => motion?.reset(),
  resetSheetScroll = () => {
    journeyEl.scrollTop = jBody.scrollTop = 0;
  };
export const uncoverSearch = () => {
  if (has('sheet-over-search')) placeSheet('mid', true);
};
const raised = LAYERS.kind('journey-sheet', {
  within: ['plan', 'trip', 'follow'],
  close: () => (cancelSheetDrag(), setDetent(has('following') ? 'low' : 'mid', true)),
});
export function placeSheet(d: SheetDetent, animate: boolean) {
  if (motion?.dragging()) return motion.remeasure();
  const pos = sheetPositions();
  if (d === 'mid' && pos.mid >= pos.low) d = 'low';
  if (d !== sheetDetent && (d === 'full' || !sheet.focus)) resetSheetScroll();
  sheetDetent = d;
  const extras = d !== 'full' ? jBody.querySelector<HTMLElement>('.trip-extras') : null;
  if (extras && !extras.hidden)
    (extras.hidden = true), jFoot.querySelector('.trip-more')?.setAttribute('aria-expanded', 'false');
  if (d === 'low' || (d === 'mid' && !has('following'))) raised.out();
  bodyCls.remove('sheet-high');
  if (d === 'full' || !sheet.focus) jBody.style.paddingBottom = '';
  journeyEl.style.height = `${pos.h - pos.full}px`;
  moveSheet(journeyEl, (sheet.y = pos[d]), animate);
  journeyEl.dataset.detent = d;
  journeyEl.style.setProperty('--foot-h', `${jFoot.offsetHeight}px`);
  sheetOverSearch(d === 'full' && overSearch());
  TRIP.look?.placed(d);
  jHandle.setAttribute('aria-label', d === 'full' ? 'Show more of the map' : 'Show more of the journey');
}
export const snapJourneySheet = (d: SheetDetent) =>
  void (setDetent(d, true), (sheetDetent === 'full' || (sheetDetent === 'mid' && has('following'))) && raised.open());
export function setDetent(d: SheetDetent, refit?: boolean) {
  if (motion?.dragging()) return motion.remeasure();
  const prev = sheetDetent,
    conn = journey.conn;
  placeSheet(d, true);
  if (sheetDetent === prev || !refit || sheetDetent === 'full' || !conn) return;
  setTimeout(
    () =>
      journey.conn === conn &&
      sheetDetent === d &&
      !sheet.focus &&
      !followCamOn() &&
      !vehicleFollowing() &&
      (journey.overview ? fitJourney() : fitStep(journey.step)),
    320,
  );
}
export function openSheet(initial: SheetDetent = 'low') {
  cancelSheetDrag();
  [journeyEl, jFoot].forEach(restoreSheet);
  resetSheetScroll();
  moveSheet(journeyEl, innerHeight, false);
  void journeyEl.offsetHeight;
  placeSheet(initial, true);
}
export const openDirs = new Set<number>(),
  openStops = new Set<number | string>(),
  openWays = new Set<string>();
export function start() {
  const inJourney = () => has('journey-mode'),
    pulled = () => inJourney() && !TRIP.look?.still();
  motion = bindSheet({
    el: journeyEl,
    grip: jHandle,
    scroll: () => journeyEl,
    enabled: pulled,
    scrolls: (t) => !!TRIP.look?.scrolls(t),
    current: () => sheetDetent,
    positions: sheetPositions,
    drag: (y) => (TRIP.look?.held(), moveSheet(journeyEl, (sheet.y = y), false)),
    settle: snapJourneySheet,
    hideAt: () => Math.max(176, topUiBottom() + 56),
  });
  on(jHandle, 'click', () =>
    ((pos) =>
      snapJourneySheet(sheetDetent === 'full' ? 'low' : sheetDetent === 'low' && pos.mid < pos.low ? 'mid' : 'full'))(
      sheetPositions(),
    ),
  );
  on(window, 'resize', () => inJourney() && placeSheet(sheetDetent, false));
  if (window.ResizeObserver)
    ((ro) => [jHead, jFoot, menu].forEach((t) => ro.observe(t)))(
      new ResizeObserver(() => inJourney() && placeSheet(sheetDetent, true)),
    );
}
