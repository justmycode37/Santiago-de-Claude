// The train you are walking to, as the station view shows it: its coaches in order, the sectors of the platform each
// one stops in, their class, and how full the forecast says the train will be. docs/train-formation.md
//
//   loadTrain(train, engine) → Promise<TrainShown>: never rejects; what could not be had is left out (coaches null,
//     crowd null). engine: the Kante client (KANTE in engine.ts; passed in so this module loads anywhere, the tests too)
//   parseFormation(formation, uic, toUic?) → TrainCoach[] | null     (pure: the tests feed it made-up answers)
//   parseTripFormation(stops, uic, toUic?) → TrainCoach[] | null      the same from transport.opendata.ch's /v1/formation
//   coachesFor(coaches, cls, wheelchair) → { picks, missing }  where to get on, or why nothing is recommended
//   evuOf(operator) → 'SBBP' | 'BLSP' | … | null          the railway's code in the Train Formation Service
//   sectorList("A-D") → ['A', 'B', 'C', 'D']
//
// Sources, all open data:
//   - the coaches: the Train Formation Service of opentransportdata.swiss (formation/v2/formations_full). It needs a
//     key, so the app asks the Kante engine (GetFormation, which holds the key: kante/engine/crates/server/src/
//     formation.rs). When the engine has none for the train (or none with this stop), or cannot ask now (out of
//     requests, no answer): transport.opendata.ch's /v1/formation, which passes on the same service with a key of its
//     own, by the trip's id (parseTripFormation).
//   - how full: opentransportdata.swiss's occupancy forecast (SBB, BLS, SOB, Thurbo, zb) per class (1 low, 2 medium,
//     3 high), from the engine with the plan (the boarding call's `occupancy`) when it lists "occupancy" and has one;
//     else as transport.opendata.ch's station board passes it on (capacity1st / capacity2nd). It is one
//     figure per class for the train from this stop to the next, not per coach: no open source has coach-level
//     occupancy. (A bus's is the engine's alone, of MVV's regional buses: src/app/boarding-strip.ts crowdStrip().)
//   - without a formation: the sectors the timetable gives the train at this platform ("7A-D"), so the view can at
//     least show where it stops.

import type { Code } from '@connectrpc/connect';
import { CODE } from './grpc-web.ts';
import type { StationRouteEndpoint } from './station-route.ts';
import type { Formation, FormationVehicle } from './gen/kante/v1/engine_pb.js';
import { feedHas } from './regions.ts';
import { uicOf } from './station-id.ts';

/** What is needed of the engine's client (KANTE, engine.ts): its GetFormation, which throws a KanteError (`code`:
 *  the gRPC status) when it has no answer; whether it has an optional part (its meta's features). */
export interface TrainEngine { base: string; formation(evu: string, date: string, train: string): Promise<Formation>; has?(feature: string): boolean }

/** One end of a ride: the stop, its platform, the station model it is in, and the walk that comes before (at the
 *  boarding end: where it starts) or after (at the alighting end: where it goes). */
export interface RideEnd {
  uic: string;
  /** The platform or stop edge: "7", "H"; the sectors the timetable gives the vehicle there: "A-D", "AB", ''. */
  ref: string;
  sectors: string;
  name: string;
  /** The station model it is in (Station3D.has), or null. */
  key: string | null;
  /** The other end of the walk at this stop (a station router endpoint), or null when it is not in the model. */
  walk: StationRouteEndpoint | null;
  /** The stop's position, and the compass direction the vehicle travels in there (degrees; null if not known). */
  ll: LngLat | null;
  heading: number | null;
  /** The ride before (at the boarding end of a change) whose coach you get off: the walk starts at its door. */
  via?: Station3DTrain | null;
}
/** A ride as the 3D view shows it: the vehicle at the end `role` (board: the walk leads to it; alight: the walk starts
 *  from it), with both ends so that the coach is chosen once for the whole ride (coach-plan.ts). */
export interface Station3DTrain {
  /** The trip and its day, and the boarding stop: the same ride whichever end is shown. */
  id: string;
  /** The timetable feed the trip is of (RideLeg.feed: "ch", "delfi"; '' or left out: the engine's first). A feed
   *  whose region publishes no coach order or forecast is not asked for one, wherever the train is boarded. */
  feed?: string;
  mode: 'train' | 'tram' | 'bus' | 'other';
  role: 'board' | 'alight';
  board: RideEnd;
  alight: RideEnd;
  /** You stay on one trip from end to end (the formation's coaches are the same at both): the coach is chosen over
   *  both ends. False when you stay seated across trips (another train number on the way). */
  through: boolean;
  /** Trains in a row with this one (changes from train to train), in order, this one among them (each at its
   *  boarding end): their coaches are chosen together (coach-plan.ts). Null or one: this ride alone. */
  chain?: Station3DTrain[] | null;
  /** The train number at the end shown, "1083". */
  number: string;
  /** The national timetable's trip id at the end shown (".ojp-91-1-D.1.TA.994.j26") and its service day: that very
   *  trip's formation and forecast from transport.opendata.ch. */
  trip?: string;
  tripDate?: string;
  /** "Schweizerische Bundesbahnen SBB", "BLS AG (bls)" (the timetable's operator name). */
  operator: string;
  /** "IC", "S". */
  category: string;
  /** "IC8", "S31". */
  line: string;
  headsign: string;
  /** The operating day, "2026-11-24". */
  date: string;
  /** When it leaves the boarding stop (unix seconds, as timetabled), and the delay the live data has there. */
  dep: number | null;
  delayS?: number | null;
  /** The end shown: its station (UIC), platform and the timetable's sectors there (= board or alight's). */
  uic: string;
  ref: string;
  sectors: string;
  /** Where you get off (UIC, name): a train that splits on the way is boarded in the part that stops there. */
  toUic?: string;
  toName?: string;
  /** The engine's occupancy forecast at the boarding stop (its plan's boarding call), null when it has none. */
  occupancy?: TrainShown['crowd'];
}
/** The end of the ride the view shows. */
export const endOf = (t: Station3DTrain): RideEnd => (t.role === 'board' ? t.board : t.alight);
/** 1: few people, 2: some, 3: many (the forecast's own three levels). */
export type TrainCrowd = 1 | 2 | 3;
export type TrainCoachKind = 'coach' | 'loco' | 'restaurant' | 'sleeper' | 'luggage' | 'other';
export interface TrainCoach {
  /** Its place in the train (1 = the first in the formation's order; locomotives count). */
  pos: number;
  /** The number on the coach (seat reservations); null when it has none. */
  number: number | null;
  /** The platform's sectors it stands in at this stop. */
  sectors: string[];
  /** 1, 2, 12 (both), or null (no seats: a locomotive, a luggage van). */
  cls: 1 | 2 | 12 | null;
  kind: TrainCoachKind;
  /** Metres. */
  len: number;
  closed: boolean;
  /** Its class limits are lifted today (a 1st class coach anyone may use). */
  declassed: boolean;
  wheelchair: boolean;
  bike: boolean;
  stroller: boolean;
  family: boolean;
  business: boolean;
  lowFloor: boolean;
  /** The same vehicle at every stop: its European vehicle number, else its place in the train ("pos:4"). */
  id: string;
  /** Where this part of the train goes, when the train is split on the way (else null). */
  goesTo: string | null;
  /** It stops where you get off (true / false); null: not known (no stop given, or the formation does not say). */
  reaches: boolean | null;
}
export interface TrainShown {
  train: Station3DTrain;
  /** In the order of the formation (pos), or null: no formation for this train. */
  coaches: TrainCoach[] | null;
  /** Known coach order without platform positions, for the journey sheet. */
  unplacedCoaches?: TrainCoach[];
  /** The platform's sectors the train stands in: from the formation, else the timetable's. */
  sectors: string[];
  crowd: { first: TrainCrowd | null; second: TrainCrowd | null } | null;
  /** The forecast came by transport.opendata.ch's station board (an engine without "occupancy"), not the engine. */
  crowdVia?: 'transport.opendata.ch';
  /** Why there are no coaches: 'nokey' (no source has a key), 'none' (no formation for this train), 'failed',
   *  'operator' (a railway the service does not have), 'unplaced' (listed, but not where they stop here), 'pending'
   *  (not published yet: from about three hours before the train starts). */
  missing?: 'nokey' | 'none' | 'failed' | 'operator' | 'unplaced' | 'pending';
  /** With 'pending': when the formation is expected (ISO time), if known. */
  availableFrom?: string | null;
  /** Something failed that may work when asked again (no answer, too many requests): the formation ('failed', or
   *  'pending' within hours) or the forecast. */
  retry?: boolean;
  /** The forecast could not be asked for (no answer): not the same as none for this train. */
  crowdFailed?: boolean;
}

// ------------------------------------------------------------------ the railway
const EVU: [RegExp, string][] = [
  // the service's OeBB is the Oensingen-Balsthal-Bahn, its VDBB the Verein Dampfbahn Bern; Austria's ÖBB is not in it
  // (before SBB: "Bundesbahnen" is in both names)
  [/Oensingen|\bOeBB\b/, 'OeBB'],
  [/[ÖO]BB\b|sterreichische Bundesbahnen/i, ''],
  [/\bSBB\b|Schweizerische Bundesbahnen|\bCFF\b|\bFFS\b/i, 'SBBP'],
  [/\bBLS\b/i, 'BLSP'],
  [/S[üu]dostbahn|\bSOB\b/i, 'SOB'],
  [/thurbo/i, 'THURBO'],
  [/Rh[äa]tische|\bRhB\b/i, 'RhB'],
  [/Zentralbahn|\bzb\b/i, 'ZB'],
  [/\bTPF\b|fribourgeois/i, 'TPF'],
  [/\bTRN\b|transN/i, 'TRN'],
  [/\bMBC\b|Morges-Bi[èe]re/i, 'MBC'],
  [/\bSZU\b|Sihltal/i, 'SZU'],
  [/\bVDBB\b|Dampfbahn Bern/i, 'VDBB'],
];
export const evuOf = (operator: string | null | undefined): string | null => {
  for (const [re, code] of EVU) if (re.test(operator || '')) return code || null;
  return null;
};

/** "A-D" (or "D-A") → A, B, C, D; "AB" / "B,A" → A, B; '' → []. Sorted. */
export function sectorList(s: string | null | undefined): string[] {
  const t = String(s || '').toUpperCase().replace(/\s+/g, '');
  if (!t || t === 'N/A') return [];
  const out: string[] = [];
  for (const part of t.split(',')) {
    const m = /^([A-Z])[-–]([A-Z])$/.exec(part);
    if (m) {
      const a = Math.min(m[1].charCodeAt(0), m[2].charCodeAt(0)), b = Math.max(m[1].charCodeAt(0), m[2].charCodeAt(0));
      for (let c = a; c <= b; c++) out.push(String.fromCharCode(c));
      continue;
    }
    for (const ch of part) if (/[A-Z]/.test(ch)) out.push(ch);
  }
  return [...new Set(out)].sort();
}

const LOCO = /^(Re|Ae|Ee|Am|Bm|Tm|Aem|Eem|Rem|Be|Ge|HGe|Gem)[\s_\d]/i;
/** A vehicle the engine read from the stop-based short string (`shortKind`): its kind and classes there, as
 *  transport.opendata.ch reads the same string (a classless "K" has no seats to offer: 'other'). */
const SHORT: Record<string, [TrainCoachKind, 1 | 2 | 12 | null]> = {
  1: ['coach', 1], 2: ['coach', 2], 12: ['coach', 12], FA: ['coach', 2], K: ['other', null], CC: ['sleeper', 2], WL: ['sleeper', null],
  WR: ['restaurant', null], W1: ['restaurant', 1], W2: ['restaurant', 2], LK: ['loco', null], D: ['luggage', null],
};
function kindOf(v: FormationVehicle): TrainCoachKind {
  if (v.shortKind) return (SHORT[v.shortKind] || ['other'])[0];
  const seats = v.seatsFirst + v.seatsSecond;
  if (v.restaurantPlaces > 0 && v.restaurantPlaces >= seats) return 'restaurant';   // a dining car (some seats in it or not)
  if (v.beds > 0) return 'sleeper';
  if (seats > 0) return 'coach';
  if (LOCO.test(v.typeCode + ' ')) return 'loco';
  return /^D/.test(v.typeCode) ? 'luggage' : 'other';
}

/** The coaches standing at stop `uic`, in the formation's order; null when the formation does not have this stop. */
export function parseFormation(formation: Formation | null | undefined, uic: string | number, toUic?: string | number | null, arriving = false): TrainCoach[] | null {
  if (!formation) return null;
  const here = (s: string | undefined) => !!s && s === String(uic);
  const there = (s: string | undefined) => toUic != null && !!s && s === String(toUic);
  // a train that splits: where each part goes, by position (only when there is more than one goal)
  const stop = formation.stops.find((f) => here(f.uic));
  const goals = (stop && stop.goals) || [];
  const goalOf = (pos: number) => {
    if (goals.length < 2) return null;
    const g = goals.find((x) => x.fromPosition <= pos && pos <= x.toPosition);
    return (g && g.destination) || null;
  };
  // Every formation lists the vehicles of one part of the journey. Where the train is put together anew (it turns,
  // coaches are added or left), a vehicle can be in the formation arriving and in the one leaving: the one leaving
  // counts, and a vehicle whose run ends here (toStop) is not boarded here.
  // A vehicle's list of stops can run over the whole journey, past its own part (from its fromStop to its toStop: seen
  // for SBB's S 19262 and BLS's S 15463 on 9 December 2026, whose coaches were counted twice where a second part ran):
  // it is at a stop only within its part, in the order of the journey's stops.
  const order = new Map(formation.stops.map((s, i) => [s.uic, i] as const));
  const within = (v: FormationVehicle, u: string) => {
    const i = order.get(u), a = v.fromUic ? order.get(v.fromUic) : undefined, b = v.toUic ? order.get(v.toUic) : undefined;
    return i == null || ((a == null || a <= i) && (b == null || i <= b));
  };
  const cands: { v: FormationVehicle; sectors: string; ends: boolean; starts: boolean }[] = [];
  for (const v of formation.vehicles) {
    const at = v.stops.find((s) => here(s.uic));
    if (!at || !within(v, String(uic))) continue;
    cands.push({ v, sectors: at.sectors, ends: here(v.toUic), starts: here(v.fromUic) });
  }
  // The parts of a unit (a Thurbo GTW: cab coaches, power module, middle coach) can all carry the unit's EVN: such a
  // vehicle is told apart by its type and, of the same type in its part of the journey, its place (else the unit
  // would be one coach). A vehicle in the arriving and the leaving part keeps its id.
  // (the same EVN at other places of the same part: a unit's; at the same place, the same vehicle listed again)
  const places = new Map<string, Set<number>>();
  for (const v of formation.vehicles) {
    if (!v.evn) continue;
    const k = v.evn + '|' + v.fromUic + '|' + v.toUic;
    places.set(k, (places.get(k) || new Set()).add(v.position));
  }
  const unitEvn = new Set([...places].filter(([, p]) => p.size > 1).map(([k]) => k.split('|')[0]));
  const evnOf = (v: FormationVehicle) => {
    if (!v.evn) return v.shortKind && v.number ? 'no:' + v.number : '';
    if (!unitEvn.has(v.evn)) return v.evn;
    const same = formation.vehicles.filter((w) => w.evn === v.evn && w.typeCode === v.typeCode && w.fromUic === v.fromUic && w.toUic === v.toUic)
      .sort((a, b) => a.position - b.position);
    const n = same.indexOf(v);
    return `${v.evn}/${v.typeCode}${n > 0 ? '#' + n : ''}`;
  };
  // where you get off (arriving), the other way round: the coaches arriving count, not those that start here
  const leaving = arriving ? (cands.some((c) => !c.starts) ? cands.filter((c) => !c.starts) : cands)
    : cands.some((c) => !c.ends) ? cands.filter((c) => !c.ends) : cands;
  leaving.sort((a, b) => arriving ? Number(b.ends) - Number(a.ends) : Number(b.starts) - Number(a.starts));
  const seen = new Set<string>(), out: TrainCoach[] = [];
  for (const { v, sectors } of leaving) {
    const pos = v.position;
    // (a vehicle from the short string has no EVN: its number, as transport.opendata.ch's coaches are told apart)
    const evn = evnOf(v);
    const id = evn ? 'evn|' + evn : 'pos|' + pos;
    if (seen.has(id)) continue;
    seen.add(id);
    const kind = kindOf(v);
    const short = v.shortKind ? (SHORT[v.shortKind] || ['other', null])[1] : undefined;
    const c1 = short !== undefined ? short === 1 || short === 12 : v.seatsFirst > 0, c2 = short !== undefined ? short === 2 || short === 12 : v.seatsSecond > 0;
    const status = v.status || 'Normal';
    out.push({
      pos, number: v.number ? v.number : null, id: evn ? evn : 'pos:' + pos,
      sectors: sectorList(sectors),
      cls: c1 && c2 ? 12 : c1 ? 1 : c2 ? 2 : null,
      kind,
      len: v.lengthM > 8 && v.lengthM < 40 ? v.lengthM : kind === 'loco' ? 18.5 : 26.5,
      closed: v.closed || /^Geschlossen/.test(status),
      declassed: /Deklassiert/.test(status),
      wheelchair: v.wheelchair || v.wheelchairSpaces > 0,
      bike: v.bike || v.bikePlatform || v.bikeHooks > 0,
      stroller: v.stroller,
      family: v.family,
      business: v.business,
      lowFloor: v.lowFloor,
      goesTo: goalOf(pos),
      reaches: toUic == null ? null : v.stops.some((s) => there(s.uic)) && within(v, String(toUic)),
    });
  }
  if (!out.length) return null;
  // a formation that lists its coaches only where it starts and ends (no detail per stop) says nothing about where
  // you get off: not known, rather than "no coach stops there"
  if (toUic != null && !out.some((c) => c.reaches)) out.forEach((c) => { c.reaches = null; });
  return out.sort((a, b) => a.pos - b.pos);
}

// ------------------------------------------------------------------ transport.opendata.ch's /v1/formation
/** A stop of transport.opendata.ch's /v1/formation answer (the parts read here): the coaches there, the front first
 *  in the direction the train leaves in, and how far each part of the train runs. */
export interface TripFormationStop {
  station?: { id?: string | null } | null;
  coaches?: {
    position?: number; sector?: string | null; number?: string | number | null; type?: string; classes?: number[];
    offers?: string[]; closed?: boolean;
  }[];
  destinations?: { id?: string | null; name?: string | null; fromPosition?: number; toPosition?: number }[];
}
export interface TripFormationAnswer { status?: string; availableFrom?: string | null; stops?: TripFormationStop[] }
const TRIP_KIND: Record<string, TrainCoachKind> = {
  coach: 'coach', family: 'coach', restaurant: 'restaurant', couchette: 'sleeper', sleeper: 'sleeper', baggage: 'luggage', locomotive: 'loco',
};
/** The coaches standing at stop `uic` in transport.opendata.ch's /v1/formation answer (as parseFormation reads the
 *  service's own): null when the answer does not have this stop. A coach is the same at every stop by its number
 *  (positions can be counted anew where the train turns); one without a number by its place at this stop. */
export function parseTripFormation(stops: TripFormationStop[] | null | undefined, uic: string | number, toUic?: string | number | null): TrainCoach[] | null {
  if (!stops) return null;
  const at = (u: string | number) => stops.find((s) => s.station && String(s.station.id) === String(u));
  const here = at(uic);
  if (!here || !here.coaches || !here.coaches.length) return null;
  const there = toUic != null ? at(toUic) : undefined;
  // (one without a number only at this stop: positions are counted anew where the train turns)
  const idOf = (c: NonNullable<TripFormationStop['coaches']>[number], u: string | number = uic) =>
    (c.number != null && String(c.number) !== '' ? 'no:' + c.number : `pos:${c.position}@${u}`);
  const thereIds = there && there.coaches ? new Set(there.coaches.filter((c) => c.type !== 'parked').map((c) => idOf(c, toUic!))) : null;
  const goals = here.destinations || [];
  const out: TrainCoach[] = [];
  for (const c of here.coaches) {
    const pos = Number(c.position) || out.length + 1;
    const offers = new Set(c.offers || []);
    const classes = new Set(c.classes || []);
    // (a coach without a class has no seats to offer: a service or special coach)
    const kind = (classes.size || !/^(coach|family)$/.test(c.type || '') ? TRIP_KIND[c.type || ''] : null) || 'other';
    const goal = goals.length > 1 ? goals.find((g) => (g.fromPosition ?? 0) <= pos && pos <= (g.toPosition ?? 0)) : null;
    const n = Number(c.number);
    out.push({
      pos, number: Number.isFinite(n) && n > 0 ? n : null, id: idOf(c),
      sectors: sectorList(c.sector),
      cls: classes.has(1) && classes.has(2) ? 12 : classes.has(1) ? 1 : classes.has(2) ? 2 : null,
      kind, len: kind === 'loco' ? 18.5 : 26.5,
      closed: !!c.closed || c.type === 'parked', declassed: false,
      wheelchair: offers.has('wheelchair'), bike: offers.has('bicycle') || offers.has('bicycleReservation'),
      stroller: offers.has('stroller'), family: c.type === 'family' || offers.has('family'), business: offers.has('business'),
      lowFloor: offers.has('lowFloor'),
      goesTo: (goal && goal.name) || null,
      // a coach without a number: there with the train when it does not split, else not known
      // (a part that ends where you get off is not listed there: the answer lists the coaches leaving a stop)
      reaches: toUic != null && goal && String(goal.id) === String(toUic) ? true : !thereIds ? null : thereIds.has(idOf(c, toUic!)) ? true
        : idOf(c).startsWith('pos:') ? (goals.length > 1 ? null : true) : false,
    });
  }
  if (toUic != null && !out.some((c) => c.reaches)) out.forEach((c) => { c.reaches = null; });
  return out.sort((a, b) => a.pos - b.pos);
}

// ------------------------------------------------------------------ fetching
const TIMEOUT_MS = 8000;
async function getJson(url: string, headers?: Record<string, string>): Promise<{ status: number; json: unknown }> {
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), TIMEOUT_MS);
  try {
    const r = await fetch(url, { headers, signal: ctl.signal });
    let json: unknown = null;
    try { json = await r.json(); } catch (e) { /* an empty or broken answer */ }
    return { status: r.status, json };
  } finally { clearTimeout(t); }
}
/** The train's formation, by way of the engine (GetFormation: it holds the service's key). */
async function formationOf(engine: TrainEngine, evu: string, date: string, number: string): Promise<FormationGot> {
  if (!engine.base) return { formation: null, missing: 'nokey' };
  try {
    return { formation: await engine.formation(evu, date, number) };
  } catch (e) {
    const code = (e as { code?: Code }).code;
    // no key on the engine (or one the service refused), or an engine without GetFormation: the same to us
    if (code === CODE.FailedPrecondition || code === CODE.Unimplemented) return { formation: null, missing: 'nokey' };
    if (code === CODE.NotFound) return { formation: null, missing: 'none' };
    return { formation: null, missing: 'failed' };
  }
}

const TAPI = 'https://transport.opendata.ch/v1/';
/** missing 'unknown': a trip transport.opendata.ch's timetable does not have (an extra train). */
type TripFormationGot = { stops?: TripFormationStop[]; missing?: 'none' | 'unknown' | 'operator' | 'pending' | 'failed'; availableFrom?: string | null };
/** That very trip's formation from transport.opendata.ch's /v1/formation (the same service, asked with its own key). */
async function tripFormationOf(trip: string, date: string): Promise<TripFormationGot> {
  const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: trip, date }));
  const a = r.status === 200 && r.json && typeof r.json === 'object' ? r.json as TripFormationAnswer : null;
  if (!a) return { missing: r.status === 404 ? 'none' : 'failed' };
  if (a.status === 'available' && Array.isArray(a.stops) && a.stops.length) return { stops: a.stops };
  if (a.status === 'pending') return { missing: 'pending', availableFrom: a.availableFrom || null };
  if (a.status === 'unsupported') return { missing: 'operator' };
  if (a.status === 'unknown') return { missing: 'unknown' };
  if (a.status === 'none' || a.status === 'available') return { missing: 'none' };
  return { missing: 'failed' };
}

interface BoardEntry { name?: string; number?: string; category?: string; stop?: { departure?: string; platform?: string | null; prognosis?: { capacity1st?: number | string | null; capacity2nd?: number | string | null } }; capacity1st?: number | string | null; capacity2nd?: number | string | null }
const crowdOf = (v: unknown): TrainCrowd | null => { const n = Number(v); return n === 1 || n === 2 || n === 3 ? n : null; };
const crowdPair = (a: unknown, b: unknown): TrainShown['crowd'] => {
  const first = crowdOf(a), second = crowdOf(b);
  return first || second ? { first, second } : null;
};
/** "2026-11-24 14:31" in Swiss time. */
function swissMinute(unix: number) {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
    .formatToParts(new Date(unix * 1000)).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}`;
}
/** The occupancy forecast at the boarding stop, per class: the engine's (with the plan), else transport.opendata.ch's
 *  station board. The board stays for the trains the engine has none for: it gives TPF's trains a figure the open
 *  dataset has not (docs/train-formation.md, "Where the data comes from"). null: no forecast for this train; throws
 *  when the board could not be asked (no answer). */
async function crowdAt(t: Station3DTrain, engine: TrainEngine): Promise<TrainShown['crowd']> {
  // at the boarding stop whichever end is shown (the forecast is for the train from there); the train number is the
  // boarding trip's only when you stay on one trip
  const b = t.board, dep = t.dep;
  if (t.mode !== 'train' || dep == null) return null;
  if (t.occupancy && engine.has?.('occupancy')) return t.occupancy;
  // (the forecast is the Swiss service's station board: of a station it has a number for)
  const uic = uicOf(b.uic);
  if (!uic) return null;
  t = { ...t, uic, ref: b.ref, number: t.role === 'board' || t.through ? t.number : '' };
  const q = new URLSearchParams({ id: t.uic, datetime: swissMinute(dep - 60), limit: '40' });
  q.append('transportations[]', 'train');
  const r = await getJson(TAPI + 'stationboard?' + q);
  const sb = r.json && typeof r.json === 'object' ? (r.json as { stationboard?: BoardEntry[] }).stationboard : null;
  if (r.status !== 200 || !Array.isArray(sb)) throw new Error('no station board: HTTP ' + r.status);
  const board: BoardEntry[] = sb;
  const num = Number(t.number);
  // by its number; without one, the same line at the same minute from the same platform (not one the other way)
  const plat = (j: BoardEntry) => String((j.stop && j.stop.platform) || '').replace(/[^0-9].*$/, '');
  const near = (j: BoardEntry, s: number) => !!(j.stop && j.stop.departure) && Math.abs(Date.parse(j.stop.departure!) / 1000 - dep) < s;
  // (the line is the boarding trip's only when you stay on one trip)
  const sameLine = t.role === 'board' || t.through;
  const hit = board.find((j) => Number.isFinite(num) && num > 0 && Number(j.name) === num && near(j, 180))
    || (!(num > 0) && sameLine ? board.find((j) => near(j, 60)
      && `${j.category}${j.number}` === t.line && plat(j) !== '' && plat(j) === t.ref.replace(/[^0-9].*$/, '')) : undefined);
  if (!hit) return null;
  const pr = (hit.stop && hit.stop.prognosis) || {};
  return crowdPair(pr.capacity1st ?? hit.capacity1st, pr.capacity2nd ?? hit.capacity2nd);
}

/** The train's formation: the service's answer by way of the engine (formation), else that of transport.opendata.ch
 *  for the trip (tripStops), else why there is none. */
type FormationGot = { formation: Formation | null; tripStops?: TripFormationStop[]; missing?: TrainShown['missing']; availableFrom?: string | null };
/** One answer per id for a while: `keepMs` of it (0: asked again next time). */
function memo<T>(map: Map<string, Promise<T>>, id: string, make: () => Promise<T>, keepMs: (v: T) => number): Promise<T> {
  let p = map.get(id);
  if (!p) {
    const made = make();
    map.set(id, p = made);
    void made.then((v) => {
      const ms = keepMs(v);
      if (ms <= 0) { if (map.get(id) === made) map.delete(id); } else setTimeout(() => { if (map.get(id) === made) map.delete(id); }, ms);
    });
  }
  return p;
}
/**
 * When a coach order not published yet is to be, from transport.opendata.ch's `availableFrom`: three hours before the
 * train starts. The service has been sending the train's start plus three hours instead (R 16 from Chur at 13:08:
 * "2026-12-11T16:08:00+0100", read in its own time zone as it should be): a time later than three hours before the
 * train leaves where you board cannot be right, and is read as that (six hours earlier); one that still does not fit
 * is not shown. depS: the train's departure where you board, Unix seconds.
 */
export function publishedFrom(iso: string | null | undefined, depS: number | null | undefined): string | null {
  const at = iso ? Date.parse(iso) : NaN;
  if (!Number.isFinite(at)) return null;
  if (depS == null) return iso!;
  const latest = depS * 1000 - 3 * 3600e3 + 600e3; // (ten minutes' leeway for the timetables' differences)
  if (at <= latest) return iso!;
  const back = at - 6 * 3600e3;
  return back <= latest ? new Date(back).toISOString() : null;
}
// a failure is asked again next time; a formation not published yet after 5 s; an answer kept three minutes
const keepFor = (missing: string | undefined) => (missing === 'failed' ? 0 : missing === 'pending' ? 5e3 : 180e3);
const engineFormations = new Map<string, Promise<FormationGot>>();
const tripFormations = new Map<string, Promise<TripFormationGot>>();
const hasStop = (f: Formation, uic: string) => f.vehicles.some((v) => v.stops.some((s) => s.uic === String(uic)));
/** The formation for the end shown (`uic`): the engine's, else (none, none with this stop, or not asked now) the
 *  trip's own from transport.opendata.ch, which has had formations the engine's request did not find. */
/** fresh: asked again, not answered from what was kept ("Try again": the coach order may be out since). */
export async function formationFor(t: Pick<Station3DTrain, 'operator' | 'number' | 'date' | 'trip' | 'tripDate' | 'uic' | 'dep'>, engine: TrainEngine, fresh = false): Promise<FormationGot> {
  const evu = evuOf(t.operator);
  const num = String(Number(t.number) || t.number || '');
  // the service day of the trip at the end shown (a ride stayed on across midnight has another one at its end)
  const day = t.tripDate || t.date;
  if (!(evu && num) && !t.trip) return { formation: null, missing: 'operator' };
  if (fresh) { engineFormations.delete([evu, day, num].join('|')); if (t.trip) tripFormations.delete(t.trip + '|' + day); }
  const failed = (): FormationGot => ({ formation: null, missing: 'failed' });
  const got: FormationGot = evu && num
    ? await memo(engineFormations, [evu, day, num].join('|'), () => formationOf(engine, evu, day, num).catch(failed), (v) => keepFor(v.missing))
    : { formation: null, missing: 'operator' };
  if ((got.formation && hasStop(got.formation, t.uic)) || !t.trip) return got;
  const trip = t.trip;
  const alt = await memo(tripFormations, trip + '|' + day, () => tripFormationOf(trip, day).catch((): TripFormationGot => ({ missing: 'failed' })),
    (v) => keepFor(v.missing));
  if (alt.stops) return { formation: null, tripStops: alt.stops };
  if (got.formation) return got; // (the engine's, though without this stop)
  if (alt.missing === 'pending') return { formation: null, missing: 'pending', availableFrom: publishedFrom(alt.availableFrom, t.dep) };
  if (alt.missing === 'none') return { formation: null, missing: 'none' };
  // a trip it does not know: the engine's answer stands (asked again when that failed)
  if (alt.missing === 'unknown') return { formation: null, missing: got.missing === 'failed' ? 'failed' : 'none' };
  if (alt.missing === 'failed') return { formation: null, missing: got.missing === 'none' || got.missing === 'failed' || got.missing === 'nokey' ? 'failed' : got.missing };
  // a railway transport.opendata.ch does not have formations of
  return { formation: null, missing: got.missing === 'failed' || got.missing === 'none' ? got.missing : 'operator' };
}
/** The coaches standing at the end shown, as the view uses them: null when the formation does not place them there. */
export function coachesAt(f: FormationGot, t: Station3DTrain): Pick<TrainShown, 'coaches' | 'unplacedCoaches' | 'missing' | 'availableFrom'> {
  // at the boarding end, which coaches stop where you get off; at the alighting end, just the coaches there
  const toUic = t.role === 'board' ? t.toUic : null;
  const coaches = f.tripStops ? parseTripFormation(f.tripStops, t.uic, toUic) : parseFormation(f.formation, t.uic, toUic, t.role === 'alight');
  if (coaches && !coaches.some((c) => c.sectors.length)) return { coaches: null, unplacedCoaches: coaches, missing: 'unplaced' };
  if (coaches) return { coaches };
  return { coaches: null, missing: f.formation || f.tripStops ? 'none' : f.missing || 'none', availableFrom: f.availableFrom };
}

const cache = new Map<string, Promise<Omit<TrainShown, 'train'>>>();
/** The forecasts asked for (kept apart: a train asked for again over its formation does not ask for it again). */
const crowds = new Map<string, Promise<{ c: TrainShown['crowd']; failed: boolean }>>();
/** The train's coaches at the end shown and how full it is; what fails is left out (the promise never rejects). */
/** fresh: "Try again": asked again, not answered from what was kept (it kept "not published yet" for minutes after the
 *  coach order was out). */
export function loadTrain(t: Station3DTrain, engine: TrainEngine, fresh = false): Promise<TrainShown> {
  const id = [t.id, t.role, t.operator, t.line, t.number, t.trip, t.tripDate, t.date, t.dep, t.uic, t.ref, t.sectors, t.toUic, t.feed || ''].join('|');
  if (fresh) cache.delete(id);
  if (!cache.has(id)) {
    // What there is of a train is said by its trip's feed (src/regions.ts feedHas()): Germany and Austria publish
    // no coach order and no crowding forecast of their trains in the open (Germany's of MVV's buses only), so a
    // trip of their feeds is not asked for a coach order, its crowding is the engine's or, at a Swiss station, the
    // station board's, and the page says so in one line or not at all; a Swiss train is asked, wherever it stops. ÖBB's coach order is only on
    // an unofficial web backend (docs/train-formation.md, "Where the data comes from"), which the app does not use.
    const formation = t.mode === 'train' && feedHas(t.feed, 'formation') ? formationFor(t, engine, fresh) : Promise.resolve<FormationGot>({ formation: null, missing: 'operator' });
    // how full: the forecast from where you board (also shown at the end you get off)
    let crowdFailed = false;
    const crowdId = [t.board.uic, t.dep, t.role === 'board' || t.through ? t.number : '', t.line, JSON.stringify(t.occupancy || null)].join('|');
    const crowd = !feedHas(t.feed, 'occupancy') ? Promise.resolve(null)
      : memo(crowds, crowdId, () => crowdAt(t, engine).then((c) => ({ c, failed: false }), () => ({ c: null, failed: true })), (v) => (v.failed ? 0 : 180e3))
        .then((v) => { crowdFailed = v.failed; return v.c; });
    const p = Promise.all([formation, crowd]).then(([f, crowd]) => {
      const placement = coachesAt(f, t);
      const { coaches } = placement;
      const fromCoaches = coaches ? [...new Set(coaches.flatMap((c) => c.sectors))].sort() : [];
      // a formation not published yet is asked again once it is to be (before then the answer stays the same)
      const due = placement.missing === 'pending' && !(placement.availableFrom && Date.parse(placement.availableFrom) > Date.now() + 60e3);
      const retry = (!coaches && !placement.unplacedCoaches && (placement.missing === 'failed' || due)) || crowdFailed;
      const via = crowd && !(t.occupancy && engine.has?.('occupancy')) ? { crowdVia: 'transport.opendata.ch' as const } : {};
      return { ...placement, sectors: fromCoaches.length ? fromCoaches : sectorList(t.sectors), crowd, ...via, ...(retry ? { retry } : {}), ...(crowdFailed ? { crowdFailed } : {}) };
    });
    cache.set(id, p);
    // what failed (or is not published yet) is asked again at the next opening; a good answer is kept three minutes
    // (one not published yet only until it is to be: asked again then, it is not this answer again)
    p.then((s) => {
      if (s.retry) { cache.delete(id); return; }
      // (not published yet: kept half a minute at most, as it may come out before the time the service says)
      const from = s.missing === 'pending' ? (s.availableFrom ? Date.parse(s.availableFrom) - Date.now() : 0) : NaN;
      setTimeout(() => { if (cache.get(id) === p) cache.delete(id); }, s.missing === 'pending' ? Math.min(30e3, Math.max(5e3, from)) : 180e3);
    });
  }
  return cache.get(id)!.then(data => ({ ...data, train: t }));
}

// ------------------------------------------------------------------ where to get on
/** Why no coach is recommended: the train splits and its data does not say which part stops where you get off; no
 *  coach of your class; none with a wheelchair space. */
export type TrainPickMissing = 'portion' | 'class' | 'wheelchair';
/** The coaches to get on (indices): open, in the part of the train that stops where you get off, of your class, with
 *  a wheelchair space when you need one. Nothing is recommended when one of these cannot be confirmed. */
export function coachesFor(coaches: TrainCoach[], cls: 1 | 2, wheelchair: boolean): { picks: number[]; missing: TrainPickMissing | null } {
  let pool = coaches.map((c, i) => ({ c, i }))
    .filter(({ c }) => !c.closed && c.kind !== 'loco' && c.kind !== 'luggage' && c.kind !== 'other' && c.kind !== 'restaurant' && c.sectors.length);
  const parts = new Set(coaches.map((c) => c.goesTo).filter(Boolean));
  if (pool.some(({ c }) => c.reaches === true)) pool = pool.filter(({ c }) => c.reaches === true);
  else if (parts.size > 1) return { picks: [], missing: 'portion' };
  pool = pool.filter(({ c }) => c.cls === 12 || c.cls === cls || (cls === 2 && c.declassed));
  if (!pool.length) return { picks: [], missing: 'class' };
  if (wheelchair) {
    pool = pool.filter(({ c }) => c.wheelchair);
    if (!pool.length) return { picks: [], missing: 'wheelchair' };
  }
  return { picks: pool.map(({ i }) => i), missing: null };
}
