// Journey bottom sheet primitives, icons, badges, detents, and shared sheet gesture/motion helpers.
import { LAYERS } from '../layers.ts';
import { snapTo, type Detent, type Positions } from '../util.ts';
import { menu } from './overlays.ts';
import { wrap } from './search.ts';
import { topUiBottom } from './trip-ends.ts';
import { jBody, jFoot, jHandle, jHead, journeyEl } from './journey-map.ts';
import { stopName, type JourneyRideStep } from './journey-steps.ts';
import { platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { attr, h, kSaid } from './ui-bits.ts';
import { fitJourney, fitStep } from './pill.ts';
import { followCamOn } from './follow-cam.ts';
import { vehicleFollowing } from './vehicle-follow.ts';
import { saidOf } from '../said.ts';
import { journey, sheet } from './state.ts';
import { TRIP } from '../shell/trip-seam.ts';
import type { JourneyEdge, JourneyPlatformAt } from '../engine-journey.ts';

// Keep sheet imports working while the shell can use the same helpers without loading the map.
export { h, kSaid };
export {
  MODE_K,
  MODE_NAME,
  STEP_K,
  chainIcon,
  kBadge,
  kBtn,
  kDelay,
  kIcon,
  kSeen,
  nameSpan,
  slashBreaks,
  type KIconName,
} from './ui-bits.ts';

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
