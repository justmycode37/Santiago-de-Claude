// One lazy worker owns the search cache, the timetable and both walking areas.
// Adapt its scheduled results to the same messages consumed by the app views.
import { create } from '@bufbuild/protobuf';
import * as PB from './gen/kante/v1/engine_pb.js';
import { CODE, coord, CoverKind, ll, LiveState, Mode, modeOf, pathOf, PlaceKind, QuayNoun, WalkKind, WalkStepKind } from './kante-api.ts';
import type { KanteAsk } from './engine.ts';
import { distM } from './geo.ts';
import { nowS } from './now.ts';

type Plan = KanteAsk<typeof PB.PlanRequestSchema>;
type Ref = KanteAsk<typeof PB.PlaceRefSchema>;
type Search = KanteAsk<typeof PB.SearchRequestSchema>;
interface Hit {
  id: string; name: string; kind: 'Station' | 'Address' | 'Poi'; detail: string;
  pos: { latE7: number; lonE7: number }; modes: number; icon: string; category: string;
  prominence: number | null; tag: string; distM: number | null; info?: KanteAsk<typeof PB.PoiInfoSchema> | null;
}
interface Position { lat: number; lon: number }
interface Stop {
  id: string; station: string; name: string; platform: string; pos: Position;
  modes: number; precision: PB.QuayPrecision; access: PB.QuayAccess;
}
interface Call { seq: number; stop: Stop; arr: number; dep: number; pickupOnRequest: boolean; dropoffOnRequest: boolean }
interface Service { line: string; category: string; operator: string; mode: string; trip: string; serviceDate: string }
interface Row extends Service { stop: Stop; terminal: Stop; position: number; dep: number }
interface Ride extends Service { kind: 'ride'; terminal: Stop; calls: Call[]; staySeated: boolean; onboard: boolean }
interface Path {
  dist_m: number; climb_m: number; descent_m: number; stairs_up: number; stairs_down: number; lifts: number;
  escalators: number; closed_m: number; unmapped_level_changes: number; geometry: Position[]; levels: number[];
  covered: [number, number, keyof typeof CoverKind][];
  steps: { kind: string; text: string; name: string; level: number; to_level: number; from: number; to: number;
    dist_m: number; cost: { var_m: number; fix_s: number } }[];
}
interface Foot { kind: 'walk' | 'access' | 'egress' | 'transfer' | 'toVia' | 'fromVia'; via?: number; from?: Stop; to?: Stop; dep: number; arr: number; path?: Path }
interface Route { dep: number; arr: number; transfers: number; legs: (Foot | Ride)[] }

// This module also typechecks in the Node tools project without the DOM library.
interface LocalWorker {
  onmessage: (event: { data: { id: number; error?: string; result?: unknown } }) => void;
  onerror: () => void;
  onmessageerror: () => void;
  postMessage(message: unknown): void;
  terminate(): void;
}
declare const Worker: new (url: string, options: { type: 'module' }) => LocalWorker;
let worker: LocalWorker | undefined, next = 0;
const pending = new Map<number, { resolve: (r: unknown) => void; reject: (e: Error) => void }>();
function error(message: string) {
  const code = /outside timetable/.test(message) ? CODE.OutOfRange
    : /unknown (station|quay|trip)|no local walking path|no connected footway|outside the walking network|does not run/.test(message) ? CODE.NotFound
    : /invalid|different endpoints|via station|next stop/i.test(message) ? CODE.InvalidArgument : CODE.Unavailable;
  return Object.assign(new Error(message), { reason: code === CODE.Unavailable ? 'down' : 'refused', code });
}
function start() {
  const w = new Worker('kante-local/worker.mjs', { type: 'module' });
  w.onmessage = ({ data }) => {
    const job = pending.get(data.id);
    if (!job) return;
    pending.delete(data.id);
    if (data.error) job.reject(error(data.error));
    else job.resolve(data.result);
  };
  w.onerror = w.onmessageerror = () => {
    w.terminate();
    if (worker !== w) return;
    worker = undefined;
    for (const job of pending.values()) job.reject(error('Local routing worker unavailable'));
    pending.clear();
  };
  return w;
}
function ask<T>(request: object): Promise<T> {
  return new Promise((resolve, reject) => {
    const w = worker ??= start(), id = ++next;
    w.postMessage({ id, ...request });
    pending.set(id, { resolve: result => resolve(result as T), reject });
  });
}
const kinds = { Station: PlaceKind.STATION, Address: PlaceKind.ADDRESS, Poi: PlaceKind.POI };
const modes = (mask: number) => Array.from({ length: 11 }, (_, i) => i + 1 as PB.Mode).filter(m => mask & (1 << (m - 1)));
const point = (p: Search['near']) => p && { lat: (p.latE7 ?? 0) / 1e7, lon: (p.lonE7 ?? 0) / 1e7 };
const at = (time?: number) => new Date((time ?? nowS()) * 1000).toISOString();
function place(h: Hit) {
  return create(PB.PlaceSchema, {
    id: h.id, kind: kinds[h.kind], name: h.name, detail: h.detail || undefined,
    pos: h.pos, modes: modes(h.modes), distM: h.distM ?? undefined, icon: h.icon, category: h.category || undefined,
    prominence: h.prominence ?? undefined, tag: h.tag || undefined, info: h.info ?? undefined,
  });
}
export async function search(req: Search) {
  const { results } = await ask<{ results: Hit[] }>({
    q: req.q ?? '', near: point(req.near), limit: req.limit || 10, tags: req.tags, named: req.named, radiusM: req.radiusM,
    within: req.within && { southWest: point(req.within.southWest), northEast: point(req.within.northEast) },
  });
  return create(PB.SearchResponseSchema, { results: results.map(place) });
}
export async function reverse(pos: PB.Coord) {
  const { results } = await ask<{ results: Hit[] }>({ reverse: true, near: point(pos) });
  return results.length ? place(results[0]) : create(PB.PlaceSchema, { pos, kind: PlaceKind.COORD });
}
const xy = (p: Position): LngLat => [p.lon / 1e7, p.lat / 1e7];
function quay(s: Stop) {
  const served = modes(s.modes);
  return create(PB.QuaySchema, {
    id: s.id, stationId: s.station, stationName: s.name, label: s.platform, pos: coord(xy(s.pos)), modes: served,
    precision: s.precision, access: s.access, noun: served.includes(Mode.RAIL) ? QuayNoun.TRACK : QuayNoun.STOP,
  });
}
const service = (r: Service, headsign: string) => ({
  line: { name: r.line, category: r.category, mode: modeOf(r.mode), operator: r.operator },
  tripId: r.trip, serviceDate: r.serviceDate, headsign,
});
const call = (c: Call) => create(PB.StopCallSchema, {
  seq: c.seq, quay: quay(c.stop), dep: c.dep, arr: c.arr, aimedDep: c.dep, aimedArr: c.arr, onRequest: c.pickupOnRequest || c.dropoffOnRequest,
});
const geometry = (cs: Call[]) => pathOf(cs.map(c => xy(c.stop.pos)));
export async function departures(req: KanteAsk<typeof PB.DeparturesRequestSchema>) {
  const board = req.at?.case === 'quay' ? 'quay:' + req.at.value : req.at?.value;
  const data = await ask<{ quays: Stop[]; departures: Row[] }>({ board, at: at(req.time), limit: req.limit || 20 });
  const s = data.quays[0];
  return create(PB.DeparturesResponseSchema, {
    station: s && { id: s.station, name: s.name, kind: PlaceKind.STATION, pos: coord(xy(s.pos)) },
    quays: data.quays.map(quay), departures: data.departures.map(r => ({
      ...service(r, r.terminal.name), seq: r.position, dep: r.dep, aimedDep: r.dep, quayId: r.stop.id,
    })),
  });
}
export async function trip(id: string, date: string) {
  const r = await ask<Service & { calls: Call[] }>({ trip: id, serviceDate: date });
  return create(PB.TripSchema, {
    ...service(r, r.calls.at(-1)!.stop.name), calls: r.calls.map(call), geometry: geometry(r.calls), live: LiveState.TIMETABLE,
  });
}
const level = (v: number) => v === -128 ? undefined : v / 2;
const walkKinds = { walk: WalkKind.DIRECT, transfer: WalkKind.TRANSFER, toVia: WalkKind.TO_VIA, fromVia: WalkKind.FROM_VIA, access: WalkKind.ACCESS, egress: WalkKind.EGRESS };
function foot(w: Foot, start?: Ref, end?: Ref, speed = 1.3) {
  const p = w.path, a = w.from && quay(w.from), b = w.to && quay(w.to);
  const from = { pos: a?.pos ?? start?.pos, quay: a }, to = { pos: b?.pos ?? end?.pos, quay: b };
  const line = p ? p.geometry.map(xy) : a && b ? [ll(a.pos), ll(b.pos)] : [];
  return create(PB.WalkSchema, {
    from, to, dep: w.dep, arr: w.arr, durationS: w.arr - w.dep, kind: walkKinds[w.kind], approximate: !p,
    geometry: pathOf(line), distanceM: Math.round(p?.dist_m ?? 0), climbM: Math.round(p?.climb_m ?? 0), descentM: Math.round(p?.descent_m ?? 0),
    stairsUp: p?.stairs_up, stairsDown: p?.stairs_down, lifts: p?.lifts, escalators: p?.escalators, closedM: Math.round(p?.closed_m ?? 0),
    unmappedLevelChanges: p?.unmapped_level_changes, levels: p?.levels.map(v => ({ level: level(v) })),
    covered: p?.covered.map(([from, to, k]) => ({ from, to, kind: CoverKind[k.toUpperCase() as keyof typeof CoverKind] })),
    steps: p?.steps.map(s => ({
      kind: WalkStepKind[s.kind.replace(/([a-z])([A-Z])/g, '$1_$2').toUpperCase() as keyof typeof WalkStepKind],
      from: s.from, to: s.to, level: level(s.level), toLevel: level(s.to_level), text: s.text, name: s.name,
      distM: Math.round(s.dist_m), durS: Math.ceil(s.cost.var_m / speed + s.cost.fix_s),
    })),
  });
}
export async function walk(req: KanteAsk<typeof PB.WalkRequestSchema>) {
  const r = await ask<Foot>({ walk: true, from: point(req.from?.pos), to: point(req.to?.pos), at: at(req.time), options: req.options });
  return foot(r, req.from, req.to, req.options?.walkSpeed);
}
function journey(r: Route, req: Plan) {
  const from = req.start?.case === 'from' ? req.start.value : undefined;
  let walkS = 0, walkM = 0;
  const legs = r.legs.map((l): PB.Leg => {
    if (l.kind !== 'ride') {
      const via = l.via != null ? req.via?.[l.via]?.place : undefined;
      const value = foot(l, l.kind === 'fromVia' ? via : from, l.kind === 'toVia' ? via : req.to, req.options?.walkSpeed);
      walkS += value.durationS;
      walkM += value.distanceM;
      return create(PB.LegSchema, { kind: { case: 'walk', value } });
    }
    const stops = l.calls.map(call);
    return create(PB.LegSchema, { kind: { case: 'ride', value: {
      ...service(l, l.terminal.name), stayOnBoard: l.staySeated, onboard: l.onboard, live: LiveState.TIMETABLE,
      from: stops[0], to: stops.at(-1), intermediate: stops.slice(1, -1), geometry: geometry(l.calls),
    } } });
  });
  const id = [r.dep, r.arr, ...r.legs.flatMap(l => l.kind === 'ride' ? [l.trip, l.calls[0].seq, l.calls.at(-1)!.seq] : [])].join('|');
  return create(PB.JourneySchema, { id, dep: r.dep, arr: r.arr, transfers: r.transfers, durationS: r.arr - r.dep, walkS, walkM, legs });
}
const endpoint = (p?: Ref) => p?.id?.startsWith('st:') ? p.id : point(p?.pos);
export async function plan(req: Plan) {
  const page = req.page?.split(':'), onboard = req.start?.case === 'onboard' && req.start.value;
  const options = {
    ...req.options, arriveBy: !page && !!req.arriveBy, earlier: page?.[0] === 'e', window: 3600,
    via: req.via?.map(v => [v.station || endpoint(v.place), v.stayS || 0]),
    onboard: onboard ? [onboard.tripId, onboard.serviceDate, onboard.nextSeq] : undefined,
  };
  const from = req.start?.case === 'from' ? endpoint(req.start.value) : 'st:onboard';
  const to = endpoint(req.to), when = at(page ? Number(page[1]) : req.time);
  const data = await ask<{ journeys: Route[] }>({ from, to, at: when, options });
  // A station ID selects all its quays for transit. A direct walk can still
  // use the position of the station the user selected.
  if (!page && !options.via?.length && req.start?.case === 'from' && (typeof from === 'string' || typeof to === 'string')) {
    const a = point(req.start.value.pos), b = point(req.to?.pos);
    const reach = (req.options?.walkSpeed ?? 1.3) * (req.options?.maxWalkMin ?? 15) * 60;
    if (a && b && distM([a.lon, a.lat], [b.lon, b.lat]) <= reach) {
      const leg = await ask<Foot>({ walk: true, from: a, to: b, at: when, options }).catch(() => null);
      if (leg) data.journeys.push({ dep: leg.dep, arr: leg.arr, transfers: 0, legs: [leg] });
    }
  }
  const journeys = data.journeys.filter(r => r.legs.some(l => l.kind === 'ride')).map(r => journey(r, req));
  const direct = data.journeys.find(r => r.legs[0]?.kind === 'walk');
  const times = journeys.map(j => j.dep);
  if (options.arriveBy && direct && req.time != null) {
    const delta = direct.arr - req.time;
    direct.dep -= delta;
    direct.arr -= delta;
    const w = direct.legs[0];
    if (w.kind === 'walk') { w.dep = direct.dep; w.arr = direct.arr; }
  }
  return create(PB.PlanResponseSchema, {
    journeys, walkOnly: direct && journey(direct, req),
    earlier: times.length && !onboard ? 'e:' + (Math.min(...times) - 1) : undefined,
    later: times.length && !onboard ? 'l:' + (Math.max(...times) + 1) : undefined,
  });
}
