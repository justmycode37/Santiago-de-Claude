// Map pin placement via tap-to-place, drag-from-card, marker drag, and long-press/context menu.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { setMenu } from './overlays.ts';
import { showToast } from '../toast.ts';
import { inSwitzerland } from './location.ts';
import { PIN_ART, form, inputs, toks, type SearchField, type SearchResult } from './search.ts';
import {
  blurSearch,
  closeEmptyVia,
  closeSearch,
  moveVia,
  pointOf,
  putVia,
  setField,
  setPlanOpen,
  setStart,
  showDestinationJourney,
  showVias,
} from './trip-ends.ts';
import { pins } from './search-pins.ts';
import { platformPopup } from './platforms.ts';
import { journeyEl } from './journey-map.ts';
import { setDetent, sheetDetent } from './sheet.ts';
import { renderSheet } from './sheet-content.ts';
import { viasAt } from './journey-steps.ts';
import { journey, searchState, type JourneyDest, type JourneyVia } from './state.ts';
import { PlaceSearch } from '../places.ts';
import { MAX_VIAS, viasOf } from '../shared-journey.ts';
import { LAYERS, popupLayer } from '../layers.ts';
import { SLOTS } from '../extensions/slots.ts';
import { holdsPin, onEndMoved, start as startTransit } from './transit.ts';
import { mk } from '../dom.ts';
interface PinDrag {
  id: number;
  x0: number;
  y0: number;
  x: number;
  y: number;
  lift: number;
  on: boolean;
  raf?: number;
}
const FIELD_TEXT: Record<SearchField, [string, string]> = {
  from: ['start', 'Start here'],
  via: ['via stop', 'Via here'],
  to: ['destination', 'Go here'],
};
const ENDS: SearchField[] = ['from', 'via', 'to'],
  ghost = mk('div', 'pin-ghost'),
  bodyCls = document.body.classList;
const inJourney = () => bodyCls.contains('journey-mode') && !bodyCls.contains('trip-away'),
  sheetRect = () => (inJourney() ? journeyEl.getBoundingClientRect() : null);
const [pinHint, pinHintText, pinHintCancel] = ['pinHint', 'pinHintText', 'pinHintCancel'].map(
  (id) => document.getElementById(id)!,
);
const S = { armed: null as SearchField | null, pick: null as ((ll: LngLat) => void) | null, menuAt: 0, quiet: 0 };
const pickLayer = LAYERS.kind('map-pick', { close: () => armPin(null) });
export const pinMenu = new maplibregl.Popup({
  closeButton: false,
  closeOnClick: false,
  className: 'pf-pop pin-menu',
  maxWidth: 'none',
  offset: 10,
});
popupLayer(pinMenu, 'pin-menu');
const tick = (ms = 12) => {
  try {
    (globalThis as { navigator?: { vibrate?: (p: number) => boolean } }).navigator?.vibrate?.(ms);
  } catch {}
};
const clearPins = () => (armPin(null), pinMenu.remove());
const prepareMapTap = (f?: SearchField) => (
  closeSearch(),
  setMenu(false),
  pinMenu.remove(),
  f === 'from' && setPlanOpen(true),
  inJourney() && sheetDetent !== 'low' && setDetent('low')
);
const setHint = (text: string | null) => (
  bodyCls.toggle('pin-armed', !!text),
  (pinHint.hidden = !text),
  text ? ((pinHintText.textContent = text), pickLayer.open()) : pickLayer.closed()
);
export function armPin(f: SearchField | null) {
  if (S.armed === 'via' && f !== 'via' && document.activeElement !== inputs.via && !bodyCls.contains('pin-dragging'))
    closeEmptyVia();
  Object.assign(S, { armed: f, pick: null });
  ENDS.forEach((k) => toks[k].classList.toggle('armed', k === f));
  if (f) prepareMapTap(f);
  setHint(f ? `Tap the map to set the ${FIELD_TEXT[f][0]}` : null);
}
export const armMapPick = (text: string, fn: (lngLat: LngLat) => void) => (clearPins(), (S.pick = fn), setHint(text));
/** `more`: another via, not in place of the one there. */
export function dropPin(f: SearchField, lngLat: LngLat, name?: string, more = false) {
  if (!inSwitzerland(lngLat)) return (showToast('Pins can only be placed in Switzerland.'), false);
  const base = { title: name || 'Dropped pin', subtitle: '', origin: 'pin' as const, lngLat };
  const target: JourneyVia | SearchResult = f === 'via' ? { ...base, stayS: 0 } : { ...base, kind: 'address' as const };
  if (f === 'via') putVia(target as JourneyVia, more);
  else if (!(f === 'from' ? setStart(target as SearchResult) : showDestinationJourney(target as SearchResult, true)))
    return false;
  return (!name && void namePin(target), true);
}
function nameVia(via: JourneyVia, title: string) {
  journey.steps.forEach((st) => st.via === 'to' && viasAt(st).includes(via) && (st.toName = title));
  via.title = title;
  const row = journey.via?.next && document.getElementById(`viaName${viasOf(journey.via).indexOf(via)}`);
  if (row)
    row.textContent = title; // (its stay's picker may be open)
  else if (document.activeElement !== inputs.via && pins?.field !== 'via') showVias();
  if (inJourney()) renderSheet();
}
async function namePin(r: Pick<JourneyDest, 'title' | 'lngLat'>) {
  const hit = await PlaceSearch.reverse(r.lngLat).catch(() => null);
  const via = viasOf(journey.via).find((v) => v.lngLat === r.lngLat),
    f = searchState.tripStart === r ? 'from' : journey.dest === r ? 'to' : via ? 'via' : null;
  if (!hit || !f) return;
  if (via && f === 'via') return nameVia(via, hit.title);
  const was = r.title;
  r.title = hit.title;
  if (inputs[f].value === was || (document.activeElement !== inputs[f] && pins?.field !== f)) setField(f, r.title);
  if (f === 'from') journey.from = r.title;
  else
    journey.steps.forEach(
      (st) => (st.final && (st.toName = r.title), st.type === 'arrive' && (st.destTitle = r.title)),
    );
  if (inJourney()) renderSheet();
}
function pinDropPoint(d: PinDrag): [x: number, y: number] | null {
  const x = d.x,
    y = d.y - d.lift,
    card = form.getBoundingClientRect(),
    s = sheetRect();
  if (
    x < 0 ||
    y < 0 ||
    x > window.innerWidth ||
    y > window.innerHeight ||
    (x >= card.left - 6 && x <= card.right + 6 && y <= card.bottom + 6)
  )
    return null;
  return s && x >= s.left && x <= s.right && y >= s.top ? null : [x, y];
}
function panAtEdge(d: PinDrag) {
  if (!pinDropPoint(d)) return;
  const m = 56,
    s = sheetRect(),
    bottom = s && d.x >= s.left && d.x <= s.right ? Math.min(window.innerHeight, s.top) : window.innerHeight;
  const over = (v: number) => Math.max(0, Math.min(1, v / m)) * 9;
  const dx = over(d.x - (window.innerWidth - m)) - over(m - d.x),
    dy = over(d.y - (bottom - m)) - over(m - (d.y - d.lift));
  if (dx || dy) map.panBy([dx, dy], { duration: 0 });
}
function beginPinDrag(f: SearchField, d: PinDrag) {
  d.on = true;
  if (d.lift) tick();
  bodyCls.add('pin-dragging');
  armPin(null);
  prepareMapTap(f);
  toks[f].classList.add('out');
  ghost.innerHTML = PIN_ART(f) + '<i></i><b></b>';
  ghost.lastChild!.textContent = FIELD_TEXT[f][1];
  document.body.appendChild(ghost);
  const loop = () => d.on && (panAtEdge(d), (d.raf = requestAnimationFrame(loop)));
  d.raf = requestAnimationFrame(loop);
}
function endPinDrag(f: SearchField, d: PinDrag, cancelled: boolean) {
  d.on = false;
  cancelAnimationFrame(d.raf!);
  const p = cancelled ? null : pinDropPoint(d);
  ghost.remove();
  bodyCls.remove('pin-dragging');
  toks[f].classList.remove('out');
  if (p) dropPin(f, map.unproject(p).toArray());
  if (f === 'via' && document.activeElement !== inputs.via) closeEmptyVia();
}
export const pinMenuItems = (lngLat: LngLat) => [
  ...(inSwitzerland(lngLat)
    ? (
        [
          ['from', 'From here'],
          ['via', 'Via here'],
          ['to', 'To here'],
        ] as const
      )
        .filter(
          ([pin]) =>
            pin !== 'via' ||
            (!!journey.dest &&
              (bodyCls.contains('following') ? !journey.via?.next : viasOf(journey.via).length < MAX_VIAS)),
        )
        .map(([pin, label]) => ({
          label,
          pin,
          run: () => dropPin(pin, lngLat, undefined, !bodyCls.contains('following')),
        }))
    : []),
  ...SLOTS.render('map.press', (fn) => fn(lngLat)).flat(),
];
function openPinMenu(lngLat: LngLat) {
  if (WALK_PACE.drawing() || Date.now() - S.menuAt < 600 || bodyCls.contains('pin-dragging')) return;
  const items = pinMenuItems(lngLat);
  if (!items.length) return;
  Object.assign(S, { menuAt: Date.now(), quiet: Date.now() + 700 });
  armPin(null);
  blurSearch();
  platformPopup.remove();
  const body = mk('div', 'pin-menu-body');
  body.append(
    ...items.map(({ label, pin, run }) =>
      ((b) => (b.append(label), b.addEventListener('click', () => (pinMenu.remove(), run())), b))(
        Object.assign(mk('button'), { type: 'button', innerHTML: PIN_ART(pin) }),
      ),
    ),
  );
  pinMenu.setLngLat(lngLat).setDOMContent(body).addTo(map);
}
export function pinTap(lngLat: LngLat) {
  if (S.pick)
    return inSwitzerland(lngLat)
      ? ((fn) => (armPin(null), fn(lngLat), true))(S.pick)
      : (showToast('Pins can only be placed in Switzerland.'), true);
  if (S.armed)
    return ((f, more) => (armPin(null), dropPin(f, lngLat, undefined, more), true))(
      S.armed,
      S.armed === 'via' && !!journey.via && !pointOf('via'),
    ); // (armPin() ends adding one more)
  return pinMenu.isOpen() && (Date.now() > S.quiet && pinMenu.remove(), true);
}
export function start() {
  SLOTS.onChange('map.press', () => pinMenu.remove());
  pinHintCancel.addEventListener('click', () => armPin(null));
  for (const f of ENDS) {
    const tok = toks[f];
    let drag: PinDrag | null = null,
      dragged = false;
    const finish = (e: PointerEvent, cancelled: boolean) =>
      drag?.id === e.pointerId &&
      ((d) => ((drag = null), d.on && ((dragged = true), endPinDrag(f, d, cancelled))))(drag);
    for (const [ev, fn] of [
      [
        'pointerdown',
        (e: PointerEvent) => {
          if (e.button > 0 || drag || tok.disabled) return;
          if (f === 'via') e.preventDefault();
          [dragged, drag] = [
            false,
            {
              id: e.pointerId,
              x0: e.clientX,
              y0: e.clientY,
              x: e.clientX,
              y: e.clientY,
              lift: e.pointerType === 'mouse' ? 0 : 52,
              on: false,
            },
          ];
          try {
            tok.setPointerCapture(e.pointerId);
          } catch {}
        },
      ],
      [
        'pointermove',
        (e: PointerEvent) => {
          if (drag?.id !== e.pointerId) return;
          Object.assign(drag, { x: e.clientX, y: e.clientY });
          if (!drag.on && Math.hypot(drag.x - drag.x0, drag.y - drag.y0) < 8) return;
          if (!drag.on) beginPinDrag(f, drag);
          ghost.style.transform = `translate3d(${drag.x}px,${drag.y - drag.lift}px,0)`;
          ghost.classList.toggle('off', !pinDropPoint(drag));
        },
      ],
      ['pointerup', (e: PointerEvent) => finish(e, false)],
      ['pointercancel', (e: PointerEvent) => finish(e, true)],
      ['click', () => (dragged ? (dragged = false) : armPin(S.armed === f ? null : f))],
    ] as const)
      tok.addEventListener(ev as string, fn as EventListener);
  }
  let timer = 0,
    at: maplibregl.Point | null = null;
  const cancel = () => (clearTimeout(timer), void (timer = 0));
  for (const [ev, fn] of [
    [
      'contextmenu',
      (e: maplibregl.MapMouseEvent) => (
        e.preventDefault(), e.originalEvent.isTrusted && openPinMenu(e.lngLat.toArray())
      ),
    ],
    [
      'touchstart',
      (e: maplibregl.MapTouchEvent) => {
        cancel();
        const oe = e.originalEvent,
          ll = e.lngLat.toArray();
        if (oe.touches.length === 1 && oe.target === map.getCanvas() && !holdsPin())
          [at, timer] = [e.point, setTimeout(() => ((timer = 0), tick(), openPinMenu(ll)), 550)];
      },
    ],
    [
      'touchmove',
      (e: maplibregl.MapTouchEvent) =>
        timer && (e.originalEvent.touches.length !== 1 || e.point.dist(at!) > 10) && cancel(),
    ],
    ['touchend', () => (cancel(), pinMenu.isOpen() && (S.quiet = Date.now() + 400))],
    ['touchcancel', cancel],
  ] as const)
    map.on(ev as never, fn as never);
  document.addEventListener('keydown', (e) => e.key === 'Escape' && clearPins());
  startTransit(() => (tick(), clearPins()));
  onEndMoved('start', (to) => void dropPin('from', to));
  onEndMoved('end', (to) => void dropPin('to', to));
  for (let i = 0; i < MAX_VIAS; i++)
    onEndMoved(`via${i}`, (lngLat) => {
      if (!inSwitzerland(lngLat)) showToast('Pins can only be placed in Switzerland.');
      else {
        const pin = { title: 'Dropped pin', subtitle: '', origin: 'pin' as const, lngLat };
        if (moveVia(i, pin)) void namePin(pin);
      }
    });
}
