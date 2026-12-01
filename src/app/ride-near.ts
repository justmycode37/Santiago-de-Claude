// ---- The vehicles around you that may be the one you are on, as candidates for ride-detect.ts ----
// Asked by pill.ts checkRide() (on another vehicle than planned, while a journey is followed) and sheet-content.ts ("I'm on
// board", from the list of journeys): the vehicles in a box around you (GET /api/vehicles), those whose way passes
// near you going your way, and their trips (GET /api/trip), kept a minute.
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { bearingDeg } from '../compass.ts';
import { RIDE_DETECT } from './ride-detect.ts';
import type { RideCandidate } from './ride-detect.ts';

const { cumKm, metres, project } = RIDE_DETECT;
export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
/** A line as two trips are told to be of the same one by: its mode, category and name as the engine has them. */
export const lineKey = (l: KanteLine) => `${l.mode}|${l.category}|${l.name}`;

/** The engine's clock less the phone's (ms), from the last answer of /api/vehicles: fixes are compared with its times. */
export const clock = { offset: 0 };

/** The engine's answers of /api/trip, by trip (kept a minute, 30 at most). */
export const tripCache = new Map<string, { trip: KanteTrip; at: number }>();
function pruneTrips() {
  const now = Date.now();
  for (const [k, t] of tripCache) if (now - t.at > 60000) tripCache.delete(k);
}
/** A trip from the engine, from the cache when it was asked for in the last minute; null when it cannot be had. */
async function tripOf(v: { tripId: string; serviceDate: string }): Promise<KanteTrip | null> {
  const k = tripKey(v), had = tripCache.get(k);
  if (had && Date.now() - had.at <= 60000) return had.trip;
  if (!KANTE) return null;
  const trip = await KANTE.trip(v.tripId, v.serviceDate).catch(() => null);
  if (trip) { tripCache.set(k, { trip, at: Date.now() }); while (tripCache.size > 30) tripCache.delete(tripCache.keys().next().value!); }
  return trip;
}

/** A trip of the engine (/api/trip) as a candidate: its way and every stop it stops at today. */
export function candidateOf(trip: KanteTrip): RideCandidate | null {
  const calls = trip.calls || [];
  if (calls.length < 2 || trip.cancelled) return null;
  let path: LngLat[], kms: number[];
  if (trip.path && trip.pathAt && trip.pathAt.length === calls.length && trip.path.length > 1) {
    path = trip.path;
    const cum = cumKm(path);
    kms = trip.pathAt.map((i) => cum[Math.min(i, cum.length - 1)]);
  } else {
    path = calls.map((c): LngLat => [c.quay.lon, c.quay.lat]);
    kms = cumKm(path);
  }
  const live = (t: number | undefined, d: number | undefined) => (t == null ? null : t + (d || 0));
  const stops = calls.map((c, i) => ({ seq: c.seq, km: kms[i], arr: live(c.arr, c.arrDelayS), dep: live(c.dep, c.depDelayS), skip: !!c.skipped }))
    .filter((s) => !s.skip).map(({ skip, ...s }) => s);
  return { key: tripKey(trip), line: lineKey(trip.line), live: KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(trip)), path, stops };
}
// metres from p to a vehicle's way between two stops: its encoded path where it has one, else the straight line
function toHop(p: LngLat, a: LngLat, b: LngLat, path?: string) {
  let cs: LngLat[] = [a, b];
  if (path) { try { const d = KANTE_LIVE.decodePolyline(path); if (d.length > 1) cs = d; } catch (e) { /* the straight line */ } }
  const q = project(cs, cumKm(cs), p);
  return q ? q.d : Infinity;
}

/** What nearTrips() found: the trips (with when they were asked for), whether too many go your way right beside you
 *  to look at them all (a station's throat), and how many of those picked the engine gave no trip for. */
interface NearTrips { trips: { trip: KanteTrip; at: number }[]; crowded: boolean; missing: number }
/** The trips of the vehicles around `ll` that may be the one you are on. Their positions are worked out from live stop
 *  times, so a fast one can be a kilometre off where it really is: they are picked by how near you are to its way
 *  between the stops before, at and after where it is drawn, going your way (`heading`, when known), not by where they
 *  are drawn. `half`: half the box's side (m); `max`: how many trips to ask for. null: the engine did not answer.
 *  `wide` ("Already on board", sheet-content.ts): ways up to `wayM` from you, and those going another way than you (or, your
 *  way not known, away from `dest`) not left out but asked for after the others as near. */
export async function nearTrips(ll: LngLat, heading: number | null, half: number, max: number,
  wide?: { wayM: number; dest: LngLat | null }): Promise<NearTrips | null> {
  if (!KANTE || !KANTE.base || !KANTE.ok()) return null;
  const kx = 111195 * Math.cos(ll[1] * Math.PI / 180), ky = 111195;
  const box: KanteBbox = [ll[0] - half / kx, ll[1] - half / ky, ll[0] + half / kx, ll[1] + half / ky];
  const sent = Date.now();
  const res = await KANTE.vehicles({ bbox: KANTE_LIVE.bboxParam(box) }).catch(() => null);
  if (!res) return null;
  if (Number.isFinite(res.t)) clock.offset = res.t * 1000 - (sent + Date.now()) / 2;
  const turn = (x: number) => { const d = Math.abs(((x - heading!) % 360 + 360) % 360); return Math.min(d, 360 - d); };
  // (extra journeys, not in the timetable, cannot be planned from on board)
  const all = (res.vehicles || []).filter((v) => !v.extra).map((v) => {
    const d = Math.min(toHop(ll, v.from, v.to, v.hopPath), v.onward ? toHop(ll, v.to, v.onward.to, v.onward.hopPath) : Infinity,
      v.behind ? toHop(ll, v.from, v.from, v.behind.hopPath) : Infinity, v.point ? metres(ll, v.point) : Infinity);
    const standing = v.from[0] === v.to[0] && v.from[1] === v.to[1];
    const hd = v.heading != null ? v.heading : standing ? (v.onward ? bearingDeg(v.to, v.onward.to) : null) : bearingDeg(v.from, v.to);
    return { v, d, hd };
  });
  // (wide: going another way than you, or your way not known, away from your destination, counts as up to 600 m
  // further, and a quarter of how far the vehicle itself is, so the near ones going your way are asked for first)
  const toward = heading ?? (wide && wide.dest ? bearingDeg(ll, wide.dest) : null);
  const awayM = (hd: number | null) => {
    if (hd == null || toward == null) return 0;
    const d = Math.abs(((hd - toward) % 360 + 360) % 360), a = Math.min(d, 360 - d);
    return 300 * (1 - Math.cos(a * Math.PI / 180));
  };
  const picks = all.filter((x) => wide ? x.d <= wide.wayM : x.d <= 400 && (heading == null || x.hd == null || turn(x.hd) <= 100))
    .map((x) => ({ ...x, rank: x.d + (wide ? awayM(x.hd) + 0.25 * metres(ll, x.v.point || x.v.from) : 0) })).sort((p, q) => p.rank - q.rank);
  pruneTrips();
  const got = await Promise.all(picks.slice(0, max).map(async ({ v }) => {
    const trip = await tripOf(v);
    return trip ? { trip, at: tripCache.get(tripKey(v))?.at ?? Date.now() } : null;
  }));
  const trips = got.filter((x): x is { trip: KanteTrip; at: number } => !!x);
  return { trips, crowded: picks.filter((x) => x.d <= 150).length > max, missing: got.length - trips.length };
}
