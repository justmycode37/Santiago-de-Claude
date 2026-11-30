// ---- "Already on board?": the journey from the vehicle you are on now ----
// At the top of the journeys to choose from (sheet-content.ts onboardCard()), a card asks the engine for the journey
// from on board the tram, bus or train you are riding, whichever it is: first which one it is (the vehicles around
// you, ranked by ride-detect.ts rank(): moving with you over the last two minutes first, then by how near each is and
// whether it goes your way, by GPS or else towards your destination), offered as a list with "I'm walking" beside
// them; then, for the one picked, the way on from it (KanteJourney.onboard(): where to get off, and what comes after).
// Nothing is asked until the card is tapped (docs/journeys.md, "Already on board").
import { KANTE } from '../engine.ts';
import { KanteJourney } from '../engine-journey.ts';
import { KANTE_LIVE } from '../live.ts';
import { gpsOn, recentFixList, userLngLat } from './location.ts';
import { RIDE_DETECT } from './ride-detect.ts';
import { candidateOf, clock, nearTrips, tripKey } from './ride-near.ts';
import { openJourney, renderSheet } from './sheet-content.ts';
import { journey, searchState } from './state.ts';
import type { RideMatch, RidePace } from './ride-detect.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import type { JourneyDest } from './state.ts';

const { rank, recentFixes, headingOf, metres, snapshot } = RIDE_DETECT;

/** A vehicle you may be on, to pick: its trip (and when it was asked for), where you are along it, its next stop; how
 *  far its vehicle is from you (m), whether it moves with you (track), and which way it goes against yours (turn,
 *  degrees, by GPS) or, yours not known, whether it heads for your destination (toward). */
export interface OnboardPick { trip: KanteTrip; at: number; match: RideMatch; next: string | null;
  distM: number | null; track: boolean; turn: number | null; toward: boolean | null }
/** What the card shows. */
export type OnboardState =
  | { kind: 'idle' }
  | { kind: 'busy'; what: 'find' | 'plan' }
  /** walkFirst: GPS says you walk (and no vehicle moves with you): "I'm walking" heads the list. */
  | { kind: 'pick'; picks: OnboardPick[]; walkFirst: boolean }
  /** gps: no fresh position; down: the engine did not answer; noroute: no way on from it. (No vehicle near: an empty
   *  pick, with "I'm walking".) */
  | { kind: 'fail'; why: 'gps' | 'down' | 'noroute'; line?: KanteLine }
  | { kind: 'chosen'; conn: Journey; pick: OnboardPick };

/** The plan this is for (the journeys on offer, or the destination when none were found), and where it stands. */
let run: { key: JourneyOptions | JourneyDest; dest: JourneyDest; state: OnboardState; seq: number } | null = null;
const onboardConns = new WeakSet<Journey>();

const planKey = () => journey.options || journey.dest;
function current() {
  const key = planKey();
  if (!key || !journey.dest) return null;
  if (!run || run.key !== key || run.dest !== journey.dest) run = { key, dest: journey.dest, state: { kind: 'idle' }, seq: 0 };
  return run;
}
const set = (r: NonNullable<typeof run>, state: OnboardState) => { r.state = state; renderSheet(); };
/** An answer is still wanted: the same plan, the same destination, and nothing asked since (a newer trip planned
 *  meanwhile would otherwise be replaced by a journey to the old destination). */
const wanted = (r: NonNullable<typeof run>, seq: number) => run === r && seq === r.seq && r.dest === journey.dest && r.key === planKey();

/** The card has a place: the trip starts where you are, now (not from a start picked, nor at another time), and you
 *  are not following a journey already. */
export const canOnboard = () => !!journey.dest && !searchState.tripStart && !journey.query.date && !journey.query.time && !!userLngLat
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
  // which way and how fast you go, by the phone's clock (the engine's is known once it has answered)
  const phone = recentFixList(), win = recentFixes(phone, Date.now());
  const heading = headingOf(win), a = win[0], z = win[win.length - 1];
  const speed = a && z && z.t > a.t ? metres(a.ll, z.ll) / ((z.t - a.t) / 1000) : 0;
  // (wide: a train can be a few minutes' ride from where its live times put it, GPS inside it far off its rails)
  const half = Math.min(4000, Math.max(1500, speed * 180));
  const dest = r.dest.lngLat;
  const res = await nearTrips(userLngLat, heading, half, 12, { wayM: 800, dest });
  if (!wanted(r, seq)) return;
  // (vehicles found, but none of their trips to be had: the engine, not the vehicles)
  if (!res || (!res.trips.length && res.missing)) { set(r, { kind: 'fail', why: 'down' }); return; }
  const byKey = new Map(res.trips.map((t) => [tripKey(t.trip), t]));
  const cands = res.trips.map((t) => candidateOf(t.trip)).filter((c) => !!c);
  const off = clock.offset, now = Date.now() + off;
  const ranking = rank(recentFixList().map((f) => ({ ...f, t: f.t + off })), cands, now, dest);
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
function nextStop(trip: KanteTrip, m: RideMatch) {
  const c = m.nextSeq == null ? null : (trip.calls || []).find((x) => x.seq === m.nextSeq);
  return c ? c.quay.stationName : null;
}

// The journey from on board the trip: asked of the engine with its newest times and where you are along it now
// (a pick may have waited a while: the vehicle has moved on since), then shown like a journey picked from the list
async function plan(r: NonNullable<typeof run>, seq: number, p: OnboardPick) {
  set(r, { kind: 'busy', what: 'plan' });
  let { trip, at, match } = p;
  if (Date.now() - at > 20000) {
    const fresh = KANTE ? await KANTE.trip(trip.tripId, trip.serviceDate).catch(() => null) : null;
    if (!wanted(r, seq)) return;
    if (fresh) {
      trip = fresh; at = Date.now();
      const c = candidateOf(trip), off = clock.offset;
      const s = c && snapshot(recentFixList().map((f) => ({ ...f, t: f.t + off })), c, Date.now() + off);
      if (s && s.match.lastSeq >= match.lastSeq) match = s.match;
    }
  }
  let opts: JourneyOptions | null = null, down = false;
  try { opts = await KanteJourney.onboard(trip, at, match.lastSeq, match.nextSeq, r.dest, (Date.now() + clock.offset) / 1000); }
  catch (e) { down = true; }
  if (!wanted(r, seq)) return;
  if (!opts) { set(r, { kind: 'fail', why: down ? 'down' : 'noroute', line: trip.line }); return; }
  const conn = opts.best, pick = { ...p, trip, at, match };
  onboardConns.add(conn);
  r.state = { kind: 'chosen', conn, pick };
  openJourney(conn);
}

/** The line of a trip as the badges take it. */
export const lineOf = (trip: KanteTrip) => KANTE_LIVE.journeyLike(trip.line, trip.headsign);
