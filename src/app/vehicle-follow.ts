import * as maplibregl from 'maplibre-gl';
import { dropPadding, map } from './map.ts';
import { onFollowVehicle, vehAnswered, vehFocus, vehFocusNow, vehLine, vehShown, type LiveVehicle } from './live-vehicles.ts';
import { MODE_NAME, h, kBadge, kBtn, setDetent, sheetDetent } from './sheet.ts';
import { queueSheet } from './sheet-content.ts';
import { jBody, jHandle, jHead, journeyEl } from './journey-map.ts';
import { goToStep, mapPadding, renderBar } from './pill.ts';
import { layoutTop } from './trip-ends.ts';
import { pauseFollowCam } from './follow-cam.ts';
import { developerMode } from '../dom.ts';
import { fmtDist } from '../util.ts';
import { fmtTime, icon, lineLabel, lineVars, liveMs, modeOf, planMs, stopName, type LineLike } from './journey-steps.ts';
import { vehMarkerShows } from './tracking.ts';
import { gpsOn, userLngLat } from './location.ts';
import { journey } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { legNow, lineKey, nearestVehicle, tripPoint, type LineGroup } from '../vehicle-pick.ts';
import { LAYERS } from '../layers.ts';
import { focusOn } from '../announce.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs } from '../now.ts';
import { distKm } from '../geo.ts';
import { PositionState, ll as apiLL, type StopCall, type Trip, type Vehicle } from '../kante-api.ts';

const OURS = { vehicleFollow: true };
interface Followed { ride: JourneyRide | null; step: number; tripId: string; serviceDate: string; line: LineLike; headsign: string; seq?: number }

let cur: Followed | null = null;
let own: { key: string; trip: Trip | null; at: number; askedAt: number; busy: boolean; fail: string | null } | null = null;
let lineSess: { group: LineGroup<Vehicle>; label: string } | null = null;
let raf = 0, textAt = 0, legAt = 0, focusSent = '', startedAt = 0, shownText = '', touchedAt = 0;
let cardEl: HTMLDivElement | null = null, placed: maplibregl.Marker | null = null, placedAt = 0;
let lineTimer: ReturnType<typeof setInterval> | undefined;
const cam = { first: true, nextAt: 0, vel: [0, 0] as LngLat, last: null as { ll: LngLat; t: number } | null, gesture: false, still: '' };

const keyOf = (f: { tripId: string; serviceDate: string }) => f.tripId + '|' + f.serviceDate;
const llOf = (c: StopCall | undefined): LngLat | null => (c?.quay?.pos ? apiLL(c.quay.pos) : null);
const trackLayer = LAYERS.kind('track', { close: () => stopFollowing() });
const lineLayer = LAYERS.kind('line', { close: () => closeLine() });
export const vehicleFollowing = () => !!cur;
export const followsRide = (ride: JourneyRide) => !!cur && cur.ride === ride;

const lineName = (j: LineLike) => { const m = modeOf(j.category), l = lineLabel(j); return m === 'train' ? l : `${MODE_NAME[m] || 'Bus'} ${l}`; };
const rideLeg = (s: JourneyRide, now = nowMs()) => s.legs[legNow(s.legs.map((l, x) => { const k = s.seqIdx[x].get(l.from?.seq ?? -1); return k == null ? null : liveMs(s.stops[k], 'dep'); }), now)];
const rideLive = (f: Followed, key: string) => { const n = f.ride ? f.ride.legs.findIndex((l) => keyOf(l) === key) : -1; return n >= 0 ? f.ride!.live[n] : null; };
const changed = () => { if (journey.conn) { queueSheet(); renderBar(); } };
const focusCard = (from: Parameters<typeof focusOn>[1]) => focusOn(cardEl?.querySelector<HTMLElement>('.fc-text b'), from);

function followTrip(t: Omit<Followed, 'ride' | 'step'> & { ride?: JourneyRide | null; step?: number }) {
  pauseFollowCam();
  if (!t.ride) trackLayer.open();
  cur = { ride: t.ride || null, step: t.step ?? -1, tripId: t.tripId, serviceDate: t.serviceDate, line: t.line, headsign: t.headsign, seq: t.seq };
  own = null; shownText = ''; focusSent = ''; startedAt = performance.now(); textAt = 0;
  Object.assign(cam, { first: true, nextAt: 0, vel: [0, 0], last: null, still: '', gesture: false });
  showPlaced(null, 0); vehFocus(keyOf(cur)); renderCard();
  focusCard([cardEl, document.querySelector('.pf-pop'), document.getElementById('journey')]);
  changed(); cancelAnimationFrame(raf); raf = requestAnimationFrame(frame);
}

export function toggleRide(i: number) {
  const st = journey.steps[i];
  if (!st || st.type !== 'ride') return;
  if (followsRide(st.s)) { stopFollowing(); return; }
  const leg = rideLeg(st.s);
  goToStep(i, false, true);
  followTrip({ tripId: leg.tripId, serviceDate: leg.serviceDate, line: st.s.line, headsign: st.s.headsign, ride: st.s, step: i });
  if (window.innerWidth < 700 && sheetDetent !== 'low') setDetent('low');
}

export function stopFollowing() {
  trackLayer.closed();
  if (!cur) return;
  const had = !!cardEl?.contains(document.activeElement), step = cur.step;
  cur = null; own = null; focusSent = '';
  vehFocus(null); cancelAnimationFrame(raf); raf = 0;
  showPlaced(null, 0); renderCard(); changed();
  if (!had) return;
  if (lineSess) { focusCard(cardEl); return; }
  if (step >= 0 && journey.conn) {
    const head = () => jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') || jHandle;
    const target = () => (sheetDetent === 'low' && window.innerWidth < 700 ? head() : jBody.querySelector<HTMLElement>(`[data-follow-step="${step}"]`) || head());
    focusOn(target(), [cardEl, journeyEl]);
    requestAnimationFrame(() => { if (!cur && !lineSess && journey.conn && (!document.activeElement || document.activeElement === document.body)) focusOn(target(), journeyEl); });
    return;
  }
  if (LAYERS.top() === 'popup' && document.querySelector('.pf-pop.pf-under')) return;
  const back = document.querySelector<HTMLElement>('.pf-pop:not(.pf-under) .pf-row, .pf-pop:not(.pf-under) .pf-name b, #menuBtn');
  focusOn(back, [cardEl, back]);
}

function fitPts(pts: LngLat[], maxZoom: number) {
  const b = pts.reduce((bb, p) => bb.extend(p), new maplibregl.LngLatBounds(pts[0], pts[0]));
  map.fitBounds(b, { padding: cardPadding(), absolutePadding: true, maxZoom, duration: 800 }, OURS);
}

export function showLine(g: LineGroup<Vehicle>, box: KanteBbox) {
  stopFollowing(); lineLayer.open();
  lineSess = { group: g, label: lineName(KANTE_LIVE.journeyLike(g.line, g.headsigns[0])) };
  vehLine({ key: g.key, match: (l) => lineKey(l) === g.key, box });
  renderCard(); focusCard([cardEl, document.getElementById('results')]);
  const pts = g.vehicles.map((v) => apiLL(v.point || v.from));
  if (pts.length) fitPts(pts, 15.5);
  clearInterval(lineTimer);
  lineTimer = setInterval(() => { if (lineSess && !cur && cardEl && performance.now() - touchedAt > 2500 && !cardEl.contains(document.activeElement)) renderCard(); }, 3000);
}
export function closeLine() {
  lineLayer.closed();
  if (!lineSess) return;
  lineSess = null; clearInterval(lineTimer); stopFollowing(); vehLine(null); renderCard(); dropPadding();
}
export function followDeparture(d: { tripId: string; serviceDate: string; seq: number; line?: Parameters<typeof KANTE_LIVE.journeyLike>[0]; headsign?: string }) {
  closeLine();
  followTrip({ tripId: d.tripId, serviceDate: d.serviceDate, line: KANTE_LIVE.journeyLike(d.line, d.headsign), headsign: d.headsign || '', seq: d.seq });
}
const followVehicle = (v: Vehicle) => followTrip({ tripId: v.tripId, serviceDate: v.serviceDate, line: KANTE_LIVE.journeyLike(v.line, v.headsign), headsign: v.headsign });

const asSigned = (text: string) => { const s = h('span', null, text); s.translate = false; return s; };
function renderCard() {
  if (!cardEl) {
    cardEl = h('div', 'kj follow-card');
    cardEl.setAttribute('role', 'region'); cardEl.setAttribute('aria-label', 'Following a vehicle');
    cardEl.addEventListener('pointerdown', () => { touchedAt = performance.now(); });
    cardEl.hidden = true; document.body.append(cardEl);
  }
  if (cur) {
    const st = h('small', null, shownText || 'Looking for it…');
    st.setAttribute('role', 'status'); st.title = st.textContent!;
    cardEl.replaceChildren(kBadge(cur.line, 'lg'), h('div', 'fc-text', h('b', null, 'to ', asSigned(cur.headsign)), st),
      kBtn('pill-btn small', `Stop following ${lineName(cur.line)}`, stopFollowing, 'End'));
  } else if (lineSess) {
    const vs = vehAnswered() ? [...vehShown()] : lineSess.group.vehicles;
    const you = gpsOn() && !!userLngLat && map.getBounds().contains(userLngLat), at = you ? userLngLat! : map.getCenter().toArray();
    const pick = nearestVehicle(vs, at, you), near = (v: Vehicle) => distKm(at, apiLL(v.point || v.from));
    const rows = [...vs].sort((a, b) => near(a) - near(b)).slice(0, 3).map((v) =>
      kBtn('fc-row', `Follow ${lineSess!.label} to ${v.headsign}`, () => followVehicle(v),
        h('span', 'fc-row-to', 'to ', asSigned(v.headsign)), h('small', null, 'Next stop: ', asSigned(v.nextStop), ` · ${fmtDist(near(v) * 1000)}`)));
    cardEl.replaceChildren(
      h('div', 'fc-top', kBadge(KANTE_LIVE.journeyLike(lineSess.group.line, lineSess.group.headsigns[0]), 'lg'),
        h('div', 'fc-text', h('b', null, lineSess.label), h('small', null, vs.length ? `${vs.length} on the way nearby · tap one on the map, or here` : 'None on the way nearby right now')),
        kBtn('pill-btn small', `Close ${lineSess.label}`, closeLine, 'Close')),
      ...(pick ? [kBtn('pill-btn small fc-nearest', null, () => followVehicle(pick.v),
        pick.coming ? 'Follow the nearest coming your way' : you ? 'Follow the nearest' : 'Follow the nearest to the map centre')] : []),
      ...rows);
  }
  cardEl.hidden = !cur && !lineSess;
  cardEl.classList.toggle('line', !cur && !!lineSess);
  if (!!cur !== document.body.classList.contains('vehicle-following')) { document.body.classList.toggle('vehicle-following', !!cur); layoutTop(); }
}

function setText(text: string) {
  if (text === shownText) return;
  shownText = text;
  const small = cardEl?.querySelector<HTMLElement>('.fc-text small');
  if (small && cur) { small.textContent = text; small.title = text; }
}
function cardPadding() {
  const p = mapPadding();
  if (cardEl && !cardEl.hidden && cardEl.offsetHeight) p.top = Math.max(p.top, cardEl.offsetTop + cardEl.offsetHeight + 24);
  return p;
}
function aimAt() {
  const p = cardPadding();
  return { offset: [(p.left - p.right) / 2, (p.top - p.bottom) / 2] as [number, number], padding: { top: 0, bottom: 0, left: 0, right: 0 } };
}

function frame() {
  raf = requestAnimationFrame(frame);
  if (!cur || document.hidden) return;
  if (cur.ride && !journey.conn?.parts.includes(cur.ride)) { stopFollowing(); return; }
  const now = nowMs(), t = performance.now();
  if (cur.ride && t - legAt > 1000) {
    legAt = t;
    const leg = rideLeg(cur.ride, now);
    if (keyOf(leg) !== keyOf(cur)) {
      const first = leg === cur.ride.legs[0];
      Object.assign(cur, { tripId: leg.tripId, serviceDate: leg.serviceDate,
        line: first ? cur.ride.line : KANTE_LIVE.journeyLike(leg.line, leg.headsign), headsign: first ? cur.ride.headsign : leg.headsign });
      own = null; shownText = ''; focusSent = '';
      vehFocus(keyOf(cur)); renderCard();
    }
  }
  const s = vehFocusNow(), text = t - textAt > 1000;
  if (text) textAt = t;
  if (s && t - s.at < 1000) {
    if (cam.still) { cam.still = ''; cam.first = true; }
    showPlaced(null, t); follow(s.ll, t);
    if (text) setText(s.old ? (!developerMode() ? `Live updates paused · Next stop: ${s.v.nextStop}` : `Not updated for ${Math.max(1, Math.round(s.old / 60000))} min: the live data is not coming through`)
      : [KANTE_LIVE.liveText(s.v.info, { basis: s.v.basis }, developerMode()).text, `Next stop: ${s.v.nextStop}`].filter(Boolean).join(' · '));
    return;
  }
  if (t - startedAt < 1500) { if (text) setText('Looking for it…'); return; }
  const w = elsewhere(now), sendAt = w.at ? w.at.map((x) => x.toFixed(3)).join() : '';
  if (sendAt !== focusSent) { focusSent = sendAt; vehFocus(keyOf(cur), w.at); }
  showPlaced(w.ll || null, t);
  if (w.ll) { if (cam.still) { cam.still = ''; cam.first = true; } follow(w.ll, t); }
  else if (w.fit?.length) { const k = w.fit.map((p) => p.join()).join(); if (cam.still !== k && !cam.gesture) { cam.still = k; cam.last = null; fitPts(w.fit, 16); } }
  if (text) setText(w.text);
  ask(now);
}

function showPlaced(p: LngLat | null, t: number) {
  if (!p || !cur || (cur.ride && vehMarkerShows(cur.ride))) { placed?.remove(); return; }
  if (!placed) {
    const el = document.createElement('div');
    el.className = 'route-veh dim follow-placed'; el.setAttribute('aria-hidden', 'true');
    placed = new maplibregl.Marker({ element: el });
  }
  const el = placed.getElement(), j = cur.line, key = [lineLabel(j), j.category, j.operator, j.to].join('|');
  if (el.dataset.key !== key) { el.dataset.key = key; el.innerHTML = icon(modeOf(j.category)); el.appendChild(document.createTextNode(lineLabel(j))); lineVars(el, j); }
  if (placed._map && t - placedAt < 100) return;
  placedAt = t; placed.setLngLat(p);
  if (!placed._map) placed.addTo(map);
}

function elsewhere(now: number): { ll?: LngLat | null; fit?: LngLat[]; at?: LngLat | null; text: string } {
  const f = cur!, key = keyOf(f), rl = rideLive(f, key);
  let ans: { trip: Trip; at: number } | null = rl?.trip ? { trip: rl.trip, at: rl.at } : null;
  if (own?.key === key && own.trip && (!ans || own.at > ans.at)) ans = { trip: own.trip, at: own.at };
  const board = f.ride && keyOf(f.ride.legs[0]) === key ? f.ride.from : f.seq != null && ans ? ans.trip.calls.find((c) => c.seq === f.seq) || null : null;
  const boardLL = llOf(board || undefined), atBoard = board ? `; at ${stopName(board)} ${fmtTime(liveMs(board, 'dep'))}` : '';
  const atStop = (text: string) => ({ fit: boardLL ? [boardLL] : [], text });
  if (ans) {
    const tr = ans.trip, pos = tr.position, age = now - ans.at;
    if (tr.cancelled) return atStop('Cancelled today');
    if (pos && age >= 120000) return atStop(!developerMode() ? `Live updates paused${atBoard}` : `No live position: the last answer is ${Math.round(age / 60000)} min old${atBoard}`);
    if (pos?.state === PositionState.BEFORE_START) {
      const first = tr.calls[0], dep = first ? KANTE_LIVE.liveDep(first) : null, startsHere = !!first?.quay && !!board && first.quay.stationName === stopName(board);
      return { fit: [llOf(first), boardLL].filter((x): x is LngLat => !!x), at: llOf(first),
        text: `Not on its way yet: due to start at ${first?.quay ? first.quay.stationName : 'its first stop'}${dep ? ' at ' + fmtTime(dep * 1000) : ''}${startsHere ? '' : atBoard}` };
    }
    if (pos?.state === PositionState.ENDED) { const last = llOf(tr.calls[tr.calls.length - 1]); return { fit: last ? [last] : [], text: 'This trip has ended' }; }
    if (pos) {
      const p = KANTE_LIVE.advance(pos, tr.calls, engineNow()), here = tripPoint(tr, p);
      if (here) {
        const detail = developerMode(), how = KANTE_LIVE.liveText(KANTE_LIVE.liveInfoOf(tr), { basis: p!.basis }, detail);
        return { ll: here, at: tripPoint(tr, pos), text: detail ? `${how.text} · placed by its times, not seen on the live map` : how.text || 'Approximate position' };
      }
    }
    return atStop(`No position for it in the live data${atBoard}`);
  }
  const fail = own?.key === key ? own.fail : null;
  const why = !KANTE.base || fail === 'off' ? (developerMode() ? 'Live data is switched off for this page' : 'Live updates unavailable')
    : fail === 'down' ? 'The live data isn’t answering' : fail === 'refused' ? 'No live data for this trip' : 'Looking for it…';
  if (why === 'Looking for it…') return { text: why };
  const plan = board ? planMs(board, 'dep') : null;
  return atStop(board && plan ? `${why}; leaves ${stopName(board)} at ${fmtTime(plan)} by the timetable` : why);
}

function ask(now: number) {
  const f = cur!, key = keyOf(f), rl = rideLive(f, key);
  if (!KANTE.base || (rl?.trip && now - rl.at < 30000) || (own?.key === key && (own.busy || now - own.askedAt < 30000))) return;
  const req = { key, trip: own?.key === key ? own.trip : null, at: own?.key === key ? own.at : 0, askedAt: now, busy: true, fail: null as string | null };
  own = req;
  KANTE.trip(f.tripId, f.serviceDate).then((tr) => { if (own === req) Object.assign(req, { trip: tr, at: nowMs(), busy: false, fail: null }); })
    .catch((e) => { if (own === req) Object.assign(req, { busy: false, fail: KANTE.failure(e) || 'down' }); });
}

function follow(p: LngLat, t: number) {
  if (cam.last && t > cam.last.t) {
    const dt = t - cam.last.t;
    if (distKm(cam.last.ll, p) > 0.3) cam.vel = [0, 0];
    else { const a = Math.min(1, dt / 250); cam.vel = [cam.vel[0] + ((p[0] - cam.last.ll[0]) / dt - cam.vel[0]) * a, cam.vel[1] + ((p[1] - cam.last.ll[1]) / dt - cam.vel[1]) * a]; }
  }
  cam.last = { ll: p, t };
  if (cam.gesture) return;
  if (cam.first) { cam.first = false; cam.nextAt = t + 950; map.easeTo({ center: p, zoom: Math.max(map.getZoom(), 16), ...aimAt(), duration: 900 }, OURS); return; }
  if (t < cam.nextAt) return;
  cam.nextAt = t + 300;
  const ahead: LngLat = [p[0] + cam.vel[0] * 520, p[1] + cam.vel[1] * 520], aim = aimAt(), el = map.getContainer(), q = map.project(ahead);
  if (Math.hypot(el.clientWidth / 2 + aim.offset[0] - q.x, el.clientHeight / 2 + aim.offset[1] - q.y) < 0.75) return;
  map.easeTo({ center: ahead, ...aim, duration: 520, easing: (k) => k }, OURS);
}

export function start() {
  onFollowVehicle((v) => followVehicle(v));
  const wait = (e: { originalEvent?: Event }) => { if (cur && e.originalEvent) cam.gesture = true; };
  map.on('dragstart', (e) => {
    if (!cur || !e.originalEvent) return;
    if ('touches' in e.originalEvent && (e.originalEvent as TouchEvent).touches.length > 1) cam.gesture = true; else stopFollowing();
  });
  map.on('zoomstart', wait); map.on('pitchstart', wait);
  map.on('rotatestart', (e) => { if (cur && e.originalEvent) stopFollowing(); });
  map.on('moveend', () => { if (cam.gesture) { cam.gesture = false; cam.nextAt = 0; } });
  document.addEventListener('visibilitychange', () => { if (!document.hidden && cur) { cam.nextAt = 0; cam.last = null; startedAt = performance.now(); } });
  let resizedAt = -1;
  map.on('resize', () => { resizedAt = performance.now(); });
  map.on('movestart', (e: { originalEvent?: Event; vehicleFollow?: boolean }) => {
    if (!cur || e.originalEvent || e.vehicleFollow) return;
    const at = performance.now();
    setTimeout(() => { if (resizedAt < at) stopFollowing(); }, 0);
  });
}
