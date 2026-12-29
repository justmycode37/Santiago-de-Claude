import * as maplibregl from 'maplibre-gl';
import { dropPadding, map } from './map.ts';
import { onFollowVehicle, vehAnswered, vehFocus, vehFocusNow, vehLine, vehShown } from './live-vehicles.ts';
import { MODE_NAME, h, kBadge, kBtn, setDetent, sheetDetent } from './sheet.ts';
import { queueSheet } from './sheet-content.ts';
import { jBody, jHandle, jHead, journeyEl } from './journey-map.ts';
import { goToStep, mapPadding, renderBar } from './pill.ts';
import { layoutTop } from './trip-ends.ts';
import { pauseFollowCam } from './follow-cam.ts';
import { developerMode } from '../dom.ts';
import { fmtDist } from '../util.ts';
import {
  fmtTime,
  icon,
  lineLabel,
  lineVars,
  liveMs,
  modeOf,
  planMs,
  stopName,
  type LineLike,
} from './journey-steps.ts';
import { vehMarkerShows } from './tracking.ts';
import { gpsOn, userLngLat } from './location.ts';
import { journey } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE, legNow, lineKey, nearestVehicle, tripPoint, type LineGroup } from '../live.ts';
import { LAYERS } from '../layers.ts';
import { focusOn } from '../announce.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs } from '../now.ts';
import { distKm } from '../geo.ts';
import { icon as lookIcon } from '../shell/icons.ts';
import { lookIs13 } from '../shell/look.ts';
import { PositionState, ll as apiLL, type StopCall, type Trip, type Vehicle } from '../kante-api.ts';

interface Followed {
  ride: JourneyRide | null;
  step: number;
  tripId: string;
  serviceDate: string;
  line: LineLike;
  headsign: string;
  seq?: number;
}
type Said = (string | { name: string })[];
const OURS = { vehicleFollow: true },
  cam = {
    first: true,
    nextAt: 0,
    vel: [0, 0] as LngLat,
    last: null as { ll: LngLat; t: number } | null,
    gesture: false,
    still: '',
  };
let cur: Followed | null = null,
  own: { key: string; trip: Trip | null; at: number; askedAt: number; busy: boolean; fail: string | null } | null =
    null;
let lineSess: { group: LineGroup<Vehicle>; like: LineLike; label: string } | null = null,
  lineTimer: ReturnType<typeof setInterval> | undefined;
let raf = 0,
  textAt = 0,
  legAt = 0,
  focusSent = '',
  startedAt = 0,
  shownText: Said = [],
  touchedAt = 0,
  placedAt = 0;
let cardEl: HTMLDivElement | null = null,
  placed: maplibregl.Marker | null = null;
const keyOf = (f: { tripId: string; serviceDate: string }) => `${f.tripId}|${f.serviceDate}`,
  llOf = (c: StopCall | undefined) => (c?.quay?.pos ? apiLL(c.quay.pos) : null);
const trackLayer = LAYERS.kind('track', { close: () => stopFollowing() }),
  lineLayer = LAYERS.kind('line', { close: () => closeLine() });
export const vehicleFollowing = () => !!cur,
  followsRide = (ride: JourneyRide) => !!cur && cur.ride === ride;
const lineName = (j: LineLike) =>
  (modeOf(j.category) === 'train' ? '' : `${MODE_NAME[modeOf(j.category)] || 'Bus'} `) + lineLabel(j);
const rideLeg = (s: JourneyRide, now = nowMs()) =>
  s.legs[
    legNow(
      s.legs.map((l, x) => liveMs(s.stops[s.seqIdx[x].get(l.from?.seq ?? -1)!], 'dep')),
      now,
    )
  ];
const rideLive = (f: Followed, key: string) => f.ride?.live[f.ride.legs.findIndex((l) => keyOf(l) === key)] ?? null;
const focusCard = (from: Parameters<typeof focusOn>[1]) =>
  focusOn(cardEl?.querySelector<HTMLElement>('.fc-text b'), from);
const asSigned = (text: string) => Object.assign(h('span', null, text), { translate: false });
function setSaid(e: HTMLElement, t: Said) {
  e.replaceChildren(...t.map((p) => (typeof p === 'string' ? p : asSigned(p.name))));
  t.every((p) => typeof p === 'string') ? (e.title = t.join('')) : e.removeAttribute('title');
  return e;
}
const cardPadding = (p = mapPadding()) =>
  cardEl && !cardEl.hidden && cardEl.offsetHeight
    ? { ...p, top: Math.max(p.top, cardEl.offsetTop + cardEl.offsetHeight + 24) }
    : p;
const aimAt = (p = cardPadding()) => ({
  offset: [(p.left - p.right) / 2, (p.top - p.bottom) / 2] as [number, number],
  padding: { top: 0, bottom: 0, left: 0, right: 0 },
});
const fitPts = (pts: LngLat[], maxZoom: number) =>
  map.fitBounds(
    pts.reduce((bb, p) => bb.extend(p), new maplibregl.LngLatBounds(pts[0], pts[0])),
    { padding: cardPadding(), absolutePadding: true, maxZoom, duration: 800 },
    OURS,
  );
function setFollow(next: Followed | null, full = true) {
  if (full) cancelAnimationFrame(raf);
  [cur, own, focusSent, shownText] = [next, null, '', []];
  if (full) showPlaced(null, 0);
  vehFocus(next ? keyOf(next) : null);
  renderCard();
  if (full && journey.conn) [queueSheet, renderBar].forEach((fn) => fn());
  if (full) raf = next ? requestAnimationFrame(frame) : 0;
}
function followTrip(t: Omit<Followed, 'ride' | 'step'> & { ride?: JourneyRide | null; step?: number }) {
  pauseFollowCam();
  if (!t.ride) trackLayer.open();
  [startedAt, textAt] = [performance.now(), 0];
  Object.assign(cam, { first: true, nextAt: 0, vel: [0, 0], last: null, still: '', gesture: false });
  setFollow({ ...t, ride: t.ride || null, step: t.step ?? -1 });
  focusCard([cardEl, document.querySelector('.pf-pop'), document.getElementById('journey')]);
}
export function toggleRide(i: number) {
  const st = journey.steps[i];
  if (st?.type !== 'ride') return;
  if (followsRide(st.s)) return stopFollowing();
  const { tripId, serviceDate } = rideLeg(st.s);
  goToStep(i, false, true);
  followTrip({ tripId, serviceDate, line: st.s.line, headsign: st.s.headsign, ride: st.s, step: i });
  if (window.innerWidth < 700 && sheetDetent !== 'low') setDetent('low');
}
export function stopFollowing() {
  trackLayer.closed();
  if (!cur) return;
  const had = !!cardEl?.contains(document.activeElement),
    step = cur.step;
  setFollow(null);
  if (!had || lineSess) return void (had && focusCard(cardEl));
  if (step >= 0 && journey.conn) {
    const target = () =>
      ((sheetDetent !== 'low' || window.innerWidth >= 700) &&
        jBody.querySelector<HTMLElement>(`[data-follow-step="${step}"]`)) ||
      jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') ||
      jHandle;
    focusOn(target(), [cardEl, journeyEl]);
    requestAnimationFrame(
      () =>
        !cur &&
        !lineSess &&
        journey.conn &&
        (!document.activeElement || document.activeElement === document.body) &&
        focusOn(target(), journeyEl),
    );
  } else if (LAYERS.top() !== 'popup' || !document.querySelector('.pf-pop.pf-under'))
    ((b) => focusOn(b, [cardEl, b]))(
      document.querySelector<HTMLElement>(
        '.pf-pop:not(.pf-under) .pf-row, .pf-pop:not(.pf-under) .pf-name b, #menuBtn',
      ),
    );
}
export function showLine(g: LineGroup<Vehicle>, box: KanteBbox) {
  stopFollowing();
  lineLayer.open();
  const like = KANTE_LIVE.journeyLike(g.line, g.headsigns[0]);
  lineSess = { group: g, like, label: lineName(like) };
  vehLine({ key: g.key, match: (l) => lineKey(l) === g.key, box });
  renderCard();
  focusCard([cardEl, document.getElementById('results')]);
  if (g.vehicles.length)
    fitPts(
      g.vehicles.map((v) => apiLL(v.point || v.from)),
      15.5,
    );
  clearInterval(lineTimer);
  lineTimer = setInterval(
    () =>
      lineSess &&
      !cur &&
      cardEl &&
      performance.now() - touchedAt > 2500 &&
      !cardEl.contains(document.activeElement) &&
      renderCard(),
    3000,
  );
}
export function closeLine() {
  lineLayer.closed();
  if (!lineSess) return;
  lineSess = null;
  clearInterval(lineTimer);
  for (const fn of [stopFollowing, () => vehLine(null), renderCard, dropPadding]) fn();
}
const followVehicle = (v: {
  tripId: string;
  serviceDate: string;
  line?: Parameters<typeof KANTE_LIVE.journeyLike>[0];
  headsign?: string;
  seq?: number;
}) =>
  followTrip({
    tripId: v.tripId,
    serviceDate: v.serviceDate,
    line: KANTE_LIVE.journeyLike(v.line, v.headsign),
    headsign: v.headsign || '',
    seq: v.seq,
  });
export const followDeparture = (d: {
  tripId: string;
  serviceDate: string;
  seq: number;
  line?: Parameters<typeof KANTE_LIVE.journeyLike>[0];
  headsign?: string;
}) => [closeLine, () => followVehicle(d)].forEach((fn) => fn());
function renderCard() {
  if (!cardEl) {
    document.body.append((cardEl = Object.assign(h('div', 'kj follow-card'), { hidden: true })));
    for (const [k, v] of [
      ['role', 'region'],
      ['aria-label', 'Following a vehicle'],
    ])
      cardEl.setAttribute(k, v);
    cardEl.addEventListener('pointerdown', () => {
      touchedAt = performance.now();
    });
  }
  if (cur) {
    const st = setSaid(h('small'), shownText.length ? shownText : ['Looking for it…']);
    st.setAttribute('role', 'status');
    const stop = `Stop following ${lineName(cur.line)}`,
      text = h('div', 'fc-text', h('b', null, 'to ', asSigned(cur.headsign)), st);
    cardEl.replaceChildren(
      ...(lookIs13()
        ? [kBtn('fc-back', stop, stopFollowing, lookIcon('back', 22)), kBadge(cur.line, 'lg'), text]
        : [kBadge(cur.line, 'lg'), text, kBtn('pill-btn small', stop, stopFollowing, 'End')]),
    );
  } else if (lineSess) {
    const vs = vehAnswered() ? [...vehShown()] : lineSess.group.vehicles,
      you = gpsOn() && !!userLngLat && map.getBounds().contains(userLngLat);
    const at = you ? userLngLat! : map.getCenter().toArray(),
      pick = nearestVehicle(vs, at, you),
      near = (v: Vehicle) => distKm(at, apiLL(v.point || v.from));
    cardEl.replaceChildren(
      h(
        'div',
        'fc-top',
        kBadge(lineSess.like, 'lg'),
        h(
          'div',
          'fc-text',
          h('b', null, lineSess.label),
          h(
            'small',
            null,
            vs.length
              ? `${vs.length} on the way nearby · tap one on the map, or here`
              : 'None on the way nearby right now',
          ),
        ),
        kBtn('pill-btn small', `Close ${lineSess.label}`, closeLine, 'Close'),
      ),
      ...(pick
        ? [
            kBtn(
              'pill-btn small fc-nearest',
              null,
              () => followVehicle(pick.v),
              pick.coming
                ? 'Follow the nearest coming your way'
                : you
                  ? 'Follow the nearest'
                  : 'Follow the nearest to the map centre',
            ),
          ]
        : []),
      ...[...vs]
        .sort((a, b) => near(a) - near(b))
        .slice(0, 3)
        .map((v) =>
          kBtn(
            'fc-row',
            null,
            () => followVehicle(v),
            h('span', 'sr-only', `Follow ${lineSess!.label} `),
            h('span', 'fc-row-to', 'to ', asSigned(v.headsign)),
            h('small', null, 'Next stop: ', asSigned(v.nextStop), ` · ${fmtDist(near(v) * 1000)}`),
          ),
        ),
    );
  }
  Object.assign(cardEl, { hidden: !cur && !lineSess }).classList.toggle('line', !cur && !!lineSess);
  if (
    document.body.classList.contains('vehicle-following') !== !!cur &&
    (document.body.classList.toggle('vehicle-following', !!cur) || true)
  )
    layoutTop();
}
function setText(text: Said) {
  if (JSON.stringify(text) === JSON.stringify(shownText)) return;
  const small = cur ? cardEl?.querySelector<HTMLElement>('.fc-text small') : null;
  if ((shownText = text) && small) setSaid(small, text);
}
function frame() {
  raf = requestAnimationFrame(frame);
  if (!cur || document.hidden) return;
  if (cur.ride && !journey.conn?.parts.includes(cur.ride)) return stopFollowing();
  const now = nowMs(),
    t = performance.now(),
    dev = developerMode();
  if (cur.ride && t - legAt > 1000 && ((legAt = t) || true)) {
    const leg = rideLeg(cur.ride, now),
      first = leg === cur.ride.legs[0];
    if (keyOf(leg) !== keyOf(cur))
      setFollow(
        {
          ...cur,
          tripId: leg.tripId,
          serviceDate: leg.serviceDate,
          line: first ? cur.ride.line : KANTE_LIVE.journeyLike(leg.line, leg.headsign),
          headsign: first ? cur.ride.headsign : leg.headsign,
        },
        false,
      );
  }
  const s = vehFocusNow(),
    text = t - textAt > 1000 && ((textAt = t) || true);
  if (s && t - s.at < 1000) {
    showPlaced(null, t);
    follow(s.ll, t);
    const how = s.old ? 'Live updates paused' : KANTE_LIVE.liveText(s.v.info, { basis: s.v.basis }, dev).text;
    return void (
      text &&
      setText(
        s.old && dev
          ? [`Not updated for ${Math.max(1, Math.round(s.old / 60000))} min: the live data is not coming through`]
          : [...(how ? [how, ' · '] : []), 'Next stop: ', { name: s.v.nextStop }],
      )
    );
  }
  if (t - startedAt < 1500) return void (text && setText(['Looking for it…']));
  const w = elsewhere(now),
    sendAt = w.at ? w.at.map((x) => x.toFixed(3)).join() : '',
    fitK = w.fit?.map((p) => p.join()).join() || '';
  if (sendAt !== focusSent && ((focusSent = sendAt) || true)) vehFocus(keyOf(cur), w.at);
  showPlaced(w.ll || null, t);
  if (w.ll) follow(w.ll, t);
  else if (fitK && !cam.gesture && cam.still !== fitK) ([cam.still, cam.last] = [fitK, null]) && fitPts(w.fit!, 16);
  if (text) setText(w.text);
  ask(now);
}
function showPlaced(p: LngLat | null, t: number) {
  if (!p || !cur || (cur.ride && vehMarkerShows(cur.ride))) return void placed?.remove();
  const el = (placed ??= new maplibregl.Marker({
    element: Object.assign(document.createElement('div'), { className: 'route-veh dim follow-placed' }),
  })).getElement();
  const j = cur.line,
    key = [lineLabel(j), j.category, j.operator, j.to].join('|');
  if (el.dataset.key !== key && (el.dataset.key = key)) {
    el.setAttribute('aria-hidden', 'true');
    lineVars(Object.assign(el, { innerHTML: icon(modeOf(j.category)) }), j).append(lineLabel(j));
  }
  if (!placed._map || t - placedAt >= 100) ((placedAt = t) || true) && !placed.setLngLat(p)._map && placed.addTo(map);
}
function elsewhere(now: number): { ll?: LngLat | null; fit?: LngLat[]; at?: LngLat | null; text: Said } {
  const f = cur!,
    key = keyOf(f),
    rl = rideLive(f, key),
    dev = developerMode(),
    pts = (...a: (LngLat | null)[]) => a.filter((x): x is LngLat => !!x);
  const ans =
    own?.key === key && own.trip && (!rl?.trip || own.at > rl.at)
      ? { trip: own.trip, at: own.at }
      : rl?.trip
        ? { trip: rl.trip, at: rl.at }
        : null;
  const board =
    f.ride && keyOf(f.ride.legs[0]) === key
      ? f.ride.from
      : f.seq != null && ans
        ? ans.trip.calls.find((c) => c.seq === f.seq) || null
        : null;
  const boardLL = llOf(board || undefined),
    atBoard: Said = board ? ['; at ', { name: stopName(board) }, ` ${fmtTime(liveMs(board, 'dep'))}`] : [];
  const atStop = (text: Said, fit = pts(boardLL)) => ({ fit, text });
  if (!ans) {
    const fail = own?.key === key ? own.fail : null,
      why =
        !KANTE.base || fail === 'off'
          ? dev
            ? 'Live data is switched off for this page'
            : 'Live updates unavailable'
          : fail === 'down'
            ? 'The live data isn’t answering'
            : fail === 'refused'
              ? 'No live data for this trip'
              : '';
    const plan = why && board ? planMs(board, 'dep') : null;
    return !why
      ? { text: ['Looking for it…'] }
      : atStop(
          board && plan
            ? [why, '; leaves ', { name: stopName(board) }, ` at ${fmtTime(plan)} by the timetable`]
            : [why],
        );
  }
  const tr = ans.trip,
    pos = tr.position,
    age = now - ans.at;
  if (tr.cancelled) return atStop(['Cancelled today']);
  if (pos && age >= 120000)
    return atStop([
      dev ? `No live position: the last answer is ${Math.round(age / 60000)} min old` : 'Live updates paused',
      ...atBoard,
    ]);
  if (pos?.state === PositionState.BEFORE_START) {
    const first = tr.calls[0],
      dep = first ? KANTE_LIVE.liveDep(first) : null,
      here = !!board && first?.quay?.stationName === stopName(board);
    const start: Said = first?.quay
      ? ['Not on its way yet: starts from ', { name: first.quay.stationName }]
      : ['Not on its way yet: starts from its first stop'];
    return {
      fit: pts(llOf(first), boardLL),
      at: llOf(first),
      text: [...start, ...(dep ? [` at ${fmtTime(dep * 1000)}`] : []), ...(here ? [] : atBoard)],
    };
  }
  if (pos?.state === PositionState.ENDED) return atStop(['This trip has ended'], pts(llOf(tr.calls.at(-1))));
  const p = pos ? KANTE_LIVE.advance(pos, tr.calls, engineNow()) : null,
    here = p && tripPoint(tr, p);
  const how = here && KANTE_LIVE.liveText(KANTE_LIVE.liveInfoOf(tr), { basis: p!.basis }, dev);
  return here && how
    ? {
        ll: here,
        at: tripPoint(tr, pos!),
        text: [
          dev ? `${how.text} · placed by its times, not seen on the live map` : how.text || 'Approximate position',
        ],
      }
    : atStop(['No position for it in the live data', ...atBoard]);
}
function ask(now: number) {
  const f = cur!,
    key = keyOf(f),
    rl = rideLive(f, key);
  if (!KANTE.base || (rl?.trip && now - rl.at < 30000) || (own?.key === key && (own.busy || now - own.askedAt < 30000)))
    return;
  const req = (own = {
    key,
    trip: own?.key === key ? own.trip : null,
    at: own?.key === key ? own.at : 0,
    askedAt: now,
    busy: true,
    fail: null as string | null,
  });
  const client = f.ride && !journey.options?.request?.publicTrip ? KANTE.cached : KANTE;
  (req.trip ? client.liveTrip : client.trip)(f.tripId, f.serviceDate).then(
    (tr) => own === req && Object.assign(req, { trip: tr, at: nowMs(), busy: false, fail: null }),
    (e) => own === req && Object.assign(req, { busy: false, fail: KANTE.failure(e) || 'down' }),
  );
}
function follow(p: LngLat, t: number) {
  if (cam.still) [cam.still, cam.first] = ['', true];
  const dt = cam.last && t > cam.last.t ? t - cam.last.t : 0,
    a = Math.min(1, dt / 250);
  if (dt)
    cam.vel =
      distKm(cam.last!.ll, p) > 0.3
        ? [0, 0]
        : ([0, 1].map((i) => cam.vel[i] + ((p[i] - cam.last!.ll[i]) / dt - cam.vel[i]) * a) as LngLat);
  cam.last = { ll: p, t };
  if (cam.gesture || (!cam.first && t < cam.nextAt)) return;
  const first = cam.first,
    aim = aimAt(),
    el = map.getContainer(),
    ahead: LngLat = [p[0] + cam.vel[0] * 520, p[1] + cam.vel[1] * 520],
    q = map.project(ahead);
  [cam.first, cam.nextAt] = [false, t + (first ? 950 : 300)];
  if (first || Math.hypot(el.clientWidth / 2 + aim.offset[0] - q.x, el.clientHeight / 2 + aim.offset[1] - q.y) >= 0.75)
    map.easeTo(
      first
        ? { center: p, zoom: Math.max(map.getZoom(), 16), ...aim, duration: 900 }
        : { center: ahead, ...aim, duration: 520, easing: (k) => k },
      OURS,
    );
}
export function start() {
  onFollowVehicle(followVehicle);
  let resizedAt = -1;
  const wait = (e: { originalEvent?: Event }) => cur && e.originalEvent && (cam.gesture = true),
    multi = (e: Event) => 'touches' in e && (e as TouchEvent).touches.length > 1;
  for (const [ev, fn] of [
    [
      'dragstart',
      (e: { originalEvent?: Event }) =>
        cur && e.originalEvent && (multi(e.originalEvent) ? (cam.gesture = true) : stopFollowing()),
    ],
    ['zoomstart', wait],
    ['pitchstart', wait],
    [
      'rotatestart',
      (e: { originalEvent?: Event }) => cur && e.originalEvent && (lookIs13() ? wait(e) : stopFollowing()),
    ],
    ['moveend', () => cam.gesture && ([cam.gesture, cam.nextAt] = [false, 0])],
    ['resize', () => (resizedAt = performance.now())],
    [
      'movestart',
      (e: { originalEvent?: Event; vehicleFollow?: boolean }) =>
        cur &&
        !e.originalEvent &&
        !e.vehicleFollow &&
        ((at) => setTimeout(() => resizedAt < at && stopFollowing(), 0))(performance.now()),
    ],
  ] as const)
    map.on(ev as never, fn as never);
  document.addEventListener(
    'visibilitychange',
    () => !document.hidden && cur && ([cam.nextAt, cam.last, startedAt] = [0, null, performance.now()]),
  );
}
