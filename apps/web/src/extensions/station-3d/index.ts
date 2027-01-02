import { PLATFORMS, platformKey } from '../../app/platforms.ts';
import { stopName, stopUic, walkEnds, type JourneyStep } from '../../app/journey-steps.ts';
import type { JourneyRide } from '../../engine-journey.ts';
import { Station3D, indoor } from '../../station3d.ts';
import { s3Plan, s3Prefs } from '../../app/station-walk.ts';
import { kBtn, kIcon, kSaid, kSeen } from '../../app/sheet.ts';
import { goToStep } from '../../app/pill.ts';
import { userLngLat } from '../../app/location.ts';
import { distKm } from '../../geo.ts';
import { routeWalk } from '../../app/routing.ts';
import { journey, sheet } from '../../app/state.ts';
import { SETTINGS } from '../../settings.ts';
import { switchRow, type ExtensionContext } from '../host.ts';
import type { Fix } from '../../gps-filter.ts';
import type { StationRouteStopRef } from '../../station-route.ts';
import { Mode } from '../../kante-api.ts';
const PRELOAD_MS = 2500,
  FIX_FRESH_MS = 60e3,
  fed = new WeakSet<Fix>();
type WalkStep = Extract<JourneyStep, { type: 'walk' | 'change' }>;
const walkRides = (st: WalkStep) => (st.type === 'change' ? [st.next, st.prev] : [st.next, st.from]);
const nearUser = (ll?: LngLat) => (ll && userLngLat && distKm(userLngLat, ll) < 0.8 ? userLngLat : null);
const open3d = (st: JourneyStep | null, opts: Omit<Parameters<typeof Station3D.open>[0], 'firstPerson'>) => (
  (sheet.s3Step = st), Station3D.open({ ...opts, firstPerson: SETTINGS.prefs().firstPerson })
);
function cubeBtn(
  cls: string,
  aria: string | null,
  key: string,
  onClick: (e: MouseEvent) => void,
  ...label: (string | Node)[]
): HTMLButtonElement {
  const button = kBtn(cls, aria, onClick, kIcon('cube', 16), ...label);
  const warm = (e: PointerEvent) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    button.removeEventListener('pointerdown', warm);
    Station3D.preload(key, false);
  };
  button.addEventListener('pointerdown', warm);
  return button;
}
const openStep = (st: JourneyStep, returnFocus: HTMLElement | null) =>
  ((plan) => plan && open3d(st, { ...plan, prefs: s3Prefs(st), returnFocus }))(s3Plan(st));
function railEnd(ride: JourneyRide | null | undefined, boarding: boolean) {
  if (!ride) return null;
  const call = boarding ? ride.from : ride.to,
    leg = boarding ? ride.legs[0] : ride.legs.at(-1),
    uic = stopUic(call);
  return (leg?.line?.mode !== Mode.RAIL && leg?.line?.mode !== Mode.RACK) || !window.STATION_LAYOUT_IDS?.includes(uic)
    ? null
    : { key: 'rail-' + uic, name: stopName(call), ref: call.quay?.label ?? '', boarding };
}
function platformWalk(uic: string, ref: string) {
  for (const st of [journey.steps[journey.step], ...journey.steps])
    if (st?.type === 'walk' || st?.type === 'change')
      for (const [i, ride] of walkRides(st).entries()) {
        const call = i === 0 ? ride?.from : ride?.to;
        if (call && stopUic(call) === uic && (!ref || platformKey(call.quay?.label ?? '') === platformKey(ref)))
          return { st, boarding: i === 0 };
      }
  return null;
}
function layoutButton(
  cls: string,
  key: string,
  name: string,
  ref: string,
  planned?: { st: WalkStep; boarding: boolean },
  edgeLL?: LngLat,
) {
  const match = () => planned || platformWalk(key.slice(5), ref),
    inJourney = !!match();
  return cubeBtn(
    cls,
    null,
    key,
    (e) => {
      e.stopPropagation();
      const visit = match(),
        start = nearUser(edgeLL);
      const journeyWalk = visit
        ? async () => ({
            walks: await Promise.all(
              (visit.st.lines || []).map(async (line, i) => {
                const known = visit.st.walks?.[i],
                  [from, to] = walkEnds(visit.st),
                  ends = [i ? { exact: true } : from, line === visit.st.lines!.at(-1) ? to : { exact: true }] as const;
                if (known && known.coords === line && !known.approx) return known;
                const routed = line.length >= 2 ? await routeWalk(line[0], line.at(-1)!, ends) : null;
                return routed?.net ? routed : { coords: line, approx: true };
              }),
            ),
            boarding: visit.boarding,
          })
        : start && edgeLL
          ? async () =>
              ((w) => ({ walks: w.net ? [w] : [], boarding: true }))(
                await routeWalk(start, edgeLL, [{ gps: true }, { exact: true, platform: true }]),
              )
          : undefined;
      open3d(visit?.st ?? null, {
        key,
        title: name,
        to: ref ? { stop: { uic: key.slice(5), ref } } : null,
        journeyWalk,
        returnFocus: e.currentTarget as HTMLElement,
      });
    },
    kSaid(inJourney ? 'Show the journey walk through ' : 'Show the 3D station layout of '),
    Object.assign(kSaid(name), { translate: false }),
    kSeen(inJourney ? '3D view' : '3D station layout'),
  );
}
export function activate(ctx: ExtensionContext): void {
  ctx.contribute('journey.stepViews', (st) => {
    const plan = s3Plan(st);
    if (plan)
      return cubeBtn(
        'view3d',
        'Show this walk in 3D, inside the station',
        plan.key,
        (e) => openStep(st, e.currentTarget as HTMLElement),
        '3D view',
      );
    if (st.type !== 'walk' && st.type !== 'change') return null;
    const station = walkRides(st)
      .map((r, i) => railEnd(r, i === 0))
      .find((x) => x != null);
    return station
      ? layoutButton('view3d', station.key, station.name, station.ref, { st, boarding: station.boarding })
      : null;
  });
  ctx.contribute('platform.views', ({ uic, edge, whole }) => {
    const key = Station3D.has(uic);
    if (!key) {
      const station = PLATFORMS.get(uic);
      return station?.mode === 'train' && window.STATION_LAYOUT_IDS?.includes(uic)
        ? layoutButton('pf-3d', 'rail-' + uic, station.name, edge.ref, undefined, whole ? undefined : edge.ll)
        : null;
    }
    const visit = platformWalk(uic, edge.ref);
    if (visit && s3Plan(visit.st)?.key === key)
      return cubeBtn(
        'pf-3d',
        'Show this journey walk in 3D',
        key,
        (e) => (e.stopPropagation(), openStep(visit.st, e.currentTarget as HTMLElement)),
        '3D route',
      );
    return cubeBtn(
      'pf-3d',
      null,
      key,
      (e) => {
        e.stopPropagation();
        const to: { ll: LngLat; stop?: StationRouteStopRef; number?: number } = {
          ll: edge.ll,
          ...(edge.ref ? { stop: { uic, ref: edge.ref } } : {}),
          ...(edge.level != null ? { number: edge.level } : {}),
        };
        const near = !whole && nearUser(edge.ll);
        open3d(null, {
          key,
          from: near ? { ll: near } : undefined,
          to: whole ? undefined : to,
          prefs: SETTINGS.journey(),
          returnFocus: e.currentTarget as HTMLElement,
          explore: true,
        });
      },
      '3D view',
    );
  });
  ctx.contribute('position', (fix) => {
    if (fed.has(fix) || Date.now() - fix.t > FIX_FRESH_MS) return;
    fed.add(fix);
    (indoor.nav || Station3D).setUser({ ll: fix.ll, accuracy: fix.acc, heading: fix.course ?? undefined, at: fix.t });
  });
  const timers = new Set<ReturnType<typeof setTimeout>>();
  ctx.contribute('journey.planned', ({ req, steps }) => {
    if (req !== journey.req) return;
    const keys = new Set(steps.map((st) => s3Plan(st)?.key).filter((k): k is string => !!k));
    if (!keys.size) return;
    const t = setTimeout(() => {
      timers.delete(t);
      if (req === journey.req && !ctx.signal.aborted) keys.forEach((k) => Station3D.preload(k));
    }, PRELOAD_MS);
    timers.add(t);
  });
  ctx.onDispose(
    Station3D.on('done', () => {
      const i = journey.steps.indexOf(sheet.s3Step!);
      Station3D.close();
      if (i >= 0 && i < journey.steps.length - 1) goToStep(i + 1);
    }),
  );
  ctx.contribute('settings.parts', {
    where: 'map',
    element: switchRow({
      setting: 'firstPerson',
      title: 'First-person walk-through',
      note: 'In the 3D station view, a button to walk the way at eye height.',
      icon: {
        path: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 1 0 0-5z',
        color: 'var(--navy)',
      },
    }),
  });
  ctx.onDispose(() => {
    timers.forEach(clearTimeout);
    timers.clear();
    Station3D.close();
  });
}
