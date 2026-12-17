import { PLATFORMS, platformKey } from '../../app/platforms.ts';
import { stopName, stopUic, type JourneyStep } from '../../app/journey-steps.ts';
import type { JourneyRide } from '../../engine-journey.ts';
import { Station3D, indoor } from '../../station3d.ts';
import { s3Plan, s3Prefs } from '../../app/station-walk.ts';
import { kBtn, kIcon } from '../../app/sheet.ts';
import { goToStep } from '../../app/pill.ts';
import { userLngLat } from '../../app/location.ts';
import { mk } from '../../dom.ts';
import { distKm } from '../../geo.ts';
import { routeWalk } from '../../app/routing.ts';
import { journey, sheet } from '../../app/state.ts';
import { SETTINGS } from '../../settings.ts';
import { switchRow, type ExtensionContext } from '../host.ts';
import type { Fix } from '../../gps-filter.ts';
import type { StationRouteStopRef } from '../../station-route.ts';
import { Mode } from '../../kante-api.ts';

const PRELOAD_MS = 2500, FIX_FRESH_MS = 60e3;
const fed = new WeakSet<Fix>();

function warmOnPress<T extends HTMLElement>(button: T, key: string): T {
  const warm = (e: PointerEvent) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    button.removeEventListener('pointerdown', warm);
    Station3D.preload(key, false);
  };
  button.addEventListener('pointerdown', warm);
  return button;
}

function openStep(st: JourneyStep, button: HTMLElement | null) {
  const plan = s3Plan(st);
  if (!plan) return;
  sheet.s3Step = st;
  Station3D.open({ ...plan, prefs: s3Prefs(st), returnFocus: button, firstPerson: SETTINGS.prefs().firstPerson });
}

function railEnd(ride: JourneyRide | null | undefined, boarding: boolean) {
  if (!ride) return null;
  const call = boarding ? ride.from : ride.to, leg = boarding ? ride.legs[0] : ride.legs.at(-1), uic = stopUic(call);
  if ((leg?.line?.mode !== Mode.RAIL && leg?.line?.mode !== Mode.RACK) || !window.STATION_LAYOUT_IDS?.includes(uic)) return null;
  return { key: 'rail-' + uic, name: stopName(call), ref: call.quay?.label ?? '', boarding };
}

function platformWalk(uic: string, ref: string) {
  for (const st of [journey.steps[journey.step], ...journey.steps]) {
    if (!st || (st.type !== 'walk' && st.type !== 'change')) continue;
    const sides = st.type === 'change' ? [st.next, st.prev] : [st.next, st.from];
    for (const [i, ride] of sides.entries()) {
      const call = i === 0 ? ride?.from : ride?.to;
      if (call && stopUic(call) === uic && (!ref || platformKey(call.quay?.label ?? '') === platformKey(ref))) return { st, boarding: i === 0 };
    }
  }
  return null;
}

function layoutButton(cls: string, key: string, name: string, ref: string, planned?: { st: Extract<JourneyStep, { type: 'walk' | 'change' }>; boarding: boolean }, edgeLL?: LngLat) {
  const match = () => planned || platformWalk(key.slice(5), ref), inJourney = !!match();
  return warmOnPress(kBtn(cls, inJourney ? `Show the journey walk through ${name}` : `Show the 3D station layout of ${name}`, (e) => {
    e.stopPropagation();
    const visit = match();
    sheet.s3Step = visit?.st ?? null;
    const start = edgeLL && userLngLat && distKm(userLngLat, edgeLL) < .8 ? userLngLat : null;
    const loadWalk = visit ? async () => {
      const walks = await Promise.all((visit.st.lines || []).map(async (line, i) => {
        const known = visit.st.walks?.[i];
        if (known && known.coords === line && !known.approx) return known;
        if (line.length < 2) return { coords: line, approx: true };
        const routed = await routeWalk(line[0], line[line.length - 1], visit.st.ends?.[i]);
        return routed.net ? routed : { coords: line, approx: true };
      }));
      return { walks, boarding: visit.boarding };
    } : start && edgeLL ? async () => {
      const w = await routeWalk(start, edgeLL, [{ gps: true }, { exact: true, platform: true }]);
      return { walks: w.net ? [w] : [], boarding: true };
    } : undefined;
    Station3D.open({ key, title: name, to: ref ? { stop: { uic: key.slice(5), ref } } : null, journeyWalk: loadWalk, firstPerson: SETTINGS.prefs().firstPerson, returnFocus: e.currentTarget as HTMLElement });
  }, kIcon('cube', 16), inJourney ? '3D view' : '3D station layout'), key);
}

export function activate(ctx: ExtensionContext): void {
  ctx.contribute('journey.stepViews', (st) => {
    const plan = s3Plan(st);
    if (plan) return warmOnPress(kBtn('view3d', 'Show this walk in 3D, inside the station', (e) => openStep(st, e.currentTarget as HTMLElement), kIcon('cube', 16), '3D view'), plan.key);
    if (st.type !== 'walk' && st.type !== 'change') return null;
    const sides = st.type === 'change' ? [railEnd(st.next, true), railEnd(st.prev, false)] : [railEnd(st.next, true), railEnd(st.from, false)];
    const station = sides.find((x) => x != null);
    return station ? layoutButton('view3d', station.key, station.name, station.ref, { st, boarding: station.boarding }) : null;
  });

  ctx.contribute('platform.views', ({ uic, edge, whole }) => {
    const key = Station3D.has(uic);
    if (!key) {
      const station = PLATFORMS.get(uic);
      if (station?.mode !== 'train' || !window.STATION_LAYOUT_IDS?.includes(uic)) return null;
      return layoutButton('pf-3d', 'rail-' + uic, station.name, edge.ref, undefined, whole ? undefined : edge.ll);
    }
    const visit = platformWalk(uic, edge.ref);
    if (visit && s3Plan(visit.st)?.key === key) {
      return warmOnPress(kBtn('pf-3d', 'Show this journey walk in 3D', (e) => { e.stopPropagation(); openStep(visit.st, e.currentTarget as HTMLElement); }, kIcon('cube', 16), '3D route'), key);
    }
    const view3d = Object.assign(warmOnPress(mk('button', 'pf-3d'), key), { type: 'button' });
    view3d.append(kIcon('cube', 16), '3D view');
    view3d.addEventListener('click', (e) => {
      e.stopPropagation();
      const to: { ll: LngLat; stop?: StationRouteStopRef; level?: number } = { ll: edge.ll };
      if (edge.ref) to.stop = { uic, ref: edge.ref };
      if (edge.level != null) to.level = edge.level;
      const near = !whole && userLngLat && distKm(userLngLat, edge.ll) < 0.8;
      sheet.s3Step = null;
      Station3D.open({ key, from: near ? { ll: userLngLat! } : undefined, to: whole ? undefined : to, prefs: SETTINGS.journey(), returnFocus: view3d, firstPerson: SETTINGS.prefs().firstPerson, explore: true });
    });
    return view3d;
  });

  ctx.contribute('position', (fix) => {
    if (fed.has(fix) || Date.now() - fix.t > FIX_FRESH_MS) return;
    fed.add(fix);
    (indoor.nav || Station3D).setUser({ ll: fix.ll, accuracy: fix.acc, heading: fix.course ?? undefined, at: fix.t });
  });

  const timers = new Set<ReturnType<typeof setTimeout>>();
  ctx.contribute('journey.planned', ({ req, steps }) => {
    const keys = new Set(steps.map((st) => s3Plan(st)?.key).filter((k): k is string => !!k));
    if (!keys.size) return;
    const t = setTimeout(() => { timers.delete(t); if (req === journey.req && !ctx.signal.aborted) keys.forEach((k) => Station3D.preload(k)); }, PRELOAD_MS);
    timers.add(t);
  });
  ctx.onDispose(() => { timers.forEach(clearTimeout); timers.clear(); });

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
  ctx.onDispose(() => Station3D.close());
}
