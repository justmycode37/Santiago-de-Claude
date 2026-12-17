// Map pin placement via tap-to-place, drag-from-card, marker drag, and long-press/context menu.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { setMenu } from './menu.ts';
import { showToast } from '../toast.ts';
import { inSwitzerland } from './location.ts';
import { FIELDS, PIN_ART, destMarker, form, inputs, startMarker, toks, type SearchResult, type TripField } from './search.ts';
import { pins } from './search-pins.ts';
import { blurSearch, closeSearch, pointOf, setField, setPlanOpen, setStart, showDestinationJourney } from './trip-ends.ts';
import { platformPopup } from './platforms.ts';
import { journeyEl } from './journey-map.ts';
import { setDetent, sheetDetent } from './sheet.ts';
import { renderSheet } from './sheet-content.ts';
import { journey, searchState } from './state.ts';
import { PlaceSearch } from '../places.ts';
import { LAYERS, popupLayer } from '../layers.ts';
import { SLOTS } from '../extensions/slots.ts';
import { mk } from '../dom.ts';

interface PinDrag { id: number; x0: number; y0: number; x: number; y: number; lift: number; on: boolean; raf?: number }
const PIN_WORD = { from: 'start', to: 'destination' }, ghost = mk('div', 'pin-ghost'), bodyCls = document.body.classList;
const pinHint = document.getElementById('pinHint')!, pinHintText = document.getElementById('pinHintText')!;
const S = { armed: null as TripField | null, pick: null as ((ll: LngLat) => void) | null, menuAt: 0, quiet: 0 };
const pickLayer = LAYERS.kind('map-pick', { close: () => armPin(null) });
export const pinMenu = new maplibregl.Popup({ closeButton: false, closeOnClick: false, className: 'pf-pop pin-menu', maxWidth: 'none', offset: 10 });
popupLayer(pinMenu, 'pin-menu');

function tick(ms = 12) {
  const nav = (globalThis as { navigator?: { vibrate?: (pattern: number) => boolean } }).navigator;
  try { if (typeof nav?.vibrate === 'function') nav.vibrate(ms); } catch { /* ignore */ }
}
function clearPins() {
  armPin(null);
  pinMenu.remove();
}
function prepareMapTap(f?: TripField) {
  closeSearch();
  setMenu(false);
  pinMenu.remove();
  if (f === 'from') setPlanOpen(true);
  if (bodyCls.contains('journey-mode') && sheetDetent !== 'low') setDetent('low');
}
function setHint(text: string | null) {
  bodyCls.toggle('pin-armed', !!text);
  pinHint.hidden = !text;
  if (text) {
    pinHintText.textContent = text;
    pickLayer.open();
  } else pickLayer.closed();
}
export function armPin(f: TripField | null) {
  Object.assign(S, { armed: f, pick: null });
  for (const k of FIELDS) toks[k].classList.toggle('armed', k === f);
  if (f) prepareMapTap(f);
  setHint(f ? `Tap the map to set the ${PIN_WORD[f]}` : null);
}
export function armMapPick(text: string, fn: (lngLat: LngLat) => void) {
  clearPins();
  S.pick = fn;
  setHint(text);
}
export function dropPin(f: TripField, lngLat: LngLat, name?: string) {
  if (!inSwitzerland(lngLat)) {
    showToast('Pins can only be placed in Switzerland.');
    return false;
  }
  const r: SearchResult = { title: name || 'Dropped pin', subtitle: '', kind: 'address', origin: 'pin', lngLat };
  if (!(f === 'from' ? setStart(r) : showDestinationJourney(r, true))) return false;
  if (!name) void namePin(r);
  return true;
}
async function namePin(r: SearchResult) {
  const hit = PlaceSearch?.reverse ? await PlaceSearch.reverse(r.lngLat).catch(() => null) : null;
  const f = searchState.tripStart === r ? 'from' : journey.dest === r ? 'to' : null;
  if (!hit || !f) return;
  const was = r.title;
  r.title = hit.title;
  if (inputs[f].value === was || (document.activeElement !== inputs[f] && pins?.field !== f)) setField(f, r.title);
  if (f === 'from') journey.from = r.title;
  else {
    for (const st of journey.steps) {
      if (st.final) st.toName = r.title;
      if (st.type === 'arrive') st.destTitle = r.title;
    }
  }
  if (bodyCls.contains('journey-mode')) renderSheet();
}

function pinDropPoint(d: PinDrag): [x: number, y: number] | null {
  const x = d.x, y = d.y - d.lift, card = form.getBoundingClientRect();
  if (x < 0 || y < 0 || x > window.innerWidth || y > window.innerHeight) return null;
  if (x >= card.left - 6 && x <= card.right + 6 && y <= card.bottom + 6) return null;
  if (bodyCls.contains('journey-mode')) {
    const s = journeyEl.getBoundingClientRect();
    if (x >= s.left && x <= s.right && y >= s.top) return null;
  }
  return [x, y];
}
function panAtEdge(d: PinDrag) {
  if (!pinDropPoint(d)) return;
  const m = 56, s = bodyCls.contains('journey-mode') ? journeyEl.getBoundingClientRect() : null;
  const bottom = s && d.x >= s.left && d.x <= s.right ? Math.min(window.innerHeight, s.top) : window.innerHeight;
  const over = (v: number) => Math.max(0, Math.min(1, v / m)) * 9;
  const dx = over(d.x - (window.innerWidth - m)) - over(m - d.x), dy = over(d.y - (bottom - m)) - over(m - (d.y - d.lift));
  if (dx || dy) map.panBy([dx, dy], { duration: 0 });
}
function beginPinDrag(f: TripField, d: PinDrag) {
  d.on = true;
  if (d.lift) tick();
  armPin(null);
  prepareMapTap(f);
  bodyCls.add('pin-dragging');
  toks[f].classList.add('out');
  ghost.innerHTML = PIN_ART(f) + '<i></i><b></b>';
  ghost.lastChild!.textContent = f === 'from' ? 'Start here' : 'Go here';
  document.body.appendChild(ghost);
  const loop = () => {
    if (!d.on) return;
    panAtEdge(d);
    d.raf = requestAnimationFrame(loop);
  };
  d.raf = requestAnimationFrame(loop);
}
function endPinDrag(f: TripField, d: PinDrag, cancelled: boolean) {
  d.on = false;
  cancelAnimationFrame(d.raf!);
  const p = cancelled ? null : pinDropPoint(d);
  ghost.remove();
  bodyCls.remove('pin-dragging');
  toks[f].classList.remove('out');
  if (p) dropPin(f, map.unproject(p).toArray());
}

function openPinMenu(lngLat: LngLat) {
  if (WALK_PACE.drawing() || Date.now() - S.menuAt < 600 || bodyCls.contains('pin-dragging')) return;
  const said = SLOTS.render('map.press', (fn) => fn(lngLat)), extra = said.flat();
  const core = inSwitzerland(lngLat) && (!extra.length || said.some((x) => !x.length))
    ? ([['from', 'From here'], ['to', 'To here']] as const).map(([pin, label]) => ({ label, pin, run: () => dropPin(pin, lngLat) })) : [];
  const items = [...core, ...extra];
  if (!items.length) return;
  Object.assign(S, { menuAt: Date.now(), quiet: Date.now() + 700 });
  armPin(null);
  blurSearch();
  platformPopup.remove();
  const body = mk('div', 'pin-menu-body');
  for (const { label, pin, run } of items) {
    const b = Object.assign(mk('button'), { type: 'button', innerHTML: PIN_ART(pin) });
    b.append(label);
    b.addEventListener('click', () => {
      pinMenu.remove();
      run();
    });
    body.append(b);
  }
  pinMenu.setLngLat(lngLat).setDOMContent(body).addTo(map);
}
export function pinTap(lngLat: LngLat) {
  if (S.pick) {
    const fn = S.pick;
    if (!inSwitzerland(lngLat)) {
      showToast('Pins can only be placed in Switzerland.');
      return true;
    }
    armPin(null);
    fn(lngLat);
    return true;
  }
  if (S.armed) {
    const f = S.armed;
    armPin(null);
    dropPin(f, lngLat);
    return true;
  }
  if (!pinMenu.isOpen()) return false;
  if (Date.now() > S.quiet) pinMenu.remove();
  return true;
}

export function start() {
  SLOTS.onChange('map.press', () => pinMenu.remove());
  document.getElementById('pinHintCancel')!.addEventListener('click', () => armPin(null));
  for (const f of FIELDS) {
    const tok = toks[f];
    let drag: PinDrag | null = null, dragged = false;
    tok.addEventListener('pointerdown', (e) => {
      if (e.button > 0 || drag) return;
      dragged = false;
      drag = { id: e.pointerId, x0: e.clientX, y0: e.clientY, x: e.clientX, y: e.clientY, lift: e.pointerType === 'mouse' ? 0 : 52, on: false };
      try { tok.setPointerCapture(e.pointerId); } catch { /* pointer gone */ }
    });
    tok.addEventListener('pointermove', (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      Object.assign(drag, { x: e.clientX, y: e.clientY });
      if (!drag.on) {
        if (Math.hypot(drag.x - drag.x0, drag.y - drag.y0) < 8) return;
        beginPinDrag(f, drag);
      }
      ghost.style.transform = `translate3d(${drag.x}px,${drag.y - drag.lift}px,0)`;
      ghost.classList.toggle('off', !pinDropPoint(drag));
    });
    const finish = (e: PointerEvent, cancelled: boolean) => {
      if (!drag || e.pointerId !== drag.id) return;
      const d = drag;
      drag = null;
      if (!d.on) return;
      dragged = true;
      endPinDrag(f, d, cancelled);
    };
    tok.addEventListener('pointerup', (e) => finish(e, false));
    tok.addEventListener('pointercancel', (e) => finish(e, true));
    tok.addEventListener('click', () => {
      if (dragged) dragged = false;
      else armPin(S.armed === f ? null : f);
    });
  }
  map.on('contextmenu', (e) => {
    e.preventDefault();
    if (e.originalEvent.isTrusted) openPinMenu(e.lngLat.toArray());
  });
  let timer = 0, at: maplibregl.Point | null = null;
  const cancel = () => {
    clearTimeout(timer);
    timer = 0;
  };
  map.on('touchstart', (e) => {
    cancel();
    const oe = e.originalEvent;
    if (oe.touches.length !== 1 || oe.target !== map.getCanvas()) return;
    at = e.point;
    const lngLat = e.lngLat.toArray();
    timer = setTimeout(() => {
      timer = 0;
      tick();
      openPinMenu(lngLat);
    }, 550);
  });
  map.on('touchmove', (e) => { if (timer && (e.originalEvent.touches.length !== 1 || e.point.dist(at!) > 10)) cancel(); });
  map.on('touchend', () => {
    cancel();
    if (pinMenu.isOpen()) S.quiet = Date.now() + 400;
  });
  map.on('touchcancel', cancel);
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') clearPins(); });
  for (const [f, marker] of [['from', startMarker], ['to', destMarker]] as const) {
    marker.on('dragstart', () => {
      tick();
      clearPins();
    });
    marker.on('dragend', () => {
      const was = pointOf(f);
      if (!dropPin(f, marker.getLngLat().toArray()) && was) marker.setLngLat(was.lngLat);
    });
  }
}
