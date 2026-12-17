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

function tick(ms = 12) {
  const nav = (globalThis as { navigator?: { vibrate?: (pattern: number) => boolean } }).navigator;
  try { if (typeof nav?.vibrate === 'function') nav.vibrate(ms); } catch { /* ignore */ }
}

const PIN_WORD = { from: 'start', to: 'destination' };
const pinHint = document.getElementById('pinHint')!;
const ghost = document.createElement('div');
ghost.className = 'pin-ghost';

let armedPin: TripField | null = null;
let mapPick: ((lngLat: LngLat) => void) | null = null;
let pinMenuAt = 0;
let pinMenuQuiet = 0;

const pickLayer = LAYERS.kind('map-pick', { close: () => armPin(null) });
export const pinMenu = new maplibregl.Popup({ closeButton: false, closeOnClick: false, className: 'pf-pop pin-menu', maxWidth: 'none', offset: 10 });
popupLayer(pinMenu, 'pin-menu');

function prepareMapTap(f?: TripField) {
  closeSearch();
  setMenu(false);
  pinMenu.remove();
  if (f === 'from') setPlanOpen(true);
  if (document.body.classList.contains('journey-mode') && sheetDetent !== 'low') setDetent('low');
}

export function armPin(f: TripField | null) {
  armedPin = f;
  mapPick = null;
  for (const k of FIELDS) toks[k].classList.toggle('armed', k === f);
  document.body.classList.toggle('pin-armed', !!f);
  pinHint.hidden = !f;
  if (!f) { pickLayer.closed(); return; }
  document.getElementById('pinHintText')!.textContent = `Tap the map to set the ${PIN_WORD[f]}`;
  prepareMapTap(f);
  pickLayer.open();
}

export function armMapPick(text: string, fn: (lngLat: LngLat) => void) {
  armPin(null);
  mapPick = fn;
  document.body.classList.add('pin-armed');
  pinHint.hidden = false;
  document.getElementById('pinHintText')!.textContent = text;
  pinMenu.remove();
  pickLayer.open();
}

export function dropPin(f: TripField, lngLat: LngLat, name?: string) {
  if (!inSwitzerland(lngLat)) { showToast('Pins can only be placed in Switzerland.'); return false; }
  const r: SearchResult = { title: name || 'Dropped pin', subtitle: '', kind: 'address', origin: 'pin', lngLat };
  if (!(f === 'from' ? setStart(r) : showDestinationJourney(r, true))) return false;
  if (!name) void namePin(r);
  return true;
}

async function namePin(r: SearchResult) {
  if (!PlaceSearch?.reverse) return;
  const hit = await PlaceSearch.reverse(r.lngLat).catch(() => null);
  const f = searchState.tripStart === r ? 'from' : journey.dest === r ? 'to' : null;
  if (!hit || !f) return;
  const was = r.title;
  r.title = hit.title;
  if (inputs[f].value === was || (document.activeElement !== inputs[f] && pins?.field !== f)) setField(f, r.title);
  if (f === 'from') journey.from = r.title;
  else journey.steps.forEach((st) => { if (st.final) st.toName = r.title; if (st.type === 'arrive') st.destTitle = r.title; });
  if (document.body.classList.contains('journey-mode')) renderSheet();
}

interface PinDrag { id: number; x0: number; y0: number; x: number; y: number; lift: number; on: boolean; raf?: number }

function pinDropPoint(d: PinDrag): [x: number, y: number] | null {
  const x = d.x;
  const y = d.y - d.lift;
  if (x < 0 || y < 0 || x > window.innerWidth || y > window.innerHeight) return null;
  const card = form.getBoundingClientRect();
  if (x >= card.left - 6 && x <= card.right + 6 && y <= card.bottom + 6) return null;
  if (document.body.classList.contains('journey-mode')) {
    const s = journeyEl.getBoundingClientRect();
    if (x >= s.left && x <= s.right && y >= s.top) return null;
  }
  return [x, y];
}

function movePinGhost(d: PinDrag) {
  ghost.style.transform = `translate3d(${d.x}px,${d.y - d.lift}px,0)`;
  ghost.classList.toggle('off', !pinDropPoint(d));
}

function panAtEdge(d: PinDrag) {
  if (!pinDropPoint(d)) return;
  const m = 56;
  const max = 9;
  const w = window.innerWidth;
  const s = document.body.classList.contains('journey-mode') ? journeyEl.getBoundingClientRect() : null;
  const bottom = s && d.x >= s.left && d.x <= s.right ? Math.min(window.innerHeight, s.top) : window.innerHeight;
  const over = (v: number) => Math.max(0, Math.min(1, v / m)) * max;
  const dx = over(d.x - (w - m)) - over(m - d.x);
  const dy = over(d.y - (bottom - m)) - over(m - (d.y - d.lift));
  if (dx || dy) map.panBy([dx, dy], { duration: 0 });
}

function beginPinDrag(f: TripField, d: PinDrag) {
  d.on = true;
  if (d.lift) tick();
  armPin(null);
  prepareMapTap(f);
  document.body.classList.add('pin-dragging');
  toks[f].classList.add('out');
  ghost.innerHTML = PIN_ART(f) + '<i></i><b></b>';
  ghost.lastChild!.textContent = f === 'from' ? 'Start here' : 'Go here';
  document.body.appendChild(ghost);
  const loop = () => { if (!d.on) return; panAtEdge(d); d.raf = requestAnimationFrame(loop); };
  d.raf = requestAnimationFrame(loop);
}

function endPinDrag(f: TripField, d: PinDrag, cancelled: boolean) {
  d.on = false;
  cancelAnimationFrame(d.raf!);
  const p = cancelled ? null : pinDropPoint(d);
  ghost.remove();
  document.body.classList.remove('pin-dragging');
  toks[f].classList.remove('out');
  if (p) dropPin(f, map.unproject(p).toArray());
}

function openPinMenu(lngLat: LngLat) {
  if (WALK_PACE.drawing() || Date.now() - pinMenuAt < 600 || document.body.classList.contains('pin-dragging')) return;
  const said = SLOTS.render('map.press', (fn) => fn(lngLat));
  const extra = said.flat();
  const core = inSwitzerland(lngLat) && (!extra.length || said.some((x) => !x.length))
    ? ([['from', 'From here'], ['to', 'To here']] as const).map(([pin, label]) => ({ label, pin, run: () => dropPin(pin, lngLat) }))
    : [];
  const items = [...core, ...extra];
  if (!items.length) return;
  pinMenuAt = Date.now();
  pinMenuQuiet = pinMenuAt + 700;
  armPin(null);
  blurSearch();
  platformPopup.remove();
  const body = document.createElement('div');
  body.className = 'pin-menu-body';
  for (const { label, pin, run } of items) {
    const b = document.createElement('button');
    b.type = 'button';
    b.innerHTML = PIN_ART(pin);
    b.append(label);
    b.addEventListener('click', () => { pinMenu.remove(); run(); });
    body.append(b);
  }
  pinMenu.setLngLat(lngLat).setDOMContent(body).addTo(map);
}

export function pinTap(lngLat: LngLat) {
  if (mapPick) {
    const fn = mapPick;
    if (!inSwitzerland(lngLat)) { showToast('Pins can only be placed in Switzerland.'); return true; }
    armPin(null);
    fn(lngLat);
    return true;
  }
  if (armedPin) {
    const f = armedPin;
    armPin(null);
    dropPin(f, lngLat);
    return true;
  }
  if (!pinMenu.isOpen()) return false;
  if (Date.now() > pinMenuQuiet) pinMenu.remove();
  return true;
}

export function start() {
  SLOTS.onChange('map.press', () => pinMenu.remove());
  document.getElementById('pinHintCancel')!.addEventListener('click', () => armPin(null));
  for (const f of FIELDS) {
    const tok = toks[f];
    let drag: PinDrag | null = null;
    let dragged = false;
    tok.addEventListener('pointerdown', (e) => {
      if (e.button > 0 || drag) return;
      dragged = false;
      drag = { id: e.pointerId, x0: e.clientX, y0: e.clientY, x: e.clientX, y: e.clientY, lift: e.pointerType === 'mouse' ? 0 : 52, on: false };
      try { tok.setPointerCapture(e.pointerId); } catch { /* pointer gone */ }
    });
    tok.addEventListener('pointermove', (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      drag.x = e.clientX;
      drag.y = e.clientY;
      if (!drag.on) {
        if (Math.hypot(drag.x - drag.x0, drag.y - drag.y0) < 8) return;
        beginPinDrag(f, drag);
      }
      movePinGhost(drag);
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
      if (dragged) { dragged = false; return; }
      armPin(armedPin === f ? null : f);
    });
  }

  map.on('contextmenu', (e) => {
    e.preventDefault();
    if (e.originalEvent.isTrusted) openPinMenu(e.lngLat.toArray());
  });

  let timer = 0;
  let at: maplibregl.Point | null = null;
  const cancel = () => { clearTimeout(timer); timer = 0; };
  map.on('touchstart', (e) => {
    cancel();
    const oe = e.originalEvent;
    if (oe.touches.length !== 1 || oe.target !== map.getCanvas()) return;
    at = e.point;
    const lngLat = e.lngLat.toArray();
    timer = setTimeout(() => { timer = 0; tick(); openPinMenu(lngLat); }, 550);
  });
  map.on('touchmove', (e) => { if (timer && (e.originalEvent.touches.length !== 1 || e.point.dist(at!) > 10)) cancel(); });
  map.on('touchend', () => { cancel(); if (pinMenu.isOpen()) pinMenuQuiet = Date.now() + 400; });
  map.on('touchcancel', cancel);

  document.addEventListener('keydown', (e) => {
    if (e.key !== 'Escape') return;
    armPin(null);
    pinMenu.remove();
  });

  for (const [f, marker] of [['from', startMarker], ['to', destMarker]] as const) {
    marker.on('dragstart', () => { tick(); pinMenu.remove(); armPin(null); });
    marker.on('dragend', () => {
      const was = pointOf(f);
      if (!dropPin(f, marker.getLngLat().toArray()) && was) marker.setLngLat(was.lngLat);
    });
  }
}
