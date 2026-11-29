// The passenger's position is an input to drawing only. Tracking and the "another vehicle" decision
// keep their raw fixes, so a vehicle can't confirm itself or carry someone on after they get off.
import type { KanteShownVehicle } from '../live.ts';
import { KANTE_LIVE } from '../live.ts';
import { lengthOf, makeOf } from '../live-layout.ts';
import { candidateOf, clock, tripKey } from './ride-near.ts';
import { passes, cumKm } from './ride-detect.ts';
import { fixTime, userAccuracy, userLngLat } from './location.ts';
import { journey, tracking } from './state.ts';
import type { Journey, JourneyRide } from '../engine-journey.ts';
import { PassengerFilter } from './passenger-filter.ts';

function encode(points: LngLat[]) {
  let lat = 0, lon = 0, out = '';
  function put(delta: number) {
    let v = delta < 0 ? ~(delta << 1) : delta << 1;
    while (v >= 32) { out += String.fromCharCode(95 + (v & 31)); v >>>= 5; }
    out += String.fromCharCode(63 + v);
  }
  for (const [x, y] of points) {
    const a = Math.round(y * 1e5), b = Math.round(x * 1e5);
    put(a - lat); put(b - lon); lat = a; lon = b;
  }
  return out;
}
function geometry(trip: KanteTrip) {
  const c = candidateOf(trip), path = trip.path, indices = trip.pathAt;
  if (!c || !path || !indices || indices.length !== trip.calls.length) return null;
  const stops = c.stops, cum = cumKm(path);
  const seq = new Map(trip.calls.map((call, i) => [call.seq, i]));
  const hops = stops.slice(1).map((next, i) => {
    const prev = stops[i], a = seq.get(prev.seq)!, b = seq.get(next.seq)!;
    const p = trip.calls[a].quay, q = trip.calls[b].quay;
    return { from: [p.lon, p.lat] as LngLat, to: [q.lon, q.lat] as LngLat, nextSeq: next.seq,
      dep: prev.dep ?? prev.arr!, arr: next.arr ?? next.dep!, hopPath: encode(path.slice(indices[a], indices[b] + 1)) };
  });
  if (!hops.length || hops.some(h => h.dep == null || h.arr == null)) return null;
  return { stops, path, cum, hops };
}
type Sample = { km: number; now: number; speed: number };
type Shape = NonNullable<ReturnType<typeof geometry>>;
let own: { conn: Journey; key: string; trip: KanteTrip; shape: Shape; half: number; filter: PassengerFilter;
  ride: JourneyRide; leg: number; checked: number; updated: number;
  lastDraw?: Sample; lastPrior?: Sample;
  ridingStep: number | null; lastFix: number; ref: number; until: number; explicit: boolean } | null = null;

function refreshShape(a: NonNullable<typeof own>, shape: Shape, trip: KanteTrip, at: number) {
  const old = a.shape;
  if (old.hops.length !== shape.hops.length || old.hops.some((h, i) =>
    h.hopPath !== shape.hops[i].hopPath || old.stops[i].seq !== shape.stops[i].seq || h.nextSeq !== shape.hops[i].nextSeq)) {
    const bySeq = new Map(shape.stops.map(s => [s.seq, s.km]));
    const common = old.stops.filter(s => bySeq.has(s.seq));
    if (common.length >= 2) {
      const kmOnNew = (km: number) => {
        const end = common.findIndex(s => s.km >= km);
        const i = end < 0 ? common.length - 1 : Math.max(1, end);
        const p = common[i - 1], q = common[i];
        const fraction = (km - p.km) / Math.max(1e-8, q.km - p.km);
        return bySeq.get(p.seq)! + fraction * (bySeq.get(q.seq)! - bySeq.get(p.seq)!);
      };
      a.filter.rebase(m => 1000 * kmOnNew(m / 1000));
      a.ref = kmOnNew(a.ref);
      if (a.lastDraw) a.lastDraw.km = kmOnNew(a.lastDraw.km);
      if (a.lastPrior) a.lastPrior.km = kmOnNew(a.lastPrior.km);
    } else {
      a.filter = new PassengerFilter();
      a.lastDraw = a.lastPrior = undefined;
      a.ref = NaN;
    }
  }
  a.shape = shape; a.trip = trip; a.updated = at;
}

export function confirmPassenger(conn: Journey, trip: KanteTrip, km: number, explicit = false, tripAt = Date.now()) {
  const key = tripKey(trip);
  if (own?.conn === conn && own.key === key) {
    own.until = Date.now() + 60000;
    own.explicit ||= explicit;
    if (own.trip !== trip && tripAt >= own.updated) {
      const newer = geometry(trip);
      if (newer) refreshShape(own, newer, trip, tripAt);
    }
    return;
  }
  const ride = conn.parts.find((p): p is JourneyRide => p.type === 'ride' && p.legs.some(l => tripKey(l) === key));
  if (!ride) return;
  const shape = geometry(trip);
  if (!shape) { own = null; return; }
  own = { conn, key, trip, shape, half: lengthOf(makeOf(trip.line)) / 2, filter: new PassengerFilter(),
    ride, leg: ride.legs.findIndex(l => tripKey(l) === key), checked: 0, updated: tripAt, ridingStep: null, ref: km, lastFix: 0, until: Date.now() + 60000, explicit };
}
export function clearAutoPassenger() { if (own && !own.explicit) own.until = 0; }

// A through ride is explicitly one vehicle in the plan. Carry identity across the boundary only
// while still tracked on that ride, with a fresh accepted fix at the common stop. Its new trip
// starts its own kilometre scale. Otherwise rank the vehicles afresh.
export function passengerKey(now = Date.now()): string | null {
  const a = own;
  if (!a || a.conn !== journey.conn || journey.list) return null;
  if (now - a.checked < 1000) return a.key;
  a.checked = now;
  const live = a.ride.live[a.leg], trip = live?.trip;
  if (trip?.cancelled) { own = null; return null; }
  if (trip && trip !== a.trip && live.at > a.updated) {
    const shape = geometry(trip);
    if (!shape) { own = null; return null; }
    refreshShape(a, shape, trip, live.at);
  }
  const next = a.ride.live[a.leg + 1]?.trip;
  const dep = next && KANTE_LIVE.liveDep(next.calls[0]);
  if (next && dep != null && (now + clock.offset) / 1000 >= dep) {
    const track = tracking.track, st = track && journey.steps[track.i];
    const last = a.shape.stops[a.shape.stops.length - 1];
    if (track && !track.off && !track.missed && st?.type === 'ride' && st.s === a.ride &&
      now - a.filter.lastObservation < 15000 && Math.abs(last.km - a.ref) < 0.12 && (a.explicit || now <= a.until)) {
      confirmPassenger(a.conn, next, 0, a.explicit);
    } else { own = null; }
  }
  return own?.key ?? null;
}

// The camera or fallback marker can ask first on the frame that identifies the passenger.
let visibleEngine: (key: string) => KanteShownVehicle | undefined = () => undefined;
export function setPassengerEngineLookup(lookup: typeof visibleEngine) { visibleEngine = lookup; }

export function passengerPlace(key: string, now = Date.now(), engine?: KanteShownVehicle) {
  if (passengerKey(now) !== key || !own) return null;
  const a = own;
  const visible = visibleEngine(key);
  engine ??= visible;
  const track = tracking.track, step = track && journey.steps[track.i];
  if (step?.type === 'ride' && step.s.legs.some(l => tripKey(l) === key)) a.ridingStep = track!.i;
  if (track && (track.arrived || track.off || track.missed || (a.ridingStep != null && track.i > a.ridingStep))) {
    own = null; return null;
  }
  const identified = a.explicit || now <= a.until;
  const { path, cum, hops, stops } = a.shape;
  const sec = (now + clock.offset) / 1000;
  if (sec < hops[0].dep - 180 || sec > hops[hops.length - 1].arr + 30) return null;
  let i = hops.findIndex(h => sec <= h.arr);
  if (i < 0) i = hops.length - 1;
  const h = hops[i], t = Math.max(0, Math.min(1, (sec - h.dep) / Math.max(1, h.arr - h.dep)));
  let prior = stops[i].km + (stops[i + 1].km - stops[i].km) * t;
  if (engine) {
    const n = stops.findIndex(s => s.seq === engine.rec.nextSeq);
    if (n >= 0) {
      const standing = engine.rec.from[0] === engine.rec.to[0] && engine.rec.from[1] === engine.rec.to[1];
      if (standing) prior = stops[n].km;
      else if (n > 0) prior = stops[n - 1].km + (stops[n].km - stops[n - 1].km) * engine.f;
      prior -= KANTE_LIVE.stopInset(engine.rec, engine.f, a.half * 2) / 1000;
      a.lastPrior = { km: prior, now, speed: engine.v || 0 };
    }
  } else if (a.lastPrior && now - a.lastPrior.now < 2000) {
    prior = a.lastPrior.km + (now - a.lastPrior.now) * a.lastPrior.speed / 1e6;
  }
  if (!Number.isFinite(a.ref)) a.ref = prior;
  const at = fixTime();
  let fix;
  if (identified && at > a.lastFix && userLngLat && now - at < 5000 && userAccuracy <= 60) {
    a.lastFix = at;
    const qs = passes(path, cum, userLngLat, Math.max(15, userAccuracy + 12));
    const q = qs.sort((p, q) => Math.abs(p.km - a.ref) - Math.abs(q.km - a.ref))[0];
    if (q) fix = { at, m: q.km * 1000, accuracy: userAccuracy };
  }
  if (visible && !a.lastDraw) a.filter.update(now, prior * 1000, a.half);
  const km = a.filter.update(now, prior * 1000, a.half, fix) / 1000;
  const last = a.lastDraw;
  const speed = last && now > last.now ? Math.max(0, (km - last.km) * 1e6 / (now - last.now)) : last?.speed || 0;
  a.lastDraw = { km, now, speed };
  const age = now - a.filter.lastObservation;
  if (age > 30000 && Math.abs(km - prior) < 0.001) {
    if (!identified) own = null;
    return null;
  }
  if (fix && a.filter.lastObservation === fix.at) a.ref = fix.m / 1000;
  else if (age > 10000) a.ref = km;
  let j = stops.findIndex((s, n) => n > 0 && s.km >= km) - 1;
  if (j < 0) j = hops.length - 1;
  const rec = { ...hops[j], passengerCentre: true, line: a.trip.line, onward: hops[j + 1], behind: hops[j - 1] };
  const f = Math.max(0, Math.min(1, (km - stops[j].km) / Math.max(1e-8, stops[j + 1].km - stops[j].km)));
  return { rec, f, speed, recent: identified && age <= 10000, ll: KANTE_LIVE.pointAtShare(rec, f) };
}
