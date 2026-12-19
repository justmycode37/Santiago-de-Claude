// ---- The journey sheet's content: its header, the steps and the footer with the action bar. Add-ons put buttons into
//      it through the extension points (src/extensions/slots.ts): a step's views ('journey.stepViews', the 3D view),
//      the action bar ('journey.actions', AR), the fare row ('journey.fare', the fare optimizer) and rows above the
//      journeys of the list ('journey.optionRows', Ski down and Ski there) and rows at the timeline's ends
//      ('journey.ends', the way on skis to or from the journey; its times: 'journey.span'). ----

import { KANTE } from '../engine.ts';
import { boardingStrip } from './boarding-strip.ts';
import { KanteJourney, viaLeftOut, type Journey, type JourneyOptions } from '../engine-journey.ts';
import { KANTE_LIVE } from '../live.ts';
import { gpsOn, recentFixList, userLngLat } from './location.ts';
import { RIDE_DETECT, type RideMatch, type RidePace } from './ride-detect.ts';
import { journey, searchState, sheet, tracking, type JourneyDest, type JourneyMoreDir, type JourneyTab, type JourneyVia } from './state.ts';
import { sayViaLeftOut } from './tracking.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { fromSwiss, swissDate } from '../swiss-time.ts';
import { jBody, jFoot, jHead, journeyEl, refreshRouteHighlight } from './journey-map.ts';
import { dayLabel, endOf, fmtTime, hasForecast, isRide, journeyEnd, journeyStart, kDur, kDurExact, lateMin, levelChange, lineLabel, lineVars, liveMs, modeOf, planMs, spareOf, startOf, stopName, viaArrival, viaMark, viaSpareOf, viaStep, type StopTime, type JourneyChangeStep, type JourneyDirection, type JourneyRideStep, type JourneyStep, type JourneyWalkStep } from './journey-steps.ts';
import { liveParts, replan } from './live-line.ts';
import { buzzAtStop } from '../alight-buzz.ts';
import { sayTripState } from './live-say.ts';
import { livePoll, liveStale, rideTrip } from './live-engine.ts';
import { ACCESS, STEP_FREE_UNKNOWN, continuesAs, earlyText, headwayText, officialShort, rowNotes, stepFreeUnknown, topAlerts, walkAlerts, walkFeatures } from './journey-notes.ts';
import { developerMode } from '../dom.ts';
import { fmtDist } from '../util.ts';
import { lengthKm } from '../geo.ts';
import { cap, compassWord, levelShort } from './live-vehicles.ts';
import { MODE_K, MODE_NAME, STEP_K, chainIcon, h, kBadge, kBtn, kDelay, kIcon, kPlat, kSaid, kSeen, nameSpan, openDirs, openStops, openWays, overSearch, placeSheet, quayOf, setDetent, sheetDetent, slashBreaks, type KIconName, type Quay } from './sheet.ts';
import { fareRow, focusDir, journeyHeadline, overview, shareJourney, sharedWhen, showQuay, startFollowing, ticketLink } from './journey-actions.ts';
import { copyFor, planChanged, type JourneyCopy } from './journey-copy.ts';
import { candidateOf, fitJourney, goToStep, nearTrips, renderBar, renderJourney, retryJourney, startJourney, tripKey, updatePillTimes } from './pill.ts';
import { followsRide, stopFollowing, toggleRide } from './vehicle-follow.ts';
import { endJourney, refineJourney, rowSteps } from './routing.ts';
import { SETTINGS } from '../settings.ts';
import { loadShelter, outside as outsideOf, shelterKnown, type OutsideWait } from '../outside.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { SLOTS } from '../extensions/slots.ts';
import { refreshSave, saveButton } from './saved-journeys-ui.ts';
import { ladderBlock, ladderOf, laddersAround, ownStops, rideWays } from './leeway.ts';
import { followLayer, tripClosed, tripOpened } from './journey-nav.ts';
import { setFollowing } from './trip-ends.ts';
import { nowMs, toNow } from '../now.ts';
import * as reminders from './trip-reminders.ts';
import { speedOf } from '../gps-filter.ts';
import { AlertSeverity, WalkKind, type Line, type StopCall, type Trip } from '../kante-api.ts';
import { announce, focusOn } from '../announce.ts';
import { LAYERS } from '../layers.ts';
import { rememberMode } from './time-picker.ts';

// ---- "Already on board?": the journey from the vehicle you are on now ----
// At the top of the journeys to choose from (onboardCard()), a card asks the engine for the journey
// from on board the tram, bus or train you are riding, whichever it is: first which one it is (the vehicles around
// you, ranked by ride-detect.ts rank(): moving with you over the last two minutes first, then by how near each is and
// whether it goes your way, by GPS or else towards your destination), offered as a list with "I'm walking" beside
// them; then, for the one picked, the way on from it (KanteJourney.onboard(): where to get off, and what comes after).
// Nothing is asked until the card is tapped (docs/journeys.md, "Already on board").

const { rank, recentFixes, headingOf, snapshot } = RIDE_DETECT;

/** A vehicle you may be on, to pick: its trip (and when it was asked for), where you are along it, its next stop; how
 *  far its vehicle is from you (m), whether it moves with you (track), and which way it goes against yours (turn,
 *  degrees, by GPS) or, yours not known, whether it heads for your destination (toward). */
export interface OnboardPick { trip: Trip; at: number; match: RideMatch; next: string | null;
  distM: number | null; track: boolean; turn: number | null; toward: boolean | null }
/** What the card shows. */
type OnboardState =
  | { kind: 'idle' }
  | { kind: 'busy'; what: 'find' | 'plan' }
  /** walkFirst: GPS says you walk (and no vehicle moves with you): "I'm walking" heads the list. */
  | { kind: 'pick'; picks: OnboardPick[]; walkFirst: boolean }
  /** gps: no fresh position; down: the engine did not answer; noroute: no way on from it. (No vehicle near: an empty
   *  pick, with "I'm walking".) */
  | { kind: 'fail'; why: 'gps' | 'down' | 'noroute'; line?: Line }
  | { kind: 'chosen'; conn: Journey; pick: OnboardPick };

/** The plan this is for (the journeys on offer, or the destination when none were found, and its via as it is), and
 *  where it stands. */
let run: { key: JourneyOptions | JourneyDest; dest: JourneyDest; via: JourneyVia | null; state: OnboardState; seq: number } | null = null;
const onboardConns = new WeakSet<Journey>();

const planKey = () => journey.options || journey.dest;
function current() {
  const key = planKey();
  if (!key || !journey.dest) return null;
  if (!run || run.key !== key || run.dest !== journey.dest || run.via !== journey.via) {
    run = { key, dest: journey.dest, via: journey.via, state: { kind: 'idle' }, seq: 0 };
    onboardLayer.closed(); // (another plan: its card asks afresh)
  }
  return run;
}
// The card asked (finding, the vehicles to pick from, a failure to read) is a layer of the Back stack, over the trip:
// Back goes back to the card's question, as its ✕ does, not out of the trip. (Opened in the tap that asks, as
// findOnboard() sets 'busy' at once; a journey chosen, or the question again, closes it.)
const onboardLayer = LAYERS.kind('onboard', { within: ['plan'], close: () => resetOnboard() });
const set = (r: NonNullable<typeof run>, state: OnboardState) => {
  r.state = state;
  if (state.kind === 'idle' || state.kind === 'chosen') onboardLayer.closed();
  else onboardLayer.open();
  renderSheet();
};
/** An answer is still wanted: the same plan, the same destination, and nothing asked since (a newer trip planned
 *  meanwhile would otherwise be replaced by a journey to the old destination). */
const wanted = (r: NonNullable<typeof run>, seq: number) => run === r && seq === r.seq && r.dest === journey.dest && r.key === planKey();

/** The card has a place: the trip starts where you are, now (not from a start picked, nor at another time, nor from
 *  a start reached first: JourneyOrigin.query), and you are not following a journey already. */
export const canOnboard = () => !!journey.dest && !searchState.tripStart && !journey.origin?.query && !journey.query.date && !journey.query.time && !!userLngLat
  && !document.body.classList.contains('following');
export const onboardState = (): OnboardState => current()?.state || { kind: 'idle' };
/** A journey from on board (its first ride is the one you are on). */
export const isOnboard = (conn: Journey | null | undefined) => !!conn && onboardConns.has(conn);
/** The journey from on board chosen for the plan on show, if any (it counts as one more to choose from). */
export function chosenOnboard(): Journey | null {
  const s = run && run.key === planKey() && run.dest === journey.dest ? run.state : null;
  return s && s.kind === 'chosen' ? s.conn : null;
}
/** Back to the card's first question (a pick dismissed, or a failure read). */
export function resetOnboard() {
  const r = current();
  if (r) { r.seq++; set(r, { kind: 'idle' }); }
}

/** The card tapped: the vehicles you may be on, nearest and going your way first, to pick from (or "I'm walking"). */
export async function findOnboard() {
  const r = current();
  if (!r || r.state.kind === 'busy') return;
  const seq = ++r.seq;
  if (!gpsOn() || !userLngLat) { set(r, { kind: 'fail', why: 'gps' }); return; }
  set(r, { kind: 'busy', what: 'find' });
  // which way and how fast you go, on the phone's clock as the fixes are
  const phone = recentFixList(), win = recentFixes(phone, Date.now());
  const heading = headingOf(win), speed = speedOf(win) ?? 0;
  // (wide: a train can be a few minutes' ride from where its live times put it, GPS inside it far off its rails)
  const half = Math.min(4000, Math.max(1500, speed * 180));
  const dest = r.dest.lngLat;
  const res = await nearTrips(userLngLat, heading, half, 12, { wayM: 800, dest });
  if (!wanted(r, seq)) return;
  // (vehicles found, but none of their trips to be had: the engine, not the vehicles)
  if (!res || (!res.trips.length && res.missing)) { set(r, { kind: 'fail', why: 'down' }); return; }
  const byKey = new Map(res.trips.map((t) => [tripKey(t.trip), t]));
  const cands = res.trips.map((t) => candidateOf(t.trip)).filter((c) => !!c);
  const ranking = rank(recentFixList().map((f) => ({ ...f, t: toNow(f.t) })), cands, nowMs(), dest);
  const picks = ranking.ranked.map((x): OnboardPick | null => {
    const t = byKey.get(x.cand.key);
    return t ? { trip: t.trip, at: t.at, match: x.match, next: nextStop(t.trip, x.match),
      distM: x.distM, track: x.track, turn: x.turn, toward: x.toward } : null;
  }).filter((p): p is OnboardPick => !!p);
  set(r, { kind: 'pick', picks, walkFirst: walkFirst(ranking.pace, picks) });
}
// "I'm walking" first: GPS says you walk, or stand where no vehicle is close, and none moves with you
function walkFirst(pace: RidePace, picks: OnboardPick[]) {
  if (picks.some((p) => p.track)) return false;
  return pace === 'walk' || (pace === 'still' && !picks.some((p) => p.distM != null && p.distM <= 150));
}
/** "I'm walking": not on a vehicle; the journeys from where you are, as they were. */
export function walkingOnboard() { resetOnboard(); }
/** A vehicle picked from the card: the journey from on board it. */
export async function pickOnboard(p: OnboardPick) {
  const r = current();
  if (!r || r.state.kind === 'busy') return;
  await plan(r, ++r.seq, p);
}
// The name of the stop the vehicle comes to next (as its display says), from where you are along it
function nextStop(trip: Trip, m: RideMatch) {
  const c = m.nextSeq == null ? null : (trip.calls || []).find((x) => x.seq === m.nextSeq);
  return c ? c.quay?.stationName ?? null : null;
}

// The journey from on board the trip: asked of the engine with its newest times and where you are along it now
// (a pick may have waited a while: the vehicle has moved on since), then shown like a journey picked from the list
async function plan(r: NonNullable<typeof run>, seq: number, p: OnboardPick) {
  set(r, { kind: 'busy', what: 'plan' });
  // (another trip planned meanwhile, to the same destination too, the plan's key the same while it has no options yet:
  // that one stands)
  const req = journey.req, still = () => wanted(r, seq) && journey.req === req;
  // (not wanted, while the card is still this one's: it asks afresh, not "Planning…" for good)
  const drop = () => { if (run === r && seq === r.seq) set(r, { kind: 'idle' }); };
  let { trip, at, match } = p;
  if (Date.now() - at > 20000) {
    const fresh = KANTE ? await KANTE.trip(trip.tripId, trip.serviceDate).catch(() => null) : null;
    if (!still()) return drop();
    if (fresh) {
      trip = fresh; at = Date.now();
      const c = candidateOf(trip);
      const s = c && snapshot(recentFixList().map((f) => ({ ...f, t: toNow(f.t) })), c, nowMs());
      if (s && s.match.lastSeq >= match.lastSeq) match = s.match;
    }
  }
  // (the via as it is: the card is there only while no journey is followed (canOnboard()), so the journey on show is
  // not one you are on, its place on it no reason to drop the via or shorten its stay; the list goes through it too:
  // all of its stay, as every trip asks for it. One the engine takes for the destination: without it this time, said,
  // the via kept)
  let opts: JourneyOptions | null = null, down = false;
  try { opts = await KanteJourney.onboard(trip, at, match.lastSeq, match.nextSeq, r.dest, nowMs() / 1000, journey.via); }
  catch (e) { down = true; }
  if (!still()) return drop();
  if (viaLeftOut(opts)) sayViaLeftOut();
  if (!opts) { set(r, { kind: 'fail', why: down ? 'down' : 'noroute', line: trip.line }); return; }
  const conn = opts.best, pick = { ...p, trip, at, match };
  onboardConns.add(conn);
  r.state = { kind: 'chosen', conn, pick };
  openJourney(conn);
}

/** The line of a trip as the badges take it. */
export const lineOf = (trip: Trip) => KANTE_LIVE.journeyLike(trip.line, trip.headsign);

// Where a walk leads: a platform's words ("Platform 7"), else a place's name, as written (a via or a destination can be
// an address or a place of your own: never sent to the page's translation, in no aria-label: nameSpan())
function walkTarget(st: JourneyStep): { words: string; name?: undefined } | { name: string; words?: undefined } {
  const r = st.type === 'change' || !st.final ? st.nextRide : null;
  if (!r) { const n = st.toName || (journey.dest && journey.dest.title); return n ? { name: n } : { words: 'your destination' }; }
  const q = quayOf(r, 'dep');
  return q.label ? { words: `${q.word} ${q.label}` } : { name: stopName(r.s.from) };
}
// A direction, its name as written (JourneyDirection `name`)
const dirText = (d: JourneyDirection) => [d.text, d.name != null ? [' ', nameSpan(d.name)] : null];
// Metres on foot, once every part of the walk has been routed (null until then); rerouted from where you were, the
// part already walked as well
function walkDist(st: JourneyStep) {
  const lines = st.lines || [];
  if (!lines.length) return 0;
  const ws = st.walks || [], walked = (st.walked || []).reduce((sum, pc) => sum + lengthKm(pc.coords), 0) * 1000;
  return lines.every((_, k) => ws[k] && ws[k].dist != null) ? Math.round(walked + ws.reduce((sum, w) => sum + (w ? w.dist! : 0), 0)) : null;
}
const walkMinOf = (st: JourneyStep) => (st.type === 'change' ? st.walkMin || 0 : st.min || 0);
// Metres climbed on foot, as the engine counts them ("↑ 25 m" from 10 m: less is the lie of the land)
function walkClimb(st: JourneyStep) {
  const m = (st.walks || []).reduce((sum, w) => sum + ((w && w.climb) || 0), 0);
  return m >= 10 ? Math.round(m / 5) * 5 : 0;
}

// Written directions for a walk, from the engine's and the station models' directions, with the floor change in its place
export function walkDirections(st: JourneyStep) {
  if (st._dirsV === tracking.geoVersion) return st._dirs!;
  const out: JourneyDirection[] = [];
  (st.walks || []).forEach((w) => {
    // the engine's walk, or a stretch through a modelled station: its own directions, floor changes included
    if (w && w.dirs) out.push(...w.dirs);
  });
  const lvl = st.floors ? null : levelChange(st);
  if (lvl) {
    const item: JourneyDirection = { kind: lvl.to < lvl.from ? 'stairs-down' : 'stairs-up', text: lvl.text, from: lvl.from, to: lvl.to, coords: lvl.at ? [lvl.at] : null };
    if (st.type === 'walk' && (st.final || st.via === 'to')) out.unshift(item);
    else if (st.type === 'walk') out.push(item);
    else out.splice(Math.ceil(out.length / 2), 0, item);
  }
  if (out.length) {
    const cs = (st.lines || []).flat();
    const t = walkTarget(st);
    out.push({ kind: 'arrive', text: t.name != null ? 'Arrive at' : `Arrive at ${t.words}`, name: t.name, coords: cs.length ? [cs[cs.length - 1]] : null });
  }
  st._dirs = out;
  st._dirsV = tracking.geoVersion;
  return out;
}

// What to do first, and when: the verb is yours when the trip starts on foot ("Leave in 4 min"), the vehicle's otherwise
// (`start`: an add-on's, before the journey: yours too)
function firstAction(now: number, start: number | null) {
  const first = journey.steps[0], ride = journey.steps.find((st) => st.type === 'ride');
  // a journey from on board: you are on its first ride already, so what matters is where you get off (the stop's name
  // as written: never sent to the page's translation, translate.ts NAMES)
  if (ride && isOnboard(journey.conn) && ride.t1 != null && now <= ride.t1 + 60000) {
    return { text: ['On board · get off at ', h('b', 'stop-name', stopName(ride.s.to))], state: 'plain', delay: 0, quay: null };
  }
  const walkFirst = start != null || (first && first.type === 'walk');
  const when = start ?? (first && first.type === 'walk' ? first.t0 : ride ? ride.t0 : null);
  if (when == null) return { text: '', quay: ride && quayOf(ride, 'dep') };
  const s = (when - now) / 1000;
  let text = '';
  if (s < -45) text = `Left ${kDur(-s)} ago`;
  else if (s < 60) text = walkFirst ? 'Leave now' : 'Leaves now';
  else if (s < 3600) text = `${walkFirst ? 'Leave' : 'Leaves'} in ${kDur(Math.floor(s / 60) * 60)}`;
  const late = ride ? lateMin(ride.s.from, 'dep') : 0;
  const forecast = ride && hasForecast(ride.s.from, 'dep');
  return { text, gone: s < -45, state: !forecast ? 'plain' : late > 0 ? 'late' : 'ok', delay: late, quay: ride && quayOf(ride, 'dep') };
}

// The journey's chain (walk 4 › tram 7 › S44), as a screen reader hears it: "Walk 4 min, Tram 7, S44"
function chainWalk(m: number, cls = 'chain-walk') {
  const e = h('span', cls, kIcon('walk', 14), String(m));
  e.setAttribute('role', 'img');
  e.setAttribute('aria-label', `Walk ${m} min`);
  return e;
}
// (the comma out of the flow: the chain's gaps stay as they were)
const chainSep = () => [kIcon('right', 12, 'chain-sep'), kSaid(', ')];
// The via the journey stops at: a yellow ring, as its pin's dot and its row's. Said "Via <name>" in words the eye does
// not see, the name kept from the page's translation (no place name in an aria-label: docs/development.md)
function chainVia(title: string) {
  const name = kSaid(title);
  name.translate = false;
  return h('span', 'chain-via', kSaid('Via '), name);
}
function chainMore(n: number) {
  const e = h('span', 'chain-more', `+${n}`);
  e.setAttribute('role', 'img');
  e.setAttribute('aria-label', `and ${n} more`);
  return e;
}
function legChain() {
  const rides = journey.steps.some((st) => st.type === 'ride'); // a walk-only journey keeps its walk
  // (none for a journey planned without the via: Journey.viaLeftOut, as its timeline)
  const mark = journey.conn?.viaLeftOut ? null : viaMark(journey.steps), items: (JourneyStep | 'via' | 'via-seated')[] = [];
  journey.steps.forEach((st, i) => {
    if (mark && mark.i === i && !mark.after) items.push('via');
    if (st.type === 'ride' || ((st.type === 'walk' || st.type === 'change') && (!rides || walkMinOf(st) > 3))) items.push(st);
    if (mark && mark.i === i && mark.after) items.push(mark.seated ? 'via-seated' : 'via');
  });
  const max = 7, cut = items.length > max ? items.slice(0, max - 1) : items;
  // the opened journey's heading: its rides and walks, what a screen reader skims the sheet by
  const chain = h('span', 'chain');
  chain.setAttribute('role', 'heading');
  chain.setAttribute('aria-level', '2');
  cut.forEach((st, i) => {
    if (i && st !== 'via-seated') chain.append(...chainSep());
    chain.append(st === 'via' || st === 'via-seated' ? chainVia(journey.via!.title) : st.type === 'ride' ? kBadge(st.s.line, null, chainIcon(st.s.line)) : chainWalk(walkMinOf(st)));
  });
  if (cut.length < items.length) chain.append(chainMore(items.length - cut.length));
  return chain;
}
// The sheet's handle moves it between the map and the list; this closes the journey
function sheetActions() {
  return h('span', 'sheet-actions', withAct(kBtn('round-btn', 'Close journey', () => endJourney(), kIcon('close', 18)), 'close'));
}
// What a button of the header does, for the focus to find it again once the header is drawn anew (renderHead()): not
// its label, which the page's translation rewrites and which can change with it (the bell), nor its look
function withAct<T extends HTMLElement>(b: T, key: string): T {
  b.dataset.act = key;
  return b;
}
// A walking direction picked: step through them, or back to the whole journey
function stepNav(): HTMLDivElement {
  const st = journey.steps[sheet.focus!.step], dirs = st ? walkDirections(st) : [], k = sheet.focus!.dir, d = dirs[k];
  if (!d) { sheet.focus = null; return buildHead(); }
  const text = h('div', 'stepnav-text', h('small', null, `${k + 1} of ${dirs.length}`), h('strong', 'trunc2', dirText(d)));
  // (said by renderHead() as it changes: a live region here would be made anew with every direction)
  const prev = withAct(kBtn('round-btn', 'Previous direction', () => focusDir(sheet.focus!.step, k - 1), kIcon('back', 18)), 'prev');
  const next = withAct(kBtn('round-btn', 'Next direction', () => focusDir(sheet.focus!.step, k + 1), kIcon('go', 18)), 'next');
  prev.disabled = k === 0;
  next.disabled = k === dirs.length - 1;
  return h('div', 'stepnav', prev, text, next, withAct(kBtn('round-btn', 'Show full journey', overview, kIcon('close', 18)), 'overview'));
}
// ---- The journeys to choose from (the list of the Kante app, branch nikitas-implementation): one row each with
//      its vehicles, times and first boarding point; walking all the way, when that is near enough, on a tab of
//      its own. The one shown first is drawn on the map; a tap on a row opens that journey. ----
export const optionCount = () => (journey.options ? journey.options.list.length + (journey.options.walk ? 1 : 0) : 0) + (chosenOnboard() ? 1 : 0);
// "Less outside": a journey's minutes outside. Until the shelter data has come (a plan waits 4 s for it at most)
// every stop counts as open; once it is in, the sheet is drawn again with the stops' roofs (outside() works them out
// again then). When it could not be loaded, it is asked again only a minute later, and the sheet is not drawn again
// for that (each drawing would ask anew)
let shelterAsked = false;
function outside(conn: Journey) {
  if (!shelterKnown() && !shelterAsked) {
    shelterAsked = true;
    loadShelter().then(() => {
      if (!shelterKnown()) { setTimeout(() => { shelterAsked = false; }, 60000); return; }
      shelterAsked = false;
      if (journey.conn) queueSheet(true);
    });
  }
  return outsideOf(conn);
}
// A row is timed by its journey's steps, their walks through a station model routed as the sheet routes them
// (routing.ts rowSteps()), so that a journey's row and its sheet say the same
const stepsOf = (c: Journey) => rowSteps(c, (journey.dest && journey.dest.title) || '');
export const connStart = (c: Journey) => startOf(stepsOf(c), c);
export const connEnd = (c: Journey) => endOf(stepsOf(c), c);
// The time to spare a journey's row weighs (journey-notes.ts rowNotes()): every change's, and the ride on from a via
// place it can no longer catch after the stay (as a missed change)
function rowSpares(steps: JourneyStep[]) {
  return steps.flatMap((st, i) => {
    const sp = st.type === 'change' ? spareOf(st) : viaSpareOf(steps, i);
    return sp && (st.type === 'change' || sp.level === 'missed') ? [sp] : [];
  });
}
/** Whether the live times leave a change of this journey impossible (its row's "Missed"): a change, or the ride on
 *  from the via after the stay there. For the add-ons that pick a journey of the list (src/extensions). */
export const connBroken = (c: Journey) => rowSpares(stepsOf(c)).some((sp) => sp.s < 0);
/** When a journey starts and ends for you, as shown: an add-on's way to its first stop or on from its last counted in
 *  ('journey.span': the way on skis), else `t0`, `t1`, its own; `own`: the start is the add-on's. */
function spanOf(conn: Journey, t0: number, t1: number) {
  const s = SLOTS.render('journey.span', (span) => span(conn))[0];
  return { t0: s?.start ?? t0, t1: s?.end ?? t1, own: s?.start != null };
}
const connSecs = (c: Journey) => { const s = spanOf(c, connStart(c), connEnd(c)); return Math.max(0, s.t1 - s.t0) / 1000; };

// A ride of the journey is cancelled: as planned, or by the trip's live data (the journey shown polls it)
export const rideCancelled = (c: Pick<Journey, 'parts'>) => c.parts.some((s) => isRide(s) && s.legs.some((l, n) => l.cancelled || rideTrip(s, n, true)?.cancelled));
function optionRow(conn: Journey, now: number) {
  const rides = conn.parts.filter(isRide), first = rides[0];
  const steps = stepsOf(conn), span = spanOf(conn, startOf(steps, conn), endOf(steps, conn)), t0 = span.t0, t1 = Math.max(span.t1, t0 + 60000);
  // line 1: every vehicle's badge, with the walks between them, and how long it all takes
  const chain = h('span', 'chain'); // (read as part of the row: "Walk 4 min, Tram 7, S44")
  const long = KanteJourney.longWalks(conn); // a walk longer than the maximum walk of Settings stands out
  const add = (node: HTMLElement) => { if (chain.childNodes.length) chain.append(...chainSep()); chain.append(node); };
  // (each walk's minutes as its step has them, as the sheet's own chain does: legChain(); and the via it stops at)
  const mark = conn.viaLeftOut ? null : viaMark(steps);
  steps.forEach((st, i) => {
    if (mark && mark.i === i && !mark.after) add(chainVia(journey.via!.title));
    if (st.type === 'ride') add(kBadge(st.s.line, null, chainIcon(st.s.line)));
    else if ((st.type === 'walk' || st.type === 'change') && walkMinOf(st) > 3) {
      const over = (st.engineWalks || []).some((w) => long.has(w.kind));
      add(chainWalk(walkMinOf(st), 'chain-walk' + (over ? ' over' : '')));
    }
    if (mark && mark.i === i && mark.after) (mark.seated ? chain.append(chainVia(journey.via!.title)) : add(chainVia(journey.via!.title)));
  });
  // line 2: the two times, and between them the rides to scale (a ring where you change)
  const bar = h('span', 'tbar', h('i', 'tbar-base'));
  bar.setAttribute('aria-hidden', 'true');
  const pct = (t: number) => Math.min(100, Math.max(0, ((t - t0) / (t1 - t0)) * 100));
  rides.forEach((s, k) => {
    const a = pct(liveMs(s.from, 'dep')!), b = pct(liveMs(s.to, 'arr')!);
    const ride = lineVars(h('i', 'tbar-ride'), s.line);
    ride.style.left = a + '%';
    ride.style.width = Math.max(4, b - a) + '%';
    bar.append(ride);
    if (!k) return;
    const change = h('i', 'tbar-change');
    change.style.left = pct((liveMs(rides[k - 1].to, 'arr')! + liveMs(s.from, 'dep')!) / 2) + '%';
    bar.append(change);
  });
  // "Less outside": where the journey keeps you outside, over the dotted walks and waits (outside.ts)
  const less = SETTINGS.prefs().lessOutside, out = less ? outside(conn) : null;
  if (out) out.spans.forEach((sp) => {
    if (sp.cover !== 'open' && sp.cover !== 'roof') return;
    const a = pct(sp.t0 * 1000), b = pct(sp.t1 * 1000);
    if (b - a < 0.5) return;
    const seg = h('i', 'tbar-out' + (sp.cover === 'roof' ? ' roof' : ''));
    seg.style.left = a + '%';
    seg.style.width = (b - a) + '%';
    bar.append(seg);
  });
  bar.append(h('i', 'tbar-end a'), h('i', 'tbar-end b'));
  // line 3: where it leaves from, in how long, and the changes (with the time there is for the tightest)
  // (from when its first walk starts, as the sheet's firstAction() counts)
  const walkFirst = span.own || (!!steps[0] && steps[0].type === 'walk');
  const secs = ((walkFirst || !first ? t0 : liveMs(first.from, 'dep')!) - now) / 1000;
  const aboard = isOnboard(conn), gone = !aboard && secs < -45;
  const text = aboard ? 'On board' : gone ? `Left ${kDur(-secs)} ago` : secs < 60 ? (walkFirst ? 'Leave now' : 'Leaves now')
    : secs < 3600 ? `${walkFirst ? 'Leave' : 'Leaves'} in ${kDur(Math.floor(secs / 60) * 60)}` : '';
  const late = first ? lateMin(first.from, 'dep') : 0;
  const forecast = first && hasForecast(first.from, 'dep');
  // what else the row says: a cancelled ride (in place of the countdown), a tight or missed change (beside the time
  // there is for it), and the most serious of the engine's other alerts on a line of its own (journey-notes.ts)
  const shownSpares = rowSpares(steps);
  const notes = rowNotes(conn, SETTINGS.prefs().extraChangeMin || 0, shownSpares);
  if (rideCancelled(conn)) notes.cancelled = true; // (or by the trip's live data)
  const gaps = rides.slice(1).map((s, k) => Math.max(0, Math.floor((liveMs(s.from, 'dep')! - liveMs(rides[k].to, 'arr')!) / 60000)));
  // "· ≥ 4 min" for the eye; "at least 4 min to change" for a screen reader
  const mins = h('span', null, kSeen(`· ${gaps.length === 1 ? '' : '≥ '}`), kSaid(gaps.length === 1 ? ', ' : ', at least '), `${Math.min(...gaps)} min`, kSaid(' to change'));
  const changes = !rides.length ? ['On foot'] : !gaps.length ? ['Direct']
    : [notes.flag === 'tight' ? 'Tight' : notes.flag === 'missed' ? 'Missed' : '',
      `${notes.flag ? '· ' : ''}${gaps.length} ${gaps.length === 1 ? 'change' : 'changes'}`, notes.flag === 'missed' ? '' : mins];
  // (the flag first, a short word of its own: the parts that do not fit drop out from the end, so a narrow row keeps it whole)
  const act = notes.cancelled && !aboard ? h('span', 'jrow-act late', 'Cancelled')
    : text ? h('span', 'jrow-act ' + (gone ? 'gone' : !forecast ? 'plain' : late > 0 ? 'late' : 'ok'), text, gone ? null : kDelay(late)) : null;
  const row = kBtn('jrow' + (gone || (notes.cancelled && !aboard) ? ' gone' : '') + (conn === journey.conn ? ' shown' : ''), null, () => openOption(conn),
    h('span', 'jrow-l1', chain, h('b', 'jrow-dur', kDur((t1 - t0) / 1000))),
    h('span', 'jrow-l2', h('b', 'jrow-time', fmtTime(t0)), kSaid(' to '), bar, h('b', 'jrow-time end', fmtTime(span.t1))),
    h('span', 'jrow-l3', h('span', 'jrow-plat', first ? kPlat(quayOf({ s: first }, 'dep')) : null),
      h('span', 'jrow-mid', act,
        h('span', 'jrow-chg' + (notes.flag ? ' ' + notes.flag : ''), changes.filter(Boolean).map((t) => (typeof t === 'string' ? h('span', null, t) : t))))),
    notes.alert ? h('span', 'jrow-alert ' + notes.alert.severity, kIcon('alert', 15), h('span', 'trunc', notes.alert.text)) : null,
    out ? h('span', 'jrow-out', kIcon('temp', 15), `${Math.round(out.secs / 60)} min outside`) : null);
  if (conn === journey.conn) row.setAttribute('aria-current', 'true'); // the one drawn on the map
  return row;
}
function walkCard(conn: Journey) {
  const m = conn.walkM, span = spanOf(conn, connStart(conn), connEnd(conn)); // (as its duration: the way on skis in)
  return kBtn('walkcard', null, () => openOption(conn),
    h('span', 'walkcard-big', h('b', null, kDur(connSecs(conn))), h('span', null, m ? fmtDist(m) : '')),
    h('span', 'walkcard-sub', `${fmtTime(span.t0)} – ${fmtTime(span.t1)}`),
    h('span', 'walkcard-cta', 'Walking directions', kIcon('right', 16)));
}
// ---- "Already on board?": at the top of the journeys, the journey from the vehicle you are on ----
// What a screen reader is told as the card changes (said once each: the list is drawn again every few seconds, and a
// live region in the card would be made anew each time)
let onboardSaid = '';
function sayOnboard(text: string) {
  if (text && text !== onboardSaid) announce(text);
  onboardSaid = text;
}
function onboardCard(): HTMLElement | null {
  const st = onboardState();
  if (!canOnboard() && st.kind !== 'chosen') { sayOnboard(''); return null; }
  const card = h('div', 'obcard');
  const icon = () => h('span', 'ob-ic', kIcon('tram', 20));
  if (st.kind !== 'fail') sayOnboard(st.kind === 'busy' ? (st.what === 'find' ? 'Finding your vehicle…' : 'Planning from on board…')
    : st.kind === 'pick' ? (st.picks.length ? 'Which one are you on?' : 'No vehicle found around you') : '');
  if (st.kind === 'idle') {
    card.append(kBtn('ob-ask', null, findOnboard, icon(),
      h('span', 'ob-text', h('b', null, 'Already on board?'), h('small', null, 'Find your vehicle and where to get off')), kIcon('right', 16, 'ob-go')));
  } else if (st.kind === 'busy') {
    card.append(h('div', 'ob-ask busy', icon(), h('span', 'ob-text', h('b', null, st.what === 'find' ? 'Finding your vehicle…' : 'Planning from on board…'))));
  } else if (st.kind === 'pick') {
    // the vehicles near you, the likeliest first (the same line the same way twice: the next stop tells them apart, as
    // their displays do), and "I'm walking": first when GPS says you walk
    const walk = walkRow();
    const rows = st.picks.map((p) => h('li', null, kBtn('ob-pick', null, () => pickOnboard(p), kBadge(lineOf(p.trip)),
      h('span', 'ob-main', h('span', 'ob-head trunc', nameSpan(p.trip.headsign)), h('small', 'ob-next', pickDetail(p))),
      kIcon('right', 16, 'ob-go'))));
    card.append(h('div', 'ob-q', h('b', null, st.picks.length ? 'Which one are you on?' : 'No vehicle found around you'),
      h('span', 'ob-acts', kBtn('ob-x', 'Look again', findOnboard, kIcon('refresh', 16)), kBtn('ob-x', 'Close', resetOnboard, kIcon('close', 16)))),
      h('ul', 'ob-picks', st.walkFirst ? [walk, ...rows] : [...rows, walk]));
  } else if (st.kind === 'fail') {
    const msg = st.why === 'gps' ? 'Waiting for your location' : st.why === 'down' ? (developerMode() ? 'The Kante engine isn’t answering' : 'Live vehicles unavailable right now')
      : `No way on from ${st.line ? lineLabel(KANTE_LIVE.journeyLike(st.line)) : 'that vehicle'}`;
    sayOnboard(msg);
    card.append(h('div', 'ob-q', h('span', null, msg),
      h('span', 'ob-acts', kBtn('pill-btn small', null, findOnboard, kIcon('refresh', 16), 'Try again'), kBtn('ob-x', 'Close', resetOnboard, kIcon('close', 16)))),
      ...(st.why !== 'noroute' ? [h('ul', 'ob-picks', walkRow())] : []));
  } else {
    card.classList.add('chosen');
    card.append(optionRow(st.conn, nowMs()), kBtn('ob-link', null, findOnboard, 'Not this vehicle?'));
  }
  return card;
}
// "I'm walking": not on a vehicle, back to the journeys from where you are
function walkRow() {
  return h('li', null, kBtn('ob-pick', null, walkingOnboard, h('span', 'ob-ic sm', kIcon('walk', 18)),
    h('span', 'ob-main', h('span', 'ob-head trunc', 'I’m walking'), h('small', 'ob-next trunc', 'Not on a vehicle · journeys from here')),
    kIcon('right', 16, 'ob-go')));
}
// Under a vehicle to pick: its next stop, how far it is from you, and which way it goes against yours (by GPS; else
// whether it heads for your destination)
function pickDetail(p: OnboardPick) {
  // (short, and the line may wrap: which way it goes is what tells two of one line apart)
  const way = p.track ? 'moving with you' : p.turn != null ? (p.turn <= 45 ? 'your way' : p.turn >= 135 ? 'the other way' : null)
    : p.toward != null ? (p.toward ? 'heading your way' : 'heading away') : null;
  const rest = [p.distM != null ? fmtDist(p.distM) : null, way].filter(Boolean).join(' · ');
  // (the next stop's name as written: never sent to the page's translation, translate.ts NAMES)
  return p.next ? ['Next: ', h('b', 'stop-name', p.next), rest && ` · ${rest}`] : [rest];
}
// Open a journey as a row tapped in the list does (the journey from on board)
export function openJourney(conn: Journey) { openOption(conn); }
function listHead() {
  const o = journey.options!;
  let title = h('h2', 'trunc', 'Journeys'); // (an h1 here is a place name, which the translator leaves alone)
  if (o.walk && o.list.length) {
    // public transport (its quickest journey) · on foot
    const tab = (key: JourneyTab, icon: KIconName, secs: number, label: string) => {
      const b = kBtn(journey.tab === key ? 'on' : '', `${label}, ${kDur(secs)}`, () => setJourneyTab(key), kIcon(icon, 20), kDur(secs));
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(journey.tab === key));
      return withAct(b, 'tab-' + key);
    };
    title = h('div', 'tabs', tab('pt', 'rail', Math.min(...o.list.map(connSecs)), 'Public transport'), tab('walk', 'walk', connSecs(o.walk), 'On foot'));
    title.setAttribute('role', 'tablist');
    title.setAttribute('aria-label', 'How to travel');
  }
  // (a phone held sideways: the raised list steps the search card aside, and with it the time chip; this is its way
  // in, shown only then, index.html)
  const when = withAct(kBtn('round-btn when-btn', 'Change the time: ' + (document.getElementById('whenText')?.textContent || 'Leave now'),
    () => document.getElementById('whenChip')?.click(), kIcon('clock', 18)), 'when');
  const acts = sheetActions();
  acts.prepend(when);
  return h('div', 'jhead', h('div', 'sheet-title', title, acts));
}
function listBody() {
  const o = journey.options!, now = nowMs(), frag = document.createDocumentFragment();
  const ob = onboardCard();
  if (ob) frag.append(ob);
  if (journey.tab === 'walk' && o.walk) {
    frag.append(walkCard(o.walk), h('div', 'list-end'));
    return frag;
  }
  const more = (dir: JourneyMoreDir) => {
    const b = kBtn('more', null, () => loadMoreJourneys(dir), kIcon(dir === 'earlier' ? 'up' : 'down', 16),
      journey.more === dir ? `Loading ${dir} journeys…` : cap(dir));
    b.disabled = !!journey.more;
    return b;
  };
  // the add-ons' other ways to make the trip (the ski add-on's "Ski down", "Ski there"), above the journeys
  if (journey.origin && journey.dest) {
    const trip = { origin: journey.origin, dest: journey.dest, query: journey.query, options: o };
    frag.append(...SLOTS.render('journey.optionRows', (row) => row(trip)));
  }
  if (o.earlier) frag.append(more('earlier'));
  const ol = h('ol', 'journeys');
  let lastDay = 'Today';
  o.list.forEach((conn) => {
    const day = dayLabel(conn.t0);
    ol.append(h('li', null, day !== lastDay ? h('div', 'day-sep', day) : null, optionRow(conn, now)));
    lastDay = day;
  });
  frag.append(ol);
  if (o.later) frag.append(more('later'));
  frag.append(h('div', 'list-end'));
  return frag;
}
// Make one of the journeys the one on the map (and the one the sheet is about, once it is opened)
function showOption(conn: Journey) {
  if (conn === journey.conn || !journey.dest) return;
  const id = ++journey.req; // what was still being fetched for the last one is dropped
  openDirs.clear();
  openStops.clear();
  openWays.clear();
  renderJourney(conn, journey.dest.title);
  refineJourney(id);
  livePoll(); // live times for its rides at once
}
// A row tapped: that journey, as before (the header gets a way back to the list, and so does Back)
function openOption(conn: Journey) {
  showPicked(conn);
  tripOpened();
}
/** That journey of the list opened (a row tapped, or Forward or a reload to it: journey-nav.ts). */
export function showPicked(conn: Journey) {
  journey.list = false;
  if (conn === journey.conn) renderSheet();
  else showOption(conn);
  setDetent('low', true); // the map with that journey, its times, and Start
}
/** The journeys to choose from again (the header's way back, and Back). */
export function showOptions() {
  if (optionCount() < 2) { tripClosed(); return; }
  stopFollowing(); // the journeys to choose from on the map
  journey.list = true;
  tracking.viaAsk++; // (a question on the via asked of the trip before: back to the same one, it is answered no more)
  tripClosed();
  sheet.focus = null;
  if (!journey.overview) { journey.overview = true; refreshRouteHighlight(); }
  renderSheet();
  if (sheetDetent === 'low') setDetent(overSearch() ? 'full' : 'mid', true); // (on a short screen the middle shows no journey)
  else fitJourney();
}
function setJourneyTab(tab: JourneyTab) {
  const o = journey.options;
  if (!o || tab === journey.tab) return;
  journey.tab = tab;
  const conn = tab === 'walk' ? o.walk : o.best !== o.walk && !rideCancelled(o.best) ? o.best : o.list.find((c) => !rideCancelled(c)) || o.list[0];
  if (conn && conn !== journey.conn) showOption(conn);
  else renderSheet();
}
// "Earlier" / "Later": more journeys for the same trip (from the Kante engine)
export async function loadMoreJourneys(dir: JourneyMoreDir) {
  const o = journey.options;
  if (!o || journey.more) return;
  journey.more = dir;
  renderBody();
  const had = new Set(o.list.map((c) => c.id)), left = viaLeftOut(o);
  let failed = false;
  try { await KanteJourney.more(o, dir); }
  catch (e) { failed = true; }
  // none later, and the last one listed is on the timetable's last day: it ends there, and the list says so (the
  // button did nothing before)
  const ends = !failed && dir === 'later' && !o.list.some((c) => !had.has(c.id)) ? await timetableEnd(o.list[o.list.length - 1]) : null;
  if (o !== journey.options) return; // another trip has been planned meanwhile
  journey.more = null;
  if (ends) {
    o.later = false;
    if (o.request) o.request.later = null;
  }
  // (said while the list is on show: a journey of it opened meanwhile has its own messages, its question on the via)
  if (!journey.list) return;
  if (failed) showToast(`${cap(dir)} journeys could not be loaded.`);
  else if (ends) showToast(`No later journeys: the timetable ends on ${ends}.`);
  else if (viaLeftOut(o) && !left) sayViaLeftOut();
  renderBody();
}
/** The timetable's last day, written out, when this journey leaves on it or after it (else null). */
async function timetableEnd(last: Journey | undefined) {
  const meta = last ? await KANTE.ready().catch(() => null) : null;
  if (!last || !meta?.validTo || swissDate(last.t0) < meta.validTo) return null;
  return dayLabel(fromSwiss(meta.validTo, '12:00')).replace(/^(Today|Tomorrow)$/, (w) => w.toLowerCase());
}
// The countdowns in the rows ("Leaves in 6 min") move on with the clock
export function refreshList() {
  if (!journey.list || !journey.options) return;
  const fresh = document.createElement('div');
  fresh.append(buildBody());
  if (fresh.innerHTML !== jBody.innerHTML) renderBody();
}

function buildHead(): HTMLDivElement {
  if (journey.list && journey.options) return listHead();
  if (sheet.focus) return stepNav();
  const head = h('div', 'jhead');
  if (!journey.conn) {
    head.append(h('div', 'sheet-title', h('h1', 'trunc', journey.dest ? journey.dest.title : 'Journey'), sheetActions()));
    // the engine could not be reached: a way to ask it again, with the same trip; a custom date/time with no routes: a one-tap way back to Leave now
    const busy = sheet.msg === 'Finding a connection…' || sheet.msg === 'Finding where you are…';
    const action = sheet.retry && journey.dest
      ? withAct(kBtn('pill-btn small', null, retryJourney, kIcon('refresh', 16), 'Try again'), 'retry')
      : !busy && journey.dest && journey.origin && !!KANTE.base && (journey.query.date || journey.query.time)
        ? withAct(kBtn('pill-btn small', null, () => {
          journey.query = { mode: 'dep', date: '', time: '' };
          rememberMode('dep');
          planChanged();
          startJourney(journey.dest!, true);
        }, 'Leave now'), 'now')
        : null;
    if (sheet.msg) head.append(h('div', 'jhead-act', h('span', 'jrow-act gone', sheet.msg), action));
    return head;
  }
  const now = nowMs(), { t0: start, t1: end, own } = spanOf(journey.conn, journeyStart(), journeyEnd());
  const rides = journey.steps.filter((st) => st.type === 'ride');
  const tr = Math.max(0, rides.length - 1);
  const onFoot = () => { const d = walkDist(journey.steps[0]); return d ? `${fmtDist(d)} on foot` : 'On foot'; };
  const following = document.body.classList.contains('following'); // under way: the pill at the top has the two times
  head.append(
    h('div', 'sheet-title',
      optionCount() > 1 && !following ? withAct(kBtn('round-btn', 'All journeys', showOptions, kIcon('back', 18)), 'all') : null,
      legChain(), sheetActions()));
  if (!following) head.append(
    h('div', 'jhead-times', h('b', null, `${fmtTime(start)} – ${fmtTime(end)}`),
      h('span', null, `${kDur((end - start) / 1000)} · ${!rides.length ? onFoot() : tr === 0 ? 'Direct' : `${tr} ${tr === 1 ? 'change' : 'changes'}`}`
        + (SETTINGS.prefs().lessOutside ? ` · ${Math.round(outside(journey.conn).secs / 60)} min outside` : ''))));
  const act = h('div', 'jhead-act');
  // live: off the route, missed a ride, followed by GPS, or a ride under way — otherwise what to do first
  const lp = liveParts(now);
  // your stop is next: a buzz, once a ride, while you follow the trip (alight-buzz.ts)
  if (lp && lp.alight && lp.alightKey && journey.conn) buzzAtStop(journey.conn, lp.alightKey, following, SETTINGS.prefs().alightBuzz);
  const rideNow = rides.some((st) => st.t0 != null && now >= st.t0 && now <= st.t1!);
  // the bell: a notification when it is time to leave, with the screen off too (the Android app: trip-reminders.ts)
  const set = reminders.leaveSet();
  const bell = !following && reminders.offerLeave(now)
    ? withAct(kBtn('round-btn bell' + (set ? ' on' : ''), set ? 'Reminder set: cancel it' : 'Remind me when to leave', () => {
      void reminders.toggleLeave().then((r) => {
        if (r === 'refused') showToast('Notifications are off for this app: allow them in Android’s settings to be reminded.', 8000, appSettingsAction());
        renderHead(true);
      });
    }, kIcon('bell', 18)), 'bell')
    : null;
  // what goes at the row's end: the platform, the hurry, the bell (one, or together)
  const ending = (...items: (HTMLElement | null | undefined)[]) => {
    const got = items.filter((x): x is HTMLElement => !!x);
    if (got.length > 1) act.append(h('span', 'jhead-end', ...got));
    else if (got.length) act.append(got[0]);
  };
  // the live line as a screen reader has it (a line's badge by its label: "Tram 7"); the header is no live region
  const spoken = () => (lp ? lp.parts.map((p) => (p && typeof p !== 'string' ? p.getAttribute('aria-label') ?? p.textContent : p) ?? '').join('') : '');
  if (now > end + 120000) act.append(h('span', 'jrow-act gone', 'This journey has ended'));
  else if (lp && lp.kind === 'off') {
    if (journey.conn) { const text = spoken(); sayTripState(journey.conn, 'off', text.split(' · ')[0], text); }
    act.append(h('span', 'jrow-act late', lp.parts));
    ending(withAct(kBtn('pill-btn small', null, replan, kIcon('refresh', 16), 'Replan'), 'replan'), bell); // (the bell set before: it can still be taken back)
  }
  else if (lp && (lp.kind === 'gps' || (lp.kind === 'est' && rideNow))) {
    if (journey.conn) sayTripState(journey.conn, lp.alight && lp.alightKey ? 'alight' : null, lp.alightKey || '', spoken());
    act.append(h('span', 'jrow-act' + (lp.alight ? ' alight' : ''), lp.parts));
    ending(lp.rest ? h('span', 'jhead-rest' + (lp.restLevel ? ' hurry-' + lp.restLevel : ''), lp.rest) : null, bell);
  } else {
    if (journey.conn) sayTripState(journey.conn, null, '', '');
    const a = firstAction(now, own ? start : null);
    if (a.text) act.append(h('span', 'jrow-act ' + (a.gone ? 'gone' : a.state), a.text, a.gone ? null : kDelay(a.delay!)));
    else if (a.quay || bell) act.append(h('span')); // (the platform or the bell at the row's end all the same)
    ending(a.quay && kPlat(a.quay, true), bell); // (no platform at a stop without signed bays)
  }
  reminders.syncLeave();
  // live times that have stopped coming (in a tunnel, no connection): since when the times above are
  const stale = now <= end + 120000 && (following || rideNow) ? liveStale(now) : null;
  if (following) reminders.syncOngoing(act, stale); // (the lock screen's notification: the same line)
  if (act.childNodes.length) head.append(act);
  if (stale) head.append(h('div', 'jhead-stale', stale));
  return head;
}
// What the sheet is now about, for the focus: the journeys to choose from, one journey, one under way, why there are
// none or that one is being found ('msg'), or neither yet ('wait': nothing to read)
let headKind = '', stepSaid = '', msgSaid = '';
export function renderHead(force?: boolean) {
  const node = buildHead();
  const key = node.outerHTML;
  if (!force && key === sheet.headKey) return; // unchanged: leave it alone (and its buttons pressable)
  // the header emptied (endJourney() in routing.ts): this journey's is new to a screen reader, whatever the last one's was
  if (!sheet.headKey) headKind = stepSaid = msgSaid = '';
  sheet.headKey = key;
  // a button of the header pressed (Next direction, the bell, a tab): the focus on the same button drawn anew, found by
  // what it does (withAct()); one that can no longer be pressed (the last direction), or the heading itself: the heading,
  // or in the walking directions (no heading) the first button that can be
  const was = document.activeElement instanceof HTMLElement && jHead.contains(document.activeElement) ? document.activeElement : null;
  jHead.replaceChildren(node);
  if (was && !was.isConnected) {
    const same = was.dataset.act ? node.querySelector<HTMLButtonElement>(`[data-act="${was.dataset.act}"]`) : null;
    const heading = node.querySelector<HTMLElement>('h1, h2, [role="heading"]');
    if (same && !same.disabled) same.focus({ preventScroll: true });
    else if (heading) focusOn(heading);
    else node.querySelector<HTMLButtonElement>('[data-act]:not(:disabled)')?.focus({ preventScroll: true });
  }
  // a walking direction stepped to: said. Its place in the list and the direction apart: the direction is translated
  // as the screen has it (the same words, already asked for), not sent again inside a new sentence.
  const dir = node.querySelector('.stepnav-text');
  // (a name in it, as written: said as it is, never sent to the translation: dirText())
  const pos = dir?.querySelector('small')?.textContent || '', strong = dir?.querySelector('strong');
  const text = [...(strong?.childNodes || [])].map((n) => (n instanceof Element && n.getAttribute('translate') === 'no' ? { asIs: n.textContent || '' } : n.textContent || ''));
  const said = dir ? `${pos}. ${strong?.textContent || ''}` : '';
  if (said && said !== stepSaid) announce([`${pos}.`, ...text]);
  stepSaid = said;
  const kind = !journey.dest ? '' : journey.list && journey.options ? 'list' : sheet.focus ? 'step'
    : !journey.conn ? (sheet.msg ? 'msg' : 'wait') : document.body.classList.contains('following') ? 'follow' : 'open';
  // why there is no journey, as it changes: "Finding a connection…", then what came of it ("No connection…")
  if (kind === 'msg' && sheet.msg !== msgSaid) announce(sheet.msg);
  msgSaid = kind === 'msg' ? sheet.msg : '';
  if (kind === headKind) return;
  headKind = kind;
  // a screen reader goes on at the sheet's heading (the row or the button pressed is gone)
  if (kind && kind !== 'wait' && kind !== 'step') {
    focusOn(node.querySelector<HTMLElement>('[role="tab"][aria-selected="true"], h1, h2, [role="heading"]'), [jHead.closest('section'), jFoot]);
  }
}

export function placeRow(t: number | null | undefined, name: string, kind: 'from' | 'to' | 'via', note?: string) {
  return h('li', 'tl-row tl-place ' + kind,
    h('span', 'tl-time', h('b', null, fmtTime(t))),
    h('span', 'tl-rail', h('i', kind === 'to' ? 'od-pin' : 'od-ring')),
    h('span', 'tl-name', h('strong', null, name), note ? h('small', null, note) : null));
}
// The journey's via (journey.via): the walk to its place or on from it, the change there or the ride boarded or left
// there (buildBody()), or the stop of the ride that passes it (rideBlock())
const viaAt = () => (journey.via ? viaStep(journey.steps, journey.via.kanteId) : null);
function spareLine({ s, level, extra, short, est, text }: ReturnType<typeof spareOf>) {
  const note = short ? ` — less than your ${extra} min extra change time` : est ? ' — the walk is estimated' : '';
  return h('div', 'spare ' + level, kIcon(level === 'ok' ? 'check' : 'alert', 15),
    level === 'missed' ? h('span', null, h('b', null, est ? `Change may be missed — about ${Math.max(1, Math.round(-s / 60))} min short` : `Missed change — ${kDurExact(-s)} too late`))
      : h('span', null, h('b', null, text), note ? h('small', null, note) : null));
}
function stepRow(d: JourneyDirection, active: boolean, onClick: () => void) {
  const b = kBtn('step' + (active ? ' active' : '') + ' k-' + d.kind, null, (e) => {
    const had = document.activeElement === e.currentTarget;
    onClick();
    // the list is drawn anew with this direction picked: the focus on its row again, not lost on the page (the
    // header says the direction)
    if (had) jBody.querySelector<HTMLElement>('.steps .step[aria-current="step"]')?.focus({ preventScroll: true });
  },
    h('span', 'step-icon', kIcon(STEP_K[d.kind] || 'walk', 18)), h('span', 'step-text', dirText(d)),
    d.from != null && d.to != null ? h('span', 'tag lvl', levelShort(d.from), kIcon('go', 11), levelShort(d.to)) : null);
  if (active) b.setAttribute('aria-current', 'step');
  return h('li', null, b);
}
// What a walk or a change has below its line: the other ways to see it besides the map, from the add-ons (the 3D
// station view in a modelled station; the AR camera is one for the whole trip, in the footer), and its directions.
function walkExtras(st: JourneyWalkStep | JourneyChangeStep, i: number): HTMLElement[] {
  const out: HTMLElement[] = [];
  const views = h('div', 'step-views', ...SLOTS.render('journey.stepViews', (view) => view(st, i)));
  if (views.childNodes.length) out.push(views);
  const dirs = walkDirections(st);
  const expanded = openDirs.has(i) || (!!sheet.focus && sheet.focus.step === i);
  if (dirs.length > 1) {
    const toggle = kBtn('expander', null, () => {
      if (expanded) { openDirs.delete(i); if (sheet.focus && sheet.focus.step === i) sheet.focus = null; } else openDirs.add(i);
      renderSheet();
      const again = jBody.querySelector<HTMLElement>(`.expander[data-dirs="${i}"]`);
      if (again) again.focus({ preventScroll: true });
    }, kIcon(expanded ? 'up' : 'down', 16), expanded ? 'Hide directions' : `Walking directions (${dirs.length})`);
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.dataset.dirs = String(i);
    out.push(toggle);
    if (expanded) out.push(h('ol', 'steps', dirs.map((d, k) => stepRow(d, !!sheet.focus && sheet.focus.step === i && sheet.focus.dir === k, () => focusDir(i, k)))));
  }
  return out;
}
// A change whose two rides share a stretch: the ladder (leeway.ts), headed by the change's own button
function ladder(st: JourneyChangeStep, i: number) {
  const n = st.next;
  // (where it goes, as written: in no aria-label, which goes to the page's translation; the badge says the line)
  const head = kBtn('walk-sum', null, () => goToStep(i),
    h('strong', 'lad-head', 'Change to ', kBadge(n.line), h('span', 'lad-to', kSeen('→ '), kSaid(' to '), nameSpan(n.headsign))), kSaid('. Show on map'));
  head.dataset.step = String(i);
  // what is on the planned change's walk, and what the engine says about it (as walkBlock()); a tight or missed
  // change gets its own line, under the planned stop's row
  const spare = spareOf(st);
  const feats = walkFeatures(st.walks || [], !!SETTINGS.prefs().stepFree);
  const on = feats.text.length || feats.stepFree ? h('div', 'quiet-line', feats.text.join(', ') || null, feats.stepFree ? h('span', 'tag ok', 'Step-free') : null) : null;
  return ladderBlock(st, i, head, [...(on ? [on] : []), ...walkNotes(st, spare), ...walkExtras(st, i)], !journey.overview && journey.step === i, renderBody,
    spare.easy ? null : spareLine(spare));
}
// What the engine says about a walk or change besides its time and length (journey-notes.ts): a change shorter than
// the official change time, when to leave to be early, its alerts, step-free access not checked
// Where a wait at a change is spent: "Wait indoors, 2 min away" when there is time to walk there and back, else what is
// over the platform (a stop OpenStreetMap says nothing about is said to have no known shelter); nothing for a short wait
function waitText(w: OutsideWait) {
  if (w.secs < 120) return '';
  if (w.refuge) return `Wait indoors, ${Math.max(1, Math.round(w.refugeS! / 60))} min away`;
  return w.cover === 'indoor' ? 'Stop indoors' : w.cover === 'under' ? 'Stop underground' : w.cover === 'roof' ? 'Roof at the stop' : 'No roof known at the stop';
}
function walkNotes(st: JourneyWalkStep | JourneyChangeStep, spare: ReturnType<typeof spareOf> | null) {
  const out: HTMLElement[] = [], stepFreeAsked = !!SETTINGS.prefs().stepFree;
  // a change with less time than the timetable's official change time there
  const legs = st.engineWalks || [], lastLeg = legs[legs.length - 1];
  const depMs = st.type === 'change' ? liveMs(st.next.from, 'dep') : null;
  const official = st.type === 'change' ? officialShort(st.t0 != null && depMs != null ? (depMs - st.t0) / 1000 : null, lastLeg && lastLeg.officialMinS) : '';
  // (under a tight or missed change's own warning, plain: one warning is enough)
  if (official) out.push(spare && !spare.easy ? h('div', 'quiet-line', official) : h('div', 'quiet-line warn', kIcon('alert', 14), official));
  // "Less outside": where to wait for the next ride (outside.ts)
  if (st.type === 'change' && journey.conn && SETTINGS.prefs().lessOutside) {
    const k = journey.conn.parts.filter(isRide).indexOf(st.next), w = outside(journey.conn).waits.find((x) => x.ride === k);
    const text = w && waitText(w);
    if (text) out.push(h('div', 'quiet-line', kIcon(w!.refuge || w!.cover !== 'open' ? 'shelter' : 'temp', 14), h('span', null, text)));
  }
  // the walk to the first stop: when to leave, when that leaves time in hand at the stop (the ride now later)
  if (st.type === 'walk' && !st.final && st.nextRide && !st.reroute && st.t0 != null) {
    const early = earlyText(st.t1, liveMs(st.nextRide.s.from, 'dep'));
    if (early) out.push(h('div', 'quiet-line', `Leave by ${fmtTime(st.t0)} ${early}`));
  }
  // what the engine says about this walk (step-free access it could not check); else, asked for step-free ways, the
  // walk's own unmapped parts
  const said = journey.conn ? walkAlerts(journey.conn, legs) : [];
  said.forEach((a) => out.push(h('div', 'quiet-line' + (a.severity <= AlertSeverity.INFO ? '' : ' warn'), kIcon(a.severity <= AlertSeverity.INFO ? 'info' : 'alert', 14), h('span', null, a.text))));
  // (an engine warning there says why; its info, that the walking time is a guess, does not)
  if (!said.some((a) => a.severity > AlertSeverity.INFO) && st.walks && stepFreeUnknown(st.walks, stepFreeAsked)) out.push(h('div', 'quiet-line warn', kIcon('alert', 14), STEP_FREE_UNKNOWN));
  return out;
}
function walkBlock(st: JourneyWalkStep | JourneyChangeStep, i: number) {
  const transfer = st.type === 'change';
  const mins = walkMinOf(st);
  // a walk of a few seconds (to a door), or of none (kept for the stay at the via before it), is "< 1 min", not "0 min"
  const secs = mins ? mins * 60 : Math.max(1, st.walkS || 0);
  const target = walkTarget(st);
  if (transfer) {
    const pq = quayOf(st.prevRide!, 'arr'), nq = quayOf(st.nextRide!, 'dep');
    const samePlace = stopName(st.prev.to) === stopName(st.next.from);
    if (!mins && !(st.lines && st.lines.length) && samePlace && pq.label && pq.word === nq.word && pq.label === nq.label) {
      return h('li', 'tl-row tl-walk same', h('span', 'tl-time'), h('span', 'tl-rail walk'),
        h('div', 'tl-main', h('strong', null, `Change at the same ${nq.word.toLowerCase()}`), spareLine(spareOf(st))));
    }
  }
  const dist = walkDist(st);
  const climb = walkClimb(st);
  const lvl = levelChange(st);
  const pq = (transfer && quayOf(st.prevRide!, 'arr')) as Quay, nq = (transfer && quayOf(st.nextRide!, 'dep')) as Quay;
  const spare = st.type === 'change' ? spareOf(st) : null;
  // what is on the way (the engine's count of steps, escalators and lifts), and whether it is step-free
  const stepFreeAsked = !!SETTINGS.prefs().stepFree;
  const feats = walkFeatures(st.walks || [], stepFreeAsked);
  // (how long the walk takes is in the time column beside it)
  const meta = [
    !mins && transfer && pq.label && nq.label ? (pq.word === nq.word ? `${pq.word} ${pq.label} → ${nq.label}` : `${pq.short} ${pq.label} → ${nq.short} ${nq.label}`) : '',
    dist ? fmtDist(dist) : '',
    climb ? `↑ ${climb} m` : '',
    lvl ? lvl.text.replace(/^Go /, '') : '',
    feats.text.join(', '),
    spare && spare.easy ? spare.text : '',
  ].filter(Boolean).join(' · ');
  const active = !journey.overview && journey.step === i;
  const lead = transfer ? 'Change to' : 'Walk to';
  const rest = `, ${kDur(secs)}${dist ? ', ' + fmtDist(dist) : ''}${climb ? `, ${climb} m uphill` : ''}${feats.text.length ? ', ' + feats.text.join(', ') : ''}${feats.stepFree ? ', step-free' : ''}. Show on map`;
  const line = meta || feats.stepFree ? h('span', 'walk-meta', meta || null, feats.stepFree ? h('span', 'tag ok', 'Step-free') : null) : null;
  // to a platform: one text each, as the app's own translations know them ("Walk to Platform 7", its label); to a
  // place's name: the name as written, in no aria-label (walkTarget()), the rest said in words the eye does not see
  // what its line below shows
  let sum: HTMLButtonElement;
  if (target.name == null) sum = kBtn('walk-sum', `${lead} ${target.words}${rest}`, () => goToStep(i), h('strong', null, `${lead} ${target.words}`), line);
  else {
    line?.setAttribute('aria-hidden', 'true');
    sum = kBtn('walk-sum', null, () => goToStep(i), h('strong', null, `${lead} `, nameSpan(target.name)), kSaid(rest), line);
  }
  sum.dataset.step = String(i);
  const main = h('div', 'tl-main', sum);
  if (st.type === 'change' && !spare!.easy) main.append(spareLine(spare!)); // a tight or missed change gets its own line
  // (on from a via place: its ride gone before the stay there is over and the walk done, by the live times)
  const onward = st.type === 'walk' ? viaSpareOf(journey.steps, i) : null;
  if (onward?.level === 'missed') main.append(spareLine(onward));
  main.append(...walkNotes(st, spare));
  // a walk longer than the maximum walk of Settings (the engine offers it where the journey is far better for it)
  const kind = st.type === 'walk' && (st.via === 'to' ? WalkKind.TO_VIA : st.via ? WalkKind.FROM_VIA : st.final ? WalkKind.EGRESS : WalkKind.ACCESS);
  if (kind && journey.conn && KanteJourney.longWalks(journey.conn).has(kind)) {
    main.append(h('div', 'spare tight', kIcon('alert', 15), h('span', null, h('b', null, 'Longer than your maximum walk'),
      h('small', null, ` — ${SETTINGS.prefs().maxWalkMin} min`))));
  }
  main.append(...walkExtras(st, i));
  return h('li', 'tl-row tl-walk' + (active ? ' active' : ''),
    h('span', 'tl-time', h('small', null, kDur(secs))),
    h('span', 'tl-rail walk', kIcon('walk', 18)),
    main);
}

// Where to stand: what the boarding row above it does not say (which side of the road, the sectors, the level,
// the way the vehicle leaves). One row; a tap shows the boarding point on the map. Nothing when nothing is known.
function standCard(st: JourneyRideStep, i: number) {
  const q = quayOf(st, 'dep'), edge = q.edge;
  const bearing = q.travel;
  const side = edge && edge.side ? cap(edge.side) : ''; // the engine names the street
  const level = edge && edge.level ? `Level ${levelShort(edge.level)}` : '';
  const next = st.s.stops[1] && stopName(st.s.stops[1]);
  // boarding without steps, for a traveller who asked for step-free ways
  const acc = SETTINGS.prefs().stepFree && st.s.from.quay?.access ? ACCESS[st.s.from.quay.access] ?? null : null;
  let compass = null;
  if (next && bearing != null) {
    compass = h('span', 'stand-compass', kIcon('arrow', 14));
    compass.style.transform = `rotate(${bearing}deg)`;
    compass.setAttribute('role', 'img');
    compass.setAttribute('aria-label', `Leaves towards the ${compassWord(bearing)}`);
  }
  const nextEl = next ? h('b', 'stop-name', slashBreaks(next)) : null;
  if (nextEl) nextEl.translate = false;
  const info = h('span', 'stand-info',
    side ? h('span', 'stand-side', side) : null,
    q.sectors || level || acc ? h('span', 'stand-tags',
      q.sectors ? h('span', 'tag strong', `${q.sectors.replace(/[^A-Za-z0-9]/g, '').length === 1 ? 'Sector' : 'Sectors'} `, nameSpan(q.sectors)) : null,
      level ? h('span', 'tag', level) : null,
      acc ? h('span', 'tag' + (acc.ok ? ' ok' : ' warn'), acc.text) : null) : null,
    // (before boarding "Next stop" read as the stop you are at: this is the one after it, to tell the direction by)
    nextEl ? h('span', 'stand-dir', compass, h('span', null, 'Then stops at ', nextEl)) : null,
    q.planned ? h('span', 'stand-note warn', kIcon('alert', 16), `Changed today: ${q.word} ${q.label} (was ${q.planned})`) : null,
    !edge ? h('span', 'stand-note', kIcon('info', 16), 'Platform or bay unknown. Map pin shows the stop.') : null);
  if (!info.childNodes.length) return null;
  const card = kBtn('stand', null, () => showQuay(i), info, kIcon('map', 18, 'stand-go'));
  card.title = 'Show on map';
  card.dataset.step = String(i);
  return card;
}
// A journey opened again that could not be planned (no connection, after Android started the app again or a reload):
// the copy kept of it as it was last seen (journey-copy.ts), until it is planned again
function copyCard(c: JourneyCopy) {
  const list = h('ol', 'jcopy-list', c.rides.map((r) => h('li', null,
    h('span', null, h('b', null, r.dep), ' ', h('b', null, r.line), ' from ', nameSpan(r.from), r.fromAt ? `, ${r.fromAt}` : ''),
    h('span', null, h('b', null, r.arr), ' at ', nameSpan(r.to), r.toAt ? `, ${r.toAt}` : ''))));
  return h('div', 'jcopy', h('p', 'jcopy-head', `Your journey as it was at ${fmtTime(c.at)}`), list);
}
// Scheduled time; a delay follows as "+4 min" in the alarm colour
function callTime(stop: StopCall, which: StopTime, strong?: boolean) {
  const t = planMs(stop, which) || planMs(stop, which === 'dep' ? 'arr' : 'dep');
  if (!t) return h('span', 'tl-time');
  return h('span', 'tl-time', strong ? h('b', null, fmtTime(t)) : h('span', null, fmtTime(t)), kDelay(lateMin(stop, which)));
}
// Real-time state as a word, never by colour alone
function liveTag(st: JourneyRideStep) {
  const p = hasForecast(st.s.from, 'dep') || hasForecast(st.s.to, 'arr');
  return h('span', 'live-tag ' + (p ? 'predicted' : 'timetable'), p ? h('i', 'live-dot') : kIcon('clock', 12), p ? 'Live times' : 'Timetable');
}
// The line and where it goes: a tap follows its vehicle on the map (vehicle-follow.ts), a second tap stops
function rideLine(st: JourneyRideStep, i: number) {
  const j = st.s.line, on = followsRide(st.s);
  const head = h('span', 'ride-head', slashBreaks(st.s.headsign));
  head.setAttribute('translate', 'no');
  // "Follow Bus 10 to <where it goes> on the map", said from what is drawn (the badge says the line), the name as
  // written: in no aria-label, which goes to the page's translation (pressed or not: aria-pressed)
  const cue = h('span', 'follow-cue', on ? 'Following' : 'Follow');
  cue.setAttribute('aria-hidden', 'true');
  const b = kBtn('ride-line follow' + (on ? ' on' : ''), null, () => toggleRide(i),
    kSaid('Follow '), kBadge(j, 'lg'), kIcon('go', 14), kSaid(' to '), head, kSaid(' on the map'), cue);
  b.setAttribute('aria-pressed', String(on));
  b.dataset.followStep = String(i);
  return b;
}
function rideBlock(st: JourneyRideStep, i: number) {
  const s = st.s, j = s.line, mode = modeOf(j.category);
  const list = s.stops;
  // a ladder at either end draws the stops the two rides share, the boarding or the getting off with them
  const { before, after } = laddersAround(journey.steps, i);
  const [lo, hi] = ownStops(s, before, after);
  const t0 = before ? liveMs(before[before.length - 1].board, 'dep') : st.t0, t1 = after ? liveMs(after[0].alight, 'arr') : st.t1;
  // the ride you are on already (a journey from on board): no boarding, only where you get off
  const aboard = isOnboard(journey.conn) && journey.steps.find((x) => x.type === 'ride') === st;
  const li = lineVars(h('li', 'tl-ride' + (before ? ' from-ladder' : '') + (after ? ' into-ladder' : '')), j);
  if (!before) li.append(h('div', 'tl-row board',
    aboard ? h('span', 'tl-time', h('b', null, 'Now')) : callTime(s.from, 'dep', true),
    h('span', 'tl-rail ride first', h('i', 'tl-node', kIcon(MODE_K[mode] || 'bus', 15))),
    aboard ? h('span', 'tl-name', h('strong', null, 'Already on ', kBadge(j)), h('small', 'tl-cue', 'since ', nameSpan(stopName(s.from))))
      : h('span', 'tl-name', h('strong', null, slashBreaks(stopName(s.from)))),
    aboard ? null : kPlat(quayOf(st, 'dep'))));
  // cancelled (as planned, or by the trip's live data); a ride that runs every so often rather than to a timetable
  // (journey-notes.ts)
  const cancelled = rideCancelled({ parts: [s] });
  const headway = headwayText(s);
  // Where the vehicle goes on as another line or to another place (journey-notes.ts): the stop's place in `stops` and
  // the line it goes on as. The ride is then drawn a line at a time: at that stop a row headed "Stay on board", then the
  // line it becomes with its own card, its own stops and its colour. One a ladder's rows draw (a stop the two rides
  // share) has no row of its own: it is said under the line instead.
  const turns = continuesAs(s, (l) => lineLabel(KanteJourney.line(l.line, l.headsign)))
    .map((l) => ({ k: s.seqIdx[s.legs.indexOf(l)].get(l.from!.seq) ?? -1, line: KanteJourney.line(l.line, l.headsign), to: l.headsign }));
  // the via station, passed seated (not where it is boarded or left: a row of its own, buildBody()): said under the
  // line, and its stop's row marked
  const vs = viaAt(), viaK = vs && vs.i === i && vs.k && vs.k < list.length - 1 ? vs.k : undefined, viaCall = viaK != null ? list[viaK] : null;
  const shown = turns.filter((t) => t.k >= lo && t.k < hi);
  const goesOn = turns.filter((t) => !shown.includes(t));
  // the line the vehicle is at stop k; a row of another line than the one boarded has that line's colours
  const lineAt = (k: number) => turns.filter((t) => t.k <= k).pop()?.line || j;
  const asLine = <E extends HTMLElement>(row: E, k: number) => (lineAt(k) === j ? row : lineVars(row, lineAt(k)));
  // A line's part of the ride (n: 0 the line boarded, then one a turn): its stops in between ([a, b) in `stops`, folded
  // on their own), how many stops it goes and how long. Their stops and minutes add up to the ride's.
  const part = (n: number) => {
    const a = n ? shown[n - 1].k + 1 : lo, b = n < shown.length ? shown[n].k : hi;
    const key = n ? `${i}.${n}` : i, open = openStops.has(key);
    // (to the stop of the next turn, or where you get off; a ladder's rows count that one)
    const count = b - a + (n < shown.length || !(before || after) ? 1 : 0);
    const from = n ? liveMs(list[shown[n - 1].k], 'dep') : t0, to = n < shown.length ? liveMs(list[shown[n].k], 'arr') : t1;
    const dur = kDur(Math.max(0, ((to || 0) - (from || 0)) / 1000));
    const sum = b > a ? kBtn('expander', null, () => {
      if (open) openStops.delete(key); else openStops.add(key);
      renderBody();
      jBody.querySelector<HTMLElement>(`.expander[data-stops="${key}"]`)?.focus({ preventScroll: true }); // (drawn anew)
    }, kIcon(open ? 'up' : 'down', 16), `${count} ${count === 1 ? 'stop' : 'stops'} · ${dur}`)
      : h('span', 'quiet-line', count ? `Non-stop · ${dur}` : dur);
    if (sum instanceof HTMLButtonElement) { sum.setAttribute('aria-expanded', String(open)); sum.dataset.stops = String(key); }
    const rows = open ? list.slice(a, b).map((stop, m) => asLine(h('div', 'tl-row mid' + (a + m === viaK ? ' via' : ''),
      h('span', 'tl-time', h('span', null, fmtTime(liveMs(stop, 'arr') || liveMs(stop, 'dep')))),
      h('span', 'tl-rail ride', h('i', 'tl-stopdot')),
      h('span', 'tl-name', slashBreaks(stopName(stop))),
      stop.onRequest ? h('small', 'tl-note', 'On request') : null), a + m)) : [];
    return { sum, rows };
  };
  const first = part(0);
  li.append(h('div', 'tl-row', h('span', 'tl-time'), h('span', 'tl-rail ride'),
    h('div', 'tl-main',
      cancelled ? h('div', 'spare missed', kIcon('alert', 15), h('b', null, 'Cancelled')) : null,
      aboard ? null : standCard(st, i),
      aboard ? null : boardingStrip(st),
      rideLine(st, i),
      // (one sentence for the translator; the line and where it goes as on the signs)
      goesOn.map((g) => h('div', 'quiet-line', h('span', null, 'Stay on board, it goes on as'), kBadge(g.line), kIcon('go', 12), nameSpan(g.to))),
      viaCall ? h('div', 'quiet-line', kIcon('stay', 14), h('span', null, 'Via'), nameSpan(stopName(viaCall)), h('b', null, fmtTime(liveMs(viaCall, 'arr') || liveMs(viaCall, 'dep')))) : null,
      headway ? h('div', 'quiet-line', kIcon('clock', 14), headway) : null,
      h('div', 'ride-sum', first.sum, liveTag(st)),
      // the other ways to do this ride (one line, a tap lists them)
      aboard ? null : rideWays(st, i, !journey.steps.slice(i + 1).some((x) => x.type === 'ride'), renderBody))),
    ...first.rows);
  // each turn: the stop, the rail fading from the line before into the next under a "stay on board" arrow (not a node:
  // no change of vehicle), then the next line's card as the first (the first's Follow follows the vehicle on)
  shown.forEach((t, n) => {
    const next = part(n + 1);
    li.append(lineVars(h('div', 'tl-row turn',
      callTime(list[t.k], 'arr', true),
      lineVars(h('span', 'tl-rail ride turn', h('i', 'tl-stay', kIcon('stay', 15))), lineAt(t.k - 1)),
      h('span', 'tl-name', h('strong', 'stay-head', 'Stay on board'), h('span', 'stay-at', 'at ', h('b', null, nameSpan(stopName(list[t.k])))))), t.line));
    const head = h('span', 'ride-head', slashBreaks(t.to));
    head.setAttribute('translate', 'no');
    li.append(lineVars(h('div', 'tl-row', h('span', 'tl-time'), h('span', 'tl-rail ride'),
      h('div', 'tl-main', h('div', 'ride-line follow then', kBadge(t.line, 'lg'), kIcon('go', 14), head), h('div', 'ride-sum', next.sum))), t.line),
      ...next.rows);
  });
  // where to get off, said in so many words (the time beside it is when); in a ladder, its rows say it
  if (!after) li.append(asLine(h('div', 'tl-row alight', callTime(s.to, 'arr', true), h('span', 'tl-rail ride last', h('i', 'tl-enddot')),
    h('span', 'tl-name', h('small', 'tl-cue', 'Get off at'), h('strong', null, slashBreaks(stopName(s.to)))), kPlat(quayOf(st, 'arr'))), list.length - 1));
  return li;
}
// How much walking the journey has in all (nothing for a journey without any)
function footNote() {
  const walks = journey.steps.filter((st) => st.type === 'walk' || st.type === 'change');
  const mins = walks.reduce((sum, st) => sum + walkMinOf(st), 0);
  if (mins <= 0) return null;
  const dists = walks.map(walkDist);
  const dist = dists.every((d) => d != null) ? dists.reduce((a, b) => a + b, 0) : null;
  return h('p', 'foot-note', `Total walking: ${kDur(mins * 60)}${dist ? ` (${fmtDist(dist)})` : ''}`);
}
function buildBody() {
  if (journey.list && journey.options) return listBody();
  const frag = document.createDocumentFragment();
  const shared = journey.shared;
  if (shared) {
    // (the sender's description, until the journey is planned: its stops' names in it, and the destination's subtitle,
    // an address: as written, never sent to the page's translation)
    const said = !journey.conn && shared.description ? nameSpan(shared.description) : h('span', null, journey.conn ? journeyHeadline() : sharedWhen(shared));
    frag.append(h('div', 'shared-summary', h('strong', null, 'Shared journey'), said,
      shared.to.subtitle ? nameSpan(shared.to.subtitle) : null,
      journey.conn && journey.sharedBySender ? h('span', null, "Timed with the sender's settings: your walks and changes may take longer.") : null));
  }
  // (reopened, a saved or reloaded one: not shown as shared, still timed for the sender)
  else if (journey.conn && journey.sharedBySender) frag.append(h('p', 'foot-note', "Timed with the sender's settings: your walks and changes may take longer."));
  if (!journey.conn) {
    if (shared) {
      // (in a row of their own: side by side, 8 px apart)
      frag.append(h('div', 'shared-acts', journey.options ? kBtn('pill-btn', null, () => {
        const opts = journey.options;
        if (!opts) return;
        journey.shared = null;
        journey.list = optionCount() > 1;
        journey.tab = opts.best === opts.walk ? 'walk' : 'pt';
        showOption(opts.best);
      }, 'See available routes') : null, kBtn('pill-btn', null, shareJourney, kIcon('share', 18), 'Share journey')));
      return frag;
    }
    if (sheet.msg === 'Finding a connection…') for (let k = 0; k < 4; k++) frag.append(h('div', 'skeleton'));
    else if (journey.dest && sheet.retry) { const c = copyFor(journey.dest.title); if (c) frag.append(copyCard(c)); } // (planned again once it can be)
    else if (journey.dest && !sheet.retry) { const ob = onboardCard(); if (ob) frag.append(ob); } // none from here: maybe from on board
    return frag;
  }
  // one journey only (no list to choose from, where the card is): the card above it; the journey from on board is the
  // one, with a way to say it is the wrong vehicle
  if (optionCount() < 2) {
    if (!isOnboard(journey.conn) || onboardState().kind !== 'chosen') { const ob = onboardCard(); if (ob) frag.append(ob); }
    else if (canOnboard()) frag.append(kBtn('ob-link', null, findOnboard, 'Not this vehicle?'));
  }
  // (while stepping through directions, the header's own button leads back to the whole journey)
  if (!journey.overview && !sheet.focus) frag.append(kBtn('pill-btn overview-btn', null, overview, kIcon('map', 16), 'Show full journey'));
  // the engine's alerts that no step says by itself (journey-notes.ts), most serious first
  topAlerts(journey.conn).forEach((a) => frag.append(h('p', 'notice ' + a.severity, kIcon('alert', 16), h('span', null, a.text))));
  // (the journey on show planned without the via, the engine taking it for an end of the journey: none in it to say)
  const via = journey.conn?.viaLeftOut ? null : journey.via, vs = viaAt();
  // planned through the via, its stop skipped since (live) or not walked to: said, as the journey goes there no more
  if (via && !vs) frag.append(h('p', 'notice', kIcon('alert', 16), h('span', null, 'No longer goes through ', h('b', 'stop-name', via.title))));
  const tl = h('ol', 'tl');
  // the add-ons' rows at either end (the way on skis down to the first stop, or on from the last), around core's own
  const conn = journey.conn, ends = (at: 'start' | 'end') =>
    SLOTS.render('journey.ends', (rows) => rows({ conn, at, time: at === 'start' ? journeyStart() : journeyEnd() })).flat();
  tl.append(...ends('start'));
  const first = journey.steps[0];
  if (first && first.type === 'walk') tl.append(placeRow(first.t0, journey.from, 'from'));
  const va = via && viaArrival(journey.steps, via.kanteId, via.stayS);
  journey.steps.forEach((st, i) => {
    // the via, with the least stay asked for: after the walk to its place, before the walk on from it (a ride left you
    // there); before the change at a via station or the first ride boarded there (walked to from the start); after
    // the walk of a change that leads there from another station, and after the last ride that leaves you there (the
    // destination walked to from there)
    const walkedTo = st.type === 'change' && !!st.walkMin && st.prev.to?.quay?.stationId !== via?.kanteId;
    const end = !via || !vs || vs.i !== i ? null : vs.walk ? (vs.walk === 'to' ? 'after' : 'before')
      : vs.k == null ? (walkedTo ? 'after' : 'before') : vs.k === 0 ? 'before'
        : st.type === 'ride' && vs.k === st.s.stops.length - 1 ? 'after' : null;
    const viaRow = () => placeRow(va ? va.t : end === 'after' ? st.t1 : st.t0, via!.title, 'via', via!.stayS ? `Via · stay at least ${kDur(via!.stayS)}` : 'Via');
    if (end === 'before') tl.append(viaRow());
    if (st.type === 'ride') tl.append(rideBlock(st, i));
    else if (st.type === 'change' && ladderOf(st).length) tl.append(ladder(st, i));
    else if (st.type === 'walk' || st.type === 'change') tl.append(walkBlock(st, i));
    if (end === 'after') tl.append(viaRow());
  });
  const last = journey.steps.filter((st) => st.type !== 'arrive').pop();
  if (last && last.type === 'walk' && last.final) tl.append(placeRow(journeyEnd(), journey.dest ? journey.dest.title : 'Destination', 'to'));
  tl.append(...ends('end'));
  const note = footNote();
  frag.append(tl, ...(note ? [note] : []), h('div', 'sheet-end'));
  return frag;
}
// the list of journeys last drawn: a new one (another plan, not more journeys loaded into it) opens at its top
let bodyFor: JourneyOptions | null = null;
function renderBody() {
  if (!sheet.focus) jBody.style.paddingBottom = '';
  const sc = sheetDetent === 'full' && journeyEl.classList.contains('sheet-scroll-all') ? journeyEl : jBody;
  const top = sc.scrollTop;
  jBody.replaceChildren(buildBody());
  const fresh = journey.list && !!journey.options && journey.options !== bodyFor;
  if (journey.list) bodyFor = journey.options;
  sc.scrollTop = fresh ? 0 : top;
  if (fresh) requestAnimationFrame(() => showChosen());
}
// A new list: the journey chosen for it (the one on the map) in sight, should it be out of sight further down, as one
// to arrive by a time can be (the latest before it, below the earlier ones). The sheet half up runs off the screen, so scrolling it
// cannot bring a row that far down into sight: it goes all the way up for it then (after its move, again).
function showChosen(raised = false) {
  const row = jBody.querySelector<HTMLElement>('.jrow.shown');
  if (!row || !journey.list) return;
  const sc = sheetDetent === 'full' && journeyEl.classList.contains('sheet-scroll-all') ? journeyEl : jBody;
  const b = sc.getBoundingClientRect(), r = row.getBoundingClientRect();
  const bottom = Math.min(b.bottom, window.innerHeight); // (the part of the sheet on the screen)
  // The soonest, first in the list, is where a list starts anyway: the sheet as it is, a peek of it at mid height.
  if (row === jBody.querySelector('.jrow') || r.bottom <= bottom) return;
  const topInset = sc === journeyEl ? 34 : 8;
  const room = sc.scrollHeight - sc.clientHeight - sc.scrollTop;
  const need = Math.min(r.bottom - bottom + 12, r.top - b.top - topInset);
  if (need <= room || raised || sheetDetent === 'full') { sc.scrollTop += need; return; }
  setDetent('full');
  setTimeout(() => showChosen(true), 360); // (the sheet's move: .32 s)
}
// what the footer was drawn for: it is drawn again only when one of these changed (or an add-on came or went)
let ticketFoot: { conn: Journey; tracking: boolean; following: boolean; slots: number; bar: HTMLElement; refresh?: () => void } | null = null;
export function renderFoot() {
  if (!journey.conn || journey.list) { jFoot.replaceChildren(); ticketFoot = null; return; }
  const tracking = SETTINGS.prefs().fareTracking;
  const following = document.body.classList.contains('following');
  const slots = SLOTS.version;
  if (ticketFoot?.conn === journey.conn && ticketFoot.tracking === tracking && ticketFoot.following === following
    && ticketFoot.slots === slots && ticketFoot.bar.isConnected) { refreshSave(); return; } // (live times change the journey in place)
  const ticket = ticketLink();
  const pricing = fareRow(!!ticket);
  // the fare sits at the end of the bar; an add-on's fare row with a form (the fare optimizer) is a row of its own
  const bar = h('div', 'actionbar',
    // under way: Stop in Start's place (as Back: the journey as it was before Start; only Back and × did it), and
    // the same button, small, brings the map back to where you are on the trip
    following ? kBtn('pill-btn', 'Stop following the trip', () => { if (followLayer.isOpen()) followLayer.close(); else setFollowing(false); }, 'Stop') : null,
    following ? kBtn('round-btn', 'Back to where you are', startFollowing, kIcon('nav', 18))
      : kBtn('pill-btn start', null, startFollowing, kIcon('nav', 18), 'Start'),
    ...SLOTS.render('journey.actions', (action) => action()), // the add-ons' buttons (the AR camera, one for the whole trip)
    ticket,
    kBtn('round-btn', 'Share journey', shareJourney, kIcon('share', 18)),
    saveButton(), // (saved-journeys-ui.ts)
    pricing && !pricing.form ? pricing.row : null);
  // the focus on a button of the bar drawn afresh (Start or Stop pressed, by a keyboard or TalkBack): on the new
  // bar's first (Stop for Start, Start for Stop), else on the button in its place, not lost to the page
  const old = ticketFoot?.bar.isConnected ? ticketFoot.bar : null;
  const focused = old && document.activeElement instanceof HTMLElement && old.contains(document.activeElement)
    ? [...old.querySelectorAll('button, a')].indexOf(document.activeElement) : -1;
  const turned = !!ticketFoot && ticketFoot.following !== following;
  jFoot.replaceChildren(bar, ...(pricing?.form ? [pricing.row, pricing.form] : []));
  ticketFoot = { conn: journey.conn, tracking, following, slots, bar, refresh: pricing?.refresh };
  if (focused >= 0 && (!document.activeElement || document.activeElement === document.body)) {
    const all = bar.querySelectorAll<HTMLElement>('button, a');
    all[turned ? 0 : Math.min(focused, all.length - 1)]?.focus({ preventScroll: true });
  }
}
export function renderSheet() {
  renderHead(true);
  renderBody();
  renderFoot();
  if (document.body.classList.contains('journey-mode')) {
    if (!journey.conn && sheetDetent === 'low' && jBody.querySelector('.jcopy')) placeSheet(overSearch() ? 'full' : 'mid', true);
    else if (sheetDetent === 'low') placeSheet('low', true); // the header's height may have changed
  }
}
let sheetQueued = false, timesQueued = false;
// times: the trip's times have changed too, so the pill, the bar and the footer follow
export function queueSheet(times?: boolean) {
  if (times) timesQueued = true;
  if (sheetQueued) return;
  sheetQueued = true;
  requestAnimationFrame(() => {
    const t = timesQueued;
    sheetQueued = timesQueued = false;
    if (!journey.conn) return;
    renderHead();
    renderBody();
    if (!t) return;
    document.getElementById('jDep')!.textContent = fmtTime(journeyStart());
    updatePillTimes();
    renderBar();
    renderFoot();
  });
}

export function start() {
  // the trips or the travel profile changed, or whether trips are kept: the fare row follows
  PRICING_HISTORY.onChange(() => {
    if (!ticketFoot?.bar.isConnected) return;
    renderFoot();
    ticketFoot?.refresh?.();
  });
  // an add-on came or went: its buttons come or go in the journey on show
  SLOTS.onChange(['journey.stepViews', 'journey.actions', 'journey.fare', 'journey.optionRows', 'journey.ends', 'journey.span'], () => { if (journey.conn) queueSheet(true); });
}
