// Navigation follow camera, double-tap/two-finger tilt toggle, and north button.
import { LEAST_ZOOM, LIES, MOST_ZOOM, NO_ROOM, map } from './map.ts';
import { gpsOn, headingFor, userMarker } from './location.ts';
import { mapCover } from './map-cover.ts';
import { journey, tracking } from './state.ts';
import { clamp, distM } from '../geo.ts';
import { tripHere, tripLive } from './tracking.ts';
import { angDiff } from '../compass.ts';
import { flagKey } from '../store.ts';
import { lookIs13 } from '../shell/look.ts';

interface Aim {
  center: LngLat;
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
  DOT_AT = 0.64;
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
  aim: null as Aim | null,
};
const tilt = () => (S.flat ? 0 : PITCH),
  setFollowFlat = (v: boolean) => ((S.flat = v), FLAT_KEY.set(v));
const flatEase = () => map.go({ bearing: 0, pitch: LIES }, 500);
const stopTimer = () => (clearInterval(S.timer), document.body.classList.remove('following-position'));
export const followCamOn = () => S.state === 'on' && gpsOn() && tripLive();
function followZoom(onRide: boolean) {
  if (!onRide) return ZOOM_WALK;
  const step = journey.steps[tracking.track?.i ?? journey.step];
  if (step?.type !== 'ride' || !step.depLL || !step.arrLL || step.stops.length > 4) return ZOOM_RIDE;
  const span = distM(step.depLL, step.arrLL);
  return span < 50 || span > 1600
    ? ZOOM_RIDE
    : ZOOM_RIDE + clamp(Math.log2(Math.min(800, map.width * 2) / span), -0.55, 1);
}
const dotOffset = (): [number, number] =>
  ((p, h) => [(p.left - p.right) / 2, p.top + Math.max(0, h - p.top - p.bottom) * DOT_AT - h / 2])(
    mapCover(),
    map.height,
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
  const zoom = clamp(followZoom(onRide) + S.zoomBias, LEAST_ZOOM, MOST_ZOOM),
    center = userMarker.at,
    [ox, oy] = dotOffset(),
    pitch = tilt();
  const aim = map.moves ? S.aim : null,
    b0 = aim ? aim.bearing : map.bearing,
    turn = S.bearing != null && Math.abs(angDiff(S.bearing, b0)) >= deadband;
  const at = map.spot(center),
    a = aim && map.spot(aim.center);
  const off = a
    ? Math.hypot(a.x - at.x, a.y - at.y) > 4 || Math.hypot(aim!.ox - ox, aim!.oy - oy) > 4
    : Math.hypot(at.x - (map.width / 2 + ox), at.y - (map.height / 2 + oy)) > 4;
  const reframe = aim
    ? Math.abs(aim.zoom - zoom) > 0.05 || aim.pitch !== pitch
    : Math.abs(map.zoom - zoom) > 0.05 || Math.abs(map.pitch - pitch) > 0.5;
  if (!force && !turn && !off && !reframe) return;
  const to = turn || force ? (S.bearing ?? b0) : b0;
  Object.assign(S, { lastMove: now, aim: { center, bearing: to, zoom, pitch, ox, oy } });
  map.go({ center, zoom, pitch, bearing: to, aside: [ox, oy], room: NO_ROOM }, force ? 700 : 900);
}
export function followCam() {
  if (S.state === 'off') Object.assign(S, { bearing: null, zoomBias: 0 });
  clearInterval(S.timer);
  Object.assign(S, { state: 'on', lastMove: 0, timer: setInterval(() => step(), EVERY) });
  step(true);
}
export const pauseFollowCam = () => (S.state === 'on' && (S.state = 'paused'), stopTimer());
export function stopFollowCam() {
  const was = S.state;
  stopTimer();
  Object.assign(S, { state: 'off', tilting: false });
  if (was !== 'off' && (map.bearing || map.pitch)) flatEase();
}
export const toggleMapTilt = () =>
  ((layFlat) => (
    S.state !== 'off' && setFollowFlat(layFlat),
    followCamOn() ? step(true) : map.go({ pitch: layFlat ? LIES : PITCH }, 250)
  ))(map.pitch > PITCH / 2);
function showNorth() {
  const turned = Math.abs(map.bearing) > 0.5 || (!look13 && map.pitch > 0.5); // (the new look's map lies tilted by itself)
  if (turned && northBtn.hidden && map.moves) return;
  northBtn.hidden = !turned || S.state === 'on';
  if (!northBtn.hidden) needle.style.transform = `rotate(${-map.bearing}deg)`;
}
export function start() {
  map.hear('hand', ({ does }) => {
    if (S.state === 'off') return;
    if (does === 'tilts') {
      if (!S.tilting) S.tiltFrom = map.pitch;
      Object.assign(S, { tilting: true, ...(S.state === 'on' ? { pinching: true } : {}) });
    } else if (S.state !== 'on') return;
    else if (does === 'zooms') S.pinching = true;
    else (S.pinching = false), pauseFollowCam(), showNorth();
  });
  map.hear('rests', () => {
    const tilted = S.tilting,
      by = map.pitch - S.tiltFrom;
    S.tilting = false;
    if (tilted) {
      const to = Math.abs(by) < TILT_SLOP ? (S.tiltFrom > PITCH / 2 ? PITCH : 0) : (setFollowFlat(by < 0), tilt());
      if (!followCamOn())
        setTimeout(() => {
          const settle = () => S.state !== 'off' && !S.tilting && !followCamOn() && map.go({ pitch: to || LIES }, 300);
          map.moves ? map.once('rests', settle) : settle();
        }, 0);
    }
    if (S.pinching) {
      Object.assign(S, { pinching: false, lastMove: 0 });
      if (!tilted) S.zoomBias = map.zoom - followZoom(!!tripHere()?.onRide);
      step();
    }
    showNorth();
  });
  map.hear('moves', showNorth);
  northBtn.addEventListener('click', () => (pauseFollowCam(), flatEase()));
  document.addEventListener('visibilitychange', () => !document.hidden && S.state === 'on' && step(true));
}
