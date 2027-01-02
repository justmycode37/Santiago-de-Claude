import { Mark } from '../map-engine/marks.ts';
import { FOLLOWS, dropRoom, map } from './map.ts';
import { onFollowVehicle, vehAnswered, vehFocus, vehFocusNow, vehLine, vehShown } from './live-vehicles.ts';
import { MODE_NAME, h, kBadge, kBtn, setDetent, sheetDetent } from './sheet.ts';
import { queueSheet } from './sheet-content.ts';
import { jBody, jHandle, jHead, journeyEl } from './journey-map.ts';
import { allOf, coverMap } from './map-cover.ts';
import { goToStep, renderBar } from './pill.ts';
import { layoutTop } from './trip-ends.ts';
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
import { journey, placeView } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE, legNow, lineKey, nearestVehicle, tripPoint, type LineGroup } from '../live.ts';
import { LAYERS } from '../layers.ts';
import { focusOn } from '../announce.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs } from '../now.ts';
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
  /** It was chosen on the map, not in a list. */
  onMap?: boolean;
}
type Said = (string | { name: string })[];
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
  placed: Mark | null = null;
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
      s.legs.map((l) => liveMs(l.from, 'dep')),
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
const latLon = ([lon, lat]: LngLat): [number, number] => [lat, lon];
function setFollow(next: Followed | null, full = true) {
  if (full) cancelAnimationFrame(raf);
  [cur, own, focusSent, shownText] = [next, null, '', []];
  if (full) showPlaced(null, 0);
  vehFocus(next ? keyOf(next) : null);
  renderCard();
  // (the map draws it, and so goes along with it by itself; for while it does not: `frame`)
  if (next) map.goAlong({ follow: { who: 'vehicle', id: keyOf(next), near: full && !next.onMap } });
  if (full && journey.conn) [queueSheet, renderBar].forEach((fn) => fn());
  if (full) raf = next ? requestAnimationFrame(frame) : 0;
}
function followTrip(t: Omit<Followed, 'ride' | 'step'> & { ride?: JourneyRide | null; step?: number }) {
  if (!t.ride) trackLayer.open();
  [startedAt, textAt] = [performance.now(), 0];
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
  if (map.follows === FOLLOWS.vehicle || !map.follows) map.goAlong({ follow: { who: 'nobody' } });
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
    map.show(
      g.vehicles.map((v) => apiLL(v.point || v.from)),
      allOf(15.5),
      800,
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
  for (const fn of [stopFollowing, () => vehLine(null), renderCard, dropRoom]) fn();
}
const followVehicle = (v: {
  tripId: string;
  serviceDate: string;
  line?: Parameters<typeof KANTE_LIVE.journeyLike>[0];
  headsign?: string;
  seq?: number;
  onMap?: boolean;
}) =>
  followTrip({
    tripId: v.tripId,
    serviceDate: v.serviceDate,
    line: KANTE_LIVE.journeyLike(v.line, v.headsign),
    headsign: v.headsign || '',
    seq: v.seq,
    onMap: v.onMap,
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
      you = gpsOn() && !!userLngLat && map.sees(userLngLat);
    const at = you ? userLngLat! : map.center,
      pick = nearestVehicle(vs, at, you);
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
      ...(pick?.near ?? []).map(({ v, metres }) =>
        kBtn(
          'fc-row',
          null,
          () => followVehicle(v),
          h('span', 'sr-only', `Follow ${lineSess!.label} `),
          h('span', 'fc-row-to', 'to ', asSigned(v.headsign)),
          h('small', null, 'Next stop: ', asSigned(v.nextStop), ` · ${fmtDist(metres)}`),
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
  placeView.follow = cardEl.hidden ? 0 : cardEl.offsetTop + cardEl.offsetHeight;
  if (cur) coverMap();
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
    sendAt = w.at ? w.at.map((x) => x.toFixed(3)).join() : '';
  if (sendAt !== focusSent && ((focusSent = sendAt) || true)) vehFocus(keyOf(cur), w.at);
  showPlaced(w.ll || null, t);
  const near = w.ll || w.stop;
  map.goAlong({ at: near ? latLon(near) : null });
  if (text) setText(w.text);
  ask(now);
}
function showPlaced(p: LngLat | null, t: number) {
  if (!p || !cur || (cur.ride && vehMarkerShows(cur.ride))) return void placed?.remove();
  const el = (placed ??= new Mark(
    Object.assign(document.createElement('div'), { className: 'route-veh dim follow-placed' }),
  )).element;
  const j = cur.line,
    key = [lineLabel(j), j.category, j.operator, j.to].join('|');
  if (el.dataset.key !== key && (el.dataset.key = key)) {
    el.setAttribute('aria-hidden', 'true');
    lineVars(Object.assign(el, { innerHTML: icon(modeOf(j.category)) }), j).append(lineLabel(j));
  }
  if (!placed.isOn || t - placedAt >= 100) ((placedAt = t) || true) && placed.show(map, p);
}
/** `ll`: where it is. `stop`: the stop that the map shows meanwhile. */
function elsewhere(now: number): { ll?: LngLat | null; stop?: LngLat | null; at?: LngLat | null; text: Said } {
  const f = cur!,
    key = keyOf(f),
    rl = rideLive(f, key),
    dev = developerMode();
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
  const atStop = (text: Said, stop = boardLL) => ({ stop, text });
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
      stop: llOf(first) ?? boardLL,
      at: llOf(first),
      text: [...start, ...(dep ? [` at ${fmtTime(dep * 1000)}`] : []), ...(here ? [] : atBoard)],
    };
  }
  if (pos?.state === PositionState.ENDED) return atStop(['This trip has ended'], llOf(tr.calls.at(-1)));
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
  (req.trip ? KANTE.liveTrip : KANTE.trip)(f.tripId, f.serviceDate).then(
    (tr) => own === req && Object.assign(req, { trip: tr, at: nowMs(), busy: false, fail: null }),
    (e) => own === req && Object.assign(req, { busy: false, fail: KANTE.failure(e) || 'down' }),
  );
}
export function start() {
  onFollowVehicle((v) => followVehicle({ ...v, onMap: true }));
  // (a hand, or something else that moves the map, has ended it)
  map.hear('follows', (who) => cur && who !== FOLLOWS.vehicle && stopFollowing());
  document.addEventListener('visibilitychange', () => !document.hidden && cur && (startedAt = performance.now()));
}
