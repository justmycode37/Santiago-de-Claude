// ---------- Under way: the map follows you, turned the way you go, like a navigation app ----------
// After Start (journey-actions.ts), the camera keeps your blue dot in the lower part of the free map, looking ahead,
// tilted, and turned so that up on the screen is the way you face: on foot the compass (drawn towards the direction
// you walk: heading.ts), on a ride the way the track or road goes where you are (tracking.ts), else the direction
// GPS says you go. It moves only when that changes enough to see, a few times a second at most: each camera move
// runs the map's move handlers (cards, vehicles), so it never moves frame by frame.
//
// Dragging the map or picking a step, a direction or a stop in the sheet hands the camera back to you; "Back to
// where you are" takes it up again. A pinch only zooms: the camera follows on at the zoom you chose. Two fingers
// dragged down lay the map flat, dragged up tilt it again: the camera follows on that way, on later trips too
// (kept on this device). Without a GPS fix it waits and leaves the map as it is.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { gpsOn, userMarker } from './location.ts';
import { headingFor } from './heading.ts';
import { mapPadding } from './pill.ts';
import { journey, tracking } from './state.ts';
import { distM } from '../geo.ts';
import { tripHere, tripLive } from './tracking.ts';
import { angDiff } from '../compass.ts';
import { flagKey } from '../store.ts';

const ZOOM_WALK = 17.6, ZOOM_RIDE = 14;
// Spread out nearby stops while keeping the exit in view on short rides.
function followZoom(onRide: boolean) {
  if (!onRide) return ZOOM_WALK;
  const step = journey.steps[tracking.track?.i ?? journey.step];
  if (step?.type !== 'ride' || !step.depLL || !step.arrLL || step.stops.length > 4) return ZOOM_RIDE;
  const span = distM(step.depLL, step.arrLL);
  if (span < 50 || span > 1600) return ZOOM_RIDE;
  // At Swiss latitudes zoom 14 spans roughly 3.25 metres per CSS pixel.
  const room = Math.min(800, map.getContainer().clientWidth * 2);
  return ZOOM_RIDE + Math.max(-.55, Math.min(1, Math.log2(room / span)));
}
const PITCH = 45; // tilted, as in the introduction's demo journey: the way ahead fills the screen
// Degrees two fingers must move the tilt to change it (32 px of drag): less springs back. Just past the 30 px within
// which MapLibre takes two fingers for a tap (one zoom level out), so a drag that tilts never zooms too.
const TILT_SLOP = 16;
const FLAT_KEY = flagKey('followFlat');
const EVERY = 250; // ms between looks at where you are
const DOT_AT = 0.7; // how far down the free map (between the top pill and the sheet) your dot sits

let state: 'off' | 'on' | 'paused' = 'off';
let timer: ReturnType<typeof setInterval> | undefined;
let lastMove = 0;
let bearing: number | null = null; // the last bearing it turned to from something that said it
let zoomBias = 0; // how much closer or further than its own zoom you have pinched it
let pinching = false;
let flat = FLAT_KEY.get(); // you laid the map flat: it follows you seen from straight above
let tiltFrom = 0; // the tilt as two fingers came down
let tilting = false; // they are changing it (or the map still glides from that)
let tiltTo: number | null = null; // the tilt it settles at, from when they let go
const tilt = () => (flat ? 0 : PITCH);
let aim: { center: maplibregl.LngLat; bearing: number; zoom: number; pitch: number; ox: number; oy: number } | null = null; // where the last move goes

/** The follow camera has the map: GPS moves it, and the fits of the steps (pill.ts, sheet.ts) leave it alone. Only
 *  while the trip is on (from 30 min before it starts): a trip changed to a later time is shown, not you. */
export const followCamOn = () => state === 'on' && gpsOn() && tripLive();
/** Under way (after Start), whether or not you have taken the camera back. */

// Where on the screen your dot should be, from the centre of the map (px; positive: lower)
function dotOffset(): [number, number] {
  const p = mapPadding(), h = map.getContainer().clientHeight;
  const free = Math.max(0, h - p.top - p.bottom);
  return [(p.left - p.right) / 2, p.top + free * DOT_AT - h / 2];
}

function step(force = false) {
  const following = followCamOn();
  document.body.classList.toggle('following-position', following);
  if (!following || document.hidden || pinching) return;
  const now = Date.now();
  if (!force && now - lastMove < EVERY) return;
  const here = tripHere();
  const onRide = !!here && here.onRide;
  // on a ride, the way the line goes is steadier than the fixes; on foot the phone's compass leads
  const h = headingFor(onRide);
  // (a calmer map than the beam: it turns once the direction has clearly changed, more so the less sure it is)
  let target: number | null = null, deadband = 5;
  if (onRide && here && here.bearing != null) target = here.bearing;
  else if (h) { target = h.deg; deadband = Math.max(6, h.spread / 3); }
  else if (here && here.bearing != null) target = here.bearing;
  if (target != null) bearing = target;
  const zoom = Math.min(map.getMaxZoom(), Math.max(map.getMinZoom(), followZoom(onRide) + zoomBias));
  const center = userMarker.getLngLat(); // where the dot is drawn: on the walking route when GPS is near it
  const [ox, oy] = dotOffset(), pitch = tilt();
  // Measured against where the map is going while it still glides there, else against where it is: a glide under
  // way is not started again for the same place
  const gliding = map.isMoving() && aim;
  const b0 = gliding ? aim!.bearing : map.getBearing();
  const turn = bearing != null && Math.abs(angDiff(bearing, b0)) >= deadband;
  let off: boolean, reframe: boolean;
  if (gliding) {
    const a = map.project(aim!.center), b = map.project(center);
    off = Math.hypot(a.x - b.x, a.y - b.y) > 4 || Math.hypot(aim!.ox - ox, aim!.oy - oy) > 4;
    reframe = Math.abs(aim!.zoom - zoom) > 0.05 || aim!.pitch !== pitch;
  } else {
    const at = map.project(center), w = map.getContainer().clientWidth, h = map.getContainer().clientHeight;
    off = Math.hypot(at.x - (w / 2 + ox), at.y - (h / 2 + oy)) > 4;
    reframe = Math.abs(map.getZoom() - zoom) > 0.05 || Math.abs(map.getPitch() - pitch) > 0.5;
  }
  if (!force && !turn && !off && !reframe) return; // nothing to see: the map stays still (and so do its handlers)
  lastMove = now;
  const to = turn || force ? (bearing ?? b0) : b0;
  aim = { center, bearing: to, zoom, pitch, ox, oy };
  map.easeTo({
    center, zoom, pitch, bearing: to, offset: [ox, oy],
    padding: { top: 0, bottom: 0, left: 0, right: 0 }, // (the offset is from the middle of the whole map)
    duration: force ? 700 : 900, easing: (t) => t * (2 - t),
  });
}

/** Start (or take up again) following you: journey-actions.ts on Start and "Back to where you are". */
export function followCam() {
  if (state === 'off') { bearing = null; zoomBias = 0; }
  state = 'on';
  map.touchPitch.enable();
  clearInterval(timer);
  timer = setInterval(() => step(), EVERY);
  lastMove = 0;
  step(true);
}
/** You have taken the camera back (a gesture, or a step, direction or stop picked in the sheet). */
export function pauseFollowCam() {
  if (state === 'on') state = 'paused';
  document.body.classList.remove('following-position');
  clearInterval(timer);
}
/** No longer under way: the map stands north up and flat again. */
export function stopFollowCam() {
  const was = state;
  state = 'off';
  document.body.classList.remove('following-position');
  clearInterval(timer);
  map.touchPitch.disable();
  tilting = false;
  tiltTo = null;
  if (was === 'off') return;
  if (!map.getBearing() && !map.getPitch()) return;
  map.easeTo({ bearing: 0, pitch: 0, duration: 500 }); // (a flight started straight after takes it over: it flattens too)
}

function setFollowFlat(value: boolean) {
  flat = value;
  FLAT_KEY.set(flat); // (blocked: this visit only)
}

function toggleMapTilt() {
  const layFlat = map.getPitch() > PITCH / 2;
  if (state !== 'off') setFollowFlat(layFlat);
  if (followCamOn()) step(true);
  else map.easeTo({ pitch: layFlat ? 0 : PITCH, duration: 250 });
}

// MapLibre recognizes a two-finger tap for zoom-out and a single-finger double-tap for zoom-in.
// Start its tap counter fresh on each single touch so we can use that gesture for tilt.
function bindDoubleTapTilt() {
  const canvas = map.getCanvas();
  let start: Touch | null = null, startedAt = 0;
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
      e.preventDefault(); // suppress the compatibility click/dblclick after the second tap
      requestAnimationFrame(toggleMapTilt);
    } else previous = { x, y, at: e.timeStamp };
  });
  map.on('dblclick', (e) => {
    if (e.originalEvent.target !== canvas || e.originalEvent.shiftKey) return;
    e.preventDefault();
    requestAnimationFrame(toggleMapTilt);
  });
}

// The north button: while the map is turned and the camera is not following you, a tap turns it north up and flat
const northBtn = document.getElementById('northBtn')!;
const needle = northBtn.querySelector('svg')!;
function showNorth() {
  const turned = Math.abs(map.getBearing()) > 0.5 || map.getPitch() > 0.5;
  if (turned && northBtn.hidden && map.isMoving()) return; // (not while the map turns north up by itself)
  northBtn.hidden = !turned || state === 'on';
  if (!northBtn.hidden) needle.style.transform = `rotate(${-map.getBearing()}deg)`;
}

export function start() {
  bindDoubleTapTilt();
  // dragging the map hands the camera back (the follow camera's own moves, and other code's, have no DOM event); a
  // pinch or the wheel sets how close it follows
  // (MapLibre pans along with a pinch whose fingers' middle moves: a drag with two fingers is a pinch)
  const twoFingers = (e: { originalEvent?: Event }) => !!e.originalEvent && 'touches' in e.originalEvent && (e.originalEvent as TouchEvent).touches.length > 1;
  map.on('dragstart', (e) => {
    if (!e.originalEvent || state !== 'on') return;
    if (twoFingers(e)) { pinching = true; return; }
    pauseFollowCam();
    showNorth();
  });
  map.on('rotatestart', (e) => {
    if (e.originalEvent && state === 'on') { pinching = false; pauseFollowCam(); }
  });
  map.on('zoomstart', (e) => { if (e.originalEvent && state === 'on') pinching = true; });
  // two fingers dragged up or down (under way only) tilt the map or lay it flat
  // (measured from where the fingers came down: the tilt has already begun when the map says it starts; they may
  // come down again while the map still glides from the last time, which has been measured by then)
  map.on('touchstart', (e) => { if (state !== 'off' && (!tilting || tiltTo != null) && e.originalEvent.touches.length === 2) tiltFrom = map.getPitch(); });
  map.on('pitchstart', (e) => {
    if (!e.originalEvent || state === 'off') return;
    tilting = true;
    if (state === 'on') pinching = true;
  });
  // The fingers let go (the map may glide on, and end its tilt again: how far they went counts). All the way one way
  // or the other, whichever they went; a slip leaves it as it lay (flat after a step was picked). (The map's sums
  // for 32 px fall a hair short of 16.)
  map.on('pitchend', (e) => {
    if (!tilting || tiltTo != null || !e.originalEvent) return;
    const by = map.getPitch() - tiltFrom;
    if (Math.abs(by) < TILT_SLOP - 0.01) { tiltTo = tiltFrom > PITCH / 2 ? PITCH : 0; return; }
    setFollowFlat(by < 0);
    tiltTo = tilt();
  });
  // the gesture is over (and the glide after it, if any)
  map.on('moveend', () => {
    const tilted = tilting, to = tiltTo;
    tilting = false;
    tiltTo = null;
    // Following you, the step below settles the tilt; else here. After the zoom of a tap, if MapLibre took the same
    // two fingers for one (a short quick drag): that starts right after this and would cut the way there short
    if (tilted && to != null && !followCamOn()) setTimeout(() => {
      const settle = () => { if (state !== 'off' && !tilting && !followCamOn()) map.easeTo({ pitch: to, duration: 300 }); };
      if (map.isMoving()) map.once('moveend', settle); else settle();
    }, 0);
    if (!pinching) return;
    pinching = false;
    if (!tilted) { // (two fingers that tilt do not zoom)
      const here = tripHere();
      zoomBias = map.getZoom() - followZoom(!!here?.onRide);
    }
    lastMove = 0; // and back to your dot at once
    step();
  });
  map.on('rotate', showNorth);
  map.on('pitch', showNorth);
  map.on('moveend', showNorth);
  northBtn.addEventListener('click', () => {
    pauseFollowCam();
    map.easeTo({ bearing: 0, pitch: 0, duration: 500 });
  });
  // back from another app or the lock screen: straight to where you are now
  document.addEventListener('visibilitychange', () => { if (!document.hidden && state === 'on') step(true); });
}
