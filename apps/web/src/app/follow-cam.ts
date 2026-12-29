// Navigation follow camera, double-tap/two-finger tilt toggle, and north button.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { gpsOn, headingFor, userMarker } from './location.ts';
import { mapPadding } from './pill.ts';
import { journey, tracking } from './state.ts';
import { clamp, distM } from '../geo.ts';
import { tripHere, tripLive } from './tracking.ts';
import { angDiff } from '../compass.ts';
import { flagKey } from '../store.ts';
import { lookIs13 } from '../shell/look.ts';

interface Aim {
  center: maplibregl.LngLat;
  bearing: number;
  zoom: number;
  pitch: number;
  ox: number;
  oy: number;
}
const ZOOM_WALK = 17.6,
  ZOOM_RIDE = 14,
  PITCH = 45,
  TILT_SLOP = 16,
  EVERY = 250,
  DOT_AT = 0.7;
const FLAT_KEY = flagKey('followFlat'),
  northBtn = document.getElementById('northBtn')!,
  needle = northBtn.querySelector('svg')!;
const look13 = lookIs13();
const S = {
  state: 'off' as 'off' | 'on' | 'paused',
  timer: undefined as ReturnType<typeof setInterval> | undefined,
  lastMove: 0,
  bearing: null as number | null,
  zoomBias: 0,
  pinching: false,
  flat: FLAT_KEY.get(),
  tiltFrom: 0,
  tilting: false,
  tiltTo: null as number | null,
  aim: null as Aim | null,
};
const tilt = () => (S.flat ? 0 : PITCH),
  setFollowFlat = (v: boolean) => ((S.flat = v), FLAT_KEY.set(v));
const flatEase = () => map.easeTo({ bearing: 0, pitch: 0, duration: 500 });
const stopTimer = () => (clearInterval(S.timer), document.body.classList.remove('following-position'));
export const followCamOn = () => S.state === 'on' && gpsOn() && tripLive();
function followZoom(onRide: boolean) {
  if (!onRide) return ZOOM_WALK;
  const step = journey.steps[tracking.track?.i ?? journey.step];
  if (step?.type !== 'ride' || !step.depLL || !step.arrLL || step.stops.length > 4) return ZOOM_RIDE;
  const span = distM(step.depLL, step.arrLL);
  return span < 50 || span > 1600
    ? ZOOM_RIDE
    : ZOOM_RIDE + clamp(Math.log2(Math.min(800, map.getContainer().clientWidth * 2) / span), -0.55, 1);
}
const dotOffset = (): [number, number] =>
  ((p, h) => [(p.left - p.right) / 2, p.top + Math.max(0, h - p.top - p.bottom) * DOT_AT - h / 2])(
    mapPadding(),
    map.getContainer().clientHeight,
  );
function step(force = false) {
  const following = followCamOn(),
    now = Date.now();
  document.body.classList.toggle('following-position', following);
  if (!following || document.hidden || S.pinching || (!force && now - S.lastMove < EVERY)) return;
  const here = tripHere(),
    onRide = !!here?.onRide,
    h = headingFor(onRide),
    rideBrg = onRide && here?.bearing != null;
  const target = rideBrg ? here.bearing! : h ? h.deg : (here?.bearing ?? null),
    deadband = !rideBrg && h ? Math.max(6, h.spread / 3) : 5;
  if (target != null) S.bearing = target;
  const zoom = clamp(followZoom(onRide) + S.zoomBias, map.getMinZoom(), map.getMaxZoom()),
    center = userMarker.getLngLat(),
    [ox, oy] = dotOffset(),
    pitch = tilt();
  const aim = map.isMoving() ? S.aim : null,
    b0 = aim ? aim.bearing : map.getBearing(),
    turn = S.bearing != null && Math.abs(angDiff(S.bearing, b0)) >= deadband;
  const at = map.project(center),
    c = map.getContainer(),
    a = aim && map.project(aim.center);
  const off = a
    ? Math.hypot(a.x - at.x, a.y - at.y) > 4 || Math.hypot(aim!.ox - ox, aim!.oy - oy) > 4
    : Math.hypot(at.x - (c.clientWidth / 2 + ox), at.y - (c.clientHeight / 2 + oy)) > 4;
  const reframe = aim
    ? Math.abs(aim.zoom - zoom) > 0.05 || aim.pitch !== pitch
    : Math.abs(map.getZoom() - zoom) > 0.05 || Math.abs(map.getPitch() - pitch) > 0.5;
  if (!force && !turn && !off && !reframe) return;
  const to = turn || force ? (S.bearing ?? b0) : b0;
  Object.assign(S, { lastMove: now, aim: { center, bearing: to, zoom, pitch, ox, oy } });
  map.easeTo({
    center,
    zoom,
    pitch,
    bearing: to,
    offset: [ox, oy],
    padding: { top: 0, bottom: 0, left: 0, right: 0 },
    duration: force ? 700 : 900,
    easing: (t) => t * (2 - t),
  });
}
export function followCam() {
  if (S.state === 'off') Object.assign(S, { bearing: null, zoomBias: 0 });
  clearInterval(S.timer);
  Object.assign(S, { state: 'on', lastMove: 0, timer: setInterval(() => step(), EVERY) });
  map.touchPitch.enable();
  step(true);
}
export const pauseFollowCam = () => (S.state === 'on' && (S.state = 'paused'), stopTimer());
export function stopFollowCam() {
  const was = S.state;
  stopTimer();
  Object.assign(S, { state: 'off', tilting: false, tiltTo: null });
  map.touchPitch.disable();
  if (was !== 'off' && (map.getBearing() || map.getPitch())) flatEase();
}
export const toggleMapTilt = () =>
  ((layFlat) => (
    S.state !== 'off' && setFollowFlat(layFlat),
    followCamOn() ? step(true) : map.easeTo({ pitch: layFlat ? 0 : PITCH, duration: 250 })
  ))(map.getPitch() > PITCH / 2);
let byTaps = { tilts: () => true, tilt: toggleMapTilt };
/** What a double tap on the map does where the look has a camera of its own (map13-camera.ts); where it does not tilt, it zooms. */
export const onDoubleTap = (does: typeof byTaps) => void (byTaps = does);
function showNorth() {
  const turned = Math.abs(map.getBearing()) > 0.5 || (!look13 && map.getPitch() > 0.5); // (the new look's map lies tilted by itself)
  if (turned && northBtn.hidden && map.isMoving()) return;
  northBtn.hidden = !turned || S.state === 'on';
  if (!northBtn.hidden) needle.style.transform = `rotate(${-map.getBearing()}deg)`;
}
export function start() {
  const canvas = map.getCanvas();
  const twoFingers = (e: { originalEvent?: Event }) =>
    !!e.originalEvent && 'touches' in e.originalEvent && (e.originalEvent as TouchEvent).touches.length > 1;
  let startTouch: Touch | null = null,
    startedAt = 0,
    previous: { x: number; y: number; at: number } | null = null;
  const cancel = () => {
    [startTouch, previous] = [null, null];
  };
  const fireTilt = (e: { preventDefault(): void }) =>
    byTaps.tilts() && (e.preventDefault(), requestAnimationFrame(() => byTaps.tilt()));
  for (const [ev, fn] of [
    [
      'touchstart',
      ({ originalEvent: e }: maplibregl.MapTouchEvent) => {
        if (S.state !== 'off' && (!S.tilting || S.tiltTo != null) && e.touches.length === 2)
          S.tiltFrom = map.getPitch();
        if (e.target !== canvas || e.touches.length !== 1) return cancel();
        [startTouch, startedAt] = [e.touches[0], e.timeStamp];
        map.doubleClickZoom.disable();
        map.doubleClickZoom.enable();
      },
    ],
    [
      'touchmove',
      ({ originalEvent: e }: maplibregl.MapTouchEvent) =>
        startTouch &&
        Math.hypot(e.touches[0].clientX - startTouch.clientX, e.touches[0].clientY - startTouch.clientY) > 10 &&
        cancel(),
    ],
    ['touchcancel', cancel],
    [
      'touchend',
      ({ originalEvent: e }: maplibregl.MapTouchEvent) => {
        if (!startTouch || e.touches.length || e.timeStamp - startedAt > 300) return cancel();
        const { clientX: x, clientY: y } = startTouch;
        startTouch = null;
        if (previous && e.timeStamp - previous.at <= 350 && Math.hypot(x - previous.x, y - previous.y) <= 30)
          (previous = null), fireTilt(e);
        else previous = { x, y, at: e.timeStamp };
      },
    ],
    [
      'dblclick',
      (e: maplibregl.MapMouseEvent) => e.originalEvent.target === canvas && !e.originalEvent.shiftKey && fireTilt(e),
    ],
    [
      'dragstart',
      (e: { originalEvent?: Event }) =>
        e.originalEvent && S.state === 'on' && (twoFingers(e) ? (S.pinching = true) : (pauseFollowCam(), showNorth())),
    ],
    [
      'rotatestart',
      (e: { originalEvent?: Event }) => e.originalEvent && S.state === 'on' && ((S.pinching = false), pauseFollowCam()),
    ],
    ['zoomstart', (e: { originalEvent?: Event }) => e.originalEvent && S.state === 'on' && (S.pinching = true)],
    [
      'pitchstart',
      (e: { originalEvent?: Event }) =>
        e.originalEvent &&
        S.state !== 'off' &&
        Object.assign(S, { tilting: true, ...(S.state === 'on' ? { pinching: true } : {}) }),
    ],
    [
      'pitchend',
      (e: { originalEvent?: Event }) => {
        if (!S.tilting || S.tiltTo != null || !e.originalEvent) return;
        const by = map.getPitch() - S.tiltFrom;
        S.tiltTo =
          Math.abs(by) < TILT_SLOP - 0.01 ? (S.tiltFrom > PITCH / 2 ? PITCH : 0) : (setFollowFlat(by < 0), tilt());
      },
    ],
    [
      'moveend',
      () => {
        const tilted = S.tilting,
          to = S.tiltTo;
        Object.assign(S, { tilting: false, tiltTo: null });
        if (tilted && to != null && !followCamOn())
          setTimeout(() => {
            const settle = () =>
              S.state !== 'off' && !S.tilting && !followCamOn() && map.easeTo({ pitch: to, duration: 300 });
            map.isMoving() ? map.once('moveend', settle) : settle();
          }, 0);
        if (S.pinching)
          Object.assign(S, {
            pinching: false,
            lastMove: 0,
            ...(!tilted ? { zoomBias: map.getZoom() - followZoom(!!tripHere()?.onRide) } : {}),
          }),
            step();
        showNorth();
      },
    ],
    ['rotate', showNorth],
    ['pitch', showNorth],
  ] as const)
    map.on(ev as never, fn as never);
  northBtn.addEventListener('click', () => (pauseFollowCam(), flatEase()));
  document.addEventListener('visibilitychange', () => !document.hidden && S.state === 'on' && step(true));
}
