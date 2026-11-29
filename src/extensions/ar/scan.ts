// ---- Scan, the AR camera's screen (stopvision.ts): loaded the first time AR opens, with what it gets of the page ----
import { map } from '../../app/map.ts';
import { showToast } from '../../toast.ts';
import { load, reloadNote } from '../../lazy.ts';
import { menuBtn } from '../../app/menu.ts';
import { fixAge, userAccuracy, userLngLat } from '../../app/location.ts';
import { PLATFORMS, openPlatform, platformKey, platformsReady, startPlatforms } from '../../app/platforms.ts';
import { lineLabel, liveMs, stopName, stopUic } from '../../app/journey-steps.ts';
import { badge, platformOf } from '../../app/live-vehicles.ts';
import { distKm } from '../../app/routing.ts';
import { journey } from '../../app/state.ts';
import { pauseFollowCam } from '../../app/follow-cam.ts';
import { KANTE } from '../../engine.ts';
import { KANTE_BOARD } from '../../engine-departures.ts';
import { indoor } from '../../station3d.ts';
import type { STOPVISION } from '../../stopvision.ts';
import type { StopVisionHooks, StopVisionRoute } from '../../stopvision.ts';
import type { JourneyRideStep } from '../../app/journey-steps.ts';

// Scan's screen with these hooks, once stopvision.ts and the stop positions are loaded (the AR camera, ar.ts, opens it)
let scan: typeof STOPVISION | null = null;
/** Bumped by closeScan(): an opening still waiting for Scan or the stop positions is dropped (and its camera stopped). */
let generation = 0;
/** Cameras asked for by openings not yet handed to Scan: closeScan() stops them (also one granted later). */
const pending = new Set<Promise<MediaStream>>();
const stopCamera = (camera: Promise<MediaStream>) => camera.then((st) => st.getTracks().forEach((t) => t.stop()), () => {});
export function openScanWith(hooks: StopVisionHooks, camera: Promise<MediaStream>, orientation: Promise<unknown>, then?: () => void) {
  startPlatforms(); // the stop positions are needed straight away
  const mine = generation;
  pending.add(camera);
  // then: as soon as the screen is up (open() builds it before it waits for the camera), not once the camera plays
  const go = () => platformsReady.then(() => {
    if (mine !== generation) { stopCamera(camera); return; } // switched off meanwhile: don't leave the camera on
    pending.delete(camera); // Scan's now: it stops it when it closes
    const opened = scan!.open(hooks, camera, orientation);
    if (then) then();
    return opened;
  });
  if (scan) go();
  else {
    load(import.meta.url, () => import('../../stopvision.ts')).then((m) => { scan = m.STOPVISION; }).then(go, (e) => {
      showToast(reloadNote(e, 'to use Scan') || 'Scan could not be loaded.');
      pending.delete(camera);
      stopCamera(camera); // don't leave the camera on
    });
  }
}
// A ride of the journey as Scan's route: where it is boarded (the stop's edge with the same letter at the engine's
// boarding point), its line, direction and live time. The AR camera (ar.ts) gives Scan the ride it guides you to.
export function scanRouteOf(r: JourneyRideStep): StopVisionRoute {
  const id = stopUic(r.s.from);
  const pst = PLATFORMS.get(id);
  const e = r.depAt && r.depAt.edge;
  // the stop's edge with the same letter at the engine's boarding point
  let i = -1;
  if (pst && e && e.ll) {
    const k = platformKey(e.ref);
    const near = pst.edges.map((x, n): [number, number] => [distKm(x.ll, e.ll), n])
      .filter(([d, n]) => d < 0.012 && (!k || pst.edges[n].key === k)).sort((x, y) => x[0] - y[0]);
    if (near.length) i = near[0][1];
  }
  const key = platformKey(platformOf(r.s.from)), t = liveMs(r.s.from, 'dep');
  return { uic: id, name: stopName(r.s.from), edge: i >= 0 ? i : null,
           exact: !!pst && i >= 0 && ((!!key && pst.edges[i].key === key) || !!(e && e.ref && platformKey(e.ref) === pst.edges[i].key)),
           line: lineLabel(r.s.line), to: r.s.headsign || undefined,
           time: t != null ? new Date(t).toISOString() : undefined }; // live time
}

// What Scan (the AR camera's screen) gets from the page
export function scanHooks(): StopVisionHooks {
  return {
    PLATFORMS, badge,
    position: () => (userLngLat ? { ll: userLngLat, acc: userAccuracy, age: fixAge() } : null),
    openStop: (id, i) => {
      const st = PLATFORMS.get(String(id));
      if (!st) return;
      const ll = i != null && st.edges[i] ? st.edges[i].ll : st.edges[0].ll;
      pauseFollowCam();
      map.flyTo({ center: ll, zoom: Math.max(map.getZoom(), 18), bearing: 0, pitch: 0 });
      openPlatform({ properties: { id: String(id), i } });
    },
    toast: (t) => showToast(t),
    board: KANTE_BOARD,
    signs: () => indoor.sign,
    onClose: () => menuBtn.focus(),
    // What is about to stop at a place, from the Kante engine (/api/due, kante/docs/LIVE-API.md); null without it
    due: (params) => (KANTE && KANTE.base
      ? KANTE.ready().then((m) => (m && KANTE!.has('due') ? KANTE!.due(params).catch(() => null) : null))
      : Promise.resolve(null)),
    // The next ride of the journey under way, for Scan to say "your bus leaves from this side / across the road".
    // exact: the engine names the platform, and it is that edge of the stop (not only a boarding point nearby).
    route: () => {
      if (!journey.steps || !journey.steps.length) return null;
      const r = journey.steps.find((st) => st.type === 'ride' && (st.t0 || 0) > Date.now() - 60000);
      return r && r.type === 'ride' ? scanRouteOf(r) : null;
    },
  };
}

/** Closes Scan if it is open, and drops an opening on its way (the add-on is switched off). */
export function closeScan() {
  generation++;
  for (const camera of pending) stopCamera(camera); // at once, not when the loads it waited for settle
  pending.clear();
  if (scan) scan.close(); // (nothing when it is not open)
}
