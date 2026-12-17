// Navigation follow camera, double-tap/two-finger tilt toggle, and north button.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { gpsOn, userMarker } from './location.ts';
import { headingFor } from './heading.ts';
import { mapPadding } from './pill.ts';
import { tripHere, tripLive } from './tracking.ts';
import { angDiff } from '../compass.ts';
import { flagKey } from '../store.ts';

interface Aim { center: maplibregl.LngLat; bearing: number; zoom: number; pitch: number; ox: number; oy: number }
const ZOOM_WALK = 17.6, ZOOM_RIDE = 15.6, PITCH = 45, TILT_SLOP = 16, EVERY = 250, DOT_AT = 0.7;
const FLAT_KEY = flagKey('followFlat'), northBtn = document.getElementById('northBtn')!, needle = northBtn.querySelector('svg')!;
const S = {
  state: 'off' as 'off' | 'on' | 'paused', timer: undefined as ReturnType<typeof setInterval> | undefined,
  lastMove: 0, bearing: null as number | null, zoomBias: 0, pinching: false, flat: FLAT_KEY.get(),
  tiltFrom: 0, tilting: false, tiltTo: null as number | null, aim: null as Aim | null,
};
const tilt = () => (S.flat ? 0 : PITCH);
export const followCamOn = () => S.state === 'on' && gpsOn() && tripLive();

function dotOffset(): [number, number] {
  const p = mapPadding(), h = map.getContainer().clientHeight;
  return [(p.left - p.right) / 2, p.top + Math.max(0, h - p.top - p.bottom) * DOT_AT - h / 2];
}
function step(force = false) {
  if (!followCamOn() || document.hidden || S.pinching) return;
  const now = Date.now();
  if (!force && now - S.lastMove < EVERY) return;
  const here = tripHere(), onRide = !!here?.onRide, h = headingFor(onRide);
  const target = onRide && here?.bearing != null ? here.bearing : h ? h.deg : here?.bearing ?? null;
  const deadband = !(onRide && here?.bearing != null) && h ? Math.max(6, h.spread / 3) : 5;
  if (target != null) S.bearing = target;
  const zoom = Math.min(19.5, Math.max(12, (onRide ? ZOOM_RIDE : ZOOM_WALK) + S.zoomBias));
  const center = userMarker.getLngLat(), [ox, oy] = dotOffset(), pitch = tilt(), gliding = map.isMoving() && S.aim;
  const b0 = gliding ? S.aim!.bearing : map.getBearing(), turn = S.bearing != null && Math.abs(angDiff(S.bearing, b0)) >= deadband;
  const at = map.project(center);
  let off: boolean, reframe: boolean;
  if (gliding) {
    const a = map.project(S.aim!.center);
    off = Math.hypot(a.x - at.x, a.y - at.y) > 4 || Math.hypot(S.aim!.ox - ox, S.aim!.oy - oy) > 4;
    reframe = Math.abs(S.aim!.zoom - zoom) > 0.05 || S.aim!.pitch !== pitch;
  } else {
    const c = map.getContainer();
    off = Math.hypot(at.x - (c.clientWidth / 2 + ox), at.y - (c.clientHeight / 2 + oy)) > 4;
    reframe = Math.abs(map.getZoom() - zoom) > 0.05 || Math.abs(map.getPitch() - pitch) > 0.5;
  }
  if (!force && !turn && !off && !reframe) return;
  const to = turn || force ? (S.bearing ?? b0) : b0;
  Object.assign(S, { lastMove: now, aim: { center, bearing: to, zoom, pitch, ox, oy } });
  map.easeTo({
    center, zoom, pitch, bearing: to, offset: [ox, oy], padding: { top: 0, bottom: 0, left: 0, right: 0 },
    duration: force ? 700 : 900, easing: (t) => t * (2 - t),
  });
}

export function followCam() {
  if (S.state === 'off') Object.assign(S, { bearing: null, zoomBias: 0 });
  clearInterval(S.timer);
  Object.assign(S, { state: 'on', lastMove: 0, timer: setInterval(() => step(), EVERY) });
  map.touchPitch.enable();
  step(true);
}
export function pauseFollowCam() {
  if (S.state === 'on') S.state = 'paused';
  clearInterval(S.timer);
}
export function stopFollowCam() {
  const was = S.state;
  clearInterval(S.timer);
  Object.assign(S, { state: 'off', tilting: false, tiltTo: null });
  map.touchPitch.disable();
  if (was !== 'off' && (map.getBearing() || map.getPitch())) map.easeTo({ bearing: 0, pitch: 0, duration: 500 });
}
function setFollowFlat(value: boolean) {
  S.flat = value;
  FLAT_KEY.set(value);
}
function toggleMapTilt() {
  const layFlat = map.getPitch() > PITCH / 2;
  if (S.state !== 'off') setFollowFlat(layFlat);
  if (followCamOn()) step(true);
  else map.easeTo({ pitch: layFlat ? 0 : PITCH, duration: 250 });
}

function bindDoubleTapTilt() {
  const canvas = map.getCanvas();
  let start: Touch | null = null, startedAt = 0, previous: { x: number; y: number; at: number } | null = null;
  const cancel = () => {
    start = null;
    previous = null;
  };
  map.on('touchstart', ({ originalEvent: e }) => {
    if (e.target !== canvas || e.touches.length !== 1) return cancel();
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
    if (!start || e.touches.length || e.timeStamp - startedAt > 300) return cancel();
    const { clientX: x, clientY: y } = start;
    start = null;
    if (previous && e.timeStamp - previous.at <= 350 && Math.hypot(x - previous.x, y - previous.y) <= 30) {
      previous = null;
      e.preventDefault();
      requestAnimationFrame(toggleMapTilt);
    } else previous = { x, y, at: e.timeStamp };
  });
  map.on('dblclick', (e) => {
    if (e.originalEvent.target !== canvas || e.originalEvent.shiftKey) return;
    e.preventDefault();
    requestAnimationFrame(toggleMapTilt);
  });
}
function showNorth() {
  const turned = Math.abs(map.getBearing()) > 0.5 || map.getPitch() > 0.5;
  if (turned && northBtn.hidden && map.isMoving()) return;
  northBtn.hidden = !turned || S.state === 'on';
  if (!northBtn.hidden) needle.style.transform = `rotate(${-map.getBearing()}deg)`;
}

export function start() {
  bindDoubleTapTilt();
  const twoFingers = (e: { originalEvent?: Event }) => !!e.originalEvent && 'touches' in e.originalEvent && (e.originalEvent as TouchEvent).touches.length > 1;
  map.on('dragstart', (e) => {
    if (!e.originalEvent || S.state !== 'on') return;
    if (twoFingers(e)) return void (S.pinching = true);
    pauseFollowCam();
    showNorth();
  });
  map.on('rotatestart', (e) => {
    if (!e.originalEvent || S.state !== 'on') return;
    S.pinching = false;
    pauseFollowCam();
  });
  map.on('zoomstart', (e) => { if (e.originalEvent && S.state === 'on') S.pinching = true; });
  map.on('touchstart', (e) => { if (S.state !== 'off' && (!S.tilting || S.tiltTo != null) && e.originalEvent.touches.length === 2) S.tiltFrom = map.getPitch(); });
  map.on('pitchstart', (e) => {
    if (!e.originalEvent || S.state === 'off') return;
    S.tilting = true;
    if (S.state === 'on') S.pinching = true;
  });
  map.on('pitchend', (e) => {
    if (!S.tilting || S.tiltTo != null || !e.originalEvent) return;
    const by = map.getPitch() - S.tiltFrom;
    if (Math.abs(by) < TILT_SLOP - 0.01) return void (S.tiltTo = S.tiltFrom > PITCH / 2 ? PITCH : 0);
    setFollowFlat(by < 0);
    S.tiltTo = tilt();
  });
  map.on('moveend', () => {
    const tilted = S.tilting, to = S.tiltTo;
    Object.assign(S, { tilting: false, tiltTo: null });
    if (tilted && to != null && !followCamOn()) {
      setTimeout(() => {
        const settle = () => { if (S.state !== 'off' && !S.tilting && !followCamOn()) map.easeTo({ pitch: to, duration: 300 }); };
        if (map.isMoving()) map.once('moveend', settle);
        else settle();
      }, 0);
    }
    if (!S.pinching) return;
    Object.assign(S, { pinching: false, lastMove: 0, ...(!tilted ? { zoomBias: map.getZoom() - (tripHere()?.onRide ? ZOOM_RIDE : ZOOM_WALK) } : {}) });
    step();
  });
  for (const ev of ['rotate', 'pitch', 'moveend'] as const) map.on(ev, showNorth);
  northBtn.addEventListener('click', () => {
    pauseFollowCam();
    map.easeTo({ bearing: 0, pitch: 0, duration: 500 });
  });
  document.addEventListener('visibilitychange', () => { if (!document.hidden && S.state === 'on') step(true); });
}
