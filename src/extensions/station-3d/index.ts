// ---- The 3D stations add-on: the 3D station view (station-view.ts, docs/station3d-solid.md) wired into the app ----
// "3D view" on a walk or change in a modelled station (the journey's steps) and on its platforms (their popup on the
// map), the GPS fixes for the view's indoor position, the view got ready in the background once a journey passes
// through such a station, and Settings › Map and display › First-person walk-through.
// What the map needs of the station models without 3D (the walk along the model's paths) is core: Station3D.loadData
// and app/station-walk.ts. The view itself (three.js, the model, the indoor position) loads the first time it opens.
import { PLATFORMS } from '../../app/platforms.ts';
import { stopName, stopUic } from '../../app/journey-steps.ts';
import type { JourneyRide } from '../../engine-journey.ts';
import { Station3D, indoor } from '../../station3d.ts';
import { s3Plan, s3Prefs } from '../../app/station-walk.ts';
import { kBtn, kIcon } from '../../app/sheet.ts';
import { mk } from '../../app/live-vehicles.ts';
import { goToStep } from '../../app/pill.ts';
import { userLngLat } from '../../app/location.ts';
import { distKm } from '../../app/routing.ts';
import { journey, sheet } from '../../app/state.ts';
import { SETTINGS } from '../../settings.ts';
import { switchRow } from '../settings-ui.ts';
import type { ExtensionContext } from '../api.ts';
import type { JourneyStep } from '../../app/journey-steps.ts';
import type { StationRouteStopRef } from '../../station-route.ts';

/** How long after a journey is shown its stations are got ready in the background (the map's own work first). */
const PRELOAD_MS = 2500;

function openStep(st: JourneyStep, button: HTMLElement | null) {
  const plan = s3Plan(st); // now, not when the sheet was drawn: the start follows your position
  if (!plan) return;
  sheet.s3Step = st;
  Station3D.open({ ...plan, prefs: s3Prefs(st), returnFocus: button, firstPerson: SETTINGS.prefs().firstPerson });
}

function railEnd(ride: JourneyRide | null | undefined, boarding: boolean) {
  if (!ride) return null;
  const call = boarding ? ride.from : ride.to;
  const leg = boarding ? ride.legs[0] : ride.legs.at(-1);
  const uic = stopUic(call);
  if ((leg?.line.mode !== 'rail' && leg?.line.mode !== 'rack') || !window.STATION_LAYOUT_IDS?.includes(uic)) return null;
  return { key: 'rail-' + uic, name: stopName(call), ref: call.quay.label };
}

function layoutButton(cls: string, key: string, name: string, ref: string) {
  return kBtn(cls, 'Show the 3D station layout of ' + name, (e) => {
    e.stopPropagation();
    sheet.s3Step = null;
    Station3D.open({ key, title: name, to: ref ? { stop: { uic: key.slice(5), ref } } : null, firstPerson: false, returnFocus: e.currentTarget as HTMLElement });
  }, kIcon('cube', 16), '3D station layout');
}

export function activate(ctx: ExtensionContext): void {
  // a walk or change in a modelled station: "3D view" beside it
  ctx.contribute('journey.stepViews', (st) => {
    if (s3Plan(st)) return kBtn('view3d', 'Show this walk in 3D, inside the station', (e) => openStep(st, e.currentTarget as HTMLElement), kIcon('cube', 16), '3D view');
    const station = st.type === 'change' ? railEnd(st.next, true) || railEnd(st.prev, false)
      : st.type === 'walk' ? railEnd(st.next, true) || railEnd(st.from, false) : null;
    return station ? layoutButton('view3d', station.key, station.name, station.ref) : null;
  });

  // a platform of a modelled station: show it in 3D, with the way there when you are nearby
  ctx.contribute('platform.views', ({ uic, edge }) => {
    const key = Station3D.has(uic);
    if (!key) {
      const station = PLATFORMS.get(uic);
      if (station?.mode !== 'train' || !window.STATION_LAYOUT_IDS?.includes(uic)) return null;
      return layoutButton('pf-3d', 'rail-' + uic, station.name, edge.ref);
    }
    const view3d = mk('button', 'pf-3d');
    view3d.type = 'button';
    view3d.append(kIcon('cube', 16), '3D view');
    view3d.addEventListener('click', (e) => {
      e.stopPropagation();
      const to: { ll: LngLat; stop?: StationRouteStopRef; level?: number } = { ll: edge.ll };
      if (edge.ref) to.stop = { uic, ref: edge.ref };
      if (edge.level != null) to.level = edge.level;
      const near = userLngLat && distKm(userLngLat, edge.ll) < 0.8;
      sheet.s3Step = null;
      Station3D.open({ key, from: near ? { ll: userLngLat! } : undefined, to, prefs: SETTINGS.journey(), returnFocus: view3d, firstPerson: SETTINGS.prefs().firstPerson });
    });
    return view3d;
  });

  // every GPS fix, through the indoor filter (indoornav.ts) once it is there: it adds the floor and the phone's steps
  ctx.contribute('position', (fix) => (indoor.nav || Station3D).setUser(fix));

  // a journey through modelled stations: the view gets them ready in the background, so "3D view" opens at once
  const timers = new Set<ReturnType<typeof setTimeout>>();
  ctx.contribute('journey.planned', ({ req, steps }) => {
    const keys = new Set(steps.map((st) => s3Plan(st)?.key).filter((k): k is string => !!k));
    if (!keys.size) return;
    const t = setTimeout(() => {
      timers.delete(t);
      if (req === journey.req && !ctx.signal.aborted) keys.forEach((k) => Station3D.preload(k));
    }, PRELOAD_MS);
    timers.add(t);
  });
  ctx.onDispose(() => { timers.forEach(clearTimeout); timers.clear(); });

  // "Done" at the end of the 3D walk: back to the journey, on the step that follows
  ctx.onDispose(Station3D.on('done', () => {
    const i = journey.steps.indexOf(sheet.s3Step!);
    Station3D.close();
    if (i >= 0 && i < journey.steps.length - 1) goToStep(i + 1);
  }));

  ctx.contribute('settings.parts', {
    where: 'map',
    element: switchRow({
      setting: 'firstPerson', title: 'First-person walk-through', note: 'In the 3D station view, a button to walk the way at eye height.',
      icon: { path: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 1 0 0-5z', color: 'var(--navy)' },
    }),
  });

  // switched off: a view that is open (or on its way) closes
  ctx.onDispose(() => Station3D.close());
}
