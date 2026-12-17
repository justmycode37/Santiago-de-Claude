// Navigation follow camera, double-tap/two-finger tilt toggle, and north button.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { gpsOn, userMarker } from './location.ts';
import { headingFor } from './heading.ts';
import { mapPadding } from './pill.ts';
import { tripHere, tripLive } from './tracking.ts';
import { angDiff } from '../compass.ts';
import { flagKey } from '../store.ts';

const ZOOM_WALK = 17.6;
const ZOOM_RIDE = 15.6;
const PITCH = 45;
const TILT_SLOP = 16;
const EVERY = 250;
const DOT_AT = 0.7;
const FLAT_KEY = flagKey('followFlat');

let state: 'off' | 'on' | 'paused' = 'off';
let timer: ReturnType<typeof setInterval> | undefined;
let lastMove = 0;
let bearing: number | null = null;
let zoomBias = 0;
let pinching = false;
let flat = FLAT_KEY.get();
let tiltFrom = 0;
let tilting = false;
let tiltTo: number | null = null;
let aim: { center: maplibregl.LngLat; bearing: number; zoom: number; pitch: number; ox: number; oy: number } | null = null;

const tilt = () => (flat ? 0 : PITCH);
export const followCamOn = () => state === 'on' && gpsOn() && tripLive();

function dotOffset(): [number, number] {
  const p = mapPadding();
  const h = map.getContainer().clientHeight;
  const free = Math.max(0, h - p.top - p.bottom);
  return [(p.left - p.right) / 2, p.top + free * DOT_AT - h / 2];
}

function step(force = false) {
  if (!followCamOn() || document.hidden || pinching) return;
  const now = Date.now();
  if (!force && now - lastMove < EVERY) return;
  const here = tripHere();
  const onRide = !!here?.onRide;
  const h = headingFor(onRide);
  let target: number | null = null;
  let deadband = 5;
  if (onRide && here?.bearing != null) target = here.bearing;
  else if (h) { target = h.deg; deadband = Math.max(6, h.spread / 3); }
  else if (here?.bearing != null) target = here.bearing;
  if (target != null) bearing = target;
  const zoom = Math.min(19.5, Math.max(12, (onRide ? ZOOM_RIDE : ZOOM_WALK) + zoomBias));
  const center = userMarker.getLngLat();
  const [ox, oy] = dotOffset();
  const pitch = tilt();
  const gliding = map.isMoving() && aim;
  const b0 = gliding ? aim!.bearing : map.getBearing();
  const turn = bearing != null && Math.abs(angDiff(bearing, b0)) >= deadband;
  let off: boolean;
  let reframe: boolean;
  if (gliding) {
    const a = map.project(aim!.center);
    const b = map.project(center);
    off = Math.hypot(a.x - b.x, a.y - b.y) > 4 || Math.hypot(aim!.ox - ox, aim!.oy - oy) > 4;
    reframe = Math.abs(aim!.zoom - zoom) > 0.05 || aim!.pitch !== pitch;
  } else {
    const at = map.project(center);
    const c = map.getContainer();
    off = Math.hypot(at.x - (c.clientWidth / 2 + ox), at.y - (c.clientHeight / 2 + oy)) > 4;
    reframe = Math.abs(map.getZoom() - zoom) > 0.05 || Math.abs(map.getPitch() - pitch) > 0.5;
  }
  if (!force && !turn && !off && !reframe) return;
  lastMove = now;
  const to = turn || force ? (bearing ?? b0) : b0;
  aim = { center, bearing: to, zoom, pitch, ox, oy };
  map.easeTo({
    center, zoom, pitch, bearing: to, offset: [ox, oy],
    padding: { top: 0, bottom: 0, left: 0, right: 0 },
    duration: force ? 700 : 900,
    easing: (t) => t * (2 - t),
  });
}

export function followCam() {
  if (state === 'off') { bearing = null; zoomBias = 0; }
  state = 'on';
  map.touchPitch.enable();
  clearInterval(timer);
  timer = setInterval(() => step(), EVERY);
  lastMove = 0;
  step(true);
}

export function pauseFollowCam() {
  if (state === 'on') state = 'paused';
  clearInterval(timer);
}

export function stopFollowCam() {
  const was = state;
  state = 'off';
  clearInterval(timer);
  map.touchPitch.disable();
  tilting = false;
  tiltTo = null;
  if (was === 'off' || (!map.getBearing() && !map.getPitch())) return;
  map.easeTo({ bearing: 0, pitch: 0, duration: 500 });
}

function setFollowFlat(value: boolean) {
  flat = value;
  FLAT_KEY.set(flat);
}

function toggleMapTilt() {
  const layFlat = map.getPitch() > PITCH / 2;
  if (state !== 'off') setFollowFlat(layFlat);
  if (followCamOn()) step(true);
  else map.easeTo({ pitch: layFlat ? 0 : PITCH, duration: 250 });
}

function bindDoubleTapTilt() {
  const canvas = map.getCanvas();
  let start: Touch | null = null;
  let startedAt = 0;
  let previous: { x: number; y: number; at: number } | null = null;
  const cancel = () => { start = null; previous = null; };
  map.on('touchstart', ({ originalEvent: e }) => {
    if (e.target !== canvas || e.touches.length !== 1) { cancel(); return; }
    start = e.touches[0];
    startedAt = e.timeStamp;
    map.doubleClickZoom.disable();
    map.doubleClickZoom.enable();
  });
  map.on('touchmove', ({ originalEvent: e }) => {
    if (start && Math.hypot(e.touches[0].clientX - start.clientX, e.touches[0].clientY - start.clientY) > 10) cancel();
  });
  map.on('touchcancel', cancel);
  map.on('touchend', ({ originalEvent: e }) => {
    if (!start || e.touches.length || e.timeStamp - startedAt > 300) { cancel(); return; }
    const { clientX: x, clientY: y } = start;
    start = null;
    if (previous && e.timeStamp - previous.at <= 350 && Math.hypot(x - previous.x, y - previous.y) <= 30) {
      previous = null;
      e.preventDefault();
      requestAnimationFrame(toggleMapTilt);
    } else {
      previous = { x, y, at: e.timeStamp };
    }
  });
  map.on('dblclick', (e) => {
    if (e.originalEvent.target !== canvas || e.originalEvent.shiftKey) return;
    e.preventDefault();
    requestAnimationFrame(toggleMapTilt);
  });
}

const northBtn = document.getElementById('northBtn')!;
const needle = northBtn.querySelector('svg')!;

function showNorth() {
  const turned = Math.abs(map.getBearing()) > 0.5 || map.getPitch() > 0.5;
  if (turned && northBtn.hidden && map.isMoving()) return;
  northBtn.hidden = !turned || state === 'on';
  if (!northBtn.hidden) needle.style.transform = `rotate(${-map.getBearing()}deg)`;
}

export function start() {
  bindDoubleTapTilt();
  const twoFingers = (e: { originalEvent?: Event }) => !!e.originalEvent && 'touches' in e.originalEvent && (e.originalEvent as TouchEvent).touches.length > 1;
  map.on('dragstart', (e) => {
    if (!e.originalEvent || state !== 'on') return;
    if (twoFingers(e)) { pinching = true; return; }
    pauseFollowCam();
    showNorth();
  });
  map.on('rotatestart', (e) => { if (e.originalEvent && state === 'on') { pinching = false; pauseFollowCam(); } });
  map.on('zoomstart', (e) => { if (e.originalEvent && state === 'on') pinching = true; });
  map.on('touchstart', (e) => { if (state !== 'off' && (!tilting || tiltTo != null) && e.originalEvent.touches.length === 2) tiltFrom = map.getPitch(); });
  map.on('pitchstart', (e) => {
    if (!e.originalEvent || state === 'off') return;
    tilting = true;
    if (state === 'on') pinching = true;
  });
  map.on('pitchend', (e) => {
    if (!tilting || tiltTo != null || !e.originalEvent) return;
    const by = map.getPitch() - tiltFrom;
    if (Math.abs(by) < TILT_SLOP - 0.01) { tiltTo = tiltFrom > PITCH / 2 ? PITCH : 0; return; }
    setFollowFlat(by < 0);
    tiltTo = tilt();
  });
  map.on('moveend', () => {
    const tilted = tilting;
    const to = tiltTo;
    tilting = false;
    tiltTo = null;
    if (tilted && to != null && !followCamOn()) {
      setTimeout(() => {
        const settle = () => { if (state !== 'off' && !tilting && !followCamOn()) map.easeTo({ pitch: to, duration: 300 }); };
        if (map.isMoving()) map.once('moveend', settle);
        else settle();
      }, 0);
    }
    if (!pinching) return;
    pinching = false;
    if (!tilted) zoomBias = map.getZoom() - (tripHere()?.onRide ? ZOOM_RIDE : ZOOM_WALK);
    lastMove = 0;
    step();
  });
  for (const ev of ['rotate', 'pitch', 'moveend'] as const) map.on(ev, showNorth);
  northBtn.addEventListener('click', () => {
    pauseFollowCam();
    map.easeTo({ bearing: 0, pitch: 0, duration: 500 });
  });
  document.addEventListener('visibilitychange', () => { if (!document.hidden && state === 'on') step(true); });
}
